import FinanceCore
import SwiftUI

struct ReviewInboxSheet: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var session: AppSession
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var type
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var skipped = Set<String>()
    @State private var previewEdits = LocalModifications()
    @State private var last: TriageEdit?
    @State private var followUp: FollowUp?
    @State private var completed = 0
    @State private var busy = false
    @State private var failed = false
    @State private var showNote = false
    @State private var note = ""
    @State private var detail: ReviewQueueItem?
    @GestureState private var translation: CGFloat = 0

    private struct FollowUp {
        let cards: [ReviewQueueItem]
        let category: CategoryPair
        let merchant: String
    }

    private var data: FinanceData? { session.resolvedData(from: model) }
    private var queue: [ReviewQueueItem] {
        (data?.reviewQueue ?? []).filter { !skipped.contains($0.id) && !previewEdits.reviewedItemKeys.contains($0.id) }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    if !session.privacyMasked {
                        if let card = queue.first {
                            progress
                            stack(card)
                            controls(card)
                        } else {
                            ContentUnavailableView {
                                Label(skipped.isEmpty ? "All clear" : "Saved for later", systemImage: "checkmark.circle")
                            } description: {
                                Text(skipped.isEmpty ? "No payments waiting for review." : "Skipped payments stay in your inbox.")
                            } actions: {
                                if !skipped.isEmpty { Button("Review skipped") { skipped.removeAll() } }
                            }
                        }
                    }
                }.verticalScrollPage().disabled(busy)
            }
            .safeAreaInset(edge: .bottom) {
                if !session.privacyMasked && last != nil { undoBar }
            }
            .background(Theme.page)
            .navigationTitle("Review").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .sensoryFeedback(.selection, trigger: queue.first?.id)
            .alert("Could not save the review", isPresented: $failed) { Button("OK") {} }
            .alert("Add a note", isPresented: $showNote) {
                TextField("Note", text: $note)
                Button("Save and review") { if let first = queue.first { commit([first], note: note) } }
                    .disabled(note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                Button("Cancel", role: .cancel) {}
            }
            .sheet(item: $detail) { card in
                if let item = card.item, let data, !session.privacyMasked { PaymentDetailSheet(item: item, data: data) }
            }
        }
    }

    private var progress: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("\(queue.count) left").font(.title.bold()).monospacedDigit().contentTransition(.numericText())
            ProgressView(value: Double(completed), total: Double(max(1, queue.count + completed)))
                .accessibilityLabel("Review progress")
        }
    }

    private func stack(_ card: ReviewQueueItem) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .center) {
                Kicker(card.reason.rawValue, color: card.alert == nil ? .white.opacity(0.83) : Color.orange)
                Spacer(minLength: 6)
                if let item = card.item, !type.isAccessibilitySize {
                    Image(systemName: CategoryStyle.forCategory(item.category).symbol)
                        .frame(width: 34, height: 34).background(.white.opacity(0.14), in: Circle())
                        .accessibilityHidden(true)
                }
            }
            if let item = card.item {
                Button { detail = card } label: {
                    VStack(alignment: .leading, spacing: 10) {
                        Text(item.merchant).font(.title.weight(.semibold)).multilineTextAlignment(.leading)
                        Figure(amount: item.amount, size: 46, tint: item.amount < 0 ? .mint : .white, payment: true)
                        Text(DayText.short(item.date) + " · " + item.source).font(.subheadline).foregroundStyle(.white.opacity(0.85))
                    }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityHint("Show payment details")
                Rectangle().fill(.white.opacity(0.22)).frame(height: 1)
                Text(item.category).font(.headline).foregroundStyle(.white)
            } else if let alert = card.alert {
                Text(alert.title).font(.title2.bold())
                Text(alert.detail).foregroundStyle(.white.opacity(0.86))
            }
            Text("Swipe left to skip or right to clear").font(.caption).foregroundStyle(.white.opacity(0.76))
        }
        .frame(maxWidth: .infinity, alignment: .leading).padding(22)
        .foregroundStyle(.white)
        .background { WalletPaper(color: Color(red: 0.12, green: 0.16, blue: 0.36), large: true) }
        .clipShape(RoundedRectangle(cornerRadius: 28, style: .continuous))
        .shadow(color: Color.black.opacity(0.10), radius: 14, y: 7)
        .offset(x: reduceMotion ? 0 : translation * 0.7)
        .rotationEffect(.degrees(reduceMotion ? 0 : Double(translation / 25)))
        .background {
            if queue.count > 1 {
                RoundedRectangle(cornerRadius: 24).fill(Theme.accent.opacity(0.35)).padding(.horizontal, 15).offset(y: 9)
            }
        }
        .simultaneousGesture(DragGesture(minimumDistance: 25)
            .updating($translation) { value, state, _ in
                if abs(value.translation.width) > abs(value.translation.height) { state = value.translation.width }
            }
            .onEnded { value in
                guard abs(value.translation.width) > max(85, abs(value.translation.height)) else { return }
                if value.translation.width > 0 { commit([card]) } else { skip(card) }
            })
        .id(card.id).transition(reduceMotion ? .opacity : .scale(scale: 0.96).combined(with: .opacity))
    }

    @ViewBuilder private func controls(_ card: ReviewQueueItem) -> some View {
        if card.item != nil {
            VStack(alignment: .leading, spacing: 12) {
                Kicker("Assign a category")
                let columns = [GridItem(.adaptive(minimum: type.isAccessibilitySize ? 260 : 132), spacing: 10)]
                LazyVGrid(columns: columns, spacing: 10) {
                    ForEach(card.suggestions.prefix(5)) { suggestion in
                        Button {
                            assign(card, suggestion.group, suggestion.category)
                        } label: {
                            Text(suggestion.category).frame(maxWidth: .infinity, minHeight: 32)
                                .fixedSize(horizontal: false, vertical: true)
                        }.buttonStyle(.glass)
                    }
                    Menu {
                        ForEach(data?.availableCategories ?? [], id: \.category) { pair in
                            Button(pair.category) { assign(card, pair.group, pair.category) }
                        }
                    } label: { Label("More", systemImage: "ellipsis").frame(maxWidth: .infinity, minHeight: 32) }
                        .buttonStyle(.glass)
                }.font(.subheadline.weight(.medium))
                actionRow {
                    Button("Transfer", systemImage: "arrow.left.arrow.right") {
                        assign(card, data?.bundle.layerConfig.resolvedExcludedGroup ?? "Excluded", "Internal transfer")
                    }
                    Button("Note", systemImage: "square.and.pencil") { note = ""; showNote = true }
                }
            }
        }
        actionRow {
            Button("Skip") { skip(card) }.buttonStyle(.glass)
            Button("Reviewed", systemImage: "checkmark") { commit([card]) }.buttonStyle(.glassProminent).tint(Theme.action)
        }
    }

    private func actionRow<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        let layout = type.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10)) :
            AnyLayout(HStackLayout(spacing: 20))
        return layout { content() }.frame(maxWidth: .infinity).font(.headline)
    }

    private var undoBar: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let followUp {
                Button {
                    commit(followUp.cards, category: followUp.category, remember: true)
                } label: {
                    Text("Apply to \(followUp.cards.count) more and remember \(followUp.merchant)")
                        .font(.subheadline.bold()).multilineTextAlignment(.leading)
                }
                Text("The merchant rule also applies to past payments without individual edits.")
                    .font(.caption).foregroundStyle(Theme.muted)
            }
            HStack {
                Text("Saved").font(.subheadline).foregroundStyle(Theme.ink2)
                Spacer()
                Button("Undo", systemImage: "arrow.uturn.backward") { undo() }.font(.headline)
            }
        }.padding(16).glassEffect(.regular, in: RoundedRectangle(cornerRadius: 22))
            .padding(.horizontal).disabled(busy)
    }

    private func skip(_ card: ReviewQueueItem) {
        withAnimation(.snappy) { _ = skipped.insert(card.id) }
    }

    private func assign(_ card: ReviewQueueItem, _ group: String, _ category: String) {
        let batch = TriageEdit.matches(for: card, in: queue).filter { $0.id != card.id }
        let choice = CategoryPair(group: group, category: category)
        let next = batch.isEmpty ? nil : FollowUp(cards: batch, category: choice, merchant: card.item?.merchant ?? "")
        commit([card], category: choice, next: next)
    }

    private func commit(_ cards: [ReviewQueueItem], category: CategoryPair? = nil,
                        remember: Bool = false, note: String? = nil, next: FollowUp? = nil) {
        guard !busy, !session.privacyMasked else { return }
        busy = true
        Task {
            defer { busy = false }
            do {
                let action: TriageEdit
                if session.isDemo {
                    action = TriageEdit.apply(cards, category: category, remember: remember, note: note, to: &previewEdits)
                } else {
                    action = try await model.review(cards, category: category, remember: remember, note: note)
                }
                withAnimation(.spring(duration: 0.32, bounce: 0.15)) {
                    last = action
                    followUp = next
                    completed += cards.count
                }
            } catch { failed = true }
        }
    }

    private func undo() {
        guard let last, !busy else { return }
        busy = true
        let oldCount = queue.count
        Task {
            defer { busy = false }
            do {
                if session.isDemo { last.undo(in: &previewEdits) } else { try await model.undoReview(last) }
                self.last = nil
                followUp = nil
                completed = max(0, completed - max(1, queue.count - oldCount))
            } catch { failed = true }
        }
    }
}
