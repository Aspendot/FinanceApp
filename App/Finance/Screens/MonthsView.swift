import Charts
import FinanceCore
import SwiftUI

struct MonthsView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var session: AppSession
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.privacyMasked) private var privacyMasked
    @State private var screenCache = ScreenModelCache<String, MonthsScreenModel>()

    private var activeData: FinanceData? {
        session.resolvedData(from: model)
    }

    private var activeSelectedID: String? {
        session.periodMode == .payCycle ? session.monthsSelectedCycleID : session.monthsSelectedMonth
    }

    private var screenCacheKey: String {
        guard let data = activeData else { return "" }
        return "\(data.id.uuidString)|\(session.periodMode.rawValue)|\(activeSelectedID ?? "")|\(session.today)"
    }

    private func resolvedScreen(for data: FinanceData) -> MonthsScreenModel {
        screenCache.get(for: screenCacheKey) {
            MonthsScreenModel(
                data: data,
                periodMode: session.periodMode,
                selectedPeriodID: activeSelectedID,
                today: session.today
            )
        }
    }

    var body: some View {
        NavigationStack {
            ScrollView(.vertical) {
                LazyVStack(alignment: .leading, spacing: Theme.cardSpacing) {
                    if let data = activeData {
                        let screen = resolvedScreen(for: data)
                        if privacyMasked {
                            PrivateCanvas()
                        } else if screen.periods.isEmpty {
                            NoDataView()
                        } else {
                            PeriodModeSwitch(mode: $session.periodMode)
                            periodMenuButton(screen: screen)
                            SpendingCharts(screen: screen, data: data).id(screen.selectedPeriodID)
                        }
                    } else if !session.hasCompletedInitialLoad {
                        StateCard(
                            kind: .loading,
                            title: "Loading data",
                            message: "Checking stored statements and recent bank emails."
                        )
                    } else if let error = model.importMessage, error.hasPrefix("Not imported:") {
                        StateCard(
                            kind: .error,
                            title: "Could not read data file",
                            message: error,
                            actionTitle: "Check again"
                        ) {
                            Task { await model.checkInbox() }
                        }
                    } else {
                        NoDataView()
                    }
                }
                .verticalScrollPage()
            }
            .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
            .background(Theme.page)
            .navigationTitle("Spending")
            .navigationBarTitleDisplayMode(.inline)
            .sensoryFeedback(.selection, trigger: session.periodMode)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        session.activeSheet = .ask
                    } label: {
                        Label("Ask", systemImage: "text.magnifyingglass")
                            .labelStyle(.titleAndIcon)
                            .font(.subheadline.weight(.medium))
                    }
                    .accessibilityLabel("Ask Finance")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    HStack(spacing: 12) {
                        Button {
                            session.privacyMasked.toggle()
                        } label: {
                            Image(systemName: session.privacyMasked ? "eye.slash.fill" : "eye")
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(session.privacyMasked ? Theme.accent : Theme.ink2)
                        }
                        .accessibilityLabel(session.privacyMasked ? "Show amounts" : "Hide amounts")

                        if !privacyMasked, let data = session.resolvedData(from: model), !data.planSummary.isEmpty {
                            Button("Targets") {
                                session.activeSheet = .targets
                            }
                            .font(.subheadline.weight(.medium))
                        }
                    }
                }
            }
            .refreshable {
                guard !session.isDemo else { return }
                await model.syncGmail()
            }
        }
    }

    private func periodMenuButton(screen: MonthsScreenModel) -> some View {
        let title = screen.selectedPeriod?.title ?? screen.selectedPeriodID
        return Menu {
            ForEach(screen.periods.reversed()) { period in
                Button {
                    selectPeriod(period.id)
                } label: {
                    let suffix = period.isInProgress ? " (active)" : ""
                    if period.id == screen.selectedPeriodID {
                        Label(period.title + suffix, systemImage: "checkmark")
                    } else {
                        Text(period.title + suffix)
                    }
                }
            }
        } label: {
            HStack(spacing: 5) {
                Text(title)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Theme.accent)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                    .allowsTightening(true)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(Theme.accent)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 6)
            .background(Theme.accentWash, in: Capsule())
            .overlay(
                Capsule().strokeBorder(Theme.accent.opacity(0.22), lineWidth: 0.6)
            )
            .frame(minHeight: 32)
            .contentShape(Rectangle())
        }
        .accessibilityLabel("Selected period, \(title)")
        .accessibilityHint("Choose another period")
    }

    private func selectPeriod(_ id: String) {
        let update = {
            if session.periodMode == .payCycle {
                session.monthsSelectedCycleID = id
            } else {
                session.monthsSelectedMonth = id
            }
        }
        if reduceMotion {
            update()
        } else {
            withAnimation(.easeInOut(duration: 0.16), update)
        }
    }

}
