import Charts
import FinanceCore
import SwiftUI

extension RunwayMood {
    var color: Color {
        switch self {
        case .healthy: return Theme.good
        case .tight: return Theme.warnText
        case .shortfall: return Theme.bad
        }
    }
}

struct Kicker: View {
    let text: String
    var color = Theme.muted
    init(_ text: String, color: Color = Theme.muted) {
        self.text = text
        self.color = color
    }
    var body: some View {
        Text(text.uppercased()).font(.caption2.weight(.bold)).tracking(1.4)
            .foregroundStyle(color).fixedSize(horizontal: false, vertical: true)
    }
}

struct Figure: View {
    @Environment(\.privacyMasked) private var masked
    @ScaledMetric(relativeTo: .largeTitle) private var scale: CGFloat = 1
    let amount: Int
    var size: CGFloat = 56
    var tint = Theme.ink
    var payment = false
    var body: some View {
        Text(payment ? MaskedMoney.payment(amount, masked: masked) : MaskedMoney.yen(amount, masked: masked))
            .font(.system(size: size * min(1.6, scale), weight: .bold, design: .rounded))
            .tracking(-size * 0.04).monospacedDigit()
            .foregroundStyle(masked ? Theme.ink : tint)
            .lineLimit(1).minimumScaleFactor(0.28)
            .contentTransition(.numericText())
            .accessibilityLabel(payment ? MaskedMoney.paymentAccessibility(amount, masked: masked) : MaskedMoney.accessibility(amount, masked: masked))
            .privacySensitive()
    }
}

struct PrivateCanvas: View {
    @EnvironmentObject private var session: AppSession
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Image(systemName: "eye.slash").font(.system(size: 36, weight: .medium)).foregroundStyle(Theme.accent)
                .frame(width: 84, height: 84)
                .background(Theme.accentWash, in: Circle())
                .overlay(Circle().strokeBorder(Theme.accent.opacity(0.2)))
                .accessibilityHidden(true)
            Text("Privacy Mode").font(.largeTitle.bold())
            Text("Amounts, activity and charts are hidden on this screen and in widgets.")
                .foregroundStyle(Theme.ink2)
            Button("Show finances") { session.privacyMasked = false }
                .buttonStyle(.glassProminent).tint(Theme.action)
        }
        .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 38)
    }
}

struct DetailLine: View {
    @Environment(\.dynamicTypeSize) private var size
    let label: String
    let value: String
    var tint = Theme.ink
    var body: some View {
        let layout = size.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4)) :
            AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 12))
        layout {
            Text(label).foregroundStyle(Theme.ink2)
            if !size.isAccessibilitySize { Spacer(minLength: 0) }
            Text(value).fontWeight(.semibold).monospacedDigit().foregroundStyle(tint)
                .fixedSize(horizontal: false, vertical: true).layoutPriority(1)
        }.frame(maxWidth: .infinity, alignment: .leading).accessibilityElement(children: .combine)
    }
}

/// A finger tracks closing cash. The readout sits outside the plot so it cannot cover a step.
struct RunwayChart: View {
    @Environment(\.privacyMasked) private var masked
    @Environment(\.dynamicTypeSize) private var typeSize
    let points: [CashFlowDayPoint]
    let tint: Color
    let payday: String?
    var forecast = false
    var overlayPurchase = false
    var purchaseDate: String?
    @State private var cursor: Int?

    private var selected: CashFlowDayPoint? {
        guard let cursor else { return nil }
        return points.min { abs($0.dayIndex - cursor) < abs($1.dayIndex - cursor) }
    }

    private var domain: ClosedRange<Int> {
        let values = points.flatMap { [$0.baselineBalance, $0.scenarioBalance] }
        let low = min(0, values.min() ?? 0)
        let high = max(0, values.max() ?? 0)
        let pad = max(1, (high - low) / 8)
        return (low - pad / 3)...(high + pad)
    }

    var body: some View {
        if !masked, let first = points.first, let last = points.last {
            VStack(alignment: .leading, spacing: 8) {
                plot(first: first, last: last)
                    .frame(height: typeSize.isAccessibilitySize ? 254 : (forecast ? 210 : 164))
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Estimated cash trajectory")
                    .accessibilityValue(speech(for: selected ?? first))
                    .accessibilityAdjustableAction { direction in
                        let i = points.firstIndex { $0.date == selected?.date } ?? 0
                        let step = direction == .increment ? 1 : -1
                        cursor = points[min(points.count - 1, max(0, i + step))].dayIndex
                    }
                if let point = selected {
                    readout(point)
                } else {
                    HStack {
                        Text(first.dayIndex < 0 ? DayText.format(first.date, template: "MMMd") : "Today")
                        Spacer()
                        if !typeSize.isAccessibilitySize {
                            Label("Slide to explore", systemImage: "hand.draw").font(.caption2)
                        }
                        Spacer()
                        Text(DayText.format(last.date, template: "MMMd"))
                    }.font(.caption.weight(.medium)).foregroundStyle(Theme.muted)
                }
            }
            .sensoryFeedback(.selection, trigger: selected?.date)
        }
    }

    private func plot(first: CashFlowDayPoint, last: CashFlowDayPoint) -> some View {
        let range = domain
        let focus = selected ?? points.first { $0.dayIndex == 0 }
        let pay = points.first { $0.date == payday }
        return Chart {
            if range.lowerBound < 0 && points.contains(where: { min($0.baselineBalance, $0.scenarioBalance) < 0 }) {
                RectangleMark(xStart: .value("First", first.dayIndex), xEnd: .value("Last", last.dayIndex),
                              yStart: .value("Low", range.lowerBound), yEnd: .value("Zero", 0))
                    .foregroundStyle(Theme.bad.opacity(0.12))
            }
            RuleMark(y: .value("Zero", 0)).foregroundStyle(Theme.muted.opacity(0.65))
                .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 4]))
            ForEach(points) { p in
                AreaMark(x: .value("Day", p.dayIndex), yStart: .value("Zero", 0), yEnd: .value("Balance", p.baselineBalance))
                    .interpolationMethod(.stepEnd)
                    .foregroundStyle(LinearGradient(colors: [tint.opacity(0.30), tint.opacity(0.025)],
                                                    startPoint: .top, endPoint: .bottom))
                LineMark(x: .value("Day", p.dayIndex), y: .value("Balance", p.baselineBalance),
                         series: .value("Path", "Scheduled"))
                    .interpolationMethod(.stepEnd).foregroundStyle(tint)
                    .lineStyle(StrokeStyle(lineWidth: 2.8, lineCap: .round, lineJoin: .round))
                if overlayPurchase {
                    LineMark(x: .value("Day", p.dayIndex), y: .value("After purchase", p.scenarioBalance),
                             series: .value("Path", "What if"))
                        .interpolationMethod(.stepEnd).foregroundStyle(Theme.ink)
                        .lineStyle(StrokeStyle(lineWidth: 2.1, lineCap: .round, dash: [5, 5]))
                }
                if !forecast && (p.dayIndex < 0 || !p.events.isEmpty) {
                    PointMark(x: .value("Day", p.dayIndex), y: .value("Balance", p.baselineBalance))
                        .symbolSize(30).foregroundStyle(tint)
                }
            }
            if let pay {
                RuleMark(x: .value("Payday", pay.dayIndex))
                    .foregroundStyle(Theme.muted.opacity(0.45))
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
                    .annotation(position: .top, overflowResolution: .init(x: .fit(to: .chart), y: .disabled)) {
                        Text("Payday").font(.system(size: typeSize.isAccessibilitySize ? 19 : 11, weight: .semibold))
                            .foregroundStyle(Theme.ink2).padding(.horizontal, 8).padding(.vertical, 3)
                            .background(Theme.track, in: Capsule())
                    }
            }
            if let focus {
                RuleMark(x: .value("Selected", focus.dayIndex)).foregroundStyle(Theme.ink.opacity(0.45))
                PointMark(x: .value("Day", focus.dayIndex),
                          y: .value("Cash", overlayPurchase ? focus.scenarioBalance : focus.baselineBalance))
                    .symbol { Circle().fill(tint).frame(width: 11, height: 11)
                        .overlay(Circle().stroke(Theme.page, lineWidth: 2))
                        .background(Circle().fill(tint.opacity(0.18)).padding(-5)) }
            }
        }
        .chartYScale(domain: range)
        .chartXAxis(.hidden)
        .chartYAxis {
            AxisMarks(position: .trailing, values: .automatic(desiredCount: typeSize.isAccessibilitySize ? 3 : 4)) { tick in
                AxisGridLine().foregroundStyle(Theme.grid.opacity(0.38))
                if let value = tick.as(Int.self) {
                    AxisValueLabel {
                        Text(FinanceFormat.compactYen(value))
                            .font(.system(size: typeSize.isAccessibilitySize ? 18 : 11, weight: .medium))
                            .foregroundStyle(Theme.muted)
                    }
                }
            }
        }
        .chartXSelection(value: $cursor)
        .chartLegend(.hidden)
        .padding(.top, typeSize.isAccessibilitySize ? 54 : 32)
    }

    private func speech(for p: CashFlowDayPoint) -> String {
        let balance = overlayPurchase ? p.scenarioBalance : p.baselineBalance
        return ([DayText.long(p.date), FinanceFormat.yenAccessibility(balance)] +
                p.events.map { $0.title + " " + FinanceFormat.paymentAccessibility($0.amount) }).joined(separator: ", ")
    }

    private func readout(_ p: CashFlowDayPoint) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            DetailLine(label: DayText.short(p.date) + (p.dayIndex < 0 ? " · Statement" : " · Est."),
                       value: Money.yen(overlayPurchase ? p.scenarioBalance : p.baselineBalance))
            if overlayPurchase { DetailLine(label: "Baseline", value: Money.yen(p.baselineBalance)) }
            if p.date == purchaseDate { Text("Includes the test purchase").foregroundStyle(Theme.ink2) }
            ForEach(p.events) { e in
                DetailLine(label: e.title + (e.isEstimate ? " · Est." : ""), value: Money.payment(e.amount))
            }
        }.font(.footnote)
    }
}

/// Fine concentric lines make the wallet and review surfaces feel related.
struct WalletPaper: View {
    var color = Color(red: 0.09, green: 0.14, blue: 0.26)
    var large = false

    var body: some View {
        LinearGradient(colors: [color, color.opacity(0.92)], startPoint: .leading, endPoint: .trailing)
            .overlay {
                Canvas { context, size in
                    for index in 0...25 {
                        let radius = CGFloat(20 + 5 * index) * (large ? 1.45 : 0.76)
                        let origin = CGPoint(x: size.width - radius * 0.86, y: -radius * 1.22)
                        let shape = CGRect(origin: origin, size: CGSize(width: radius * 2, height: radius * 2))
                        let opacity = max(0, 0.19 - Double(index) * 0.007)
                        context.stroke(Path(ellipseIn: shape), with: .color(.white.opacity(opacity)), lineWidth: 0.85)
                    }
                }.accessibilityHidden(true)
            }.accessibilityHidden(true)
    }
}
