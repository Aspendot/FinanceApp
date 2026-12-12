import Foundation
import Testing
@testable import FinanceCore

@Suite("Cash replay and payment lifecycle")
struct CashProjectionTests {
    private let day = "2040-04-10"
    private let previous = "2040-04-09"
    private let morning = "2040-04-10T09:00:00+09:00"

    private var fixture: DataBundle {
        let coverage = CoverageRange(start: "2040-01-01", end: previous)
        let match = TimelineMatch(source: "Bank A", pattern: "Sample Club", dir: "out", window: [-5, 5])
        return DataBundle(
            generatedAt: morning, asOf: previous, coverage: ["bank": coverage, "mufg_debit": coverage],
            sourceLabels: ["bank": "Bank A", "mufg_debit": "Debit A"],
            timeline: [
                TimelineEntry(id: "club", date: day, item: "Sample Club", amount: 2_000, estimate: true, match: match),
                TimelineEntry(id: "later", date: "2040-04-12", item: "Sample Bill", amount: 3_000),
                TimelineEntry(id: "pay", date: "2040-04-15", item: "Pay", amount: -50_000, payday: true, next: true),
            ],
            noticeSourceMatches: ["mufg_debit": ["bank"]],
            accountBalances: [
                AccountBalance(source: "bank", label: "Bank A", balance: 20_000, asOf: previous,
                               debitNoticeSources: ["mufg_debit"], asOfRowAmounts: [])
            ]
        )
    }

    private func payment(_ amount: Int = 2_000, at time: String = "2040-04-10T10:00:00+09:00") throws -> BillCheckoff {
        let date = try #require(ISO8601DateFormatter().date(from: time))
        return BillCheckoff(key: "id:club", checkedAt: date, source: "bank", paidAmount: amount)
    }

    private func row(_ id: String, amount: Int = 2_000, text: String = "Sample Club") -> BankTransaction {
        BankTransaction(id: id, connectedAccountID: "a", date: day, amount: amount, description: text)
    }

    private func notice(_ hour: String = "11") -> Notice {
        Notice(messageID: "notice", source: .mufgDebit, kind: .purchase,
               receivedAt: day + "T" + hour + ":00:00+09:00", occurredOn: day, amount: 2_000,
               merchant: "Sample Club", parser: "test")
    }

    private func replay(
        _ edits: LocalModifications, notices: [Notice] = [], rows: [BankTransaction] = [],
        bundle: DataBundle? = nil, on date: String? = nil
    ) -> FinanceProjection {
        FinanceProjection(bundle: bundle ?? fixture, notices: notices, bankTransactions: rows,
                          accountMapping: ["a": "bank", "b": "second"], localModifications: edits, today: date ?? day)
    }

    @Test("Open to paid to notice to statement has one cash effect at every transition")
    func lifecycle() throws {
        let base = replay(LocalModifications())
        let edits = LocalModifications(billCheckoffs: [try payment()])
        let paid = replay(edits)
        let pending = replay(edits, notices: [notice(), notice()])
        let posted = replay(edits, notices: [notice()], rows: [row("one"), row("one")])
        #expect(base.cash?.estimatedBankCash == 20_000)
        #expect(base.cash?.remainingBillsSum == 5_000)
        #expect(paid.cash?.phoneCheckedBillsSum == 2_000)
        #expect(paid.cash?.accounts.first?.phonePaid == 2_000)
        #expect(pending.timeline.first?.noticePending == true)
        #expect(pending.cash?.pendingDebitOutflow == 2_000)
        #expect(pending.cash?.phoneCheckedBillsSum == 0)
        #expect(posted.timeline.first?.noticePending == nil)
        #expect(posted.cash?.pendingDebitOutflow == 0)
        #expect(posted.cash?.phoneCheckedBillsSum == 0)
        for stage in [paid, pending, posted] {
            let live = try #require(stage.cash)
            #expect(live.estimatedBankCash == 18_000)
            #expect(live.unsettledBillsSum == 3_000)
            #expect(live.cashLeftUntilPayday == base.cash?.cashLeftUntilPayday)
            let groups = ComingUp.groups(timeline: stage.timeline, today: day)
            let running = try #require(ComingUp.runningBalances(groups: groups, today: day, liveCash: live))
            #expect(running.balanceAfter[0][0] == nil)
            #expect(running.balanceAfter[1][0] == 15_000)
            #expect(running.cashAfterBills == live.cashLeftUntilPayday)
            let forecast = CashFlowForecast.project(
                today: day, days: 7, payday: stage.payday, paydayBreakdown: nil, timeline: stage.timeline,
                allItems: [], subscriptionSummary: .compute(from: []), config: fixture.layerConfig,
                layers: [], liveCash: live
            )
            #expect(forecast.startingCashEstimate == 18_000)
        }
    }

    @Test("Actual payment can differ from plan and undo survives an older PC echo")
    func editAndUndo() throws {
        var echoed = fixture
        echoed.timeline[0].done = true
        echoed.timeline[0].phoneChecked = true
        let paid = replay(LocalModifications(billCheckoffs: [try payment(1_000)]), bundle: echoed)
        #expect(paid.cash?.estimatedBankCash == 19_000)
        #expect(paid.cash?.cashLeftUntilPayday == 16_000)
        let undone = replay(LocalModifications(), bundle: echoed)
        #expect(undone.timeline.first?.done != true)
        #expect(undone.cash?.estimatedBankCash == 20_000)
        #expect(undone.cash?.cashLeftUntilPayday == 15_000)
    }

    @Test("Paying beyond payday draws cash immediately and never creates another reservation")
    func earlyPayment() throws {
        var bundle = fixture
        bundle.timeline[0].date = "2040-04-20"
        let result = replay(LocalModifications(billCheckoffs: [try payment()]), bundle: bundle)
        #expect(result.cash?.estimatedBankCash == 18_000)
        #expect(result.cash?.cashLeftUntilPayday == 15_000)
    }

    @Test("An early payment follows the selected account, actual amount and merchant")
    func earlySettlement() throws {
        var bundle = fixture
        bundle.timeline[0].date = "2040-04-20"
        bundle.accountBalances?.append(AccountBalance(source: "second", label: "Bank B", balance: 10_000, asOf: previous))
        bundle.coverage["second"] = bundle.coverage["bank"]
        bundle.sourceLabels["second"] = "Bank B"
        var paid = try payment(1_000)
        paid.source = "second"
        let edits = LocalModifications(billCheckoffs: [paid])
        let unrelated = row("other", amount: 1_000)
        let posted = BankTransaction(id: "actual", connectedAccountID: "b", date: day, amount: 1_000, description: "Sample Club")
        let waiting = replay(edits, rows: [unrelated], bundle: bundle)
        #expect(waiting.cash?.accounts.last?.phonePaid == 1_000)
        let settled = replay(edits, rows: [unrelated, posted], bundle: bundle)
        #expect(settled.cash?.accounts.last?.phonePaid == 0)
        #expect(settled.cash?.estimatedBankCash == 28_000)
        #expect(settled.timeline.first?.done == true)
        #expect(bundle.timeline.first?.date == "2040-04-20")
    }

    @Test("A transfer and a bill cannot both claim the same debit")
    func competingMovement() {
        var bundle = fixture
        bundle.timeline[0].match = nil
        let move = BankMovement(source: "bank", amount: 2_000, recordedAt: morning, note: "Sample Club")
        let result = replay(LocalModifications(bankMovements: [move]), rows: [row("one")], bundle: bundle)
        #expect(result.cash?.estimatedBankCash == 18_000)
        #expect(result.cash?.remainingBillsSum == 5_000)
        #expect(result.cash?.cashLeftUntilPayday == 13_000)
        #expect(result.timeline.first?.done != true)
    }

    @Test("A legacy bill keeps its undo key when the actual amount changes")
    func legacyUndoKey() throws {
        var bundle = fixture
        bundle.timeline[0].id = nil
        let key = BillCheckoff.key(for: bundle.timeline[0])
        var paid = try payment(1_000)
        paid.key = key
        let result = replay(LocalModifications(billCheckoffs: [paid]), bundle: bundle)
        let bill = try #require(result.timeline.first)
        #expect(BillCheckoff.key(for: bill) == key)
        #expect(bill.amount == 1_000)
        #expect(result.cash?.accounts.first?.phonePaid == 1_000)
        #expect(result.cash?.estimatedBankCash == 19_000)
    }

    @Test("A reading anchors one account and leaves the spending ledger unchanged")
    func balanceReading() throws {
        var bundle = fixture
        bundle.accountBalances?.append(AccountBalance(source: "second", label: "Bank B", balance: 10_000, asOf: previous))
        let check = BalanceCheck(balance: 12_000, observedAt: morning, seenBankIDs: ["known"])
        let checked = LocalModifications(balanceChecks: ["bank": check])
        let earlier = row("known", amount: 1_000, text: "Early")
        let uncertain = row("late", amount: 1_000, text: "Unknown time")
        let result = replay(checked, rows: [earlier, uncertain], bundle: bundle)
        #expect(result.cash?.estimatedBankCash == 22_000)
        #expect(result.cash?.accounts.first?.uncertainRows == 1)
        #expect(result.cash?.needsReview == true)
        let original = replay(LocalModifications(), rows: [earlier, uncertain], bundle: bundle)
        #expect(result.applied.allItems == original.applied.allItems)
        #expect(original.cash?.estimatedBankCash == 28_000)
        let after = replay(checked, notices: [notice()], bundle: bundle)
        #expect(after.cash?.estimatedBankCash == 20_000)
        let before = replay(checked, notices: [notice("08")], bundle: bundle)
        #expect(before.cash?.estimatedBankCash == 22_000)
        let posted = replay(checked, notices: [notice()], rows: [row("posted")], bundle: bundle)
        #expect(posted.cash?.estimatedBankCash == 20_000)
    }

    @Test("A checked balance absorbs earlier phone payments and is replaced by the closing statement")
    func observationSupersession() throws {
        let reading = BalanceCheck(balance: 16_000, observedAt: morning)
        let oldPayment = try payment(at: "2040-04-10T08:00:00+09:00")
        var edits = LocalModifications(billCheckoffs: [oldPayment], balanceChecks: ["bank": reading])
        #expect(replay(edits).cash?.estimatedBankCash == 16_000)
        edits.billCheckoffs = [try payment()]
        #expect(replay(edits).cash?.estimatedBankCash == 14_000)
        #expect(replay(edits, rows: [row("new")]).cash?.estimatedBankCash == 14_000)
        var closed = fixture
        closed.accountBalances?[0].asOf = day
        closed.accountBalances?[0].balance = 13_000
        let after = replay(edits, bundle: closed, on: "2040-04-11")
        #expect(after.cash?.estimatedBankCash == 13_000)
        #expect(after.cash?.accounts.first?.balanceCheck == nil)
    }

    @Test("Transfers stay separate from spending, ignore duplicate IDs and match only a unique description")
    func transfers() throws {
        let move = BankMovement(source: "bank", amount: 3_000, recordedAt: morning, note: "Sample Move")
        let edits = LocalModifications(bankMovements: [move, move])
        let pending = replay(edits)
        #expect(pending.cash?.estimatedBankCash == 17_000)
        #expect(pending.applied.allItems.isEmpty)
        let posted = replay(edits, rows: [row("a", amount: 3_000, text: "Sample Move")])
        #expect(posted.cash?.estimatedBankCash == 17_000)
        #expect(posted.cash?.accounts.first?.provisionalTransfers.isEmpty == true)
        let unrelated = replay(edits, rows: [row("b", amount: 3_000, text: "Shop")])
        #expect(unrelated.cash?.needsReview == true)
        #expect(unrelated.cash?.estimatedBankCash == 14_000)
        let received = BankMovement(source: "bank", amount: -1_000, recordedAt: morning)
        #expect(replay(LocalModifications(bankMovements: [received])).cash?.estimatedBankCash == 21_000)
    }

    @Test("Rows covered by spending but newer than cash settle a bill only once")
    func ledgerAhead() {
        var bundle = fixture
        bundle.coverage["bank"]?.end = day
        let result = replay(LocalModifications(), rows: [row("posted")], bundle: bundle)
        #expect(result.layered.bankItems.isEmpty)
        #expect(result.timeline.first?.done == true)
        #expect(result.cash?.estimatedBankCash == 18_000)
        #expect(result.cash?.cashLeftUntilPayday == 15_000)
    }

    @Test("Date-only rows cannot erase payments recorded after checking the bank")
    func latePayment() throws {
        var bundle = fixture
        bundle.timeline[0].match = nil
        let reading = BalanceCheck(balance: 10_000, observedAt: morning)
        let edits = LocalModifications(billCheckoffs: [try payment()], balanceChecks: ["bank": reading])
        let result = replay(edits, rows: [row("unknown")], bundle: bundle)
        #expect(result.cash?.needsReview == true)
        #expect(result.cash?.estimatedBankCash == 8_000)
        #expect(result.cash?.cashLeftUntilPayday == 5_000)
        let confirmed = replay(edits, notices: [notice()], rows: [row("known")], bundle: bundle)
        #expect(confirmed.cash?.estimatedBankCash == 8_000)
        #expect(confirmed.cash?.phoneCheckedBillsSum == 0)
    }

    @Test("Replaying an old cycle retains unpaid bills and chooses one future payday")
    func rollover() {
        let result = replay(LocalModifications(), on: "2040-05-01")
        #expect(result.payday?.next.date == "2040-05-15")
        #expect(result.payday?.next.estimate == true)
        #expect(result.cash?.remainingBillsSum == 5_000)
        let markers = result.timeline.filter { $0.next == true }
        #expect(markers.count == 1)
    }

    @Test("Local edits decode old data and serialize unordered fields deterministically")
    func transport() throws {
        let old = try JSONDecoder().decode(LocalModifications.self, from: Data("{}".utf8))
        #expect(old.isEmpty)
        var local = LocalModifications(billCheckoffs: [try payment()], balanceChecks: [
            "bank": BalanceCheck(balance: 0, observedAt: morning, seenBankIDs: ["c", "a", "a"])
        ], reviewedItemKeys: ["c", "a", "b"])
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let bytes = try encoder.encode(local)
        local.reviewedItemKeys = ["b", "c", "a"]
        let again = try encoder.encode(local)
        #expect(bytes == again)
        let decoded = try JSONDecoder().decode(LocalModifications.self, from: bytes)
        #expect(decoded == local)
        #expect(decoded.balanceChecks["bank"]?.seenBankIDs == ["a", "c"])
    }
}
