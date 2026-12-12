import FinanceCore
import SwiftUI

struct Today: View {
    @EnvironmentObject private var session: AppSession
    @Environment(\.dynamicTypeSize) private var size
    let data: FinanceData
    let cash: LiveCashSummary
    let pay: PaydayView
    let runway: CycleRunway
    let inspect: (TimelineEntry) -> Void
    let cashDetails: () -> Void

    private var tint: Color { runway.mood.color }
    private var stacked: Bool { size.isAccessibilitySize }
    private var open: [TimelineEntry] { runway.bills }
    private var horizon: String {
        if pay.daysToPayday < 0 { return "Payday pending" }
        if pay.daysToPayday == 0 { return "Payday today" }
        return "\(pay.daysToPayday) " + (pay.daysToPayday == 1 ? "day" : "days") + " to payday"
    }
    private var health: String {
        if open.contains(where: { $0.date < session.today }) { return "Past due" }
        if cash.cashLeftUntilPayday < 0 { return "Cash gap" }
        if let target = runway.target, runway.spent > target { return "Over budget" }
        if cash.needsReview { return "Check balance" }
        return runway.mood == .tight ? "Low cushion" : "On track"
    }
    private var responsive: AnyLayout {
        stacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6)) :
            AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 8))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 21) {
            VStack(alignment: .leading, spacing: 5) {
                responsive {
                    Kicker("Available until payday")
                    if !stacked { Spacer() }
                    Text("Estimate").font(.caption.weight(.medium)).foregroundStyle(Theme.muted)
                }
                Button(action: cashDetails) {
                    Figure(amount: cash.cashLeftUntilPayday, size: 64, tint: cash.cashLeftUntilPayday < 0 ? Theme.bad : Theme.ink)
                }.buttonStyle(.plain).accessibilityHint("Shows the cash calculation")
                responsive {
                    HStack(spacing: 6) {
                        Circle().fill(tint).frame(width: 8, height: 8)
                        Text(health).foregroundStyle(tint).fontWeight(.semibold)
                    }
                    if !stacked { Spacer() }
                    Text(horizon).foregroundStyle(Theme.ink2)
                }.font(.subheadline)
                RunwayChart(points: runway.points, tint: tint, payday: runway.payday)
                    .padding(.top, 7)
                Divider().padding(.vertical, 7)
                Button(action: cashDetails) {
                    responsive {
                        Text("Cash \(Money.yen(cash.estimatedBankCash))")
                        if !stacked { Spacer() }
                        Text("Bills left \(Money.yen(cash.remainingBillsSum))")
                        Image(systemName: "chevron.right").font(.caption2.bold()).accessibilityHidden(true)
                    }.font(.subheadline.weight(.medium)).monospacedDigit().foregroundStyle(Theme.ink2)
                        .frame(maxWidth: .infinity, minHeight: 32, alignment: .leading).contentShape(Rectangle())
                }.buttonStyle(.plain)
                if cash.remainingInflowsSum != 0 {
                    DetailLine(label: "Expected before payday", value: Money.signed(cash.remainingInflowsSum)).font(.footnote)
                }
            }
            WalletStrip(data: data, cash: cash)
            if !data.reviewQueue.isEmpty { review }
            if !open.isEmpty { nextBills }
            pace
            Button { session.activeSheet = .debtPayoff } label: {
                HStack {
                    Label("Debt & credit", systemImage: "creditcard")
                    Spacer()
                    Image(systemName: "chevron.right").font(.caption.weight(.bold))
                }.font(.headline).frame(minHeight: 44)
            }
        }
    }

    private var review: some View {
        Button { session.activeSheet = .reviewInbox } label: {
            HStack(spacing: 14) {
                Image(systemName: "rectangle.stack.fill").font(.title2)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Review \(data.reviewQueue.count)").font(.headline)
                    Text("Sort payments and alerts").font(.subheadline).foregroundStyle(.white.opacity(0.86))
                }
                Spacer(minLength: 0)
                Image(systemName: "arrow.up.right").font(.headline)
            }.padding(18).foregroundStyle(.white)
                .background(LinearGradient(colors: [Color(red: 0.21, green: 0.27, blue: 0.76),
                                                     Color(red: 0.29, green: 0.35, blue: 0.86)],
                                           startPoint: .leading, endPoint: .trailing),
                            in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        }.buttonStyle(.plain)
    }

    private var nextBills: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Next up").font(.title2.bold())
            ForEach(NumberedRow.make(from: Array(open.prefix(3)))) { row in
                let bill = row.value
                let late = bill.date < session.today
                VStack(alignment: .leading, spacing: 8) {
                    Button { inspect(bill) } label: {
                        VStack(alignment: .leading, spacing: 5) {
                            Kicker((late ? "Overdue · " : "") + DayText.short(bill.date), color: late ? Theme.bad : Theme.muted)
                            DetailLine(label: bill.item, value: (bill.estimate == true ? "Est. " : "") + Money.yen(bill.amount))
                        }.contentShape(Rectangle())
                    }.buttonStyle(.plain)
                    responsive {
                        Button("Mark paid") { session.activeSheet = .cashEntry(.payment(bill)) }
                            .buttonStyle(.glass)
                        Button("Remind", systemImage: "bell") {
                            let day = max(session.today, JST.addingDays(-1, to: bill.date) ?? bill.date)
                            session.activeSheet = .addReminder(defaultTitle: bill.item, defaultDate: day,
                                                               defaultNote: "Due " + DayText.long(bill.date))
                        }.buttonStyle(.glass)
                    }.font(.subheadline.weight(.medium))
                }.padding(.vertical, 9)
                Divider()
            }
        }
    }

    @ViewBuilder private var pace: some View {
        if let target = runway.target {
            let over = runway.spent > target
            let ratio = target > 0 ? Double(max(0, runway.spent)) / Double(target) : 0
            VStack(alignment: .leading, spacing: 10) {
                Text("Cycle pace").font(.title2.bold())
                DetailLine(label: "Everyday & subscriptions", value: Money.yen(runway.spent))
                if target > 0 {
                    ProgressView(value: min(1, ratio)).tint(tint)
                        .accessibilityLabel("Cycle budget used")
                    DetailLine(label: "Cycle budget", value: Money.yen(target))
                }
                Text(Money.yen(abs(target - runway.spent)) + (over ? " over budget" : " left in this cycle"))
                    .font(.subheadline.weight(.semibold)).foregroundStyle(tint)
            }
        }
    }
}

struct WalletStrip: View {
    @EnvironmentObject private var session: AppSession
    @Environment(\.dynamicTypeSize) private var size
    let data: FinanceData
    let cash: LiveCashSummary
    private var stacked: Bool { size.isAccessibilitySize }

    var body: some View {
        if stacked {
            VStack(spacing: 12) { tiles }
        } else {
            ScrollView(.horizontal) {
                HStack(spacing: 10) { tiles }.scrollTargetLayout()
            }.scrollIndicators(.hidden).scrollTargetBehavior(.viewAligned)
                .contentMargins(.horizontal, Theme.screenPadding, for: .scrollContent)
                .padding(.horizontal, -Theme.screenPadding)
        }
    }

    @ViewBuilder private var tiles: some View {
        ForEach(Array(cash.accounts.enumerated()), id: \.element.id) { index, account in
            let date = max(account.balanceCheck?.day ?? account.asOf, account.asOf)
            let fresh = date == session.today
            Button { session.activeSheet = .account(account.source) } label: {
                tile(account.label, amount: account.estimatedBalance,
                     line: fresh ? "Updated today" : "As of " + DayText.format(date, template: "MMMd"),
                     color: index.isMultiple(of: 2) ? Color(red: 0.09, green: 0.14, blue: 0.26) :
                        Color(red: 0.20, green: 0.23, blue: 0.41), fresh: fresh, credit: false)
            }.buttonStyle(.plain)
        }
        ForEach(data.bundle.creditRooms ?? [], id: \.label) { room in
            let amount = cash.creditSources.first { $0.item == room.label }?.amount ?? 0
            Button { session.activeSheet = .debtPayoff } label: {
                tile(room.label, amount: amount, line: "Credit room", color: Color(red: 0.23, green: 0.19, blue: 0.32),
                     fresh: false, credit: true)
            }.buttonStyle(.plain)
        }
    }

    private func tile(_ name: String, amount: Int, line: String, color: Color, fresh: Bool, credit: Bool) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Image(systemName: credit ? "creditcard" : "building.columns.fill").font(.caption2)
                Text(name).font(.footnote.weight(.semibold)).fixedSize(horizontal: false, vertical: true)
            }
            Figure(amount: amount, size: 24, tint: .white)
            HStack(spacing: 4) {
                if !credit {
                    Circle().fill(fresh ? Color.mint : Color.orange).frame(width: 5, height: 5)
                }
                Text("Est. · " + line).font(.caption2.weight(.medium))
            }.foregroundStyle(.white.opacity(0.86))
        }
        .frame(maxWidth: .infinity, alignment: .leading).padding(15)
        .frame(width: stacked ? nil : 163, alignment: .leading)
        .foregroundStyle(.white)
        .background {
            ZStack {
                color
                Canvas { context, rect in
                    for i in 0...16 {
                        let radius = CGFloat(22 + 5 * i)
                        let shape = CGRect(x: rect.width - radius, y: -radius * 1.23, width: radius * 2, height: radius * 2)
                        context.stroke(Path(ellipseIn: shape), with: .color(.white.opacity(0.10)), lineWidth: 0.7)
                    }
                }.accessibilityHidden(true)
            }
        }.clipShape(RoundedRectangle(cornerRadius: 19, style: .continuous))
            .accessibilityElement(children: .combine)
    }
}
