import FinanceCore
import SwiftUI

enum CashEntryMode: Identifiable, Equatable {
    case balance(String?)
    case transfer(String?)
    case payment(TimelineEntry)

    var id: String {
        switch self {
        case .balance(let source): return "balance-" + (source ?? "")
        case .transfer(let source): return "transfer-" + (source ?? "")
        case .payment(let bill): return "bill-" + BillCheckoff.key(for: bill)
        }
    }

    var title: String {
        switch self {
        case .balance: return "Check balance"
        case .transfer: return "Record transfer"
        case .payment: return "Mark paid"
        }
    }

    var inputTitle: String {
        if case .balance = self { return "Balance shown by your bank now" }
        if case .payment = self { return "Amount paid" }
        return "Transfer amount"
    }

    var preferredAccount: String? {
        switch self {
        case .balance(let key), .transfer(let key): return key
        case .payment(let bill): return bill.match?.source
        }
    }
}

/// One local edit with a preview. Nothing here contacts a bank.
struct CashEntrySheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.privacyMasked) private var masked
    @Environment(\.dynamicTypeSize) private var typeSize
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var session: AppSession
    let mode: CashEntryMode
    @State private var source = ""
    @State private var input = ""
    @State private var note = ""
    @State private var incoming = false
    @State private var other = ""
    @State private var negative = false
    @State private var saving = false
    @State private var failed = false
    @FocusState private var editingAmount: Bool

    private var accounts: [LiveAccountBalance] {
        session.resolvedData(from: model)?.liveCash?.accounts ?? []
    }

    private var account: LiveAccountBalance? { accounts.first { $0.source == source } }

    private var canRecordWithoutAccount: Bool {
        if case .payment = mode { return accounts.isEmpty }
        return false
    }

    private var amount: Int? {
        guard let parsed = CashInput.yen(input) else { return nil }
        if case .balance = mode { return negative ? -parsed : parsed }
        guard parsed > 0 else { return nil }
        return incoming ? -parsed : parsed
    }

    private var paymentStillOpen: Bool {
        guard case .payment(let bill) = mode else { return true }
        let key = BillCheckoff.key(for: bill)
        return session.resolvedData(from: model)?.timeline.contains {
            BillCheckoff.key(for: $0) == key && $0.done != true
        } == true
    }

    var body: some View {
        NavigationStack {
            Form {
                if masked {
                    Text("Turn off Privacy Mode to enter an amount.")
                } else if !paymentStillOpen {
                    Text("This bill has changed. Check Coming up before recording it.")
                } else if canRecordWithoutAccount {
                    if case .payment(let bill) = mode {
                        Section {
                            Text(bill.item).font(.headline)
                            LabeledContent("Scheduled", value: DayText.long(bill.date))
                        } footer: {
                            Text("This data file has no bank balances. You can still mark the bill paid and undo it later.")
                        }
                        amountSection
                        if failed { Text("Could not save the payment.").foregroundStyle(Theme.bad) }
                    }
                } else if accounts.isEmpty {
                    Text("A bank balance is needed. Check your data connection in More.")
                } else {
                    accountSection
                    amountSection
                    if let account, let amount { preview(account, amount: amount) }
                    if session.isDemo { Text("Demo data. Changes are disabled.") }
                    if failed { Text("Could not save. Your previous data is still in place.").foregroundStyle(Theme.bad) }
                }
            }
            .scrollContentBackground(.hidden)
            .background(Theme.page)
            .navigationTitle(mode.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }.disabled(saving)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save() }
                        .disabled(masked || session.isDemo || saving || amount == nil || (account == nil && !canRecordWithoutAccount) || !paymentStillOpen)
                }
            }
            .interactiveDismissDisabled(saving)
            .onAppear { prepare() }
            .onChange(of: source) { _, value in
                if value == other { other = "" }
                if !value.isEmpty && !masked && !session.isDemo { editingAmount = true }
            }
            .onChange(of: accounts.map(\.source)) { _, _ in
                if account == nil { prepare() }
            }
        }
    }

    private var accountSection: some View {
        Section {
            if case .payment(let bill) = mode {
                Text(bill.item).font(.headline)
                LabeledContent("Scheduled", value: DayText.long(bill.date))
            }
            if accounts.count == 1, let only = accounts.first {
                LabeledContent("Account") {
                    Text(only.label).fixedSize(horizontal: false, vertical: true)
                }
            } else if typeSize.isAccessibilitySize {
                Text("Account").font(.headline).accessibilityAddTraits(.isHeader)
                ForEach(accounts) { option in
                    Button {
                        source = option.source
                    } label: {
                        HStack {
                            Text(option.label)
                                .multilineTextAlignment(.leading)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer()
                            if option.source == source {
                                Image(systemName: "checkmark").accessibilityHidden(true)
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .accessibilityAddTraits(source == option.source ? .isSelected : [])
                }
            } else {
                Picker("Account", selection: $source) {
                    Text("Choose account").tag("")
                    ForEach(accounts) { acc in Text(acc.label).tag(acc.source) }
                }
            }
            if let account {
                LabeledContent("Current estimate", value: Money.yen(account.estimatedBalance))
                    .monospacedDigit()
            }
        } footer: {
            Text("This only updates Finance. No money moves.")
        }
    }

    private var amountSection: some View {
        Section {
            if case .transfer = mode {
                if accounts.count > 1 {
                    Picker(incoming ? "From" : "To", selection: $other) {
                        Text("Outside this wallet").tag("")
                        ForEach(accounts.filter { $0.source != source }) { acc in Text(acc.label).tag(acc.source) }
                    }
                }
                Picker("Direction", selection: $incoming) {
                    Text("Sent").tag(false)
                    Text("Received").tag(true)
                }.pickerStyle(.segmented)
            }
            if case .balance = mode { BalanceScanner(input: $input, negative: $negative) }
            HStack {
                Text("¥").foregroundStyle(.secondary)
                TextField("Amount in yen", text: $input)
                    .accessibilityLabel(mode.inputTitle + " in yen")
                    .keyboardType(.numberPad)
                    .focused($editingAmount)
                    .font(.title2.weight(.semibold))
                    .monospacedDigit()
                    .privacySensitive()
            }
            if !input.isEmpty && amount == nil {
                Text("Enter whole yen within the supported range.").foregroundStyle(Theme.warnText)
            }
            if case .balance = mode { Toggle("Negative balance", isOn: $negative) }
            if case .transfer = mode {
                TextField("Bank description, optional", text: $note)
                    .autocorrectionDisabled().privacySensitive()
            }
        } header: {
            Text(mode.inputTitle)
        } footer: {
            switch mode {
            case .balance:
                Text("Includes activity already in your bank balance. Later notices and phone payments still count. A closing statement replaces this reading.")
            case .transfer:
                Text("Transfers between two wallet accounts update both estimates. Use Mark paid for a bill.")
            case .payment:
                if !canRecordWithoutAccount {
                    Text("Cash changes now. This bill comes out of the unpaid total and stays marked on your phone until a matching payment arrives.")
                }
            }
        }
    }

    private func preview(_ account: LiveAccountBalance, amount: Int) -> some View {
        let after: Int
        switch mode {
        case .balance: after = amount
        case .transfer, .payment: after = account.estimatedBalance - amount
        }
        return Section("After saving") {
            LabeledContent("Change", value: MaskedMoney.signed(after - account.estimatedBalance, masked: masked))
            LabeledContent("Account estimate", value: Money.yen(after)).fontWeight(.semibold)
        }.monospacedDigit()
    }

    private func prepare() {
        let key = mode.preferredAccount
        let possible = accounts.filter { $0.source == key || $0.label == key }
        source = possible.count == 1 ? possible[0].source : (accounts.count == 1 ? accounts[0].source : "")
        if case .payment(let bill) = mode { input = String(bill.amount) }
        if !masked && !session.isDemo && account != nil { editingAmount = true }
    }

    private func save() {
        guard let amount, !masked, !session.isDemo, !saving, paymentStillOpen else { return }
        let selected = account?.source
        guard selected != nil || canRecordWithoutAccount else { return }
        saving = true
        Task {
            defer { saving = false }
            do {
                switch mode {
                case .balance:
                    guard let selected else { return }
                    try await model.checkBalance(source: selected, amount: amount)
                case .transfer:
                    guard let selected else { return }
                    try await model.recordTransfer(source: selected, amount: amount, other: other,
                                                   note: note.trimmingCharacters(in: .whitespacesAndNewlines))
                case .payment(let bill):
                    try await model.recordPayment(bill, source: selected, amount: amount)
                }
                dismiss()
            } catch { failed = true }
        }
    }
}
