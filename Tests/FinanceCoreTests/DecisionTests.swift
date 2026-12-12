import FinanceCore
import Foundation
import Testing

struct DecisionTests {
    private let day = "2040-06-04"
    private func item(_ date: String, _ amount: Int, _ shop: String = "Example Store") -> BudgetItem {
        BudgetItem(date: date, source: "Bank A", merchant: shop, amount: amount, group: "Everyday", category: "Other")
    }

    @Test func trajectoryExcludesOptionalMoneyAndReservesEachBillOnce() throws {
        let rows = [
            TimelineEntry(date: "2040-06-03", item: "Late", amount: 100),
            TimelineEntry(date: "2040-06-05", item: "Extra", amount: -1000, estimate: true),
            TimelineEntry(date: "2040-06-05", item: "Credit", amount: -800, borrowed: true),
            TimelineEntry(date: "2040-06-05", item: "Service", amount: 200),
            TimelineEntry(date: "2040-06-06", item: "Pay", amount: -5000, payday: true, next: true),
            TimelineEntry(date: "2040-06-07", item: "Rent", amount: 2000)
        ]
        let pay = try #require(PaydayView.compute(timeline: rows, today: day))
        let bank = AccountBalance(source: "a", label: "Bank A", balance: 500, asOf: "2040-06-03")
        let result = LiveCashSummary.compute(accountBalances: [bank], sourceLabels: [:], bankRows: [],
                                             pendingItems: [], payday: pay, today: day)
        let cash = try #require(result)
        let runway = CycleRunway(cash: cash, pay: pay, breakdown: nil, timeline: rows, today: day, lastPayday: nil)
        let first = runway.points.prefix(5).map(\.baselineBalance)
        #expect(first == [500, 400, 200, 5200, 3200])
        #expect(first[2] == cash.cashLeftUntilPayday)
        #expect(runway.mood == .shortfall)
        #expect(RunwayMood.resolve(available: 100, days: 5, spent: 0, target: nil, overdue: false) == .tight)
        #expect(RunwayMood.resolve(available: 50000, days: 2, spent: 900, target: 800, overdue: false) == .shortfall)
        #expect(RunwayMood.resolve(available: 50000, days: 2, spent: 100, target: 800, overdue: false) == .healthy)
    }

    @Test func purchaseMovesOnlyScenarioOnDebitDay() {
        let base = CashFlowForecast.project(today: day, payday: nil, paydayBreakdown: nil, timeline: [],
            allItems: [], subscriptionSummary: .compute(from: []), config: .init(), layers: [], startingCashOverride: 500)
        let cash = base.purchasing(600, on: day)
        let card = base.purchasing(600, on: day, billedOn: "2040-06-06")
        #expect(cash.firstShortfall == day)
        #expect(card.firstShortfall == "2040-06-06")
        #expect(card.scenarioDelta == -600)
        #expect(card.baselineEndBalance == base.baselineEndBalance)
        #expect(card.points.count == 90)
        #expect(base.purchasing(600, on: "2040-06-03") == base)
        #expect(base.purchasing(600, on: day, billedOn: "2041-06-04") == base)
    }

    @Test func cumulativeComparesLikeDaysWithoutInventingFutureSpend() {
        func period(_ start: String, _ end: String) -> BudgetPeriod {
            .init(id: start, mode: .payCycle, title: "", shortLabel: "", startDate: start, endDate: end, isInProgress: false)
        }
        let p = period(day, "2040-06-07")
        let earlier = period("2040-06-01", "2040-06-03")
        let items = [item("2040-06-01", 400), item("2040-06-03", -100), item(day, 100), item("2040-06-06", 500)]
        let curve = SpendCurve(selected: p, periods: [p, earlier], spending: items, today: day)
        let current = curve.points.map(\.current)
        let previous = curve.points.map(\.previous)
        #expect(current == [100, nil, nil])
        #expect(previous == [400, 400, 300])
        #expect(curve.points.last?.average == 300)
    }

    @Test func reviewGroupingUndoAndNoteRoundTrip() throws {
        let rows = [item(day, 400), item(day, 200, "EXAMPLE STORE"), item(day, -400), item(day, 100, "Other")]
        let cards = rows.map { ReviewQueueItem(id: ReviewInboxBuilder.reviewKey(for: $0), reason: .pendingEmail, item: $0) }
        let group = TriageEdit.matches(for: cards[0], in: cards)
        #expect(group.count == 2)
        var edits = LocalModifications()
        let action = TriageEdit.apply(group, category: .init(group: "Food", category: "Lunch"), remember: true,
                                      note: "Shared", to: &edits)
        #expect(edits.reviewedItemKeys.count == 2)
        #expect(edits.categoryOverrides.count == 3)
        let decoded = try JSONDecoder().decode(LocalModifications.self, from: JSONEncoder().encode(edits))
        #expect(decoded.reviewNotes.values.first == "Shared")
        edits.targetOverrides["Other"] = 500
        action.undo(in: &edits)
        #expect(edits.targetOverrides["Other"] == 500)
        #expect(edits.reviewedItemKeys.isEmpty && edits.categoryOverrides.isEmpty && edits.reviewNotes.isEmpty)
    }

    @Test func balanceScreenParsing() {
        let rows = ["Account number 1234567", "¥500", "残高", "１２，３４５円", "Balance −¥800", "¥2,50", "$500", "¥500"]
        let amounts = BalanceRecognition.candidates(in: rows)
        #expect(amounts == [-800, 12345, 500])
        #expect(BalanceRecognition.candidates(in: ["Balance 4.50", "2020/10/10", "1234567"]).isEmpty)
    }

    @Test func deterministicAllocation() {
        let a = PayoffLoan(id: "A", balance: 10000, rateBPS: 1200, payment: 1000)
        let b = PayoffLoan(id: "B", balance: 2000, rateBPS: 0, payment: 500)
        let first = PayoffPlan.simulate([a, b], order: .avalanche, extra: 500)
        let small = PayoffPlan.simulate([a, b], order: .snowball, extra: 500)
        let chosen = PayoffPlan.simulate([a, b], order: .custom, extra: 500, first: "B")
        #expect(first.firstPayment == [1500, 500])
        #expect(small.firstPayment == [1000, 1000])
        #expect(small == chosen)
        #expect(first.months == 7)
        let instant = PayoffPlan.simulate([a, b], order: .avalanche, windfall: 12000)
        #expect(instant.months == 0 && instant.interest == 0)
        let fixed = PayoffPlan.simulate([a], order: .avalanche, extra: 9100)
        #expect(fixed.months == 1 && fixed.interest == 100)
        let noPayment = PayoffLoan(id: "C", balance: 10000, rateBPS: 1200, payment: 100)
        #expect(PayoffPlan.simulate([noPayment], order: .avalanche).months == nil)
    }
}
