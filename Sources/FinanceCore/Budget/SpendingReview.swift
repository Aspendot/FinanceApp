import Foundation

/// Space-separated terms can be entered in any order. Amounts use the magnitude in whole yen.
public struct PaymentSearch: Sendable {
    private var words: [String] = []
    private var low = 0
    private var high = Int.max
    private var amountFilter = false
    public var usesAmount: Bool { amountFilter }

    public init(_ query: String) {
        let normalized = query.replacingOccurrences(of: "≥", with: ">=")
            .replacingOccurrences(of: "≤", with: "<=")
            .replacingOccurrences(of: #"([<>]=?|=|¥)\s+(?=[0-9０-９])"#, with: "$1", options: .regularExpression)
        for part in normalized.split(whereSeparator: \.isWhitespace) {
            let token = String(part).precomposedStringWithCompatibilityMapping
            var parsed = false
            for symbol in [">=", "<=", ">", "<", "=", "¥"] where token.hasPrefix(symbol) {
                guard let value = CashInput.yen(String(token.dropFirst(symbol.count))) else { break }
                switch symbol {
                case ">=": low = max(low, value)
                case ">": low = max(low, value + 1)
                case "<=": high = min(high, value)
                case "<": high = min(high, value - 1)
                default:
                    low = max(low, value)
                    high = min(high, value)
                }
                parsed = true
                amountFilter = true
                break
            }
            if !parsed {
                let word = TextFold.key(token)
                if !word.isEmpty { words.append(word) }
            }
        }
    }

    public func matches(haystack: String, amount: Int) -> Bool {
        guard high >= low, amount.magnitude >= UInt(low), amount.magnitude <= UInt(high) else { return false }
        return words.allSatisfy { haystack.contains($0) }
    }
}

/// A lead for a user to inspect. It never creates a subscription, bill or category rule.
public struct RecurringCandidate: Identifiable, Equatable, Sendable {
    public let id: String
    public let merchant: String
    public let source: String
    public let amount: Int
    public let lastDay: String

    public static func find(
        items: [BudgetItem], known: [SubscriptionEntry], today: String,
        config: LayerConfig, layers: [LayerDefinition]
    ) -> [RecurringCandidate] {
        guard JST.dayNumber(today) != nil else { return [] }
        let monthStart = String(today.prefix(7)) + "-01"
        let months = (-3...(-1)).compactMap { PayCycleBuilder.shiftMonth(monthStart, by: $0) }
        guard let first = months.first, months.count == 3 else { return [] }
        var groups: [String: [BudgetItem]] = [:]
        for item in items where item.date >= first && item.date < monthStart {
            guard !item.isPending, item.isManual != true, item.amount != 0,
                  config.resolvedLayer(for: item, layers: layers) != nil,
                  item.merchant != PendingBuilder.missingMerchantPlaceholder else { continue }
            let key = TextFold.key(item.merchant)
            guard key.count >= 3 else { continue }
            groups[item.source + "|" + key, default: []].append(item)
        }
        var results: [RecurringCandidate] = []
        for (key, group) in groups where group.count == 3 {
            let rows = group.sorted { $0.date < $1.date }
            let last = rows[2]
            guard last.amount > 0, rows.allSatisfy({ $0.amount == last.amount }) else { continue }
            let dayNumbers = rows.compactMap { JST.dayNumber($0.date) }
            guard dayNumbers.count == 3, (26...35).contains(dayNumbers[1] - dayNumbers[0]),
                  (26...35).contains(dayNumbers[2] - dayNumbers[1]),
                  rows.map({ $0.date.prefix(7) }) == months.map({ $0.prefix(7) }) else { continue }
            guard !known.contains(where: {
                SubscriptionHistory.matchesItem(last, for: $0, config: config, layers: layers)
            }) else { continue }
            results.append(RecurringCandidate(id: key, merchant: last.merchant, source: last.source,
                                              amount: last.amount, lastDay: last.date))
        }
        return results.sorted { lhs, rhs in
            lhs.amount == rhs.amount ? lhs.id < rhs.id : lhs.amount > rhs.amount
        }
    }
}

public struct BudgetPressure: Identifiable, Equatable, Sendable {
    public var id: String { category }
    public let category: String
    public let spent: Int
    public let cap: Int
    public let projected: Int

    /// Wait for a quarter of the period before extrapolating current spending.
    public static func estimates(rows: [PlanRow], elapsed: Double?) -> [BudgetPressure] {
        guard let elapsed, elapsed.isFinite, (0.25..<1.0).contains(elapsed) else { return [] }
        var result: [BudgetPressure] = []
        for row in rows where row.isActive {
            guard let cap = row.entry.target, cap > 0, row.currentMonthSpent > 0,
                  row.currentMonthSpent <= cap, row.currentMonthSpent < 100_000_000_000 else { continue }
            let projected = Int((Double(row.currentMonthSpent) / elapsed).rounded())
            guard projected > cap else { continue }
            result.append(BudgetPressure(category: row.id, spent: row.currentMonthSpent, cap: cap, projected: projected))
        }
        return result.sorted { a, b in
            let x = a.projected - a.cap
            let y = b.projected - b.cap
            return x == y ? a.category < b.category : x > y
        }
    }
}
