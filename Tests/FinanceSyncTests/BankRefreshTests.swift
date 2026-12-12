import Foundation
import Testing
import FinanceCore
import FinanceSync

@Suite("Offline bank integration")
struct BankRefreshTests {
    let today = "2040-04-10"
    let mapping = ["a": "bank", "b": "other"]
    var bundle: DataBundle {
        DataBundle(generatedAt: "2040-04-10T10:00:00+09:00", asOf: today,
                   coverage: ["bank": CoverageRange(start: "2040-01-01", end: today)],
                   accountBalances: [AccountBalance(source: "bank", label: "Bank A", balance: 10_000, asOf: "2040-04-01")])
    }

    @Test("The oldest balance matters even when statement coverage is newer")
    func window() {
        let start = BankRefresh.startDay(bundle: bundle, mapping: mapping, today: today, defaultDays: 30)
        #expect(start == "2040-03-25")
    }

    @Test("Partial pages and an absent account retain cached rows")
    func missingAccount() {
        let one = BankTransaction(id: "1", connectedAccountID: "a", date: today, amount: 500, description: "Sample")
        let two = BankTransaction(id: "2", connectedAccountID: "b", date: today, amount: 100, description: "Other")
        let full = BankRefresh.retained(existing: [one, two], fetched: [two], completed: true,
                                        start: today, today: today, mapping: mapping, bundle: bundle)
        #expect(full.missingSources == ["bank"])
        #expect(full.rows == [one])
        let partial = BankRefresh.retained(existing: [one, two], fetched: [two], completed: false,
                                           start: today, today: today, mapping: mapping, bundle: bundle)
        #expect(partial.rows == [one, two])
    }

    @Test("Preserve activity after the older of the two coverage dates")
    func missingWhenLedgerIsOlder() {
        var previous = bundle
        previous.coverage["bank"]?.end = "2040-03-01"
        let row = BankTransaction(id: "cached", connectedAccountID: "a", date: "2040-03-15",
                                  amount: 500, description: "Sample")
        let result = BankRefresh.retained(existing: [row], fetched: [], completed: true,
                                          start: "2040-03-01", today: today, mapping: mapping, bundle: previous)
        #expect(result.rows == [row])
        #expect(!BankRefresh.accepts(previous, replacing: bundle))
        previous.coverage.removeAll()
        #expect(!BankRefresh.accepts(previous, replacing: bundle))
    }

    @Test("A new timestamp cannot silently remove, duplicate or regress a bank")
    func importSafety() {
        #expect(BankRefresh.accepts(bundle, replacing: bundle))
        var next = bundle
        next.accountBalances = nil
        #expect(!BankRefresh.accepts(next, replacing: bundle))
        next = bundle
        next.accountBalances?[0].asOf = "2040-03-01"
        #expect(!BankRefresh.accepts(next, replacing: bundle))
        next.accountBalances?.append(AccountBalance(source: "bank", label: "Copy", balance: 0, asOf: today))
        #expect(!BankRefresh.accepts(next, replacing: nil))
    }
}
