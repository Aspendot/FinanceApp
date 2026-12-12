import Foundation

/// Rebuild a card's statement window when the phone has pruned covered bank transactions.
/// Keep these rows out of both spending and bank cash. Each signed amount consumes one slot.
enum CreditLedger {
    private struct Slot: Hashable {
        let day: String
        let amount: Int
    }

    static func rows(
        for room: CreditRoom, names: Set<String>, asOf: String, today: String?,
        coverage: [String: CoverageRange], confirmed: [BudgetItem],
        bankRows: [TimelineReconciler.BankRow], labels: [String: String]
    ) -> [TimelineReconciler.BankRow] {
        let live = bankRows.filter { names.contains($0.source) && $0.date >= asOf }
        let keys = room.sourceKeys ?? []
        guard let end = keys.compactMap({ coverage[$0]?.end }).max(), end > asOf else { return live }
        var rows = [TimelineReconciler.BankRow]()
        var booked = [Slot: Int]()
        for item in confirmed where !item.isPending && item.isManual != true && item.date >= asOf {
            let source = item.fundingSource ?? item.source
            guard names.contains(source), item.date <= (today ?? end) else { continue }
            let through = coverage[source]?.end ?? keys.compactMap { key in
                labels[key] == source ? coverage[key]?.end : nil
            }.max() ?? end
            guard item.date <= through else { continue }
            rows.append(.init(source: source, date: item.date, amount: item.amount, description: item.merchant))
            booked[Slot(day: item.date, amount: item.amount), default: 0] += 1
        }
        // A separate spending ledger may itemize a card charge under another service.
        // Preserve bank-only rows and true repeats even when only part of the feed survives.
        for row in live {
            let key = Slot(day: row.date, amount: row.amount)
            if booked[key, default: 0] > 0 && !row.isPostSnapshotIntraday {
                booked[key, default: 0] -= 1
            } else {
                rows.append(row)
            }
        }
        return rows
    }
}
