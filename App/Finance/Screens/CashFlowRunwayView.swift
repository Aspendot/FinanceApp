import Charts
import FinanceCore
import SwiftUI

/// Interactive 90-day cash-flow runway curve with haptic scrubbing and What-If toggles.
struct CashFlowRunwayView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.privacyMasked) private var privacyMasked
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var session: AppSession

    @State private var cancelledSubIDs: Set<String> = []
    @State private var extraDebtPayment: Double = 0
    @State private var monthlyTrim: Double = 0
    var inTab = false
    @State private var amount = ""
    @State private var purchase: Date?
    @State private var credit = false
    @State private var due: Date?
    @State private var expanded = false
    @State private var startingCashOverride: Int? = nil
    @State private var editingStartingCash = false
    @State private var startingCashInput = ""
    @State private var forecastCache = ScreenModelCache<String, CashFlowSummary>()

    private var activeData: FinanceData? {
        session.resolvedData(from: model)
    }

    private var resolvedStartingOverride: Int? {
        session.isDemo ? nil : startingCashOverride
    }

    private var scenario: WhatIfScenario {
        WhatIfScenario(
            cancelledSubscriptionIDs: cancelledSubIDs,
            extraMonthlyDebtPayment: Int(extraDebtPayment.rounded()),
            monthlyDayToDaySavings: Int(monthlyTrim.rounded())
        )
    }

    private var forecastCacheKey: String {
        guard let data = activeData else { return "" }
        let subsKey = cancelledSubIDs.sorted().joined(separator: ",")
        return "\(data.id.uuidString)|\(session.today)|\(resolvedStartingOverride.map(String.init) ?? "auto")|\(subsKey)|\(Int(extraDebtPayment.rounded()))|\(Int(monthlyTrim.rounded()))"
    }

    private func resolvedForecast(for data: FinanceData) -> CashFlowSummary {
        forecastCache.get(for: forecastCacheKey) {
            CashFlowForecast.project(
                today: session.today,
                days: 90,
                payday: data.payday,
                paydayBreakdown: data.paydayBreakdown,
                timeline: data.timeline.filter { $0.amount >= 0 || $0.estimate != true || $0.payday == true },
                allItems: data.allItems,
                subscriptionSummary: data.subscriptionSummary,
                config: data.bundle.layerConfig,
                layers: data.bundle.layers,
                scenario: scenario,
                startingCashOverride: resolvedStartingOverride,
                liveCash: data.liveCash
            )
        }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    if privacyMasked {
                        PrivateCanvas()
                    } else if let data = activeData {
                        let base = resolvedForecast(for: data)
                        let day = max(session.today, purchase.map(JST.day) ?? session.today)
                        let debit = credit ? due.map(JST.day) : day
                        let price = CashInput.yen(amount) ?? 0
                        let valid = validate(price: price, day: day, debit: debit, base: base, data: data)
                        let estimate = valid ? base.purchasing(price, on: day, billedOn: debit) : base
                        report(estimate, data: data, active: valid, debit: debit)
                        purchaseEditor(base, day: day, price: price, valid: valid, data: data)
                        adjustments(data)
                        schedule(estimate)
                    } else { NoDataView() }
                }.verticalScrollPage()
            }
            .background(Theme.page).scrollDismissesKeyboard(.interactively)
            .navigationTitle("Forecast").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    if !privacyMasked && (!scenario.isBaseline || !amount.isEmpty || startingCashOverride != nil || credit) {
                        Button("Reset") {
                            cancelledSubIDs.removeAll()
                            extraDebtPayment = 0
                            monthlyTrim = 0
                            amount = ""
                            purchase = nil
                            due = nil
                            credit = false
                            startingCashInput = ""
                            startingCashOverride = nil
                        }
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    if inTab {
                        Button(privacyMasked ? "Show amounts" : "Hide amounts", systemImage: privacyMasked ? "eye.slash" : "eye") {
                            session.privacyMasked.toggle()
                        }.labelStyle(.iconOnly)
                    } else { Button("Done") { dismiss() } }
                }
            }
            .onAppear {
                if session.isDemo && ProcessInfo.processInfo.arguments.contains("what-if") && !privacyMasked {
                    amount = "120000"
                    purchase = JST.addingDays(3, to: session.today).flatMap(DayText.date)
                }
            }
        }
    }

    private func validate(price: Int, day: String, debit: String?, base: CashFlowSummary, data: FinanceData) -> Bool {
        guard price > 0, let debit, day <= debit, debit <= base.endDate else { return false }
        guard credit else { return true }
        return price <= cardRoom(data)
    }

    private func cardRoom(_ data: FinanceData) -> Int {
        let labels = Set((data.bundle.creditRooms ?? []).map(\.label))
        return data.liveCash?.creditSources.filter { labels.contains($0.item) }.map(\.amount).max() ?? 0
    }

    private func report(_ forecast: CashFlowSummary, data: FinanceData, active: Bool, debit: String?) -> some View {
        let comparing = active || !scenario.isBaseline
        let low = forecast.scenarioLowest
        let mood = RunwayMood.resolve(available: low?.scenarioBalance ?? 0, days: 0, spent: 0, target: nil, overdue: false)
        return VStack(alignment: .leading, spacing: 8) {
            Kicker(comparing ? "90-day low · What if" : "90-day low · Estimate")
            Figure(amount: low?.scenarioBalance ?? 0, size: 49, tint: mood.color)
            if let first = forecast.firstShortfall {
                Text("First estimated shortfall on " + DayText.short(first))
                    .font(.subheadline.weight(.medium)).foregroundStyle(Theme.bad)
            } else if let low {
                Text("Estimated low on " + DayText.short(low.date)).font(.subheadline).foregroundStyle(Theme.ink2)
            }
            RunwayChart(points: forecast.points, tint: Theme.accent, payday: data.payday?.next.date,
                         forecast: true, overlayPurchase: comparing, purchaseDate: active ? debit : nil)
            if comparing {
                HStack {
                    Label("Baseline", systemImage: "minus").foregroundStyle(Theme.accent)
                    Label("What if", systemImage: "ellipsis").foregroundStyle(Theme.ink)
                }.font(.caption.bold())
                DetailLine(label: "Change at 90 days", value: Money.signed(forecast.scenarioDelta)).font(.subheadline)
            }
        }
    }

    private func purchaseEditor(_ base: CashFlowSummary, day: String, price: Int, valid: Bool, data: FinanceData) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Can I afford this?").font(.title2.bold())
            HStack {
                Text("¥").foregroundStyle(Theme.muted)
                TextField("Purchase amount", text: $amount).keyboardType(.numberPad).monospacedDigit()
                    .accessibilityLabel("Test purchase in yen")
            }.font(.title3.weight(.semibold)).padding(15)
                .background(Theme.surface, in: RoundedRectangle(cornerRadius: 16))
            Picker("Payment method", selection: $credit) {
                Text("Cash").tag(false)
                Text("Credit").tag(true)
            }.pickerStyle(.segmented)
            if let start = DayText.date(base.startDate), let end = DayText.date(base.endDate),
               let buy = DayText.date(day), buy <= end {
                DatePicker("Purchase", selection: Binding(get: { buy }, set: { purchase = $0; due = nil }),
                           in: start...end, displayedComponents: .date)
                if credit {
                    DetailLine(label: "Largest card room · Est.", value: Money.yen(cardRoom(data)))
                    if due != nil {
                        DatePicker("Bill payment", selection: Binding(get: { due ?? buy }, set: { due = $0 }),
                                   in: buy...end, displayedComponents: .date)
                    } else {
                        Button("Choose when you pay the card") { due = buy }
                            .buttonStyle(.glass)
                    }
                    Text("Assumes one full payment, with no new fees.").font(.footnote).foregroundStyle(Theme.muted)
                }
            }
            if !amount.isEmpty && !valid {
                Text(price == 0 ? "Enter a positive whole yen amount." :
                    credit && price > cardRoom(data) ? "Above the available credit estimate." : "Choose a bill date within the forecast.")
                    .foregroundStyle(Theme.warnText).font(.footnote)
            }
            Text("Simulation only. No payment is recorded.").font(.footnote).foregroundStyle(Theme.muted)
        }.environment(\.timeZone, JST.timeZone)
    }

    private func adjustments(_ data: FinanceData) -> some View {
        DisclosureGroup("Monthly adjustments", isExpanded: $expanded) {
            VStack(alignment: .leading, spacing: 15) {
                TextField("Override starting cash in yen", text: $startingCashInput).keyboardType(.numberPad)
                    .onChange(of: startingCashInput) { _, value in startingCashOverride = CashInput.yen(value) }
                DetailLine(label: "Reduce spending", value: Money.yen(Int(monthlyTrim)))
                Slider(value: $monthlyTrim, in: 0...60000, step: 1000).accessibilityLabel("Monthly spending reduction")
                DetailLine(label: "Extra debt payments", value: Money.yen(Int(extraDebtPayment)))
                Slider(value: $extraDebtPayment, in: 0...60000, step: 1000).accessibilityLabel("Extra payment")
                if !data.subscriptionSummary.running.isEmpty {
                    Kicker("Simulate cancellations")
                    ForEach(data.subscriptionSummary.running) { sub in
                        Toggle(sub.entry.name, isOn: Binding(get: { cancelledSubIDs.contains(sub.id) }, set: { off in
                            if off { cancelledSubIDs.insert(sub.id) } else { cancelledSubIDs.remove(sub.id) }
                        }))
                    }
                }
                Text("Monthly changes are spread over the forecast. Actual billing dates can differ.").font(.footnote)
            }.padding(.vertical, 12)
        }
    }

    private func schedule(_ forecast: CashFlowSummary) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Scheduled cash flow").font(.title2.bold())
            DetailLine(label: "Starting cash · Est.", value: Money.yen(forecast.startingCashEstimate))
            DetailLine(label: "Closing cash · Est.", value: Money.yen(forecast.scenarioEndBalance))
            Divider()
            ForEach(forecast.points.flatMap(\.events)) { item in
                VStack(alignment: .leading, spacing: 4) {
                    Kicker(DayText.short(item.date) + (item.isEstimate || item.isProjectedRepeat ? " · Est." : ""))
                    DetailLine(label: item.title, value: Money.payment(item.amount))
                }
            }
            Text("Based on recent spending and repeating bills and paydays. Unconfirmed extra income is excluded.")
                .font(.footnote).foregroundStyle(Theme.muted)
        }
    }
}
