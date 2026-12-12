import Foundation

public enum PayoffOrder: String, Sendable, CaseIterable {
    case avalanche = "Avalanche"
    case snowball = "Snowball"
    case custom = "Custom"
}

public struct PayoffLoan: Sendable, Equatable, Identifiable {
    public let id: String
    public var balance: Int
    public var rateBPS: Int
    public var payment: Int

    public init(id: String, balance: Int, rateBPS: Int, payment: Int) {
        self.id = id
        self.balance = balance
        self.rateBPS = rateBPS
        self.payment = payment
    }

    public init(debt: DebtEntry) {
        id = debt.name
        balance = max(0, debt.balance)
        let rate = SpendingInsights.extractAnnualRate(from: debt.lines) ?? 0
        rateBPS = Int((min(100, max(0, rate)) * 100).rounded())
        payment = SpendingInsights.extractMonthlyPayment(from: debt.lines) ?? 0
    }

    /// Round each month's finance charge to the nearest whole yen.
    public var interest: Int { (max(0, min(balance, 1_000_000_000_000)) * max(0, min(rateBPS, 10_000)) + 60_000) / 120_000 }
}

public struct PayoffPlan: Sendable, Equatable {
    public let months: Int?
    public let interest: Int?
    public let firstPayment: [Int]

    /// Pay each minimum, then route all extra and released payments to the first open balance.
    /// A windfall is paid immediately before the first interest charge.
    public static func simulate(_ input: [PayoffLoan], order: PayoffOrder, extra: Int = 0,
                                windfall: Int = 0, first: String? = nil) -> Self {
        let unavailable = Self(months: nil, interest: nil, firstPayment: [])
        guard input.count <= 100, input.allSatisfy({
            (0...100_000_000_000).contains($0.balance) && (0...10_000).contains($0.rateBPS)
                && (0...100_000_000_000).contains($0.payment)
        }) else { return unavailable }
        var loans = input
        let budget = input.filter { $0.balance > 0 }.reduce(min(100_000_000_000, max(0, extra))) { $0 + $1.payment }
        var paid = [Int](repeating: 0, count: input.count)
        var total = 0
        func allocate(_ available: Int, month: Int) {
            var left = available
            let priority = loans.indices.filter { loans[$0].balance > 0 }.sorted { i, j in
                let a = loans[i], b = loans[j]
                if order == .custom && (a.id == first) != (b.id == first) { return a.id == first }
                if order == .snowball && a.balance != b.balance { return a.balance < b.balance }
                if a.rateBPS != b.rateBPS { return a.rateBPS > b.rateBPS }
                return i < j
            }
            for i in priority where left > 0 {
                let value = min(left, loans[i].balance)
                loans[i].balance -= value
                left -= value
                if month <= 1 { paid[i] += value }
            }
        }
        allocate(max(0, windfall), month: 0)
        for month in 0...600 {
            if loans.allSatisfy({ $0.balance == 0 }) {
                return Self(months: month, interest: total, firstPayment: paid)
            }
            guard month < 600, budget > 0 else { return unavailable }
            var remaining = budget
            for i in loans.indices where loans[i].balance > 0 {
                let charge = loans[i].interest
                total += charge
                loans[i].balance += charge
                guard loans[i].balance <= 1_000_000_000_000 else { return unavailable }
                let due = min(loans[i].balance, loans[i].payment)
                loans[i].balance -= due
                remaining -= due
                if month == 0 { paid[i] += due }
            }
            allocate(remaining, month: month + 1)
        }
        return unavailable
    }
}
