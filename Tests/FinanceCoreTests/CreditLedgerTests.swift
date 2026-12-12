import FinanceCore
import Testing

struct CreditLedgerTests {
    private let start = "2040-04-02"
    private let end = "2040-04-07"
    private let today = "2040-04-08"

    private func charge(_ day: String, _ amount: Int, _ shop: String = "Sample", source: String = "Card A") -> BudgetItem {
        BudgetItem(date: day, source: source, merchant: shop, amount: amount, group: "Everyday", category: "Other")
    }

    @Test func prunedPartialAndFullCachesAgree() {
        var manual = charge(end, 500)
        manual.isManual = true
        var pending = charge(end, 900)
        pending.isPending = true
        let room = CreditRoom(label: "Card A", available: 5_000, asOf: start,
                              sourceKeys: ["card", "feed"], asOfRowAmounts: [500])
        let items = [charge(start, 500), charge(start, 500), charge(end, 800), charge(end, 800),
                     charge(end, -100), charge(end, 900, source: "Other"), charge(today, 700), manual, pending]
        let bundle = DataBundle(
            generatedAt: today, asOf: end, coverage: ["feed": .init(start: start, end: end)],
            sourceLabels: ["card": "Card A", "feed": "Card A"], items: items,
            accountBalances: [.init(source: "bank", label: "Bank", balance: 100, asOf: end)], creditRooms: [room]
        )
        let rows = items.prefix(5).enumerated().map { i, item in
            BankTransaction(id: "row-\(i)", connectedAccountID: "a", date: item.date,
                            amount: item.amount, description: item.merchant)
        }
        let newRow = BankTransaction(id: "fresh", connectedAccountID: "a", date: today, amount: 700, description: "Sample")
        for count in 0...rows.count {
            let projection = FinanceProjection(bundle: bundle, bankTransactions: Array(rows.prefix(count)) + [newRow],
                                               accountMapping: ["a": "feed"], today: today)
            #expect(projection.cash?.openBorrowedSum == 2_300)
            #expect(projection.cash?.estimatedBankCash == 100)
        }
    }

    @Test func consumeSplitOnceAndIgnoreDeclines() {
        let key = NoticeSource.merpay.rawValue
        let room = CreditRoom(label: "Card A", available: 1_000, asOf: start, sourceKeys: [key])
        let split = Notice(messageID: "sample", source: .merpay, kind: .purchase, receivedAt: end + "T14:00:00+09:00",
                           amount: 500, currency: "JPY", merchant: "Sample", parts: ["credit": 200, "points": 300], parser: "test")
        var decline = split
        decline.messageID = "refused"
        decline.kind = .decline
        let summary = LiveCashSummary.compute(
            accountBalances: [.init(source: "bank", label: "Bank", balance: 100, asOf: end)],
            creditRooms: [room], confirmedItems: [charge(end, 500), charge(end, 500)],
            coverage: [key: .init(start: start, end: end)], sourceLabels: [key: "Card A"],
            bankRows: [.init(source: "Card A", date: end, amount: 500, description: "Sample")],
            pendingItems: [], payday: nil, notices: [split, decline], today: today
        )
        #expect(summary?.openBorrowedSum == 300)
    }
}
