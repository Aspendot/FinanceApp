import Foundation

/// One replay boundary for the app, background jobs and the desktop export.
public struct FinanceProjection: Sendable {
    public let layered: BankLayeringResult
    public let applied: LocalDataApplier.AppliedItems
    public let timeline: [TimelineEntry]
    public let payday: PaydayView?
    public let lastPayday: String?
    public let phoneCheckedKeys: Set<String>
    public let debts: [DebtEntry]
    public let cash: LiveCashSummary?

    public init(
        bundle: DataBundle,
        notices: [Notice] = [],
        bankTransactions: [BankTransaction] = [],
        accountMapping: [String: String] = [:],
        localModifications: LocalModifications = LocalModifications(),
        today: String
    ) {
        let config = bundle.layerConfig
        let notices = Self.uniqueNotices(notices, today: today)
        let bankTransactions = bankTransactions.filter { $0.date <= today }
        let layered = BankLayering.build(
            bundle: bundle,
            bankTransactions: bankTransactions,
            accountMapping: accountMapping,
            notices: notices,
            categorizer: Categorizer(rules: bundle.rules),
            config: config
        )
        let baseItems = bundle.items + layered.bankItems + layered.pendingItems
        let applied = LocalDataApplier.apply(
            baseItems: baseItems,
            modifications: localModifications,
            config: config,
            layers: bundle.layers,
            appliedBundleDeletions: bundle.appliedPhoneDeletions ?? [:]
        )
        // A row may already be in the ledger but still move a bank balance.
        // Reconcile against it without adding another spending item.
        let rows = Self.settlementRows(layered, bundle: bundle)
        let bankReconcileResult = TimelineReconciler.reconcileWithMetadata(
            timeline: Self.paymentRules(bundle: bundle, edits: localModifications),
            bankRows: rows
        )
        let consumedBankRows = bankReconcileResult.usedRowIndices.sorted().map { rows[$0] }
        let noticeReconciled = TimelineReconciler.reconcilePendingNotices(
            timeline: bankReconcileResult.timeline,
            pendingItems: layered.pendingItems,
            accountBalances: bundle.accountBalances ?? [],
            sourceLabels: bundle.sourceLabels
        )
        let withReminders = LocalDataApplier.mergeCustomReminders(
            timeline: noticeReconciled,
            reminders: localModifications.customReminders,
            deletedIDs: localModifications.deletedCustomReminderIDs
        )
        let appliedChecks = LocalDataApplier.applyBillCheckoffs(
            timeline: withReminders,
            checkoffs: localModifications.billCheckoffs
        )
        let evidence = Self.evidence(
            layered: layered, notices: notices, edits: localModifications,
            rows: rows, keysByRow: bankReconcileResult.keysByRow
        )
        let adjusted = Self.paidAmounts(appliedChecks.timeline, evidence: evidence)
        let start = Self.cycleStart(adjusted, today: today)
        let rawTimeline = Self.roll(adjusted, today: today, start: start)
        let resolvedTimeline = Self.dateOrder(rawTimeline)
        let activePayday = PaydayView.compute(timeline: resolvedTimeline, today: today)
        let resolvedDebts = LocalDataApplier.applyDebtOverrides(
            debts: bundle.debts,
            overrides: localModifications.debtBalanceOverrides
        )
        let effectiveCreditRooms = Self.creditRooms(
            bundle: bundle, localModifications: localModifications, resolvedDebts: resolvedDebts, today: today
        )
        let cash = LiveCashSummary.compute(
            accountBalances: bundle.accountBalances ?? [],
            creditRooms: effectiveCreditRooms,
            confirmedItems: bundle.items,
            coverage: bundle.coverage,
            sourceLabels: bundle.sourceLabels,
            bankRows: layered.allBankRows,
            pendingItems: layered.pendingItems,
            payday: activePayday,
            phoneCheckedBillKeys: appliedChecks.phoneCheckedKeys,
            lastPayday: start,
            consumedBankRows: consumedBankRows,
            notices: notices,
            today: today,
            evidence: evidence,
            timeline: resolvedTimeline
        )
        self.layered = layered
        self.applied = applied
        self.lastPayday = start
        self.phoneCheckedKeys = appliedChecks.phoneCheckedKeys
        self.debts = resolvedDebts
        self.cash = cash
        self.timeline = Self.settled(resolvedTimeline, cash: cash)
        self.payday = PaydayView.compute(timeline: timeline, today: today)
    }

    @inline(never)
    private static func cycleStart(_ timeline: [TimelineEntry], today: String) -> String? {
        var result: String?
        for entry in timeline where entry.payday == true {
            if entry.done != true && entry.date >= today { continue }
            if let current = result, current >= entry.date { continue }
            result = entry.date
        }
        return result
    }

    @inline(never)
    private static func uniqueNotices(_ notices: [Notice], today: String) -> [Notice] {
        var seen = Set<String>()
        var result: [Notice] = []
        for notice in notices where notice.day <= today {
            if seen.insert(notice.messageID).inserted { result.append(notice) }
        }
        return result
    }

    @inline(never)
    private static func dateOrder(_ timeline: [TimelineEntry]) -> [TimelineEntry] {
        timeline.sorted { $0.date < $1.date }
    }

    @inline(never)
    private static func settled(_ resolvedTimeline: [TimelineEntry], cash: LiveCashSummary?) -> [TimelineEntry] {
        let cleared = cash?.postBalanceMatchedKeys ?? []
        return resolvedTimeline.map { entry -> TimelineEntry in
            guard BillCheckoff.matches(entry, in: cleared) else { return entry }
            var copy = entry
            copy.done = true
            copy.estimate = true
            return copy
        }
    }

    /// A specific payment can come from another account and fall outside the planned window.
    /// Keep the merchant rule. Use the recorded account, exact yen and actual payment day.
    @inline(never)
    private static func paymentRules(bundle: DataBundle, edits: LocalModifications) -> [TimelineEntry] {
        guard !edits.billCheckoffs.isEmpty else { return bundle.timeline }
        let evidence = CashEvidence(edits: edits)
        var entries = bundle.timeline
        for index in entries.indices {
            let entry = entries[index]
            guard entry.done != true || entry.phoneChecked == true,
                  entry.amount > 0, entry.cardBilled != true, var rule = entry.match,
                  rule.dir.lowercased() == "out", let due = JST.dayNumber(entry.date),
                  let payment = evidence.matchingCheckoff(entry),
                  let source = payment.source, let amount = payment.paidAmount,
                  (1...99_999_999_999).contains(amount),
                  let account = bundle.accountBalances?.first(where: { $0.source == source }),
                  let day = JST.dayNumber(JST.day(payment.checkedAt)) else { continue }
            rule.source = bundle.sourceLabels[source] ?? account.label
            rule.minAmount = amount
            rule.maxAmount = amount
            rule.window = [day - due - 2, day - due + 5]
            entries[index].match = rule
        }
        return entries
    }

    @inline(never)
    private static func paidAmounts(_ timeline: [TimelineEntry], evidence: CashEvidence) -> [TimelineEntry] {
        // Keep the planned amount intact in the stored schedule. Undo returns to that amount.
        return timeline.map { entry -> TimelineEntry in
            guard entry.phoneChecked == true, entry.amount > 0,
                  let amount = evidence.matchingCheckoff(entry)?.paidAmount,
                  (1...99_999_999_999).contains(amount) else { return entry }
            var copy = entry
            if entry.amount != amount { copy.originalPlannedAmount = entry.amount }
            copy.amount = amount
            copy.estimate = nil
            return copy
        }
    }

    @inline(never)
    private static func creditRooms(
        bundle: DataBundle, localModifications: LocalModifications, resolvedDebts: [DebtEntry], today: String
    ) -> [CreditRoom] {
        // Synchronize standing CreditRooms with phone debt balance overrides using each debt's recorded
        // override date (`debtBalanceOverrideDates`) so later purchases draw down room live instead of
        // freezing `asOf` at `today`.
        let fallbackOverrideDay = localModifications.updatedAt.map { JST.day($0) }
        let effectiveCreditRooms: [CreditRoom] = (bundle.creditRooms ?? []).map { room in
            let roomKey = room.label.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !roomKey.isEmpty,
                  let matchedDebt = resolvedDebts.first(where: { debt in
                      localModifications.debtBalanceOverrides[debt.name] != nil
                          && debt.name.lowercased().contains(roomKey)
                  })
            else { return room }
            // A synced check already rolled forward by the exporter must retain its newer cutoff.
            if let origin = room.rolledFrom, origin == localModifications.debtBalanceOverrideDates[matchedDebt.name],
               room.rolledTimestamp == localModifications.debtBalanceOverrideTimestamps[matchedDebt.name],
               room.rolledBalance == matchedDebt.balance { return room }
            var copy = room
            if let limit = room.limit ?? matchedDebt.limit {
                copy.limit = limit
                copy.available = max(0, limit - matchedDebt.balance)
            }
            copy.asOf = localModifications.debtBalanceOverrideDates[matchedDebt.name]
                ?? fallbackOverrideDay
                ?? room.asOf
                ?? today
            copy.asOfTimestamp = localModifications.debtBalanceOverrideTimestamps[matchedDebt.name]
            copy.asOfRowAmounts = nil
            return copy
        }

        return effectiveCreditRooms
    }

    /// A missing export must not drop an overdue obligation or drift a rolled payday.
    @inline(never)
    private static func roll(_ entries: [TimelineEntry], today: String, start: String?) -> [TimelineEntry] {
        if let current = PaydayView.compute(timeline: entries, today: today),
           current.daysToPayday >= 0, current.next.done != true { return entries }

        var result = entries.filter { entry in
            guard let start, entry.date < start else { return true }
            guard entry.amount > 0, entry.event != true, entry.borrowed != true, entry.cardBilled != true else {
                return false
            }
            return entry.done != true || entry.phoneChecked == true
        }
        var nearest: Int?
        for i in result.indices {
            result[i].next = nil
            guard result[i].payday == true, result[i].done != true, result[i].date >= today else { continue }
            if let previous = nearest, result[previous].date <= result[i].date { continue }
            nearest = i
        }
        if let nearest {
            result[nearest].next = true
            return result
        }
        guard let start, let anchor = entries.first(where: { $0.payday == true && $0.date == start }) else {
            return result
        }
        let nominal = anchor.nominalDay ?? entries.filter { $0.payday == true }
            .compactMap { $0.nominalDay ?? Int($0.date.suffix(2)) }.max()
        for shift in 1...24 {
            guard let date = PayCycleBuilder.shiftMonth(start, by: shift, preferredDay: nominal) else { break }
            let rolled = anchor.rollBusinessDay == false
                ? date : CashFlowForecast.adjustBankBusinessDay(date, moveEarlier: true)
            if rolled < today { continue }
            result.append(TimelineEntry(
                date: rolled, item: "Next payday", amount: 0, note: "Waiting for updated schedule",
                payday: true, next: true, estimate: true, recurring: true, nominalDay: nominal
            ))
            break
        }
        return result
    }

    @inline(never)
    private static func settlementRows(_ layered: BankLayeringResult, bundle: DataBundle) -> [TimelineReconciler.BankRow] {
        var cutoffs: [String: String] = [:]
        for account in bundle.accountBalances ?? [] {
            let label = bundle.sourceLabels[account.source] ?? account.label
            cutoffs[label] = account.asOf
        }
        let emitted = Set(layered.bankTransactionIDs)
        return layered.allBankRows.filter { row in
            if let id = row.transactionID, emitted.contains(id) { return true }
            guard let cutoff = cutoffs[row.source] else { return false }
            return row.date > cutoff
        }
    }

    @inline(never)
    private static func evidence(
        layered: BankLayeringResult, notices: [Notice], edits: LocalModifications,
        rows: [TimelineReconciler.BankRow], keysByRow: [Int: String]
    ) -> CashEvidence {
        var paidTimes: [String: String] = [:]
        for (index, key) in keysByRow {
            guard let id = rows[index].transactionID,
                  let payment = edits.billCheckoffs.last(where: { $0.key == key }) else { continue }
            paidTimes[id] = JST.timestamp(payment.checkedAt)
        }
        return CashEvidence(edits: edits, layered: layered, notices: notices, paidAtByRow: paidTimes)
    }
}
