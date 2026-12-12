import FinanceCore
import SwiftUI

struct NowView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var session: AppSession
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.privacyMasked) private var privacyMasked

    @State private var inspectedPayment: InspectedPayment?
    @State private var selectedBill: TimelineEntry?
    @State private var showingCashBreakdown = false
    @State private var paymentError = false
    @State private var showAfterPayday = false
    @State private var showSettledDays = false
    @State private var screenCache = ScreenModelCache<String, NowScreenModel>()

    private var activeData: FinanceData? {
        session.resolvedData(from: model)
    }

    private var screenCacheKey: String {
        guard let data = activeData else { return "" }
        return "\(data.id.uuidString)|\(session.today)"
    }

    private func resolvedScreen(for data: FinanceData) -> NowScreenModel {
        screenCache.get(for: screenCacheKey) {
            NowScreenModel(data: data, today: session.today)
        }
    }

    var body: some View {
        NavigationStack {
            ScrollViewReader { scrollProxy in
                ScrollView(.vertical) {
                    LazyVStack(alignment: .leading, spacing: Theme.cardSpacing) {
                        if let data = activeData {
                            let screen = resolvedScreen(for: data)
                            if privacyMasked {
                                PrivateCanvas()
                            } else {
                                if let cash = data.liveCash, let pay = data.payday, let runway = data.runway {
                                    Today(data: data, cash: cash, pay: pay, runway: runway,
                                          inspect: { selectedBill = $0 }, cashDetails: { showingCashBreakdown = true })
                                } else {
                                    Text("Cash estimate unavailable").font(.title2.bold())
                                    Text("Sync account balances and a payday to see your runway.").foregroundStyle(Theme.muted)
                                    if !data.reviewQueue.isEmpty {
                                        Button("Review payments") { session.activeSheet = .reviewInbox }
                                    }
                                }
                                if !screen.alerts.isEmpty {
                                    alertsSection(screen: screen, scrollProxy: scrollProxy)
                                }
                                comingUpSection(screen: screen).id("comingUp")
                                if !screen.watchList.isEmpty {
                                    watchListSection(screen: screen, data: data)
                                }
                                if !screen.recentPending.isEmpty {
                                    recentPendingSection(screen: screen, data: data)
                                }
                                if !screen.notes.isEmpty {
                                    DisclosureGroup("Account notes") {
                                        ForEach(screen.notes, id: \.self) { Text($0).font(.subheadline).padding(.vertical, 6) }
                                    }
                                }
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
            }
            .background(Theme.page)
            .navigationTitle(privacyMasked ? "Now" : DayText.short(session.today))
            .navigationBarTitleDisplayMode(.inline)
            .sensoryFeedback(.selection, trigger: session.privacyMasked)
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

                        Menu {
                            Button {
                                session.activeSheet = .quickAdd
                            } label: {
                                Label("Add payment", systemImage: "plus.circle")
                            }
                            Button {
                                session.activeSheet = .cashEntry(.transfer(nil))
                            } label: {
                                Label("Record transfer", systemImage: "arrow.left.arrow.right")
                            }
                            Button {
                                session.activeSheet = .cashEntry(.balance(nil))
                            } label: {
                                Label("Check balance", systemImage: "building.columns")
                            }
                            Button {
                                session.activeSheet = .scanReceipt
                            } label: {
                                Label("Scan receipt or slip", systemImage: "doc.text.viewfinder")
                            }
                            Button {
                                session.activeSheet = .addReminder(defaultTitle: nil, defaultDate: nil, defaultNote: nil)
                            } label: {
                                Label("Add bill or reminder", systemImage: "calendar.badge.plus")
                            }
                        } label: {
                            Image(systemName: "plus")
                                .font(.body.weight(.semibold))
                        }
                        .accessibilityLabel("Add payment, receipt, or reminder")
                    }
                }
            }
            .refreshable {
                guard !session.isDemo else { return }
                await model.syncGmail()
            }
            .sheet(item: $inspectedPayment) { inspected in
                if privacyMasked {
                    PrivacyNotice()
                } else if let data = activeData {
                    PaymentDetailSheet(item: inspected.item, data: data)
                }
            }
            .sheet(isPresented: $showingCashBreakdown) {
                if privacyMasked {
                    PrivacyNotice()
                } else if let data = activeData, let liveCash = data.liveCash {
                    BankCashBreakdownSheet(
                        initialCash: liveCash,
                        payday: data.payday,
                        onOpenRunway: {
                            showingCashBreakdown = false
                            session.activeSheet = .runway
                        }
                    )
                }
            }
            .alert("Could not update the bill", isPresented: $paymentError) {
                Button("OK", role: .cancel) {}
            }
            .confirmationDialog(
                MaskedMoney.redactText(selectedBill?.item ?? "Scheduled item", masked: privacyMasked),
                isPresented: Binding(
                    get: { selectedBill != nil },
                    set: { if !$0 { selectedBill = nil } }
                ),
                titleVisibility: .visible
            ) {
                if let bill = selectedBill {
                    let isPhoneChecked = bill.phoneChecked == true
                        || (session.resolvedData(from: model).map { BillCheckoff.matches(bill, in: $0.phoneCheckedBillKeys) } ?? false)
                    let matchingReminderID: UUID? = {
                        if let matched = model.localModifications.customReminders.first(where: {
                            BillCheckoff.key(for: $0.asTimelineEntry()) == BillCheckoff.key(for: bill)
                                || BillCheckoff.legacyKey(for: $0.asTimelineEntry()) == BillCheckoff.legacyKey(for: bill)
                        }) {
                            return matched.id
                        }
                        if let rawID = bill.id, rawID.hasPrefix("rem:") {
                            return UUID(uuidString: String(rawID.dropFirst(4)))
                        }
                        return nil
                    }()
                    if bill.event != true && bill.cardBilled != true && bill.amount > 0 && (bill.done != true || isPhoneChecked) {
                        Button(isPhoneChecked ? "Undo payment" : "Mark paid") {
                            selectedBill = nil
                            guard !session.isDemo else { return }
                            if isPhoneChecked {
                                Task {
                                    do { try await model.undoPayment(bill) }
                                    catch { paymentError = true }
                                }
                            } else {
                                session.activeSheet = .cashEntry(.payment(bill))
                            }
                        }
                    }
                    if bill.event != true {
                        Button("Search past payments") {
                            let query = bill.item.split(separator: " ").first.map(String.init) ?? bill.item
                            selectedBill = nil
                            session.openPayments(month: nil, category: nil, query: query)
                        }
                    }
                    if let reminderID = matchingReminderID {
                        Button("Delete reminder", role: .destructive) {
                            selectedBill = nil
                            guard !session.isDemo else { return }
                            Task { try? await model.removeCustomReminder(id: reminderID) }
                        }
                    }
                    Button("Cancel", role: .cancel) {
                        selectedBill = nil
                    }
                }
            } message: {
                if let bill = selectedBill {
                    let shownAmount = bill.cardBilled == true ? (bill.billedAmount ?? bill.amount) : bill.amount
                    let amt = shownAmount == 0 ? "" : MaskedMoney.payment(shownAmount, masked: privacyMasked) + " · "
                    let noteText = privacyMasked ? "" : bill.note.map { "\n\(MaskedMoney.redactText($0, masked: privacyMasked))" } ?? ""
                    Text(amt + DayText.long(bill.date) + noteText)
                }
            }
        }
    }

    // MARK: - Smart alerts

    private func alertsSection(screen: NowScreenModel, scrollProxy: ScrollViewProxy) -> some View {
        let hasUrgent = screen.alerts.contains { $0.severity == .urgent }
        return FinanceCard {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .center, spacing: 8) {
                    SectionLabel(
                        "Attention",
                        symbol: hasUrgent ? "exclamationmark.circle.fill" : "bell.badge.fill",
                        color: hasUrgent ? Theme.bad : Theme.warnText
                    )
                    Spacer(minLength: 8)
                    QuietTag("\(screen.alerts.count)", tone: hasUrgent ? .bad : .warn)
                }

                VStack(alignment: .leading, spacing: 10) {
                    ForEach(Array(screen.alerts.prefix(4))) { alert in
                        alertRow(alert, scrollProxy: scrollProxy)
                    }
                }
            }
        }
    }

    private func alertRow(_ alert: FinanceAlert, scrollProxy: ScrollViewProxy) -> some View {
        let accentColor: Color = {
            switch alert.severity {
            case .urgent: return Theme.bad
            case .warning: return Theme.warn
            case .info: return Color("LayerRent")
            }
        }()
        let tone: QuietTag.Tone = {
            switch alert.severity {
            case .urgent: return .bad
            case .warning: return .warn
            case .info: return .info
            }
        }()

        return HStack(alignment: .top, spacing: 10) {
            Capsule()
                .fill(accentColor)
                .frame(width: 3)
                .padding(.vertical, 2)
                .accessibilityHidden(true)

            Button {
                handleAlertAction(alert.action, scrollProxy: scrollProxy)
            } label: {
                VStack(alignment: .leading, spacing: 4) {
                    if dynamicTypeSize.isAccessibilitySize {
                        QuietTag(alert.badge, tone: tone)
                        Text(MaskedMoney.redactText(alert.title, masked: privacyMasked))
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Theme.ink)
                            .fixedSize(horizontal: false, vertical: true)
                    } else {
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            QuietTag(alert.badge, tone: tone)
                            Text(MaskedMoney.redactText(alert.title, masked: privacyMasked))
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(Theme.ink)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    Text(MaskedMoney.redactText(alert.detail, masked: privacyMasked))
                        .font(.caption)
                        .foregroundStyle(Theme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Button {
                guard !session.isDemo else { return }
                Task { await model.dismissAlert(id: alert.id) }
            } label: {
                Image(systemName: "xmark")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(Theme.muted)
                    .frame(width: Theme.minTouchTarget, height: Theme.minTouchTarget)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Dismiss alert")
        }
        .padding(.vertical, 8)
        .padding(.horizontal, 10)
        .background(
            accentColor.opacity(0.06),
            in: RoundedRectangle(cornerRadius: Theme.innerRadius, style: .continuous)
        )
    }

    private func handleAlertAction(_ action: FinanceAlert.Action, scrollProxy: ScrollViewProxy) {
        switch action {
        case .openPayments(let month, let category, let query, let onlyUncategorized):
            session.openPayments(
                month: month,
                category: category,
                query: query,
                onlyUncategorized: onlyUncategorized
            )
        case .openComingUp:
            withAnimation(.easeInOut(duration: 0.25)) {
                scrollProxy.scrollTo("comingUp", anchor: .top)
            }
        case .openTargets:
            session.activeSheet = .targets
        }
    }

    // MARK: - Active monthly cut targets

    private func watchListSection(screen: NowScreenModel, data: FinanceData) -> some View {
        let preview = Array(screen.watchList.prefix(4))
        return FinanceCard {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .center, spacing: 8) {
                    SectionLabel("Monthly targets", symbol: "target")
                    Spacer(minLength: 8)
                    Button {
                        session.activeSheet = .targets
                    } label: {
                        HStack(spacing: 4) {
                            Text("Full plan")
                                .font(.caption.weight(.semibold))
                            Image(systemName: "chevron.right")
                                .font(.caption2.weight(.semibold))
                        }
                        .foregroundStyle(Theme.accent)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Theme.accentWash, in: Capsule())
                    }
                    .buttonStyle(.plain)
                }

                VStack(alignment: .leading, spacing: 12) {
                    ForEach(preview) { row in
                        watchRow(
                            row,
                            currentMonth: data.planSummary.currentMonth,
                            pace: screen.activePeriodPace
                        )
                    }
                }
            }
        }
    }

    private func watchRow(_ row: PlanRow, currentMonth: String, pace: Double?) -> some View {
        let target = row.entry.target ?? 0
        let ratio = row.currentMonthProgress ?? 0
        let pct = Int((ratio * 100).rounded())
        let tint: Color = privacyMasked
            ? Theme.accent
            : (row.isOverCapCurrentMonth
                ? Theme.bad
                : (row.isNearCapCurrentMonth ? Theme.warn : Theme.good))

        return Button {
            session.activeSheet = .categoryDetail(name: row.entry.category, periodID: currentMonth)
        } label: {
            HStack(alignment: .center, spacing: 12) {
                if !dynamicTypeSize.isAccessibilitySize {
                    CategoryBadge(category: row.entry.category, size: 34)
                }

                VStack(alignment: .leading, spacing: 6) {
                    if dynamicTypeSize.isAccessibilitySize {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(row.entry.category)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(Theme.ink)
                            Text(
                                privacyMasked
                                    ? "\(MaskedMoney.yen(row.currentMonthSpent, masked: true)) / \(MaskedMoney.yen(target, masked: true))"
                                    : "\(MaskedMoney.yen(row.currentMonthSpent, masked: false)) / \(MaskedMoney.yen(target, masked: false)) · \(pct)%"
                            )
                                .font(.caption.weight(.semibold))
                                .monospacedDigit()
                                .foregroundStyle((!privacyMasked && row.isOverCapCurrentMonth) ? Theme.bad : Theme.ink2)
                        }
                    } else {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text(row.entry.category)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(Theme.ink)
                                .lineLimit(1)
                            Spacer(minLength: 8)
                            HStack(alignment: .firstTextBaseline, spacing: 3) {
                                Text(MaskedMoney.yen(row.currentMonthSpent, masked: privacyMasked))
                                    .font(.subheadline.weight(.semibold))
                                    .monospacedDigit()
                                    .foregroundStyle((!privacyMasked && row.isOverCapCurrentMonth) ? Theme.bad : Theme.ink)
                                Text("/ \(MaskedMoney.yen(target, masked: privacyMasked))")
                                    .font(.caption)
                                    .monospacedDigit()
                                    .foregroundStyle(Theme.muted)
                            }
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                        }
                    }
                    ProgressMeter(ratio: privacyMasked ? 0 : ratio, tint: tint, height: 6, paceRatio: pace)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: - Coming up timeline

    private func comingUpSection(screen: NowScreenModel) -> some View {
        let nextPaydayDate = screen.payday?.next.date
        let primaryDays: [NowScreenModel.TimelineDay]
        let afterPaydayDays: [NowScreenModel.TimelineDay]
        if let cutoff = nextPaydayDate {
            primaryDays = screen.timelineDays.filter { $0.date <= cutoff }
            afterPaydayDays = screen.timelineDays.filter { $0.date > cutoff }
        } else {
            primaryDays = screen.timelineDays
            afterPaydayDays = []
        }
        let days = showAfterPayday ? screen.timelineDays : primaryDays
        let history = Set(days.filter(\.canCollapse).map(\.date))
        let visibleDays = showSettledDays ? days : days.filter { !history.contains($0.date) }
        let customReminderKeys = Set(model.localModifications.customReminders.map {
            BillCheckoff.key(for: $0.asTimelineEntry())
        })

        return FinanceCard {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .center, spacing: 8) {
                    SectionLabel("Coming up", symbol: "calendar.badge.clock")
                    Spacer(minLength: 8)
                    Text(dynamicTypeSize.isAccessibilitySize ? "" : "Tap a bill to update")
                        .font(.caption)
                        .foregroundStyle(Theme.muted)
                        .lineLimit(1)
                }

                VStack(alignment: .leading, spacing: 0) {
                    if !history.isEmpty {
                        Button {
                            withAnimation(.easeInOut(duration: 0.2)) { showSettledDays.toggle() }
                        } label: {
                            Label(showSettledDays ? "Hide settled days" : "Show settled days (\(history.count))",
                                  systemImage: showSettledDays ? "chevron.up" : "clock.arrow.circlepath")
                                .font(.footnote.weight(.medium))
                                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        }
                        .tint(Theme.accent)
                    }
                    ForEach(Array(visibleDays.enumerated()), id: \.element.id) { index, day in
                        let startsMonth = index == 0 || visibleDays[index - 1].monthKey != day.monthKey
                        if startsMonth {
                            HStack(spacing: 8) {
                                Text(DayText.monthUpper(day.monthKey))
                                    .font(.caption2.weight(.bold))
                                    .tracking(0.9)
                                    .foregroundStyle(Theme.muted)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 3)
                                    .background(Theme.well, in: Capsule())
                                HairlineDivider()
                            }
                            .padding(.top, index > 0 ? 16 : 0)
                            .padding(.bottom, 8)
                        }
                        if day.isNextPayday {
                            paydayDivider(date: day.date)
                                .padding(.top, index > 0 && !startsMonth ? 12 : 4)
                                .padding(.bottom, 8)
                        } else if index > 0 && !startsMonth {
                            HairlineDivider()
                                .padding(.vertical, 10)
                        }
                        ComingUpDayRow(
                            day: day,
                            today: session.today,
                            phoneCheckedBillKeys: screen.phoneCheckedBillKeys,
                            customReminderKeys: customReminderKeys,
                            todayCashBalance: day.isToday ? screen.todayCashBalance : nil,
                            onTapCashNow: {
                                if screen.liveCash != nil {
                                    showingCashBreakdown = true
                                }
                            },
                            onSelectEntry: { entry in
                                selectedBill = entry
                            }
                        )
                    }
                }

                if !afterPaydayDays.isEmpty, let cutoff = nextPaydayDate {
                    let afterItemsCount = afterPaydayDays.reduce(0) { $0 + $1.entries.count }
                    HairlineDivider()
                    Button {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            showAfterPayday.toggle()
                        }
                    } label: {
                        HStack {
                            Text(showAfterPayday
                                 ? "Hide after \(DayText.short(cutoff))"
                                 : "Show after \(DayText.short(cutoff)) (\(afterItemsCount) items)")
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(Theme.accent)
                            Spacer()
                            Image(systemName: showAfterPayday ? "chevron.up" : "chevron.down")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(Theme.accent)
                        }
                        .frame(minHeight: 36)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }

                if !privacyMasked, showAfterPayday, let afterNote = screen.afterNote, !afterNote.isEmpty {
                    HairlineDivider()
                    Text(MaskedMoney.redactText(afterNote, masked: privacyMasked))
                        .font(.caption)
                        .foregroundStyle(Theme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private func paydayDivider(date: String) -> some View {
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 6) {
                    HairlineDivider(color: Theme.good.opacity(0.45))
                    Text("PAYDAY · \(FinanceFormat.dayHeader(date))")
                        .font(.caption2.weight(.bold))
                        .tracking(0.8)
                        .foregroundStyle(Theme.good)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else {
                HStack(spacing: 8) {
                    HairlineDivider(color: Theme.good.opacity(0.45))
                    HStack(spacing: 4) {
                        Image(systemName: "sparkle")
                            .font(.system(size: 9, weight: .bold))
                        Text("PAYDAY · \(FinanceFormat.dayHeader(date))")
                            .font(.caption2.weight(.bold))
                            .tracking(0.8)
                    }
                    .foregroundStyle(Theme.good)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                    .layoutPriority(1)
                    HairlineDivider(color: Theme.good.opacity(0.45))
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Payday divider, \(DayText.long(date))")
    }

    // MARK: - Recent pending

    private func recentPendingSection(screen: NowScreenModel, data: FinanceData) -> some View {
        let previewRows = Array(screen.recentPending.prefix(5))
        let latestMonth = previewRows.first.map { String($0.value.date.prefix(7)) }

        return FinanceCard {
            VStack(alignment: .leading, spacing: 12) {
                if dynamicTypeSize.isAccessibilitySize {
                    VStack(alignment: .leading, spacing: 8) {
                        SectionLabel("Recent pending", symbol: "envelope.badge")
                        QuietTag("\(screen.recentPending.count) pending", tone: .accent)
                    }
                } else {
                    HStack(alignment: .center, spacing: 8) {
                        SectionLabel("Recent pending", symbol: "envelope.badge")
                        Spacer(minLength: 8)
                        QuietTag("\(screen.recentPending.count) pending", tone: .accent)
                    }
                }

                Text("From bank emails. Tap a row to review it.")
                    .font(.footnote)
                    .foregroundStyle(Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)

                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(previewRows.enumerated()), id: \.element.id) { index, row in
                        if index > 0 {
                            HairlineDivider()
                                .padding(.vertical, 10)
                        }
                        Button {
                            inspectedPayment = InspectedPayment(item: row.value)
                        } label: {
                            pendingPreviewRow(row.value, counted: data.layer(of: row.value) != nil)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }

                if screen.recentPending.count > 1 {
                    HairlineDivider()
                    LedgerRow(
                        title: "Pending spending",
                        detail: nil,
                        value: MaskedMoney.yen(screen.pendingSpendingTotal, masked: privacyMasked),
                        accessibilityValue: MaskedMoney.accessibility(screen.pendingSpendingTotal, masked: privacyMasked),
                        valueColor: Theme.ink,
                        emphasized: true
                    )
                }

                if let latestMonth {
                    Button {
                        session.openPayments(month: latestMonth, category: nil)
                    } label: {
                        HStack(spacing: 6) {
                            Text("Open in Payments")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(Theme.accent)
                            Spacer()
                            Image(systemName: "arrow.right")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(Theme.accent)
                                .accessibilityHidden(true)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 10)
                        .background(Theme.accentWash, in: RoundedRectangle(cornerRadius: Theme.innerRadius, style: .continuous))
                        .frame(maxWidth: .infinity, minHeight: Theme.minTouchTarget, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private func pendingPreviewRow(_ item: BudgetItem, counted: Bool) -> some View {
        let safeMerchant = privacyMasked ? "Pending payment" : item.merchant
        let amountText = MaskedMoney.payment(item.amount, masked: privacyMasked)
        let amountColor = !privacyMasked && item.amount < 0 ? Theme.good : Theme.ink

        return Group {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 4) {
                    Text(safeMerchant)
                        .font(.body.weight(.semibold))
                        .foregroundStyle(Theme.ink)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(amountText)
                        .font(.body.weight(.semibold))
                        .monospacedDigit()
                        .foregroundStyle(amountColor)
                        .lineLimit(1)
                        .minimumScaleFactor(0.5)
                        .allowsTightening(true)
                    Text("\(DayText.short(item.date)) · \(item.category) · \(item.source)")
                        .font(.caption)
                        .foregroundStyle(Theme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                    FlowLayout(horizontalSpacing: 6, verticalSpacing: 4) {
                        QuietTag("Pending", tone: .accent)
                        if !counted {
                            QuietTag("Not spending", tone: .neutral)
                        }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                HStack(alignment: .center, spacing: 12) {
                    CategoryBadge(category: item.category, size: 36)
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text(safeMerchant)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(Theme.ink)
                                .lineLimit(1)
                            Spacer(minLength: 8)
                            Text(amountText)
                                .font(.subheadline.weight(.semibold))
                                .monospacedDigit()
                                .foregroundStyle(amountColor)
                                .fixedSize(horizontal: true, vertical: false)
                        }
                        HStack(alignment: .center, spacing: 6) {
                            Text("\(DayText.short(item.date)) · \(item.category)")
                                .font(.caption)
                                .foregroundStyle(Theme.muted)
                                .lineLimit(1)
                            Spacer(minLength: 6)
                            QuietTag("Pending", tone: .accent)
                            if !counted {
                                QuietTag("Not spending", tone: .neutral)
                            }
                        }
                    }
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(safeMerchant), \(MaskedMoney.paymentAccessibility(item.amount, masked: privacyMasked)), pending, \(DayText.short(item.date)), \(item.category), \(item.source)")
    }

}

struct LedgerRow: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    let title: String
    let detail: String?
    let value: String
    let accessibilityValue: String
    var valueColor: Color = Theme.ink
    var emphasized: Bool = false
    var tag: (String, QuietTag.Tone)? = nil

    var body: some View {
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 4) {
                    Text(title)
                        .font(emphasized ? .body.weight(.semibold) : .body)
                        .foregroundStyle(emphasized ? Theme.ink : Theme.ink2)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(value)
                        .font(emphasized ? .body.weight(.semibold) : .body.weight(.medium))
                        .monospacedDigit()
                        .foregroundStyle(valueColor)
                        .lineLimit(1)
                        .minimumScaleFactor(0.5)
                        .allowsTightening(true)
                    if let detail, !detail.isEmpty {
                        Text(detail)
                            .font(.caption)
                            .foregroundStyle(Theme.muted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if let tag {
                        QuietTag(tag.0, tone: tag.1)
                    }
                }
            } else {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        Text(title)
                            .font(emphasized ? .subheadline.weight(.semibold) : .subheadline)
                            .foregroundStyle(emphasized ? Theme.ink : Theme.ink2)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 8)
                        Text(value)
                            .font(emphasized ? .subheadline.weight(.semibold) : .subheadline.weight(.medium))
                            .monospacedDigit()
                            .foregroundStyle(valueColor)
                            .multilineTextAlignment(.trailing)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    if let detail, !detail.isEmpty {
                        Text(detail)
                            .font(.caption)
                            .foregroundStyle(Theme.muted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if let tag {
                        QuietTag(tag.0, tone: tag.1)
                    }
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(combinedAccessibilityLabel)
    }

    private var combinedAccessibilityLabel: String {
        var segments = [title, accessibilityValue]
        if let detail, !detail.isEmpty {
            segments.append(detail)
        }
        if let tag {
            segments.append(tag.0)
        }
        return segments.joined(separator: ", ")
    }
}

// MARK: - Coming up day row

struct ComingUpDayRow: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.privacyMasked) private var privacyMasked
    let day: NowScreenModel.TimelineDay
    let today: String
    let phoneCheckedBillKeys: Set<String>
    var customReminderKeys: Set<String> = []
    var todayCashBalance: ComingUpRunningBalance? = nil
    var onTapCashNow: () -> Void = {}
    let onSelectEntry: (TimelineEntry) -> Void

    var body: some View {
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 8) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(day.label.map { "\($0.uppercased()) · \(DayText.shortMonth(day.date))" } ?? FinanceFormat.dayHeader(day.date))
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(dateColor)
                            .fixedSize(horizontal: false, vertical: true)
                            .opacity(isDayHeaderDimmed ? 0.62 : 1.0)
                        if day.isToday {
                            QuietTag("Today", tone: .accent)
                        }
                    }
                    if let todayCash = todayCashBalance {
                        todayCashBar(todayCash)
                    }
                    entriesContent
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                HStack(alignment: .top, spacing: 14) {
                    calendarTile
                        .opacity(isDayHeaderDimmed ? 0.62 : 1.0)
                        .accessibilityHidden(true)

                    VStack(alignment: .leading, spacing: 10) {
                        if day.isToday {
                            HStack(spacing: 6) {
                                QuietTag("Today", tone: .accent)
                                Text(DayText.long(day.date))
                                    .font(.caption)
                                    .foregroundStyle(Theme.muted)
                                    .lineLimit(1)
                            }
                        }
                        if let todayCash = todayCashBalance {
                            todayCashBar(todayCash)
                        }
                        entriesContent
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .padding(.horizontal, day.isNextPayday ? 12 : 0)
        .padding(.vertical, day.isNextPayday ? 11 : 2)
        .background(
            Group {
                if day.isNextPayday {
                    RoundedRectangle(cornerRadius: Theme.innerRadius, style: .continuous)
                        .fill(Theme.goodWash)
                } else {
                    Color.clear
                }
            }
        )
        .overlay(
            Group {
                if day.isNextPayday {
                    RoundedRectangle(cornerRadius: Theme.innerRadius, style: .continuous)
                        .strokeBorder(Theme.good.opacity(0.28), lineWidth: 0.75)
                }
            }
        )
    }

    /// Dim a past day's date tile only when every entry on that day is settled (nothing overdue or open).
    private var isDayHeaderDimmed: Bool {
        guard day.isPast && !day.isToday else { return false }
        return !day.entries.contains { row in
            !isEntryDimmed(row.value)
        }
    }

    private func isEntryDimmed(_ entry: TimelineEntry) -> Bool {
        if entry.done == true { return true }
        if entry.event == true && day.isPast && !day.isToday { return true }
        return false
    }

    private var calendarTile: some View {
        let shape = RoundedRectangle(cornerRadius: 11, style: .continuous)
        let fill: Color = {
            if day.isToday { return Theme.accent }
            if day.isNextPayday { return Theme.good.opacity(colorScheme == .dark ? 0.25 : 0.16) }
            return Theme.well.opacity(colorScheme == .dark ? 0.9 : 0.75)
        }()
        let topTextColor: Color = {
            if day.isToday { return colorScheme == .dark ? Theme.page.opacity(0.8) : Color.white.opacity(0.82) }
            if day.isNextPayday { return Theme.good }
            return Theme.muted
        }()
        let mainTextColor: Color = {
            if day.isToday { return colorScheme == .dark ? Theme.page : Color.white }
            if day.isNextPayday { return Theme.good }
            return Theme.ink
        }()

        return VStack(spacing: 1) {
            if let label = day.label {
                Text(label.uppercased())
                    .font(.system(size: 9.5, weight: .bold))
                    .foregroundStyle(topTextColor)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                Text(DayText.shortMonth(day.date))
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(mainTextColor)
            } else {
                Text(DayText.weekday(day.date).uppercased())
                    .font(.system(size: 9.5, weight: .bold))
                    .tracking(0.4)
                    .foregroundStyle(topTextColor)
                Text(DayText.dayOfMonth(day.date))
                    .font(.system(size: 18, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(mainTextColor)
            }
        }
        .frame(width: 48, height: 48)
        .background(fill, in: shape)
        .overlay(
            shape.strokeBorder(
                day.isToday ? Color.clear : Theme.line.opacity(0.5),
                lineWidth: 0.5
            )
        )
    }

    private var dateColor: Color {
        if day.isToday { return Theme.accent }
        if day.isNextPayday { return Theme.good }
        return Theme.ink
    }

    private func todayCashBar(_ cash: ComingUpRunningBalance) -> some View {
        let nowTint: Color = (!privacyMasked && cash.cashNow < 0) ? Theme.bad : Theme.good
        let startColor: Color = (!privacyMasked && cash.startingTodayCash < 0) ? Theme.bad : Theme.ink2
        let barWash: Color = (!privacyMasked && cash.cashNow < 0) ? Theme.badWash : Theme.goodWash
        let barStroke: Color = (!privacyMasked && cash.cashNow < 0) ? Theme.bad : Theme.good
        let holdLabel: String? = {
            guard !privacyMasked else { return nil }
            var pieces: [String] = []
            if cash.overdueUnpaidSum > 0 {
                pieces.append("−\(MaskedMoney.yen(cash.overdueUnpaidSum, masked: privacyMasked)) prior unpaid")
            }
            if cash.pastPendingInflowsSum > 0 {
                pieces.append("+\(MaskedMoney.yen(cash.pastPendingInflowsSum, masked: privacyMasked)) expected in")
            }
            guard !pieces.isEmpty else { return nil }
            return "After " + pieces.joined(separator: " · ")
        }()
        let holdAccessibilityText: String? = {
            guard !privacyMasked else { return nil }
            var pieces: [String] = []
            if cash.priorHeldSum > 0 {
                pieces.append("prior bills \(MaskedMoney.accessibility(cash.priorHeldSum, masked: privacyMasked))")
            }
            if cash.pastPendingInflowsSum > 0 {
                pieces.append("expected inflows \(MaskedMoney.accessibility(cash.pastPendingInflowsSum, masked: privacyMasked))")
            }
            guard !pieces.isEmpty else { return nil }
            return "adjusted for " + pieces.joined(separator: " and ") + ", starting today \(MaskedMoney.accessibility(cash.startingTodayCash, masked: privacyMasked))"
        }()
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)

        return Button(action: onTapCashNow) {
            VStack(alignment: .leading, spacing: 4) {
                if dynamicTypeSize.isAccessibilitySize {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Cash now · est.")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Theme.ink2)
                        Text(MaskedMoney.yen(cash.cashNow, masked: privacyMasked))
                            .font(.subheadline.weight(.bold))
                            .monospacedDigit()
                            .foregroundStyle(nowTint)
                    }
                    if let holdLabel {
                        Text("\(holdLabel): \(MaskedMoney.yen(cash.startingTodayCash, masked: privacyMasked))")
                            .font(.caption2)
                            .monospacedDigit()
                            .foregroundStyle(startColor)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                } else {
                    HStack(alignment: .center, spacing: 6) {
                        Circle()
                            .fill(nowTint)
                            .frame(width: 6, height: 6)
                            .accessibilityHidden(true)
                        Text("Cash now · est.")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Theme.ink2)
                        Spacer(minLength: 8)
                        Text(MaskedMoney.yen(cash.cashNow, masked: privacyMasked))
                            .font(.subheadline.weight(.bold))
                            .monospacedDigit()
                            .foregroundStyle(nowTint)
                        Image(systemName: "chevron.right")
                            .font(.system(size: 8.5, weight: .bold))
                            .foregroundStyle(Theme.ink2.opacity(0.75))
                            .accessibilityHidden(true)
                    }
                    if let holdLabel {
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text(holdLabel)
                                .font(.caption2)
                                .foregroundStyle(Theme.ink2)
                                .lineLimit(2)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 6)
                            Text(MaskedMoney.yen(cash.startingTodayCash, masked: privacyMasked))
                                .font(.caption2.weight(.semibold))
                                .monospacedDigit()
                                .foregroundStyle(startColor)
                                .fixedSize(horizontal: true, vertical: false)
                        }
                    }
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                barWash,
                in: shape
            )
            .overlay(
                shape.strokeBorder(
                    barStroke.opacity(colorScheme == .dark ? 0.28 : 0.22),
                    lineWidth: 0.6
                )
            )
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            "Cash now, \(MaskedMoney.accessibility(cash.cashNow, masked: privacyMasked))"
            + (holdAccessibilityText.map { ", \($0)" } ?? "")
        )
    }

    private func isInteractiveEntry(_ entry: TimelineEntry) -> Bool {
        if privacyMasked { return false }
        if entry.event != true { return true }
        if let id = entry.id, id.hasPrefix("rem:") { return true }
        return BillCheckoff.matches(entry, in: customReminderKeys)
    }

    @ViewBuilder
    private var entriesContent: some View {
        if day.entries.isEmpty {
            Text("Nothing scheduled")
                .font(.subheadline)
                .foregroundStyle(Theme.muted)
                .accessibilityLabel("Today, \(DayText.long(day.date)), nothing scheduled")
        } else {
            ForEach(day.entries) { row in
                let dimmed = isEntryDimmed(row.value)
                if isInteractiveEntry(row.value) {
                    Button {
                        onSelectEntry(row.value)
                    } label: {
                        timelineEntryRow(row.value, remainingBalance: row.remainingBalance, dimmed: dimmed)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                } else {
                    timelineEntryRow(row.value, remainingBalance: row.remainingBalance, dimmed: dimmed)
                }
            }
        }
    }

    private func timelineEntryRow(_ entry: TimelineEntry, remainingBalance: Int?, dimmed: Bool) -> some View {
        let isEvent = entry.event == true
        let isCardBilled = entry.cardBilled == true
        let moneyIn = entry.amount < 0 && entry.borrowed != true
        let isBorrowed = entry.borrowed == true
        let displayAmount = isCardBilled ? (entry.billedAmount ?? entry.amount) : entry.amount
        let amountText = (isEvent || displayAmount == 0) ? "" : MaskedMoney.payment(displayAmount, masked: privacyMasked)
        let titleColor: Color = dimmed ? Theme.ink2 : Theme.ink
        let amountColor: Color = {
            if isCardBilled { return Theme.muted }
            if dimmed { return Theme.ink2 }
            if privacyMasked { return Theme.ink }
            if isBorrowed { return Theme.bad }
            if moneyIn { return Theme.good }
            return Theme.ink
        }()

        let isPhoneChecked = entry.phoneChecked == true || BillCheckoff.matches(entry, in: phoneCheckedBillKeys)
        let isPastUnpaid = day.isPast && !day.isToday && entry.done != true && !isEvent && !isBorrowed && !isCardBilled && entry.amount > 0
        let daysOverdue: Int = {
            guard isPastUnpaid,
                  let todayNum = JST.dayNumber(today),
                  let entryNum = JST.dayNumber(entry.date) else { return 0 }
            return max(1, todayNum - entryNum)
        }()
        let inPostingGrace = isPastUnpaid && entry.match != nil && daysOverdue <= 3
        let tags: [(String, QuietTag.Tone)] = {
            var list: [(String, QuietTag.Tone)] = []
            if isPastUnpaid {
                list.append(inPostingGrace ? ("Not posted yet", .warn) : ("Overdue", .bad))
            }
            if isEvent { list.append(("Event", .accent)) }
            if isCardBilled { list.append(("On card bill", .neutral)) }
            if entry.payday == true { list.append(("Payday", .good)) }
            if entry.done == true {
                if isPhoneChecked {
                    list.append(("Paid on phone", .accent))
                } else if entry.noticePending == true {
                    list.append(("Payment notice", .accent))
                } else if isCardBilled {
                    list.append(("Charged", .good))
                } else {
                    let doneLabel = privacyMasked ? "Done" : entry.amount < 0 ? "Received" : (entry.amount > 0 ? "Paid" : "Done")
                    list.append((doneLabel, .neutral))
                }
            }
            if entry.borrowed == true { list.append(("Borrowed", .bad)) }
            if entry.estimate == true { list.append(("Estimate", .neutral)) }
            return list
        }()

        let balanceColor: Color = {
            guard let balance = remainingBalance else { return Theme.muted }
            if privacyMasked { return Theme.ink2.opacity(0.82) }
            if balance < 0 { return Theme.bad }
            if balance < 20_000 { return Theme.warnText }
            if moneyIn { return Theme.good }
            return Theme.ink2.opacity(0.82)
        }()

        let displayTitle = privacyMasked ? "Scheduled item" : entry.item

        return Group {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 4) {
                    Text(displayTitle)
                        .font(.body.weight(.semibold))
                        .foregroundStyle(titleColor)
                        .fixedSize(horizontal: false, vertical: true)
                    if !amountText.isEmpty {
                        Text(amountText)
                            .font(.body.weight(.semibold))
                            .monospacedDigit()
                            .foregroundStyle(amountColor)
                            .lineLimit(1)
                            .minimumScaleFactor(0.5)
                            .allowsTightening(true)
                    }
                    if !privacyMasked, let note = entry.note, !note.isEmpty {
                        Text(MaskedMoney.redactText(note, masked: privacyMasked))
                            .font(.caption)
                            .foregroundStyle(Theme.muted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if !tags.isEmpty {
                        FlowLayout(horizontalSpacing: 6, verticalSpacing: 4) {
                            ForEach(Array(tags.enumerated()), id: \.offset) { _, tag in
                                QuietTag(tag.0, tone: tag.1)
                            }
                        }
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 2)
                    }
                    if let balance = remainingBalance {
                        Text("Left after · \(MaskedMoney.yen(balance, masked: privacyMasked))")
                            .font(.caption2.weight(.semibold))
                            .monospacedDigit()
                            .foregroundStyle(balanceColor)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.top, 2)
                    }
                }
            } else {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text(displayTitle)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(titleColor)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 8)
                        if !amountText.isEmpty {
                            Text(amountText)
                                .font(.subheadline.weight(.semibold))
                                .monospacedDigit()
                                .foregroundStyle(amountColor)
                                .fixedSize(horizontal: true, vertical: false)
                        }
                    }
                    if !privacyMasked, let note = entry.note, !note.isEmpty {
                        Text(MaskedMoney.redactText(note, masked: privacyMasked))
                            .font(.caption)
                            .foregroundStyle(Theme.muted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if !tags.isEmpty {
                        FlowLayout(horizontalSpacing: 6, verticalSpacing: 4) {
                            ForEach(Array(tags.enumerated()), id: \.offset) { _, tag in
                                QuietTag(tag.0, tone: tag.1)
                            }
                        }
                        .padding(.top, 2)
                    }
                    if let balance = remainingBalance {
                        HStack(alignment: .firstTextBaseline, spacing: 5) {
                            Image(systemName: "arrow.turn.down.right")
                                .font(.system(size: 8.5, weight: .semibold))
                                .foregroundStyle(Theme.muted.opacity(0.6))
                                .accessibilityHidden(true)
                            Text("Left after")
                                .font(.caption2)
                                .foregroundStyle(Theme.muted)
                            Spacer(minLength: 8)
                            Text(MaskedMoney.yen(balance, masked: privacyMasked))
                                .font(.caption2.weight(.semibold))
                                .monospacedDigit()
                                .foregroundStyle(balanceColor)
                                .fixedSize(horizontal: true, vertical: false)
                        }
                        .padding(.top, 2)
                    }
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(entryAccessibilityLabel(entry, tags: tags.map(\.0), remainingBalance: remainingBalance))
    }

    private func entryAccessibilityLabel(_ entry: TimelineEntry, tags: [String], remainingBalance: Int?) -> String {
        var parts = [DayText.long(day.date), privacyMasked ? "Scheduled item" : entry.item]
        let displayAmount = entry.cardBilled == true ? (entry.billedAmount ?? entry.amount) : entry.amount
        if entry.event != true && displayAmount != 0 {
            parts.append(MaskedMoney.paymentAccessibility(displayAmount, masked: privacyMasked))
        }
        parts.append(contentsOf: tags)
        if !privacyMasked, let note = entry.note, !note.isEmpty {
            parts.append(MaskedMoney.redactText(note, masked: privacyMasked))
        }
        if let balance = remainingBalance {
            parts.append("left after \(MaskedMoney.accessibility(balance, masked: privacyMasked))")
        }
        return parts.joined(separator: ", ")
    }
}
