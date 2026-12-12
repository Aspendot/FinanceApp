import Foundation

public enum RunwayMood: String, Codable, Sendable {
    case healthy, tight, shortfall

    /// Reserve a cushion for the remaining cycle. An exhausted budget always wins over cash.
    public static func resolve(available: Int, days: Int, spent: Int, target: Int?, overdue: Bool) -> Self {
        if overdue || available < 0 || target.map({ spent > $0 }) == true { return .shortfall }
        let cushion = max(5_000, max(0, (target ?? 0) - spent) / 4, min(31, max(0, days)) * 1_000)
        if available <= cushion || target.map({ spent >= $0 }) == true { return .tight }
        return .healthy
    }
}

/// The short chart reserves scheduled cash only. The longer forecast also models everyday spending.
public struct CycleRunway: Sendable {
    public let points: [CashFlowDayPoint]
    public let mood: RunwayMood
    public let target: Int?
    public let spent: Int
    public let bills: [TimelineEntry]
    public let payday: String
    public let statementDay: String?
    public let cashNow: Int

    public init(cash: LiveCashSummary, pay: PaydayView, breakdown: PaydayBreakdown?,
                timeline: [TimelineEntry], today: String, lastPayday: String?) {
        payday = pay.next.date
        cashNow = cash.estimatedBankCash
        let open = timeline.filter {
            $0.done != true && $0.event != true && $0.borrowed != true && $0.cardBilled != true
                && !BillCheckoff.matches($0, in: cash.postBalanceMatchedKeys)
        }
        bills = open.filter { $0.amount > 0 }.sorted { $0.date < $1.date }
        spent = breakdown?.dayToDaySpentSincePayday ?? 0
        target = breakdown.map { $0.estimatedRemainingDiscretionary + $0.dayToDaySpentSincePayday }
        mood = RunwayMood.resolve(available: cash.cashLeftUntilPayday, days: pay.daysToPayday,
                                  spent: spent, target: target, overdue: bills.contains { $0.date < today })
        let latest = cash.accounts.map(\.asOf).max()
        // A combined closing balance is only a dated fact when all accounts share one cutoff.
        let common = latest == cash.oldestStatement ? latest : nil
        var path = [CashFlowDayPoint]()
        let now = JST.dayNumber(today) ?? 0
        if let common, let day = JST.dayNumber(common), day < now && day >= now - 31 {
            statementDay = common
            path.append(.init(date: common, dayIndex: day - now, baselineBalance: cash.confirmedBankCash,
                              scenarioBalance: cash.confirmedBankCash))
        } else {
            statementDay = nil
        }
        var balance = cash.estimatedBankCash
        let eligible = open.filter { entry in
            entry.amount > 0 || LiveCashSummary.isConfirmedPendingInflow(entry, lastPayday: lastPayday, today: today)
        }
        let schedule = Dictionary(grouping: eligible) { max(today, $0.date) }
        let length = min(60, max(7, pay.daysToPayday + 8))
        for offset in 0...length {
            let day = JST.day(fromDayNumber: now + offset)
            let events = (schedule[day] ?? []).enumerated().map { i, entry in
                CashFlowEvent(id: "\(day)-\(i)", date: entry.date, title: entry.item,
                              amount: entry.amount, isEstimate: entry.estimate == true, isProjectedRepeat: false)
            }
            balance -= events.reduce(0) { $0 + $1.amount }
            path.append(.init(date: day, dayIndex: offset, baselineBalance: balance, scenarioBalance: balance, events: events))
        }
        points = path
    }
}

extension CashFlowSummary {
    /// Charge the chosen amount exactly once. Credit affects bank cash only on the entered bill date.
    public func purchasing(_ amount: Int, on day: String, billedOn: String? = nil) -> Self {
        let debitDay = billedOn ?? day
        guard amount > 0, amount < 100_000_000_000, day >= startDate, debitDay >= day,
              points.contains(where: { $0.date == debitDay }) else { return self }
        var copy = self
        for index in copy.points.indices where copy.points[index].date >= debitDay {
            copy.points[index].scenarioBalance -= amount
        }
        copy.scenarioEndBalance -= amount
        copy.scenarioDelta -= amount
        copy.scenarioLowest = copy.points.min { $0.scenarioBalance < $1.scenarioBalance }
        return copy
    }

    public var firstShortfall: String? {
        points.first { $0.scenarioBalance < 0 }?.date
    }
}

public struct SpendCurve: Sendable {
    public struct Sample: Identifiable, Equatable, Sendable {
        public let id: Int
        public let current: Int?
        public let previous: Int?
        public let average: Int?
    }
    public let points: [Sample]
    public let comparisonCount: Int

    /// Align by day within the period. Short cycles drop out of later averages.
    public init(selected: BudgetPeriod, periods: [BudgetPeriod], spending: [BudgetItem], today: String) {
        let totals = Dictionary(grouping: spending, by: \.date).mapValues { $0.reduce(0) { $0 + $1.amount } }
        func series(_ period: BudgetPeriod) -> [Int] {
            guard let start = JST.dayNumber(period.startDate), let end = JST.dayNumber(min(today, period.endDate)),
                  end >= start, end - start <= 90 else { return [] }
            var amount = 0
            return (start...end).map {
                amount += totals[JST.day(fromDayNumber: $0), default: 0]
                return amount
            }
        }
        let current = series(selected)
        let history = periods.filter { $0.mode == selected.mode && $0.endDate < selected.startDate && !$0.isInProgress }
            .sorted { $0.endDate > $1.endDate }.prefix(3).map(series)
        comparisonCount = history.count
        let count = max(current.count, history.map(\.count).max() ?? 0)
        points = (0..<count).map { i in
            let values = history.compactMap { $0.indices.contains(i) ? $0[i] : nil }
            let prior = history.first.flatMap { $0.indices.contains(i) ? $0[i] : nil }
            let mean = values.isEmpty ? nil : Int((Double(values.reduce(0, +)) / Double(values.count)).rounded())
            return Sample(id: i + 1, current: i < current.count ? current[i] : nil, previous: prior, average: mean)
        }
    }
}
