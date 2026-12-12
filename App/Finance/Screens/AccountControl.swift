import FinanceCore
import PhotosUI
import SwiftUI
import Vision

struct BalanceScanner: View {
    @Binding var input: String
    @Binding var negative: Bool
    @Environment(\.privacyMasked) private var masked
    @State private var photo: PhotosPickerItem?
    @State private var candidates = [Int]()
    @State private var message = ""
    @State private var reading = false

    var body: some View {
        if !masked {
            VStack(alignment: .leading, spacing: 10) {
                PhotosPicker(selection: $photo, matching: .images) {
                    Label(reading ? "Reading balance" : "Scan bank screenshot", systemImage: "viewfinder")
                        .font(.headline).frame(maxWidth: .infinity, minHeight: 32)
                }
                .buttonStyle(.glass).disabled(reading)
                if !message.isEmpty { Text(message).font(.footnote).foregroundStyle(Theme.ink2) }
                if candidates.count > 1 {
                    ForEach(candidates, id: \.self) { value in
                        Button(Money.yen(value)) { select(value) }.buttonStyle(.bordered)
                    }
                }
            }
            .task(id: photo) {
                guard let photo else { return }
                reading = true
                candidates = []
                message = ""
                defer { reading = false }
                do {
                    guard let bytes = try await photo.loadTransferable(type: Data.self) else {
                        throw CocoaError(.fileReadUnknown)
                    }
                    let values = try await Task.detached(priority: .userInitiated) {
                        let request = VNRecognizeTextRequest()
                        request.recognitionLevel = .accurate
                        request.recognitionLanguages = ["ja-JP", "en-US"]
                        request.usesLanguageCorrection = false
                        try VNImageRequestHandler(data: bytes, options: [:]).perform([request])
                        let lines = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
                        return BalanceRecognition.candidates(in: lines)
                    }.value
                    guard !Task.isCancelled, !masked else { return }
                    candidates = values
                    if values.count == 1, let value = values.first { select(value) }
                    else { message = values.isEmpty ? "No clear balance. Enter it below." : "Choose your balance, then check it before saving." }
                } catch {
                    message = "Could not read this image. Enter the balance below."
                }
            }
        }
    }

    private func select(_ value: Int) {
        input = String(value.magnitude)
        negative = value < 0
        message = "Read on this iPhone. Check the amount before saving."
        candidates = []
    }
}

struct AccountControl: View {
    @EnvironmentObject private var session: AppSession
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var size
    let source: String?
    var checking = false
    @State private var selected: String?
    @State private var input = ""
    @State private var negative = false
    @State private var saving = false
    @State private var failed = false
    @State private var transfer = false
    @State private var add = false

    var body: some View {
        NavigationStack {
            ScrollView {
                if !session.privacyMasked, let cash = session.resolvedData(from: model)?.liveCash,
                   let account = cash.accounts.first(where: { (selected ?? source) == nil || $0.source == (selected ?? source) }) {
                    VStack(alignment: .leading, spacing: 21) {
                        heading(account, cash: cash)
                        if !checking { shortcuts }
                        editor(account).id(account.id)
                        evidence(account, cash: cash)
                    }.verticalScrollPage()
                    .sheet(isPresented: $transfer) { CashEntrySheet(mode: .transfer(account.source)) }
                    .sheet(isPresented: $add) { QuickAddSheet() }
                } else { NoDataView() }
            }
            .background(Theme.page).scrollDismissesKeyboard(.interactively)
            .navigationTitle(checking ? "Check balance" : "Account").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .alert("Could not save the balance", isPresented: $failed) { Button("OK") {} }
        }
    }

    private func heading(_ account: LiveAccountBalance, cash: LiveCashSummary) -> some View {
        let cutoff = max(account.balanceCheck?.day ?? account.asOf, account.asOf)
        return VStack(alignment: .leading, spacing: 8) {
            if checking && cash.accounts.count > 1 {
                Menu {
                    ForEach(cash.accounts) { candidate in
                        Button(candidate.label) {
                            input = ""
                            negative = false
                            selected = candidate.source
                        }
                    }
                } label: {
                    Label(account.label, systemImage: "chevron.up.chevron.down")
                        .font(.headline).foregroundStyle(.white).multilineTextAlignment(.leading)
                }.disabled(saving)
            } else {
                Label(account.label, systemImage: "building.columns.fill").font(.headline)
            }
            Figure(amount: account.estimatedBalance, size: 44, tint: .white)
            Text("Estimate · Updated " + DayText.short(cutoff)).font(.footnote.weight(.medium))
                .foregroundStyle(.white.opacity(0.82))
        }
        .foregroundStyle(.white)
        .padding(20).frame(maxWidth: .infinity, alignment: .leading)
        .background { WalletPaper(large: true) }
        .clipShape(RoundedRectangle(cornerRadius: 25, style: .continuous))
    }

    private var shortcuts: some View {
        let layout = size.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout())
        return layout {
            Button { transfer = true } label: {
                Label("Transfer", systemImage: "arrow.left.arrow.right").frame(maxWidth: .infinity, minHeight: 32)
            }
            Button { add = true } label: {
                Label("Cash entry", systemImage: "plus").frame(maxWidth: .infinity, minHeight: 32)
            }
        }.buttonStyle(.glass).font(.subheadline.weight(.medium))
    }

    private func editor(_ account: LiveAccountBalance) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(checking ? "Bank reading" : "Check balance").font(.title2.bold())
            BalanceScanner(input: $input, negative: $negative)
            HStack {
                Text(negative ? "−¥" : "¥").foregroundStyle(Theme.muted)
                TextField("Amount", text: $input).keyboardType(.numberPad).monospacedDigit().privacySensitive()
                    .accessibilityLabel("Balance in yen")
                Button { negative.toggle() } label: {
                    Image(systemName: "plus.forwardslash.minus").font(.body).frame(width: 44, height: 44)
                }.accessibilityLabel("Negative balance").accessibilityValue(negative ? "On" : "Off")
            }.font(.title2.weight(.semibold)).padding(.horizontal, 15).padding(.vertical, 6)
                .background(Theme.surface, in: RoundedRectangle(cornerRadius: 15))
            if let value = CashInput.yen(input) {
                DetailLine(label: "New reading", value: Money.yen(negative ? -value : value))
                Button("Save balance") { save(account) }.buttonStyle(.glassProminent).tint(Theme.action)
                    .disabled(saving || session.isDemo)
            } else if !input.isEmpty {
                Text("Enter whole yen.").foregroundStyle(Theme.warnText)
            }
            Text("Scanned on this iPhone. Only your saved balance syncs.")
                .font(.footnote).foregroundStyle(Theme.muted)
        }
    }

    private func evidence(_ account: LiveAccountBalance, cash: LiveCashSummary) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Kicker("Cash evidence")
            DetailLine(label: "Statement · " + DayText.short(account.asOf), value: Money.yen(account.confirmedBalance))
            if let check = account.balanceCheck {
                DetailLine(label: "New starting point · " + DayText.short(check.day), value: Money.yen(check.balance))
            }
            DetailLine(label: "Settled activity", value: Money.signed(account.postCoverageDelta))
            DetailLine(label: "Pending notices", value: Money.signed(-account.pendingDebitOutflow))
            DetailLine(label: "Phone payments", value: Money.signed(-account.phonePaid))
            DetailLine(label: "Transfers", value: Money.signed(-account.transferOutflow))
            Divider()
            DetailLine(label: "Account estimate", value: Money.yen(account.estimatedBalance))
            if account.uncertainRows > 0 { Text("Some activity has no time. Check the balance again.").foregroundStyle(Theme.warnText) }
            Kicker("All accounts · until payday").padding(.top, 8)
            DetailLine(label: "Combined cash", value: Money.yen(cash.estimatedBankCash))
            DetailLine(label: "Expected income", value: Money.signed(cash.remainingInflowsSum))
            DetailLine(label: "Unpaid bills", value: Money.signed(-cash.remainingBillsSum))
            Divider()
            DetailLine(label: "Available estimate", value: Money.yen(cash.cashLeftUntilPayday))
        }.font(.subheadline)
    }

    private func save(_ account: LiveAccountBalance) {
        guard let value = CashInput.yen(input), !saving, !session.isDemo, !session.privacyMasked else { return }
        saving = true
        Task {
            defer { saving = false }
            do {
                try await model.checkBalance(source: account.source, amount: negative ? -value : value)
                dismiss()
            } catch { failed = true }
        }
    }
}
