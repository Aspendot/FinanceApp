import FinanceCore
import AppIntents
import SwiftUI
import UIKit
import WidgetKit

struct SnapshotEntry: WidgetKit.TimelineEntry {
    let date: Date
    let snapshot: WidgetSnapshot
    let hasGroup: Bool
}

struct SnapshotProvider: TimelineProvider {
    func placeholder(in context: Context) -> SnapshotEntry {
        SnapshotEntry(date: Date(), snapshot: .placeholder, hasGroup: true)
    }

    func getSnapshot(in context: Context, completion: @escaping (SnapshotEntry) -> Void) {
        completion(context.isPreview ? placeholder(in: context) : current())
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<SnapshotEntry>) -> Void) {
        let now = Date()
        let base = SharedStore.read() ?? .placeholder
        let hasGroup = SharedStore.groupID != nil
        var entries = [SnapshotEntry(date: now, snapshot: Self.adjustedSnapshot(base, on: now), hasGroup: hasGroup)]

        // Schedule an automatic JST midnight rollover entry so `daysToPayday` advances overnight without opening the app.
        let jst = TimeZone(secondsFromGMT: 9 * 3600)!
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = jst
        if let tomorrowStart = cal.nextDate(
            after: now,
            matching: DateComponents(hour: 0, minute: 0, second: 5),
            matchingPolicy: .nextTime
        ) {
            entries.append(SnapshotEntry(
                date: tomorrowStart,
                snapshot: Self.adjustedSnapshot(base, on: tomorrowStart),
                hasGroup: hasGroup
            ))
        }
        let nextRefresh = min(
            now.addingTimeInterval(30 * 60),
            entries.count > 1 ? entries[1].date.addingTimeInterval(60) : now.addingTimeInterval(30 * 60)
        )
        completion(Timeline(entries: entries, policy: .after(nextRefresh)))
    }

    private func current() -> SnapshotEntry {
        let now = Date()
        let snap = Self.adjustedSnapshot(SharedStore.read() ?? .placeholder, on: now)
        return SnapshotEntry(date: now, snapshot: snap, hasGroup: SharedStore.groupID != nil)
    }

    /// Applies live Privacy Mode masking, recomputes `daysToPayday` from `paydayDate` in JST so countdowns
    /// never freeze overnight, and blanks expired figures once the target payday has passed.
    private static func adjustedSnapshot(_ raw: WidgetSnapshot, on date: Date) -> WidgetSnapshot {
        var copy = raw.protected(masked: SharedStore.privacyMasked)
        guard let paydayDate = copy.paydayDate,
              let targetDay = JST.dayNumber(paydayDate)
        else { return copy }
        let jst = TimeZone(secondsFromGMT: 9 * 3600)!
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = jst
        let c = cal.dateComponents([.year, .month, .day], from: date)
        guard let y = c.year, let m = c.month, let d = c.day,
              let todayNum = JST.dayNumber(String(format: "%04d-%02d-%02d", y, m, d))
        else { return copy }
        if todayNum > targetDay {
            copy.title = "Payday passed"
            copy.value = "–"
            copy.compactValue = "–"
            copy.detail = "Open Finance to refresh"
            copy.daysToPayday = nil
            copy.cycleProgress = nil
            copy.runway = nil
            copy.mood = nil
            copy.billsSum = nil
            copy.leftSum = nil
            copy.borrowedSum = nil
            copy.upcomingBills = []
            return copy
        }
        let remaining = max(0, targetDay - todayNum)
        copy.daysToPayday = remaining
        if copy.title.hasPrefix("Until payday") {
            let word = remaining == 1 ? "day" : "days"
            copy.title = "Until payday · \(remaining) \(word)"
        }
        return copy
    }

}

struct FinanceWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: SnapshotEntry
    private var snapshot: WidgetSnapshot { entry.snapshot.protected(masked: SharedStore.privacyMasked) }
    private var hidden: Bool { snapshot.isPrivacyMasked == true }
    private var tint: Color {
        switch snapshot.mood {
        case .healthy: return .mint
        case .tight: return .orange
        case .shortfall: return Color(red: 1, green: 0.47, blue: 0.54)
        case nil: return .white
        }
    }
    private var countdown: String {
        guard let bill = snapshot.upcomingBills?.first, let day = JST.dayNumber(bill.date),
              let today = JST.dayNumber(JST.day(entry.date)) else { return "No bills scheduled" }
        let n = day - today
        if n < 0 { return "Bill overdue" }
        if n == 0 { return "Bill due today" }
        return n == 1 ? "Bill tomorrow" : "Bill in \(n) days"
    }
    private var title: String {
        guard let days = snapshot.daysToPayday else { return snapshot.title }
        return days == 0 ? "Payday today" : "Payday in \(days)d"
    }

    var body: some View {
        Group {
            switch family {
            case .accessoryInline:
                Text(hidden ? "Finance · Private" : "Est. \(snapshot.value) · \(countdown)")
            case .accessoryCircular:
                VStack(spacing: 1) {
                    Image(systemName: hidden ? "eye.slash" : "waveform.path.ecg")
                    if !hidden {
                        Text(snapshot.compactValue ?? snapshot.value).font(.caption.bold()).minimumScaleFactor(0.5).lineLimit(1)
                        Text("Est.").font(.caption2)
                    }
                }
            case .accessoryRectangular:
                if hidden { Label("Privacy Mode", systemImage: "eye.slash") }
                else {
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Available · Est.").font(.caption2)
                        Text(snapshot.value).font(.headline.bold()).monospacedDigit().lineLimit(1).minimumScaleFactor(0.55)
                        Text(countdown).font(.caption2)
                    }
                }
            default:
                if hidden {
                    VStack(alignment: .leading, spacing: 8) {
                        Image(systemName: "eye.slash").font(.title2)
                        Text("Privacy Mode").font(.headline)
                    }.foregroundStyle(.white)
                } else if !entry.hasGroup || snapshot.leftSum == nil {
                    VStack(alignment: .leading) {
                        Text("Finance").font(.headline)
                        Text(entry.hasGroup ? snapshot.detail : "Open Finance to connect").font(.caption)
                    }.foregroundStyle(.white)
                } else {
                    HStack(spacing: 16) {
                        cash
                        if family == .systemMedium { actions }
                    }.foregroundStyle(.white)
                }
            }
        }
        .widgetURL(URL(string: "financeapp://forecast"))
        .containerBackground(for: .widget) {
            if family == .systemSmall || family == .systemMedium {
                LinearGradient(colors: [Color(red: 0.10, green: 0.14, blue: 0.26), Color(red: 0.04, green: 0.05, blue: 0.09)],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
            } else { Color.clear }
        }
    }

    private var cash: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("AVAILABLE · EST.").font(.system(size: 10, weight: .bold)).tracking(0.8).foregroundStyle(.white.opacity(0.75))
            Text(snapshot.value).font(.system(size: 30, weight: .bold, design: .rounded))
                .lineLimit(1).minimumScaleFactor(0.44).monospacedDigit()
            if let samples = snapshot.runway, samples.count > 1 {
                Canvas { context, size in
                    let low = samples.min() ?? 0
                    let span = Double(max(1, (samples.max() ?? 0) - low))
                    var path = Path()
                    for (i, value) in samples.enumerated() {
                        let x = CGFloat(i) * size.width / CGFloat(samples.count - 1)
                        let y = size.height * (1 - CGFloat(Double(value - low) / span))
                        if i == 0 { path.move(to: CGPoint(x: x, y: y)) }
                        else {
                            path.addLine(to: CGPoint(x: x, y: path.currentPoint?.y ?? y))
                            path.addLine(to: CGPoint(x: x, y: y))
                        }
                    }
                    context.stroke(path, with: .color(tint), style: StrokeStyle(lineWidth: 2.4, lineJoin: .round))
                }.frame(minHeight: 12, maxHeight: 35).padding(.vertical, 3).accessibilityHidden(true)
            }
            Text(title).font(.caption.weight(.semibold))
            if family == .systemSmall { Text(countdown).font(.caption2).foregroundStyle(.white.opacity(0.8)) }
        }.frame(maxWidth: .infinity, alignment: .leading).lineLimit(1).minimumScaleFactor(0.7)
    }

    private var actions: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(countdown).font(.caption.weight(.medium)).foregroundStyle(.white.opacity(0.8))
            if let bill = snapshot.upcomingBills?.first {
                Text(bill.title).font(.subheadline.bold()).lineLimit(1)
                Text((bill.isEstimate ? "Est. " : "") + "¥" + bill.amount.formatted())
                    .font(.headline).monospacedDigit().lineLimit(1).minimumScaleFactor(0.5)
            }
            HStack {
                link("quick-add", "plus", "Quick add")
                link("review", "rectangle.stack.fill", "Review")
                link("check-balance", "building.columns", "Check balance")
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private func link(_ route: String, _ symbol: String, _ label: String) -> some View {
        if let url = URL(string: "financeapp://" + route) {
            Link(destination: url) {
                Image(systemName: symbol).font(.subheadline.weight(.semibold))
                    .frame(width: 32, height: 32).background(Color.white.opacity(0.14), in: Circle())
            }.accessibilityLabel(label)
        }
    }
}

struct FinanceWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "FinanceWidget", provider: SnapshotProvider()) { entry in
            FinanceWidgetView(entry: entry)
                .privacySensitive()
        }
        .configurationDisplayName("Finance")
        .description("Until payday balance and upcoming bills shared by the Finance app.")
        .supportedFamilies([
            .systemSmall,
            .systemMedium,
            .accessoryRectangular,
            .accessoryCircular,
            .accessoryInline
        ])
    }
}

/// Control Center and Lock Screen 1-tap button that opens Quick Add directly.
struct QuickAddControlWidget: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "QuickAddControlWidget") {
            ControlWidgetButton(action: OpenQuickAddIntent()) {
                Label("Add payment", systemImage: "yensign.circle.fill")
            }
        }
        .displayName("Add payment")
        .description("Log a cash or card payment in Finance.")
    }
}

/// Control Center and Lock Screen 1-tap button that opens the AI/OCR Receipt Scanner directly.
struct ScanReceiptControlWidget: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "ScanReceiptControlWidget") {
            ControlWidgetButton(action: OpenScanReceiptIntent()) {
                Label("Scan receipt", systemImage: "doc.text.viewfinder")
            }
        }
        .displayName("Scan receipt")
        .description("Scan a paper receipt, payment slip, or screenshot in Finance.")
    }
}

struct RecordTransferControlWidget: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "RecordTransferControlWidget") {
            ControlWidgetButton(action: OpenTransferIntent()) {
                Label("Record transfer", systemImage: "arrow.left.arrow.right")
            }
        }
        .displayName("Record transfer")
        .description("Record a transfer already made in your bank app.")
    }
}

@main
struct FinanceWidgetBundle: WidgetBundle {
    var body: some Widget {
        FinanceWidget()
        QuickAddControlWidget()
        ScanReceiptControlWidget()
        RecordTransferControlWidget()
    }
}
