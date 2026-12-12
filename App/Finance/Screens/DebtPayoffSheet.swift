import FinanceCore
import SwiftUI

struct DebtPayoffSheet: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var session: AppSession
    @EnvironmentObject private var model: AppModel
    @Environment(\.dynamicTypeSize) private var type
    @State private var loans: [PayoffLoan] = []
    @State private var extra = 10000.0
    @State private var windfall = false
    @State private var order = PayoffOrder.avalanche
    @State private var chosen = ""
    @State private var detail: DebtEntry?

    private var debts: [DebtEntry] { session.resolvedData(from: model)?.effectiveDebts ?? [] }
    private var baseline: PayoffPlan { PayoffPlan.simulate(loans, order: order, first: chosen) }
    private var proposal: PayoffPlan {
        PayoffPlan.simulate(loans, order: order, extra: windfall ? 0 : Int(extra),
                            windfall: windfall ? Int(extra) : 0, first: chosen)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 23) {
                    if !session.privacyMasked && !loans.isEmpty {
                        let current = baseline
                        let plan = proposal
                        header
                        simulator(current, plan: plan)
                        ForEach(loans.indices, id: \.self) { i in
                            if loans.indices.contains(i) { loan(i, plan: plan) }
                        }
                        Text("Estimates use fixed monthly payments and rates, with no new borrowing. Released payments roll to the next balance. Check the assumptions for each account.")
                            .foregroundStyle(Theme.muted).font(.footnote)
                    } else if !session.privacyMasked {
                        ContentUnavailableView("No debt balances", systemImage: "creditcard")
                    }
                }.verticalScrollPage()
            }
            .scrollDismissesKeyboard(.interactively).background(Theme.page)
            .navigationTitle("Debt & credit").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .onChange(of: debts, initial: true) { _, latest in
                loans = latest.map(PayoffLoan.init(debt:))
                chosen = loans.first?.id ?? ""
            }
            .sheet(isPresented: Binding(get: { detail != nil }, set: { if !$0 { detail = nil } })) {
                if let detail, !session.privacyMasked { DebtDetailSheet(debt: detail) }
            }
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            Kicker("Outstanding · Estimate")
            Figure(amount: loans.reduce(0) { $0 + $1.balance }, size: 49)
            DetailLine(label: "Interest this month · Est.", value: Money.yen(loans.reduce(0) { $0 + $1.interest }),
                       tint: Theme.warnText).font(.subheadline)
        }
    }

    private func simulator(_ base: PayoffPlan, plan: PayoffPlan) -> some View {
        VStack(alignment: .leading, spacing: 15) {
            Text("Payoff lab").font(.title2.bold())
            Picker("Amount type", selection: $windfall) {
                Text("Monthly extra").tag(false)
                Text("Windfall").tag(true)
            }.pickerStyle(.segmented)
            DetailLine(label: windfall ? "Pay now" : "Add each month", value: Money.yen(Int(extra)), tint: Theme.accent)
                .contentTransition(.numericText())
            Slider(value: $extra, in: 0...100000, step: 1000)
                .accessibilityLabel("Extra payment in yen").accessibilityValue(Money.yen(Int(extra)))
            Picker("Order", selection: $order) {
                ForEach(PayoffOrder.allCases, id: \.self) { strategy in Text(strategy.rawValue).tag(strategy) }
            }.pickerStyle(.menu)
            if order == .custom {
                Picker("Pay first", selection: $chosen) {
                    ForEach(loans) { debt in Text(debt.id).tag(debt.id) }
                }
            } else {
                Text(order == .avalanche ? "Highest interest rate first" : "Smallest balance first")
                    .foregroundStyle(Theme.muted).font(.footnote)
            }
            Divider()
            if let months = plan.months, let interest = plan.interest {
                if let normal = base.months, let cost = base.interest {
                    let gain = normal - months
                    Text(gain >= 0 ? "\(gain) months sooner" : "\(abs(gain)) more months")
                        .font(.title.bold()).monospacedDigit().contentTransition(.numericText())
                    DetailLine(label: cost >= interest ? "Estimated interest saved" : "Additional interest",
                               value: Money.yen(abs(cost - interest)), tint: cost >= interest ? Theme.good : Theme.bad)
                        .contentTransition(.numericText())
                    payoffLine("Current", months: normal, maximum: max(1, normal, months), color: Theme.muted)
                    payoffLine("What if", months: months, maximum: max(1, normal, months), color: Theme.accent)
                } else {
                    Text("Current payments do not clear the balance within 50 years.")
                    DetailLine(label: "Estimated payoff", value: "\(months) months")
                }
            } else {
                Text("Check the rates and payments below. No payoff within 50 years at this pace.")
                    .foregroundStyle(Theme.warnText)
            }
        }
        .padding(18).background(Theme.surface, in: RoundedRectangle(cornerRadius: 24))
        .animation(.snappy(duration: 0.2), value: plan.months)
        .sensoryFeedback(.selection, trigger: plan.months)
    }

    private func payoffLine(_ name: String, months: Int, maximum: Int, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            DetailLine(label: name, value: "\(months) months").font(.subheadline)
            ProgressView(value: Double(months), total: Double(maximum)).tint(color).accessibilityHidden(true)
        }
    }

    private func loan(_ index: Int, plan: PayoffPlan) -> some View {
        let value = loans[index]
        return VStack(alignment: .leading, spacing: 12) {
            Button { detail = debts.first { $0.name == value.id } } label: {
                DetailLine(label: value.id, value: Money.yen(value.balance), tint: Theme.accent)
            }
            if let limit = debts.first(where: { $0.name == value.id })?.limit, limit > 0 {
                let utilization = Double(value.balance) / Double(limit)
                ProgressView(value: min(1, utilization)).tint(utilization >= 0.9 ? Theme.bad : utilization > 0.6 ? Theme.warn : Theme.accent)
                    .accessibilityLabel("Credit used")
                Text("\(Int(utilization * 100))% of \(Money.yen(limit)) used").font(.footnote).foregroundStyle(Theme.muted)
            }
            if plan.firstPayment.indices.contains(index) {
                DetailLine(label: "First month · Est.", value: Money.yen(plan.firstPayment[index]))
            }
            DisclosureGroup("Payment and rate") {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Monthly payment in yen").font(.subheadline)
                    TextField("Payment", value: $loans[index].payment, format: .number)
                        .keyboardType(.numberPad).textFieldStyle(.roundedBorder)
                    let rate = Binding<Double>(get: { Double(loans[index].rateBPS) / 100 },
                                               set: { loans[index].rateBPS = Int((min(100, max(0, $0)) * 100).rounded()) })
                    Text("Annual interest rate (%)").font(.subheadline)
                    TextField("Rate", value: rate, format: .number)
                        .keyboardType(.decimalPad).textFieldStyle(.roundedBorder)
                    Text("Simulation only. Missing payment or rate defaults to zero.").font(.caption).foregroundStyle(Theme.muted)
                }.padding(.vertical, 10)
            }
            Divider()
        }
    }
}
