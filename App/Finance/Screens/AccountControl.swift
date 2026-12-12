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
    @State private var input = ""
    @State private var negative = false
    @State private var saving = false
    @State private var failed = false
    @State private var transfer = false
    @State private var add = false

    var body: some View {
        NavigationStack {
            ScrollView {
                if !session.privacyMasked, let data = session.resolvedData(from: model),
                   let cash = data.liveCash, let account = cash.accounts.first(where: { source == nil || $0.source == source }) {
                    VStack(alignment: .leading, spacing: 22) {
                        VStack(alignment: .leading, spacing: 4) {
                            Kicker("Estimated balance")
                            Figure(amount: account.estimatedBalance, size: 48)
                            Text(account.label).font(.headline).foregroundStyle(Theme.ink2)
                        }
                        VStack(alignment: .leading, spacing: 12) {
                            Text("Check balance").font(.title2.bold())
                            BalanceScanner(input: $input, negative: $negative)
                            HStack {
                                Text(negative ? "−¥" : "¥").foregroundStyle(Theme.muted)
                                TextField("Bank balance", text: $input).keyboardType(.numberPad)
                                    .monospacedDigit().privacySensitive()
                            }.font(.title2.weight(.semibold)).padding(14)
                                .background(Theme.surface, in: RoundedRectangle(cornerRadius: 15))
                            Toggle("Negative balance", isOn: $negative).font(.subheadline)
                            Button("Save balance") { save(account) }.buttonStyle(.glassProminent)
                                .disabled(saving || session.isDemo || CashInput.yen(input) == nil)
                            Text("The screenshot stays on your iPhone. Only the balance you save syncs.")
                                .font(.footnote).foregroundStyle(Theme.muted)
                        }
                        let layout = size.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout())
                        layout {
                            Button("Transfer", systemImage: "arrow.left.arrow.right") { transfer = true }
                            Button("Cash entry", systemImage: "plus") { add = true }
                        }.buttonStyle(.glass)
                        evidence(account, cash: cash)
                    }.verticalScrollPage()
                    .sheet(isPresented: $transfer) { CashEntrySheet(mode: .transfer(account.source)) }
                    .sheet(isPresented: $add) { QuickAddSheet() }
                } else { NoDataView() }
            }
            .background(Theme.page).scrollDismissesKeyboard(.interactively)
            .navigationTitle("Account").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .alert("Could not save the balance", isPresented: $failed) { Button("OK") {} }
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
