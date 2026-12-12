import Foundation
import Testing
@testable import FinanceCore

@Suite("Private presentation and spending review")
struct ReviewAndPrivacyTests {
    @Test("Account entry accepts grouped Japanese yen and rejects typos")
    func amountEntry() {
        #expect(CashInput.yen("￥５，０００") == 5_000)
        #expect(CashInput.yen("10,000 円") == 10_000)
        #expect(CashInput.yen("0") == 0)
        for invalid in ["", "4,00", "-100", "10.00", "1 000", "100000000000", "5x", "3,"] {
            #expect(CashInput.yen(invalid) == nil)
        }
    }

    @Test("Search combines folded text with inclusive and strict amount filters")
    func paymentSearch() {
        let search = PaymentSearch("Shop >= １，０００ <3000 Debit")
        let text = TextFold.key("Sample Shop Debit A")
        #expect(search.usesAmount)
        #expect(search.matches(haystack: text, amount: -1_000))
        #expect(!search.matches(haystack: text, amount: 3_000))
        #expect(!search.matches(haystack: "shop", amount: 1_000))
        #expect(PaymentSearch("¥2,000").matches(haystack: "", amount: 2_000))
        #expect(!PaymentSearch("<0").matches(haystack: "", amount: .min))
        #expect(!PaymentSearch(">200 <100").matches(haystack: "", amount: 100))
    }

    @Test("Recurring leads require three complete months, positive posted amounts and no duplicates")
    func recurringReview() {
        var rows = ["2040-01-10", "2040-02-10", "2040-03-10"].map { date in
            BudgetItem(date: date, source: "Card", merchant: "Sample Studio", amount: 1_000,
                       group: "Media", category: "Audio", layer: "General")
        }
        func candidates() -> [RecurringCandidate] {
            RecurringCandidate.find(items: rows, known: [], today: "2040-04-01", config: LayerConfig(), layers: [])
        }
        #expect(candidates().count == 1)
        let known = SubscriptionEntry(name: "Sample Studio", monthly: 1_000)
        let skipped = RecurringCandidate.find(items: rows, known: [known], today: "2040-04-01", config: LayerConfig(), layers: [])
        #expect(skipped.isEmpty)
        rows[1].isPending = true
        #expect(candidates().isEmpty)
        rows[1].isPending = false
        rows.append(rows[1])
        #expect(candidates().isEmpty)
    }

    @Test("Budget pressure is an estimate limited to active caps after the first quarter")
    func targets() {
        let plan = [PlanEntry(category: "Books", now: 2_000, target: 1_000, status: "Cut")]
        let totals = MonthTotals(categories: ["Books": CategoryTotal(sum: 800, count: 4)])
        let summary = PlanSummary.compute(plan: plan, planWindow: nil, totalsByMonth: ["m": totals],
                                          selectedMonth: "m", currentMonth: "m", inProgressMonth: "m")
        #expect(BudgetPressure.estimates(rows: summary.active, elapsed: 0.1).isEmpty)
        #expect(BudgetPressure.estimates(rows: summary.active, elapsed: 0.5).first?.projected == 1_600)
        #expect(BudgetPressure.estimates(rows: summary.active, elapsed: 0.9).isEmpty)
    }

    @Test("Widget masking removes names, notes, dates, amounts and IDs from the serialized payload")
    func maskedWidget() throws {
        let bill = WidgetBill(title: "Sample Studio", date: "2040-04-10", dateLabel: "April", amount: 2_000, isEstimate: false)
        var raw = WidgetSnapshot(title: "Sample Studio", value: "¥2,000", detail: "A private note",
                                 updatedAt: Date(timeIntervalSinceReferenceDate: 0), compactValue: "2K",
                                 daysToPayday: 10, paydayDate: "2040-04-15", cycleProgress: 0.5,
                                 billsSum: 2_000, leftSum: 3_000, borrowedSum: 5_000, upcomingBills: [bill])
        raw.runway = [4000, 3000, 7000]
        raw.mood = .tight
        let masked = raw.protected(masked: true)
        #expect(masked.runway == nil && masked.mood == nil)
        let serialized = String(decoding: try JSONEncoder().encode(masked), as: UTF8.self)
        for secret in ["Sample", "2040", "private", "2000", "3,000", "5000", "2K", "runway", "mood", "7000"] {
            #expect(!serialized.contains(secret))
        }
        #expect(masked.protected(masked: false) == masked)
        #expect(masked.upcomingBills?.isEmpty == true)
        #expect(raw.protected(masked: false) == raw)
        #expect(SharedMoneyRedactor.redact("Store ￥２，０００").contains("０００") == false)
    }

    @Test("A missed lead time falls back to the next available morning and paid items stay silent")
    func reminders() throws {
        let now = try #require(ISO8601DateFormatter().date(from: "2040-04-10T12:00:00+09:00"))
        var entry = TimelineEntry(date: "2040-04-11", item: "Sample Studio", amount: 1_000, note: "Private", estimate: true)
        let reminder = try #require(BillReminder.make(for: entry, now: now, daysBefore: 3, hour: 9, masked: false))
        #expect(reminder.fireDay == "2040-04-11")
        #expect(reminder.title.hasPrefix("Today"))
        #expect(reminder.body.contains("estimate"))
        let hidden = try #require(BillReminder.make(for: entry, now: now, daysBefore: 3, hour: 9, masked: true))
        #expect(!hidden.title.contains("Sample"))
        #expect(!hidden.body.contains("Private"))
        #expect(!hidden.body.contains("¥"))
        entry.done = true
        #expect(BillReminder.make(for: entry, now: now, daysBefore: 3, hour: 9, masked: false) == nil)
    }
    @Test("Statement aliases are optional, local to one plan and preserved in transit")
    func billingAliases() throws {
        let plan = SubscriptionEntry(name: "Sample Studio", monthly: 500, billingAliases: ["Demo Desk"])
        let copy = try JSONDecoder().decode(SubscriptionEntry.self, from: JSONEncoder().encode(plan))
        let item = BudgetItem(date: "2040-04-10", source: "Sample Card", merchant: "DEMO DESK",
                              amount: 500, group: "Subscriptions", category: "Media")
        #expect(SubscriptionHistory.matchesItem(item, for: copy))
        let other = SubscriptionEntry(name: "Sample Studio", monthly: 500)
        #expect(!SubscriptionHistory.matchesItem(item, for: other))
    }
}
