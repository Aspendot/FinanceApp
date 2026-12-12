import FinanceCore
import Foundation
import WidgetKit

/// Everything the screens show: the imported data file, confirmed Money Forward bank
/// transactions after each source's statement cutoff, remaining pending Gmail notices,
/// and phone-local additions/overrides.
struct FinanceData: Sendable {
    /// Stable per-snapshot identity so SwiftUI views can cheaply cache derived screen models.
    let id = UUID()
    let bundle: DataBundle
    /// All recent notices kept for detail lookups (timestamps, foreign amounts, split parts) and decline alerts.
    let notices: [Notice]
    /// Notices before effective coverage, kept outside the pending totals.
    let unmatched: [Notice]
    /// Complete item list (bundle + Money Forward bank + pending notices + manual/imported local entries),
    /// with local category overrides applied.
    let allItems: [BudgetItem]
    /// Reconciled timeline (Money Forward + local bill checkoffs).
    let timeline: [FinanceCore.TimelineEntry]
    /// Keys of timeline entries marked paid on the phone rather than confirmed by a bank row.
    let phoneCheckedBillKeys: Set<String>
    /// Fingerprints of items created locally on the phone (manual or CSV import).
    let localItemKeys: Set<String>
    /// Fingerprint -> ManualEntry.ID for deleting local items.
    let localEntryByFingerprint: [String: UUID]
    /// Matched notice lookup by transaction fingerprint (`date|source|amount|foldedMerchant`) for PaymentDetailSheet.
    let noticeByFingerprint: [String: Notice]
    let payday: PaydayView?
    let paydayBreakdown: PaydayBreakdown?
    let liveCash: LiveCashSummary?
    let runway: CycleRunway?
    let comingUp: [ComingUpGroup]
    let lastPayday: String?
    let spentSincePayday: Int?
    let pendingSincePayday: Int
    /// All pending payments built from bank emails not yet matched by Money Forward.
    let pendingCount: Int
    /// Confirmed items added from Money Forward after bundle coverage end.
    let confirmedBankCount: Int
    /// Per-source coverage extended to the newest mapped Money Forward row.
    let effectiveCoverage: [String: CoverageRange]
    let months: [String]
    /// Monthly totals computed once over `allItems` (fixes Money Forward omission in Months).
    let totalsByMonth: [String: MonthTotals]
    /// Calendar-month periods covering every available month.
    let calendarPeriods: [BudgetPeriod]
    /// Payday-to-day-before-next-payday periods discovered from timeline and salary rows.
    let payCycles: [BudgetPeriod]
    /// Period totals keyed by pay-cycle `BudgetPeriod.id`.
    let totalsByCycle: [String: MonthTotals]
    /// Payments (excluding Income) grouped by month.
    let paymentsByMonth: [String: [NumberedRow<BudgetItem>]]
    /// All items (including Income) sorted newest first for all-time search and Income filtering.
    let allRowsSorted: [NumberedRow<BudgetItem>]
    /// Pre-folded search haystacks aligned 1-to-1 with `allRowsSorted` so typing in search does zero `TextFold.key` work.
    let foldedSearchByRowID: [NumberedRow<BudgetItem>.ID: String]
    let subscriptionSummary: SubscriptionSummary
    let possibleRenewals: [RecurringCandidate]
    let ambiguousMatches: Int
    /// Bundle plan rows with phone target overrides applied.
    let effectivePlan: [PlanEntry]
    /// Bundle debts with phone balance overrides applied.
    let effectiveDebts: [DebtEntry]
    let planSummary: PlanSummary
    let alerts: [FinanceAlert]
    /// Daily review inbox queue (pending emails, uncategorized items, and anomalies not yet reviewed).
    let reviewQueue: [ReviewQueueItem]
    /// Distinct (group, category) pairs available in this dataset for pickers.
    let availableCategories: [(group: String, category: String)]
    /// Most frequent known merchant display spellings for Quick Add autocomplete.
    let knownMerchants: [String]
    /// Distinct sources available for filters and Quick Add.
    let availableSources: [String]

    static func load(
        notices: [Notice],
        bankTransactions: [BankTransaction]? = nil,
        accountMapping: [String: String]? = nil,
        localModifications: LocalModifications? = nil,
        now: Date = Date()
    ) async -> FinanceData? {
        await Task.detached(priority: .utility) {
            guard let raw = BundleInbox.storedData(), let bundle = try? DataBundle.decode(from: raw) else { return nil }
            let mfState = (bankTransactions == nil || accountMapping == nil)
                ? (try? MoneyForwardStore.loadState())
                : nil
            let resolvedTxs = bankTransactions ?? mfState?.transactions ?? []
            let resolvedMapping = accountMapping ?? mfState?.accountMapping ?? [:]
            let resolvedLocal = localModifications ?? LocalDataStore.loadModifications()
            return FinanceData(
                bundle: bundle,
                notices: notices,
                bankTransactions: resolvedTxs,
                accountMapping: resolvedMapping,
                localModifications: resolvedLocal,
                today: JST.day(now)
            )
        }.value
    }

    init(
        bundle: DataBundle,
        notices: [Notice],
        bankTransactions: [BankTransaction] = [],
        accountMapping: [String: String] = [:],
        localModifications: LocalModifications = LocalModifications(),
        today: String
    ) {
        self.bundle = bundle
        self.notices = notices
        let config = bundle.layerConfig
        let projection = FinanceProjection(
            bundle: bundle, notices: notices, bankTransactions: bankTransactions,
            accountMapping: accountMapping, localModifications: localModifications, today: today
        )
        let layered = projection.layered
        unmatched = layered.unmatched
        ambiguousMatches = layered.ambiguous.count
        pendingCount = layered.pendingItems.count
        confirmedBankCount = layered.bankItems.count
        effectiveCoverage = layered.effectiveCoverage

        let applied = projection.applied
        let items = applied.allItems
        self.allItems = items
        self.localItemKeys = applied.localItemKeys
        self.localEntryByFingerprint = applied.localEntryByFingerprint

        // Build fast notice lookup for PaymentDetailSheet metadata (exact time, foreign currency, Merpay split, ref),
        // indexing both the original notice fingerprint and any matched confirmed bank item so details survive posting.
        var noticeMap: [String: Notice] = [:]
        let noticesByID = Dictionary(notices.map { ($0.messageID, $0) }, uniquingKeysWith: { first, _ in first })
        for notice in notices {
            guard let amount = notice.amount else { continue }
            let sourceLabel = bundle.sourceLabels[notice.source.rawValue] ?? notice.source.rawValue
            let merchant = (notice.merchant?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 }
                ?? PendingBuilder.missingMerchantPlaceholder
            let fp = "\(notice.day)|\(sourceLabel)|\(amount)|\(TextFold.key(merchant))"
            if noticeMap[fp] == nil {
                noticeMap[fp] = notice
            }
        }
        let bankItemByTxID = Dictionary(
            zip(layered.bankTransactionIDs, layered.bankItems),
            uniquingKeysWith: { first, _ in first }
        )
        for pair in layered.matchedPairs {
            guard let notice = noticesByID[pair.noticeID],
                  let bankItem = bankItemByTxID[pair.transactionID] else { continue }
            let fp = CategoryOverride.transactionFingerprint(for: bankItem)
            if noticeMap[fp] == nil {
                noticeMap[fp] = notice
            }
        }
        self.noticeByFingerprint = noticeMap

        self.phoneCheckedBillKeys = projection.phoneCheckedKeys
        let start = projection.lastPayday
        self.lastPayday = start
        let resolvedTimeline = projection.timeline
        let activePayday = projection.payday
        self.timeline = resolvedTimeline
        self.payday = activePayday
        self.comingUp = ComingUp.groups(timeline: resolvedTimeline, today: today)
        self.spentSincePayday = start.map {
            PaydayView.spentSince(day: $0, items: items, config: config, layers: bundle.layers)
        }
        self.paydayBreakdown = activePayday.map {
            SpendingInsights.paydayBreakdown(
                payday: $0,
                lastPayday: start,
                items: items,
                config: config,
                layers: bundle.layers
            )
        }

        if let cash = projection.cash, let pay = projection.payday {
            runway = CycleRunway(cash: cash, pay: pay, breakdown: paydayBreakdown, timeline: resolvedTimeline,
                                 today: today, lastPayday: start)
        } else { runway = nil }
        let resolvedDebts = projection.debts.map { debt -> DebtEntry in
            guard let room = bundle.creditRooms?.first(where: {
                !$0.label.isEmpty && debt.name.localizedCaseInsensitiveContains($0.label) && $0.limit == debt.limit
            }), let limit = room.limit, let cash = projection.cash else { return debt }
            var current = debt
            let available = cash.creditSources.first { $0.item == room.label }?.amount ?? 0
            current.balance = max(0, limit - available)
            return current
        }
        self.liveCash = projection.cash
        self.pendingSincePayday = start.map { day in
            layered.pendingItems.filter {
                $0.date >= day && config.resolvedLayer(for: $0, layers: bundle.layers) != nil
            }.count
        } ?? 0

        let totals = MonthTotals.compute(items: items, config: config, layers: bundle.layers)
        self.totalsByMonth = totals

        let incomeGroup = config.resolvedIncomeGroup ?? "Income"
        let sortedAll = items.sorted { ($0.date, $0.amount, $0.merchant) > ($1.date, $1.amount, $1.merchant) }
        let numberedAll = NumberedRow.make(from: sortedAll)
        self.allRowsSorted = numberedAll
        var searchMap: [NumberedRow<BudgetItem>.ID: String] = [:]
        searchMap.reserveCapacity(numberedAll.count)
        for row in numberedAll {
            let item = row.value
            searchMap[row.id] = TextFold.key([item.merchant, item.category, item.source, item.group, item.date].joined(separator: " "))
        }
        self.foldedSearchByRowID = searchMap

        let payments = sortedAll.filter { $0.group != incomeGroup }
        self.paymentsByMonth = Dictionary(grouping: NumberedRow.make(from: payments)) { String($0.value.date.prefix(7)) }
        let sortedMonths = Set(paymentsByMonth.keys).union(totals.keys).sorted()
        self.months = sortedMonths

        let calPeriods = PayCycleBuilder.calendarPeriods(months: sortedMonths, asOf: bundle.asOf, today: today)
        self.calendarPeriods = calPeriods
        let cycles = PayCycleBuilder.payCycles(items: items, timeline: resolvedTimeline, config: config, today: today)
        self.payCycles = cycles
        self.totalsByCycle = PayCycleBuilder.totalsByPeriod(
            items: items,
            periods: cycles,
            config: config,
            layers: bundle.layers
        )

        let currentMonth = String(today.prefix(7))
        let asOfMonth = String(bundle.asOf.prefix(7))
        let latestPartial = max(asOfMonth, String(today.prefix(7)))
        let inProgressMonth: String? = (currentMonth >= latestPartial) ? currentMonth : nil

        let subs = SubscriptionSummary.compute(from: bundle.subs)
        self.subscriptionSummary = subs
        self.possibleRenewals = RecurringCandidate.find(
            items: items, known: bundle.subs, today: today, config: config, layers: bundle.layers
        )

        // Recent 3 completed months average per category for newly added phone targets.
        let completedRecentMonths = Array(sortedMonths.filter { $0 != inProgressMonth }.suffix(3))
        var avgByCategory: [String: Int] = [:]
        if !completedRecentMonths.isEmpty {
            var sums: [String: Int] = [:]
            for m in completedRecentMonths {
                for (cat, stat) in totals[m]?.categories ?? [:] {
                    sums[cat, default: 0] += stat.sum
                }
            }
            for (cat, totalSum) in sums {
                avgByCategory[cat] = Int((Double(totalSum) / Double(completedRecentMonths.count)).rounded())
            }
        }

        let resolvedPlan = LocalDataApplier.applyPlanOverrides(
            plan: bundle.plan,
            overrides: localModifications.targetOverrides,
            recentAverageByCategory: avgByCategory
        )
        self.effectivePlan = resolvedPlan
        self.effectiveDebts = resolvedDebts

        let plan = PlanSummary.compute(
            plan: resolvedPlan,
            planWindow: bundle.planWindow,
            totalsByMonth: totals,
            selectedMonth: currentMonth,
            currentMonth: currentMonth,
            inProgressMonth: inProgressMonth
        )
        self.planSummary = plan

        let discreet = Set((bundle.discreetCategories ?? []).map {
            $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        })
        let detectedAlerts = SpendingInsights.detectAlerts(
            bundle: bundle,
            allItems: items,
            notices: notices,
            timeline: resolvedTimeline,
            planSummary: plan,
            subscriptionSummary: subs,
            today: today,
            discreetCategories: discreet
        )
        let activeAlerts = detectedAlerts.filter { !localModifications.dismissedAlertIDs.contains($0.id) }
        self.alerts = activeAlerts

        // Distinct categories from items + rules so pickers always offer every known category.
        var catPairs: [String: String] = [:]
        for item in items where !item.category.isEmpty {
            catPairs[item.category] = item.group
        }
        for rule in bundle.rules.rules where !rule.category.isEmpty {
            catPairs[rule.category] = catPairs[rule.category] ?? rule.group
        }
        let sortedCategories = catPairs
            .map { (group: $0.value, category: $0.key) }
            .sorted { $0.category.localizedCaseInsensitiveCompare($1.category) == .orderedAscending }
        self.availableCategories = sortedCategories

        self.reviewQueue = ReviewInboxBuilder.build(
            allItems: items,
            alerts: activeAlerts,
            availableCategories: sortedCategories,
            reviewedKeys: localModifications.reviewedItemKeys,
            today: today
        )

        // Frequent merchant names for Quick Add autocomplete.
        var merchantCounts: [String: Int] = [:]
        for item in items where item.amount > 0 && item.group != incomeGroup {
            merchantCounts[item.merchant, default: 0] += 1
        }
        self.knownMerchants = merchantCounts
            .sorted {
                if $0.value != $1.value { return $0.value > $1.value }
                return $0.key.localizedCaseInsensitiveCompare($1.key) == .orderedAscending
            }
            .prefix(80)
            .map(\.key)

        var sourceSet = Set(items.map(\.source))
        sourceSet.insert("Cash")
        self.availableSources = sourceSet.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    func layer(of item: BudgetItem) -> String? {
        bundle.layerConfig.resolvedLayer(for: item, layers: bundle.layers)
    }

    func isLocalItem(_ item: BudgetItem) -> Bool {
        guard !item.isPending, item.isManual == true || item.source.caseInsensitiveCompare("Cash") == .orderedSame else { return false }
        return localItemKeys.contains(CategoryOverride.transactionFingerprint(for: item))
    }

    func localEntryID(for item: BudgetItem) -> UUID? {
        guard isLocalItem(item) else { return nil }
        return localEntryByFingerprint[CategoryOverride.transactionFingerprint(for: item)]
    }

    func matchedNotice(for item: BudgetItem) -> Notice? {
        noticeByFingerprint[CategoryOverride.transactionFingerprint(for: item)]
    }

    func periods(for mode: BudgetPeriodMode) -> [BudgetPeriod] {
        switch mode {
        case .calendarMonth:
            return calendarPeriods
        case .payCycle:
            return payCycles.isEmpty ? calendarPeriods : payCycles
        }
    }

    func totals(for mode: BudgetPeriodMode) -> [String: MonthTotals] {
        switch mode {
        case .calendarMonth:
            return totalsByMonth
        case .payCycle:
            return payCycles.isEmpty ? totalsByMonth : totalsByCycle
        }
    }

    func currentPeriod(for mode: BudgetPeriodMode, today: String) -> BudgetPeriod? {
        let list = periods(for: mode)
        return list.first(where: { $0.contains(today) }) ?? list.last
    }

    var widgetSnapshot: WidgetSnapshot {
        widgetSnapshot(privacyMasked: SharedStore.privacyMasked)
    }

    func widgetSnapshot(privacyMasked: Bool) -> WidgetSnapshot {
        if privacyMasked { return WidgetSnapshot.placeholder.protected(masked: true) }
        guard let p = payday else {
            return WidgetSnapshot(title: "Finance", value: "–", detail: "No upcoming payday in the data file", updatedAt: Date(), isPrivacyMasked: privacyMasked)
        }
        let dayToDay = paydayBreakdown?.dayToDaySpentSincePayday ?? spentSincePayday
        let spent = privacyMasked ? "" : (dayToDay.map { " · spent " + Money.yen($0) } ?? "")
        let clearedByBank = liveCash?.postBalanceMatchedKeys ?? []
        var upcomingEntries = p.outs.filter { entry in
            entry.done != true
                && entry.cardBilled != true
                && entry.amount > 0
                && !BillCheckoff.matches(entry, in: clearedByBank)
        }
        // On payday morning (`daysToPayday == 0`) before salary posts, prioritize bills due on payday itself
        // ahead of older overdue items so today's due bills appear in the widget's next-bills list.
        if p.daysToPayday == 0 || upcomingEntries.count < 3 {
            let existingKeys = Set(upcomingEntries.map { BillCheckoff.key(for: $0) })
            let paydayOrLater = timeline.filter { entry in
                entry.date >= p.next.date
                    && entry.done != true
                    && entry.event != true
                    && entry.borrowed != true
                    && entry.cardBilled != true
                    && entry.amount > 0
                    && !BillCheckoff.matches(entry, in: clearedByBank)
                    && !existingKeys.contains(BillCheckoff.key(for: entry))
            }
            if p.daysToPayday == 0 {
                let dueToday = paydayOrLater.filter { $0.date == p.next.date }
                let later = paydayOrLater.filter { $0.date > p.next.date }
                upcomingEntries = dueToday + upcomingEntries + later
            } else {
                upcomingEntries.append(contentsOf: paydayOrLater.prefix(3 - upcomingEntries.count))
            }
        }
        let unpaidBills: [WidgetBill] = upcomingEntries
            .prefix(3)
            .enumerated()
            .map { idx, entry in
                WidgetBill(
                    id: privacyMasked ? "masked-\(idx)" : "\(idx)|\(BillCheckoff.key(for: entry))",
                    title: MaskedMoney.redactText(entry.item, masked: privacyMasked),
                    date: entry.date,
                    dateLabel: DayText.short(entry.date),
                    amount: privacyMasked ? 0 : entry.amount,
                    isEstimate: entry.estimate == true
                )
            }

        let cycleProgress: Double?
        if let start = lastPayday,
           let startNum = JST.dayNumber(start),
           let endNum = JST.dayNumber(p.next.date),
           endNum > startNum
        {
            let span = Double(endNum - startNum)
            let elapsed = span - Double(max(0, p.daysToPayday))
            cycleProgress = min(1.0, max(0.0, elapsed / span))
        } else {
            cycleProgress = nil
        }

        let heroLeft = liveCash?.cashLeftUntilPayday
            ?? paydayBreakdown?.estimatedRemainingDiscretionary
            ?? p.left
        let heroBills = liveCash?.unsettledBillsSum ?? p.outSum
        let heroBorrowed = liveCash?.openBorrowedSum ?? p.borrowedSum
        let detailPrefix = liveCash?.oldestStatement.map { "Est. · statements to " + DayText.short($0) }
            ?? "Est. after bills"

        let dayWord = p.daysToPayday == 1 ? "day" : "days"
        var result = WidgetSnapshot(
            title: "Until payday · \(p.daysToPayday) \(dayWord)",
            value: privacyMasked ? "¥•••,•••" : Money.yen(heroLeft),
            detail: liveCash == nil ? detailPrefix + spent : detailPrefix,
            updatedAt: Date(),
            compactValue: privacyMasked ? "¥•••" : FinanceFormat.compactYen(heroLeft),
            daysToPayday: p.daysToPayday,
            paydayDate: p.next.date,
            cycleProgress: cycleProgress,
            billsSum: privacyMasked ? nil : heroBills,
            leftSum: privacyMasked ? nil : heroLeft,
            borrowedSum: privacyMasked ? nil : heroBorrowed,
            upcomingBills: unpaidBills,
            isPrivacyMasked: privacyMasked
        )
        result.runway = runway?.points.map(\.baselineBalance)
        result.mood = runway?.mood
        return result.protected(masked: privacyMasked)
    }

    static func publishWidget(_ snapshot: WidgetSnapshot, force: Bool = false) {
        guard SharedStore.groupID != nil else { return }
        if !force, let current = SharedStore.read(),
           current.title == snapshot.title,
           current.value == snapshot.value,
           current.detail == snapshot.detail,
           current.daysToPayday == snapshot.daysToPayday,
           current.paydayDate == snapshot.paydayDate,
           current.cycleProgress == snapshot.cycleProgress,
           current.billsSum == snapshot.billsSum,
           current.runway == snapshot.runway, current.mood == snapshot.mood,
           current.leftSum == snapshot.leftSum,
           current.borrowedSum == snapshot.borrowedSum,
           current.upcomingBills == snapshot.upcomingBills,
           current.isPrivacyMasked == snapshot.isPrivacyMasked
        {
            // Keep the widget's "Updated HH:mm" timestamp accurate when a fresh sync completes
            // even if numbers haven't changed, throttling reloads to at most once every 10 minutes.
            guard snapshot.updatedAt.timeIntervalSince(current.updatedAt) >= 600 else {
                return
            }
        }
        SharedStore.write(snapshot)
        WidgetCenter.shared.reloadTimelines(ofKind: "FinanceWidget")
    }

    /// Fallback widget snapshot when no data file has been imported yet.
    static func noticeOnlySnapshot(notices: [Notice], now: Date = Date(), privacyMasked: Bool = SharedStore.privacyMasked) -> WidgetSnapshot {
        if privacyMasked { return WidgetSnapshot.placeholder.protected(masked: true) }
        let since = JST.timestamp(now.addingTimeInterval(-7 * 86_400))
        let amounts = notices.filter {
            $0.receivedAt >= since && [.purchase, .refund, .settlement, .cancellation].contains($0.kind)
        }.compactMap(\.amount)
        let sum = amounts.reduce(0, +)
        return WidgetSnapshot(
            title: "Card notices, 7 days",
            value: privacyMasked ? "¥•••,•••" : "¥" + sum.formatted(),
            detail: "\(amounts.count) notices",
            updatedAt: now,
            compactValue: privacyMasked ? "¥•••" : FinanceFormat.compactYen(sum),
            isPrivacyMasked: privacyMasked
        )
    }
}

/// Values identify rows across filters. The occurrence keeps identical rows distinct.
struct NumberedRow<Value: Hashable & Sendable>: Identifiable, Sendable {
    struct ID: Hashable, Sendable {
        let value: Value
        let occurrence: Int
    }

    let id: ID
    var value: Value { id.value }

    static func make(from values: [Value]) -> [Self] {
        var counts: [Value: Int] = [:]
        return values.map { value in
            let occurrence = counts[value, default: 0]
            counts[value] = occurrence + 1
            return Self(id: ID(value: value, occurrence: occurrence))
        }
    }
}

/// Yen as the dashboard writes it.
enum Money {
    static func yen(_ value: Int) -> String {
        (value < 0 ? "−¥" : "¥") + value.magnitude.formatted()
    }

    /// A payment: money out as "¥1,234", money in as "+¥1,234".
    static func payment(_ value: Int) -> String {
        value < 0 ? "+¥" + value.magnitude.formatted() : "¥" + value.formatted()
    }

    /// A ledger line: "+¥1,234" or "−¥1,234".
    static func signed(_ value: Int) -> String {
        (value < 0 ? "−¥" : value > 0 ? "+¥" : "¥") + value.magnitude.formatted()
    }
}

/// Japan-time calendar days as text, in English, with thread-safe cached formatters
/// and memoized outputs so scrolling never allocates `DateFormatter`s per frame.
enum DayText {
    static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = JST.timeZone
        return calendar
    }()

    private static let lock = NSLock()
    private nonisolated(unsafe) static var templateFormatters: [String: DateFormatter] = [:]
    private nonisolated(unsafe) static var fixedFormatters: [String: DateFormatter] = [:]
    private nonisolated(unsafe) static var parsedDates: [String: Date] = [:]
    private nonisolated(unsafe) static var formattedStrings: [String: String] = [:]

    static func date(_ day: String) -> Date? {
        lock.lock()
        if let cached = parsedDates[day] {
            lock.unlock()
            return cached
        }
        lock.unlock()

        let p = day.split(separator: "-").compactMap { Int($0) }
        guard p.count == 3 else { return nil }
        guard let d = calendar.date(from: DateComponents(year: p[0], month: p[1], day: p[2])) else { return nil }

        lock.lock()
        if parsedDates.count > 1_024 { parsedDates.removeAll(keepingCapacity: true) }
        parsedDates[day] = d
        lock.unlock()
        return d
    }

    static func format(_ day: String, template: String) -> String {
        let cacheKey = "t|\(template)|\(day)"
        lock.lock()
        if let cached = formattedStrings[cacheKey] {
            lock.unlock()
            return cached
        }
        lock.unlock()

        guard let d = date(day) else { return day }

        lock.lock()
        let f: DateFormatter
        if let existing = templateFormatters[template] {
            f = existing
        } else {
            let created = DateFormatter()
            created.locale = Locale(identifier: "en_US")
            created.timeZone = JST.timeZone
            created.setLocalizedDateFormatFromTemplate(template)
            templateFormatters[template] = created
            f = created
        }
        let result = f.string(from: d)
        if formattedStrings.count > 2_048 { formattedStrings.removeAll(keepingCapacity: true) }
        formattedStrings[cacheKey] = result
        lock.unlock()
        return result
    }

    static func formatFixed(_ day: String, dateFormat: String) -> String {
        let cacheKey = "f|\(dateFormat)|\(day)"
        lock.lock()
        if let cached = formattedStrings[cacheKey] {
            lock.unlock()
            return cached
        }
        lock.unlock()

        guard let d = date(day) else { return day }

        lock.lock()
        let f: DateFormatter
        if let existing = fixedFormatters[dateFormat] {
            f = existing
        } else {
            let created = DateFormatter()
            created.locale = Locale(identifier: "en_US")
            created.timeZone = JST.timeZone
            created.dateFormat = dateFormat
            fixedFormatters[dateFormat] = created
            f = created
        }
        let result = f.string(from: d)
        if formattedStrings.count > 2_048 { formattedStrings.removeAll(keepingCapacity: true) }
        formattedStrings[cacheKey] = result
        lock.unlock()
        return result
    }

    static func long(_ day: String) -> String { format(day, template: "EEEEMMMMd") }
    static func short(_ day: String) -> String { format(day, template: "MMMdEEE") }
    static func shortMonth(_ day: String) -> String { format(day, template: "MMM") }
    static func weekday(_ day: String) -> String { format(day, template: "EEE").uppercased() }
    static func dayOfMonth(_ day: String) -> String { String(Int(day.suffix(2)) ?? 0) }
    static func month(_ month: String) -> String { format(month + "-01", template: "MMMMyyyy") }
    static func monthUpper(_ month: String) -> String { format(month + "-01", template: "MMMM").uppercased() }
}
