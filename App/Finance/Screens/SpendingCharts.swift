import Charts
import FinanceCore
import SwiftUI

struct SpendingCharts: View {
    @EnvironmentObject private var session: AppSession
    @Environment(\.dynamicTypeSize) private var size
    let screen: MonthsScreenModel
    let data: FinanceData
    @State private var selectedDay: Int?
    @State private var angle: Double?
    @State private var frequency = false
    @State private var showAll = false
    @State private var stopped = false

    private let palette: [Color] = [Theme.accent, Theme.good, Theme.warn, .purple, .pink, .cyan, .indigo, .brown]
    private var focus: SpendCurve.Sample? {
        screen.curve?.points.first { $0.id == selectedDay } ?? screen.curve?.points.last { $0.current != nil }
    }
    private var slice: MonthsScreenModel.CategoryBar? {
        guard let angle else { return screen.categoryBars.first }
        var upper = 0.0
        for row in screen.categoryBars {
            upper += Double(row.sum)
            if angle <= upper { return row }
        }
        return nil
    }

    var body: some View {
        if !session.privacyMasked {
            VStack(alignment: .leading, spacing: 25) {
                if let curve = screen.curve { trend(curve) }
                if !screen.categoryBars.isEmpty { categories }
                recurring
                merchants
                cashflow
            }
        }
    }

    private func trend(_ curve: SpendCurve) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            Kicker(selectedDay.map { "Day \($0) · Cumulative" } ?? "Total spending")
            Figure(amount: focus?.current ?? screen.selectedTotals.total, size: 47)
            if let point = focus, let current = point.current, let previous = point.previous {
                Text(Money.yen(abs(current - previous)) + (current > previous ? " more" : current < previous ? " less" : " difference") +
                     " than the previous " + (screen.periodMode == .payCycle ? "cycle" : "month") + " at day \(point.id)")
                    .foregroundStyle(Theme.ink2).font(.subheadline)
            } else if selectedDay != nil {
                Text("No current spending recorded for this day.").font(.caption).foregroundStyle(Theme.muted)
            }
            curveChart(curve)
            FlowLayout(horizontalSpacing: 18, verticalSpacing: 8) {
                legend("Selected", value: focus?.current, color: Theme.accent)
                if curve.comparisonCount > 0 { legend("Previous", value: focus?.previous, color: Theme.warnText) }
                if curve.comparisonCount > 1 { legend("Recent average", value: focus?.average, color: Theme.muted) }
            }
        }.sensoryFeedback(.selection, trigger: selectedDay)
    }

    private func legend(_ title: String, value: Int?, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 5) {
                Circle().fill(color).frame(width: 7, height: 7)
                Text(title).foregroundStyle(Theme.muted)
            }
            Text(value.map(Money.yen) ?? "—").monospacedDigit().fontWeight(.semibold)
        }.font(.caption).accessibilityElement(children: .combine)
    }

    private func curveChart(_ curve: SpendCurve) -> some View {
        Chart {
            ForEach(curve.points) { point in
                if let previous = point.previous {
                    LineMark(x: .value("Day", point.id), y: .value("Spend", previous), series: .value("Period", "Previous"))
                        .foregroundStyle(Theme.warnText).lineStyle(StrokeStyle(lineWidth: 1.6))
                }
                if curve.comparisonCount > 1, let average = point.average {
                    LineMark(x: .value("Day", point.id), y: .value("Spend", average), series: .value("Period", "Average"))
                        .foregroundStyle(Theme.muted).lineStyle(StrokeStyle(lineWidth: 1.5, dash: [3, 4]))
                }
                if let current = point.current {
                    AreaMark(x: .value("Day", point.id), yStart: .value("Zero", 0), yEnd: .value("Spend", current))
                        .foregroundStyle(LinearGradient(colors: [Theme.accent.opacity(0.26), .clear], startPoint: .top, endPoint: .bottom))
                    LineMark(x: .value("Day", point.id), y: .value("Spend", current), series: .value("Period", "Selected"))
                        .foregroundStyle(Theme.accent).lineStyle(StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round))
                }
            }
            if let focus {
                RuleMark(x: .value("Day", focus.id)).foregroundStyle(Theme.muted.opacity(0.45))
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [2, 3]))
                if let current = focus.current {
                    PointMark(x: .value("Day", focus.id), y: .value("Spend", current)).foregroundStyle(Theme.accent)
                        .symbolSize(74)
                }
            }
        }
        .chartXScale(domain: 1...max(2, curve.points.count))
        .chartXAxis {
            AxisMarks(values: (size.isAccessibilitySize ? [1, 14, 28] : [1, 7, 14, 21, 28]).filter { $0 <= curve.points.count }) { tick in
                if let v = tick.as(Int.self) {
                    AxisValueLabel {
                        Text("D\(v)").font(.system(size: size.isAccessibilitySize ? 18 : 11, weight: .medium))
                            .foregroundStyle(Theme.muted)
                    }
                }
            }
        }
        .chartYAxis {
            AxisMarks(position: .trailing, values: .automatic(desiredCount: size.isAccessibilitySize ? 3 : 4)) { mark in
                AxisGridLine().foregroundStyle(Theme.grid.opacity(0.5))
                if let y = mark.as(Int.self) {
                    AxisValueLabel {
                        Text(FinanceFormat.compactYen(y))
                            .font(.system(size: size.isAccessibilitySize ? 18 : 11, weight: .medium))
                            .foregroundStyle(Theme.muted)
                    }
                }
            }
        }
        .chartXSelection(value: $selectedDay).chartLegend(.hidden)
        .frame(height: size.isAccessibilitySize ? 245 : 188).padding(.vertical, 6)
    }

    private var categories: some View {
        let layout = size.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .center, spacing: 12)) :
            AnyLayout(HStackLayout(spacing: 20))
        return VStack(alignment: .leading, spacing: 14) {
            Text("Categories").font(.title2.bold())
            layout {
                Chart(Array(screen.categoryBars.enumerated()), id: \.element.id) { index, bar in
                    SectorMark(angle: .value("Spending", Double(bar.sum)), innerRadius: .ratio(0.69),
                               outerRadius: .ratio(bar.id == slice?.id ? 1 : 0.92), angularInset: 1.2)
                        .cornerRadius(4).foregroundStyle(palette[index % palette.count])
                        .accessibilityLabel(bar.name).accessibilityValue(Money.yen(bar.sum))
                }
                .chartAngleSelection(value: $angle).chartLegend(.hidden)
                .frame(width: 146, height: 146)
                .overlay {
                    if let slice, !size.isAccessibilitySize {
                        let total = screen.categoryBars.reduce(0) { $0 + $1.sum }
                        let share = Double(slice.sum) / Double(max(total, 1))
                        Text(share.formatted(.percent.precision(.fractionLength(0))))
                            .font(.title3.bold()).monospacedDigit().foregroundStyle(Theme.ink)
                            .allowsHitTesting(false)
                    }
                }
                if let slice {
                    Button { drill(slice) } label: {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(slice.name).font(.headline).foregroundStyle(Theme.ink)
                            Figure(amount: slice.sum, size: 27)
                            Text("View payments ↗").font(.subheadline.weight(.medium))
                        }.multilineTextAlignment(.leading)
                    }
                }
            }
            ForEach(Array(screen.categoryBars.prefix(showAll ? screen.categoryBars.count : 4).enumerated()), id: \.element.id) { i, row in
                Button { drill(row) } label: {
                    HStack(spacing: 10) {
                        Circle().fill(palette[i % palette.count]).frame(width: 9, height: 9)
                        DetailLine(label: row.name, value: Money.yen(row.sum))
                    }.frame(minHeight: 36).contentShape(Rectangle())
                }.buttonStyle(.plain)
            }
            if screen.categoryBars.count > 4 { Button(showAll ? "Show less" : "All categories") { showAll.toggle() } }
        }.sensoryFeedback(.selection, trigger: slice?.name)
    }

    private func drill(_ row: MonthsScreenModel.CategoryBar) {
        if screen.periodMode == .payCycle { session.openPayments(cycleID: screen.selectedPeriodID, category: row.name) }
        else { session.openPayments(month: screen.selectedPeriodID, category: row.name) }
    }

    private var recurring: some View {
        let subs = data.subscriptionSummary
        let renewals = data.timeline.filter {
            $0.date >= session.today && $0.done != true && $0.event != true && ($0.recurring == true || $0.cardBilled == true)
                && ($0.billedAmount ?? $0.amount) > 0
        }
        return VStack(alignment: .leading, spacing: 14) {
            Text("Recurring").font(.title2.bold())
            DetailLine(label: "Monthly subscriptions", value: Money.yen(subs.runningMonthlyTotal))
            DetailLine(label: "Saved from cancellations", value: Money.yen(subs.monthlySavings))
            if !renewals.isEmpty {
                Kicker("Upcoming commitments")
                ForEach(NumberedRow.make(from: Array(renewals.prefix(6)))) { row in
                    let bill = row.value
                    VStack(alignment: .leading, spacing: 3) {
                        Text(DayText.short(bill.date) + (bill.estimate == true ? " · Est." : ""))
                            .font(.caption).foregroundStyle(Theme.muted)
                        DetailLine(label: bill.item, value: Money.yen(bill.billedAmount ?? bill.amount))
                    }
                }
            }
            if !subs.isEmpty {
                DisclosureGroup("Subscription details") {
                    Toggle("Show stopped plans", isOn: $stopped).padding(.vertical, 10)
                    ForEach(stopped ? subs.stopped : subs.running) { sub in
                        Button { session.activeSheet = .subscriptionDetail(sub) } label: {
                            DetailLine(label: sub.entry.name, value: Money.yen(sub.entry.monthly)).padding(.vertical, 8)
                        }
                    }
                }
            }
            if !data.possibleRenewals.isEmpty {
                DisclosureGroup("Possible renewals") {
                    ForEach(data.possibleRenewals) { row in
                        Button { session.activeSheet = .merchantDetail(name: row.merchant, periodID: nil) } label: {
                            DetailLine(label: row.merchant, value: Money.yen(row.amount)).padding(.vertical, 9)
                        }
                    }
                }
            }
        }
    }

    private var merchants: some View {
        let ordered = frequency ? screen.topMerchants.sorted {
            $0.count == $1.count ? $0.total > $1.total : $0.count > $1.count
        } : screen.topMerchants
        return VStack(alignment: .leading, spacing: 15) {
            Text("Merchants").font(.title2.bold())
            Picker("Order by", selection: $frequency) {
                Text("Most spent").tag(false)
                Text("Most visits").tag(true)
            }.pickerStyle(.segmented)
            ForEach(ordered.prefix(8)) { shop in
                Button { session.activeSheet = .merchantDetail(name: shop.merchant, periodID: screen.selectedPeriodID) } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        DetailLine(label: shop.merchant, value: Money.yen(shop.total))
                        Text("\(shop.count) payments · \(Money.yen(shop.average)) average")
                            .font(.caption).foregroundStyle(Theme.muted)
                    }
                }.buttonStyle(.plain)
            }
        }
    }

    private var cashflow: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Income & outflows").font(.title2.bold())
            DetailLine(label: "Income", value: Money.yen(screen.selectedTotals.income))
            DetailLine(label: "Spending", value: Money.yen(screen.selectedTotals.total))
            DetailLine(label: "Debt payments", value: Money.yen(screen.selectedTotals.debt))
            DetailLine(label: "Transfers to people", value: Money.yen(screen.selectedTotals.people))
            Divider()
            DetailLine(label: "Net", value: Money.yen(screen.selectedTotals.left))
            Button("Review targets") { session.activeSheet = .targets }.buttonStyle(.glass)
        }
    }
}
