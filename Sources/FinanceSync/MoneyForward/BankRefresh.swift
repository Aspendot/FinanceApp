import FinanceCore
import Foundation

/// Every mapped account may have a different statement and balance cutoff.
public enum BankRefresh {
    public static func startDay(
        bundle: DataBundle?, mapping: [String: String], today: String, defaultDays: Int
    ) -> String {
        guard let bundle else { return JST.addingDays(-defaultDays, to: today) ?? today }
        let keys = Set(mapping.values.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty })
        var days = bundle.coverage.compactMap { source, coverage in
            keys.isEmpty || keys.contains(source) ? coverage.end : nil
        }
        for account in bundle.accountBalances ?? [] where keys.isEmpty || keys.contains(account.source) {
            days.append(account.asOf)
        }
        if keys.contains(where: { bundle.coverage[$0] == nil }) { days.append(bundle.asOf) }
        let first = days.filter { JST.dayNumber($0) != nil }.min() ?? bundle.asOf
        return min(today, JST.addingDays(-7, to: first) ?? today)
    }

    /// A complete page sequence can still omit a whole bank. Retain that bank until it
    /// reappears or the statement catches up. Partial runs only upsert.
    public static func retained(
        existing: [BankTransaction], fetched: [BankTransaction], completed: Bool,
        start: String, today: String, mapping: [String: String], bundle: DataBundle?
    ) -> (rows: [BankTransaction], missingSources: Set<String>) {
        guard completed else { return (existing, []) }
        let present = Set(fetched.compactMap { $0.mappedSource(using: mapping) })
        let closings = Dictionary((bundle?.accountBalances ?? []).map { ($0.source, $0.asOf) },
                                  uniquingKeysWith: min)
        var missing = Set<String>()
        var result = [BankTransaction]()
        for tx in existing {
            if tx.date < start || tx.date > today {
                result.append(tx)
                continue
            }
            guard let source = tx.mappedSource(using: mapping), !present.contains(source) else { continue }
            let ledger = bundle?.coverage[source]?.end ?? bundle?.asOf ?? ""
            let through = min(closings[source] ?? ledger, ledger)
            guard tx.date >= through else { continue }
            result.append(tx)
            missing.insert(source)
        }
        return (result, missing)
    }

    /// A later file timestamp alone does not establish that its account history is complete.
    public static func accepts(_ next: DataBundle, replacing previous: DataBundle?) -> Bool {
        let accounts = next.accountBalances ?? []
        let sources = Set(accounts.map(\.source))
        guard sources.count == accounts.count, !sources.contains(""),
              accounts.allSatisfy({ JST.dayNumber($0.asOf) != nil }) else { return false }
        guard JST.dayNumber(next.asOf) != nil else { return false }
        for range in next.coverage.values {
            guard JST.dayNumber(range.start) != nil, JST.dayNumber(range.end) != nil,
                  range.start <= range.end else { return false }
        }
        guard let previous else { return true }
        for (source, old) in previous.coverage {
            guard let range = next.coverage[source], range.end >= old.end else { return false }
        }
        if previous.timeline.contains(where: { $0.payday == true }),
           !next.timeline.contains(where: { $0.payday == true }) { return false }
        for old in previous.accountBalances ?? [] {
            guard let newer = accounts.first(where: { $0.source == old.source }),
                  newer.asOf >= old.asOf else { return false }
        }
        return previous.items.isEmpty || !next.items.isEmpty
    }
}
