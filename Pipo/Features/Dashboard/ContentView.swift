import SwiftData
import SwiftUI
import WidgetKit

private enum DashboardPage: String, CaseIterable, Identifiable {
    case home = "Home"
    case goals = "Goals"
    case journey = "Journey"
    case profile = "Profile"

    var id: String { rawValue }

    var symbol: String {
        switch self {
        case .home: "house.fill"
        case .goals: "target"
        case .journey: "chart.bar.xaxis"
        case .profile: "person.crop.circle"
        }
    }
}

@MainActor
struct DashboardView: View {
    private let onCreateGoal: () -> Void
    private let onDeleteAccount: () -> Void
    private let onSignOut: () -> Void
    private let reminderPreference: PipoReminderPreference
    private let reminderMessage: String
    private let reminderPermissionPending: Bool
    private let remindersAvailable: Bool
    private let onReminderToggle: (Bool) -> Void
    private let onReminderTime: (Date) -> Void
    private let onSavingCompleted: (SavingTransaction, PersonalGoal, Int, Int, [PipoBadge], Bool) -> Void

    @Environment(\.modelContext) private var modelContext
    @Environment(AuthStateManager.self) private var authStateManager
    @Environment(NavigationManager.self) private var navigationManager
    @Environment(SubscriptionManager.self) private var subscriptionManager
    @Environment(\.scenePhase) private var scenePhase
    @Query(sort: \PersonalGoal.createdAt, order: .reverse)
    private var goals: [PersonalGoal]
    @Query(sort: \SavingTransaction.date, order: .reverse)
    private var transactions: [SavingTransaction]
    @Query private var profiles: [UserProfile]

    @State private var selectedPage = DashboardPage.home
    @State private var selectedGroupGoal: PersonalGoal?
    @State private var showingAchievements = false
    @State private var selectedJourneyRecord: SavingTransaction?
    @State private var showingPrivacyOverview = false
    @State private var mascotReply: String?
    @State private var goalToRecord: PersonalGoal?
    @State private var savingAmount = ""
    @State private var isShowingSaveConfirmation = false
    @State private var saveErrorMessage: String?
    @State private var savingInlineError: String?
    @State private var isSubmittingSaving = false
    @AccessibilityFocusState private var savingInlineErrorFocused: Bool
    @State private var completedSavingReward: (
        transaction: SavingTransaction,
        goal: PersonalGoal,
        xpEarned: Int,
        streakDays: Int,
        unlockedBadges: [PipoBadge],
        firstSparkEligible: Bool
    )?

    init(
        onCreateGoal: @escaping () -> Void,
        onDeleteAccount: @escaping () -> Void = {},
        onSignOut: @escaping () -> Void = {},
        reminderPreference: PipoReminderPreference = .disabled,
        reminderMessage: String = "",
        reminderPermissionPending: Bool = false,
        remindersAvailable: Bool = false,
        onReminderToggle: @escaping (Bool) -> Void = { _ in },
        onReminderTime: @escaping (Date) -> Void = { _ in },
        onSavingCompleted: @escaping (SavingTransaction, PersonalGoal, Int, Int, [PipoBadge], Bool) -> Void = {
            _, _, _, _, _, _ in
        }
    ) {
        self.onCreateGoal = onCreateGoal
        self.onDeleteAccount = onDeleteAccount
        self.onSignOut = onSignOut
        self.reminderPreference = reminderPreference
        self.reminderMessage = reminderMessage
        self.reminderPermissionPending = reminderPermissionPending
        self.remindersAvailable = remindersAvailable
        self.onReminderToggle = onReminderToggle
        self.onReminderTime = onReminderTime
        self.onSavingCompleted = onSavingCompleted
    }

    private var ownedGoals: [PersonalGoal] {
        AccountScope.visibleGoals(goals, userID: authStateManager.userID)
    }

    private var ownedTransactions: [SavingTransaction] {
        AccountScope.visibleTransactions(
            transactions, goals: ownedGoals, userID: authStateManager.userID
        )
    }

    private var activeGoals: [PersonalGoal] {
        ownedGoals.filter(\.canRecordSaving)
    }

    private var pausedGoals: [PersonalGoal] {
        ownedGoals.filter { $0.lifecycleState == .paused }
    }

    private var archivedGoals: [PersonalGoal] {
        ownedGoals.filter { $0.lifecycleState == .archived }
    }

    private var completedGoals: [PersonalGoal] {
        ownedGoals.filter { $0.lifecycleState == .completed }
    }

    private var focusGoal: PersonalGoal? {
        if let pinned = activeGoals.first(where: { $0.isFocusPreferred == true }) {
            return pinned
        }
        let personal = activeGoals.filter { !$0.isGroupGoal }
        // The most advanced active personal goal has priority over newer drafts.
        // Group goals are considered when no personal goal remains active.
        return (personal.isEmpty ? activeGoals : personal)
            .max { lhs, rhs in
                lhs.progress == rhs.progress
                    ? lhs.createdAt < rhs.createdAt
                    : lhs.progress < rhs.progress
            }
    }

    private var otherGoals: [PersonalGoal] {
        activeGoals.filter { $0.id != focusGoal?.id }
    }

    private var currentProfile: UserProfile? {
        UserProfile.existing(for: authStateManager.userID, in: profiles)
    }

    private var earnedBadgeCount: Int {
        let earned = Set(currentProfile?.unlockedBadgeIds ?? [])
        return PipoBadge.allCases.filter { earned.contains($0.rawValue) }.count
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    if ownedGoals.isEmpty && selectedPage == .home {
                        welcomeHeader
                        firstGoalWelcomeCard
                    } else {
                        switch selectedPage {
                        case .home:
                            welcomeHeader
                            homeDashboard
                        case .goals:
                            pageHeading("Saving goals", subtitle: "Every goal has its own pace.")
                            goalsPage
                        case .journey:
                            journeyPage
                        case .profile:
                            pageHeading("Your space", subtitle: "A little overview of your Pipo account.")
                            profilePage
                        }
                    }
                }
                .frame(maxWidth: 520)
                .frame(maxWidth: .infinity)
                .padding(.horizontal, 20)
                .padding(.top, 12)
                .padding(.bottom, 24)
            }
            .scrollBounceBehavior(.basedOnSize)
            .pipoPageTransition(value: selectedPage.rawValue)
            // Account and privacy controls must remain reachable even for
            // newly onboarded users who have not created a saving goal.
            bottomNavigation
        }
        .background(Color.white)
        .toolbar(.hidden, for: .navigationBar)
        .tint(PipoTheme.deepPink)
        .onAppear {
            updateWidgetSnapshot()
            openPendingDepositRequest()
            if navigationManager.consumeAchievementsRequest() {
                showingAchievements = true
            }
        }
        .onChange(of: makeWidgetSnapshot()) { _, snapshot in
            guard let snapshot, snapshot.ownerUserID == authStateManager.userID else { return }
            publishWidgetSnapshot(snapshot)
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { updateWidgetSnapshot() }
        }
        .onChange(of: navigationManager.isMilestonePresented) { _, isPresented in
            if !isPresented && navigationManager.consumeAchievementsRequest() {
                showingAchievements = true
            }
        }
        .onChange(of: navigationManager.pendingDepositGoalID) { _, goalID in
            guard goalID != nil else { return }
            openPendingDepositRequest()
        }
        .onChange(of: ownedGoals.map(\.id)) { _, _ in
            // A newly committed goal may arrive after the navigation callback.
            // Keep the pending request until SwiftData publishes this owner row.
            guard navigationManager.pendingDepositGoalID != nil else { return }
            openPendingDepositRequest()
        }
        .onChange(of: authStateManager.userID) { _, _ in
            // A presented sheet or deferred milestone cannot survive account switches.
            isShowingSaveConfirmation = false
            goalToRecord = nil
            savingAmount = ""
            savingInlineError = nil
            savingInlineErrorFocused = false
            saveErrorMessage = nil
            isSubmittingSaving = false
            selectedGroupGoal = nil
            showingAchievements = false
            selectedJourneyRecord = nil
            showingPrivacyOverview = false
            completedSavingReward = nil
            mascotReply = nil
            selectedPage = .home
            updateWidgetSnapshot()
        }
        .sheet(isPresented: $isShowingSaveConfirmation, onDismiss: clearPendingSaving) {
            if let goalToRecord,
               AccountScope.owns(goalToRecord, userID: authStateManager.userID),
               goalToRecord.canRecordSaving {
                saveConfirmation
                    .presentationDetents([.medium, .large])
            } else {
                ContentUnavailableView("Goal unavailable", systemImage: "lock.shield")
            }
        }
        .sheet(item: $selectedGroupGoal) { goal in
            if AccountScope.owns(goal, userID: authStateManager.userID) {
                groupGoalDetail(goal)
            } else {
                ContentUnavailableView("Goal unavailable", systemImage: "lock.shield")
            }
        }
        .sheet(isPresented: $showingAchievements) {
            achievementsSheet
        }
        .sheet(item: $selectedJourneyRecord) { record in
            if AccountScope.visibleTransactions(
                [record], goals: ownedGoals, userID: authStateManager.userID
            ).contains(where: { $0.id == record.id }) {
                journeyRecordDetail(record)
            } else {
                ContentUnavailableView("Entry unavailable", systemImage: "lock.shield")
            }
        }
        .sheet(isPresented: $showingPrivacyOverview) {
            privacyOverviewSheet
        }
        .alert(
            "Pipo",
            isPresented: Binding(
                get: { saveErrorMessage != nil },
                set: { if !$0 { saveErrorMessage = nil } }
            )
        ) {
            Button("OK", role: .cancel) {
                saveErrorMessage = nil
            }
        } message: {
            Text(saveErrorMessage ?? "")
        }
    }

    private var onboardingPersonalization: OnboardingPersonalization? {
        guard let userID = authStateManager.userID else { return nil }
        return OnboardingProfileStore.load(for: userID)
    }

    private var welcomeHeader: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 6) {
                    if !ownedGoals.isEmpty {
                        Text("YOUR SPACE")
                            .font(.system(size: 11, weight: .bold, design: .rounded))
                            .tracking(0.8)
                            .foregroundStyle(PipoTheme.deepPink)
                    }
                    Text(onboardingPersonalization.flatMap { $0.nickname.isEmpty ? nil : "Hey, \($0.nickname)!" } ?? "Pipo")
                        .font(.largeTitle.bold())
                        .foregroundStyle(PipoTheme.ink)
                        .accessibilityAddTraits(.isHeader)
                    Text(ownedGoals.isEmpty
                        ? (onboardingPersonalization?.motivation?.homeGreeting ?? "Little by little, it adds up.")
                        : "Your plans, your pace.")
                        .font(.subheadline)
                        .foregroundStyle(PipoTheme.muted)
                }
                Spacer(minLength: 4)
                PipoMascotView(
                    companion: .idle,
                    isPresented: !isShowingSaveConfirmation
                        && !navigationManager.isMilestonePresented
                        && saveErrorMessage == nil
                        && selectedGroupGoal == nil
                        && !showingAchievements
                        && selectedJourneyRecord == nil
                        && !showingPrivacyOverview,
                    onTap: {
                        mascotReply = mascotReply == nil ? "Small steps count, too." : nil
                    }
                )
                .frame(width: 97, height: 105)
                .accessibilityIdentifier("pipo.dashboard.mascot")
            }
            if let mascotReply, !ownedGoals.isEmpty {
                HStack(spacing: 8) {
                    Text(mascotReply)
                        .font(.footnote.weight(.medium))
                    Spacer()
                    Button("Dismiss") { self.mascotReply = nil }
                        .font(.footnote.weight(.semibold))
                }
                .foregroundStyle(PipoTheme.ink)
                .padding(12)
                .background(PipoTheme.palePink, in: RoundedRectangle(cornerRadius: 12))
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("pipo.dashboard.mascotReply")
                .transition(.opacity)
            }
        }
        .pipoAnimate(mascotReply != nil)
    }

    private func pageHeading(_ title: String, subtitle: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.largeTitle.bold()).foregroundStyle(PipoTheme.ink)
                .accessibilityAddTraits(.isHeader)
            Text(subtitle).font(.subheadline).foregroundStyle(PipoTheme.muted)
        }
        .padding(.vertical, 10)
    }

    private var firstGoalInvitation: String {
        switch onboardingPersonalization?.motivation {
        case .buildHabit:
            "Small steps start here."
        case .excitingGoal:
            "Big idea? Give it a place to grow."
        case .feelInControl:
            "Your plan, your pace."
        case .exploring:
            "Just looking around? That's fine too."
        case nil:
            "Whatever you're planning, start when you're ready."
        }
    }

    /// First-time home stays actionable and renders the approved V4 Empty B.
    /// The existing three-step guidance remains visible below the card.
    private var firstGoalWelcomeCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Your first saving goal")
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            PipoEmptyStateBCard(onCreate: onCreateGoal)
            Text(firstGoalInvitation)
                .font(.subheadline)
                .foregroundStyle(PipoTheme.muted)
            VStack(alignment: .leading, spacing: 10) {
                firstGoalStep("1", title: "Pick your goal")
                firstGoalStep("2", title: "Set a target and date")
                firstGoalStep("3", title: "Record progress as you save")
            }
            Text("Pipo tracks savings you record manually. It doesn't move money or verify bank balances.")
                .font(.footnote)
                .foregroundStyle(PipoTheme.muted)
                .accessibilityIdentifier("pipo.firstSave.homeDisclosure")
            Text("No rush. You can explore Pipo before creating a goal.")
                .font(.footnote)
                .foregroundStyle(PipoTheme.muted)
        }
        .accessibilityIdentifier("pipo.home.firstGoal")
    }

    private func firstGoalStep(_ number: String, title: String) -> some View {
        HStack(spacing: 12) {
            Text(number)
                .font(.caption.bold())
                .foregroundStyle(PipoTheme.deepPink)
                .frame(width: 26, height: 26)
                .background(PipoTheme.palePink, in: Circle())
                .accessibilityHidden(true)
            Text(title)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(PipoTheme.ink)
        }
        .accessibilityElement(children: .combine)
    }


    private var homeDashboard: some View {
        VStack(alignment: .leading, spacing: 16) {
            #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("-pipo-allcards-qa"),
               let focusGoal {
                PipoApprovedCardsGalleryQA(
                    goal: focusGoal,
                    groupGoal: ownedGoals.first(where: { $0.isGroupGoal }),
                    transactions: logs(for: focusGoal),
                    earnedIDs: Set(currentProfile?.unlockedBadgeIds ?? []),
                    onOpenCollection: { showingAchievements = true },
                    onCreateGoal: onCreateGoal,
                    onSeeJourney: { selectedPage = .journey }
                )
            }
            #endif
            if let focusGoal {
                featuredGoalCard(focusGoal)
                activityAndAchievements(for: focusGoal)
                sectionHeader("Other saving goals", action: otherGoals.isEmpty ? nil : "See all") {
                    selectedPage = .goals
                }
                if otherGoals.isEmpty {
                    Text("Your next goal can wait. Keep enjoying this one.")
                        .font(.subheadline)
                        .foregroundStyle(PipoTheme.muted)
                } else {
                    ForEach(otherGoals) { goal in
                        compactGoalRow(goal)
                    }
                }
                insightCard(for: focusGoal)
            } else {
                TicketCard {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Every goal has its moment.")
                            .font(.title3.bold())
                        Text(pausedGoals.isEmpty
                             ? "Your active goals are complete or archived. You can start another whenever you're ready."
                             : "Your plans are paused. Resume one from Saving goals when you're ready.")
                            .font(.subheadline)
                            .foregroundStyle(PipoTheme.muted)
                        Button("Create a saving goal", action: onCreateGoal)
                            .buttonStyle(PrimaryActionButtonStyle())
                    }
                }
            }
            if !pausedGoals.isEmpty {
                sectionHeader("Paused for now", action: "See all") {
                    selectedPage = .goals
                }
                ForEach(pausedGoals.prefix(2)) { goal in
                    compactGoalRow(goal)
                }
            }
            if !completedGoals.isEmpty {
                sectionHeader("Goals you reached", action: "See all") {
                    selectedPage = .goals
                }
                ForEach(completedGoals.prefix(2)) { goal in
                    PipoCompletionBCard(goal: goal) {
                        selectedPage = .journey
                    }
                }
            }
            if focusGoal != nil {
                Button("Create a saving goal", action: onCreateGoal)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(PipoTheme.deepPink)
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .accessibilityIdentifier("pipo.dashboard.createGoal")
            }
        }
    }

    private func isFirstSaveEligible(for goal: PersonalGoal) -> Bool {
        guard !goal.isGroupGoal, goal.canRecordSaving,
              goal.currentAmount == 0,
              currentProfile?.unlockedBadgeIds.contains(PipoBadge.firstSave.rawValue) != true
        else { return false }
        // A second empty goal is not a second account-wide first save.
        return ownedTransactions.isEmpty
    }

    private func spark(for goal: PersonalGoal, asOf date: Date = .now) -> PipoSparkPresentation? {
        PipoSparkGoalStatus.presentation(
            for: goal, transactions: ownedTransactions,
            userID: authStateManager.userID, asOf: date
        )
    }

    @ViewBuilder
    private func perGoalSparkChip(_ goal: PersonalGoal) -> some View {
        if goal.canRecordSaving && !goal.isGroupGoal {
            // Refresh as a saving period rolls over while the app is open.
            TimelineView(.periodic(from: .now, by: 15 * 60)) { context in
                if let presentation = spark(for: goal, asOf: context.date) {
                    PipoSparkChip(presentation: presentation)
                }
            }
        }
    }

    private func featuredGoalCard(_ goal: PersonalGoal) -> some View {
        VStack(alignment: .leading, spacing: 15) {
            HStack {
                Text("FOCUS GOAL")
                    .font(.caption2.bold())
                    .tracking(1)
                    .foregroundStyle(PipoTheme.deepPink)
                Spacer()
                Text(goal.isGroupGoal ? "GROUP" : rhythmTag(goal.rhythm))
                    .font(.caption2.bold())
                    .foregroundStyle(PipoTheme.deepPink)
            }

            focusGoalNavigation(for: goal)

            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    Text(money(goal.currentAmount, goal: goal))
                        .font(.title2.bold())
                        .foregroundStyle(PipoTheme.ink)
                    Text("/ " + money(goal.targetAmount, goal: goal))
                        .font(.caption)
                        .foregroundStyle(PipoTheme.muted)
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text(money(goal.currentAmount, goal: goal)).font(.title2.bold())
                    Text("of " + money(goal.targetAmount, goal: goal)).font(.footnote)
                }
                .foregroundStyle(PipoTheme.ink)
            }

            ProgressView(value: goal.progress)
                .tint(PipoTheme.pink)
                .accessibilityLabel("Saving goal progress")
                .accessibilityValue("\(Int(goal.progress * 100)) percent")

            HStack {
                Text("\(Int(goal.progress * 100))% complete")
                    .foregroundStyle(PipoTheme.deepPink)
                    .fontWeight(.semibold)
                Spacer(minLength: 8)
                Text("\(remainingMoney(for: goal)) left")
                    .foregroundStyle(PipoTheme.muted)
                    .multilineTextAlignment(.trailing)
            }
            .font(.caption)

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(goal.rhythm == .flexible ? "YOUR PACE" : "NEXT PLANNED")
                            .font(.caption2.bold())
                            .foregroundStyle(PipoTheme.muted)
                        if goal.rhythm == .flexible {
                            Text("Save when you can")
                                .font(.subheadline.weight(.semibold))
                        } else if let next = nextDepositDate(for: goal, lastSavingDate: nil) {
                            Text(next.formatted(date: .abbreviated, time: .omitted))
                                .font(.subheadline.weight(.semibold))
                        } else {
                            Text("Review your plan")
                                .font(.subheadline.weight(.semibold))
                        }
                    }
                    Spacer(minLength: 6)
                    if let amountText = plannedMoney(for: goal) {
                        Text(amountText)
                            .font(.subheadline.bold())
                            .multilineTextAlignment(.trailing)
                    }
                }
                .foregroundStyle(PipoTheme.ink)
            }
            .padding(12)
            .background(.white, in: RoundedRectangle(cornerRadius: 14))

            Button(isFirstSaveEligible(for: goal) ? "Record my first save" : "Record a saving") {
                beginRecording(goal)
            }
            .buttonStyle(PrimaryActionButtonStyle())
            .accessibilityIdentifier("pipo.dashboard.recordSaving")

            perGoalSparkChip(goal)

            if isFirstSaveEligible(for: goal) {
                Text("You can save later, too. Your goal will be here when you're ready.")
                    .font(.footnote)
                    .foregroundStyle(PipoTheme.muted)
                    .accessibilityIdentifier("pipo.firstSave.noPressure")
            }

            Text(goal.isGroupGoal
                 ? "Shared progress is recorded manually, not bank-verified."
                 : "Recorded by you, not a verified bank balance.")
                .font(.caption2)
                .foregroundStyle(PipoTheme.muted)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(PipoTheme.palePink, in: RoundedRectangle(cornerRadius: 24))
        // Individual actions provide their own accessibility identifiers.
    }

    private func activityAndAchievements(for goal: PersonalGoal) -> some View {
        HStack(spacing: 12) {
            Button {
                selectedPage = .journey
            } label: {
                metricCard(
                    label: goal.rhythm == .flexible ? "YOUR PACE" : "YOUR RHYTHM",
                    value: rhythmValue(for: goal),
                    hint: goal.rhythm == .flexible
                        ? "No streak required"
                        : "Recorded saving periods"
                )
            }
            .buttonStyle(PipoQuietButtonStyle())
            .accessibilityIdentifier("pipo.dashboard.rhythm")

            Button {
                showingAchievements = true
            } label: {
                metricCard(
                    label: "ACHIEVEMENTS",
                    value: "\(earnedBadgeCount) badges",
                    hint: "See your collection"
                )
            }
            .buttonStyle(PipoQuietButtonStyle())
            .accessibilityIdentifier("pipo.dashboard.achievements")
        }
        .frame(maxWidth: .infinity)
    }

    private func metricCard(label: String, value: String, hint: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label)
                .font(.caption2.bold())
                .foregroundStyle(PipoTheme.muted)
                .lineLimit(2)
            Text(value)
                .font(.title3.bold())
                .foregroundStyle(PipoTheme.ink)
                // Preserve the complete count at larger Dynamic Type sizes.
                .fixedSize(horizontal: false, vertical: true)
            Text(hint)
                .font(.caption2)
                .foregroundStyle(PipoTheme.muted)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(15)
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(minHeight: 106, alignment: .topLeading)
        .background(PipoTheme.cream, in: RoundedRectangle(cornerRadius: 18))
        .accessibilityElement(children: .combine)
    }

    private func rhythmValue(for goal: PersonalGoal) -> String {
        let count = SavingConsistency.consecutivePeriods(
            dates: logs(for: goal).map(\.date),
            rhythm: goal.rhythm,
            startDate: goal.startDate
        )
        if goal.rhythm == .flexible {
            let n = logs(for: goal).count
            return "\(n) \(n == 1 ? "save" : "saves")"
        }
        let unit: String
        switch goal.rhythm {
        case .daily: unit = count == 1 ? "day" : "days"
        case .weekly: unit = count == 1 ? "week" : "weeks"
        case .biWeekly: unit = count == 1 ? "period" : "periods"
        case .monthly: unit = count == 1 ? "month" : "months"
        case .flexible: unit = "saves"
        }
        return "\(count) \(unit)"
    }

    private func sectionHeader(_ title: String, action: String?, perform: @escaping () -> Void) -> some View {
        HStack(spacing: 8) {
            Text(title).font(.headline).foregroundStyle(PipoTheme.ink)
            Spacer(minLength: 4)
            if let action {
                Button(action, action: perform)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(PipoTheme.deepPink)
                    .frame(minHeight: 44)
            }
        }
    }

    /// A value-based NavigationLink participates directly in RootView's
    /// NavigationStack instead of relying on an imperative path mutation.
    /// Group goals retain their distinct local detail sheet.
    @ViewBuilder
    private func focusGoalNavigation(for goal: PersonalGoal) -> some View {
        if goal.isGroupGoal {
            Button {
                openGoal(goal)
            } label: {
                focusGoalNavigationLabel(for: goal)
            }
            .buttonStyle(PipoQuietButtonStyle())
            .accessibilityIdentifier("pipo.dashboard.focusGoal")
            .accessibilityLabel(focusGoalAccessibilitySummary(for: goal))
            .accessibilityHint("Opens goal details")
        } else {
            NavigationLink(value: Route.personalGoal(goal.id)) {
                focusGoalNavigationLabel(for: goal)
            }
            .buttonStyle(PipoQuietButtonStyle())
            .accessibilityIdentifier("pipo.dashboard.focusGoal")
            .accessibilityLabel(focusGoalAccessibilitySummary(for: goal))
            .accessibilityHint("Opens goal details")
        }
    }

    /// The featured goal is a separate action from Record a saving.
    /// VoiceOver needs the same account-owned status and manually recorded
    /// progress context that sighted users can read in the card.
    private func focusGoalAccessibilitySummary(for goal: PersonalGoal) -> String {
        let progressPercent = Int(goal.progress * 100)
        return "\(goal.title), \(goal.isGroupGoal ? "group" : "personal") saving goal, " +
            "\(goal.lifecycleState.title), \(money(goal.currentAmount, goal: goal)) recorded, " +
            "\(progressPercent) percent complete"
    }

    private func focusGoalNavigationLabel(for goal: PersonalGoal) -> some View {
        HStack {
            Text(goal.title)
                .font(.title3.bold())
                .multilineTextAlignment(.leading)
                .foregroundStyle(PipoTheme.ink)
            Spacer(minLength: 8)
            Image(systemName: "chevron.right")
                .font(.caption.bold())
                .foregroundStyle(PipoTheme.deepPink)
        }
        .frame(minHeight: 44)
        .contentShape(Rectangle())
    }

    private func compactGoalRow(_ goal: PersonalGoal) -> some View {
        Button {
            openGoal(goal)
        } label: {
            compactGoalRowLabel(goal)
        }
        .buttonStyle(PipoQuietButtonStyle())
        .contextMenu {
            goalLifecycleMenu(goal)
        }
        .accessibilityIdentifier("pipo.dashboard.goal.\(goal.id.uuidString)")
        .accessibilityLabel(
            "\(goal.title), \(goal.isGroupGoal ? "group" : "personal") saving goal, " +
            "\(goal.lifecycleState.title), \(money(goal.currentAmount, goal: goal)) recorded, " +
            "\(Int(goal.progress * 100)) percent complete" +
            (spark(for: goal).map { ". " + $0.accessibilityLabel } ?? "")
        )
        .accessibilityHint("Opens goal details. More actions are available.")
        // VoiceOver users must not need to discover a long-press context menu.
        // Keep these actions identical to the existing lifecycle menu.
        .accessibilityActions {
            if goal.canRecordSaving {
                Button("Make focus goal") { makeFocusGoal(goal) }
                Button("Pause goal") { changeLifecycle(of: goal, to: .paused) }
            }
            if goal.lifecycleState == .paused || goal.lifecycleState == .archived {
                Button("Resume goal") { changeLifecycle(of: goal, to: .active) }
            }
            if goal.lifecycleState == .active || goal.lifecycleState == .paused {
                Button("Archive goal") { changeLifecycle(of: goal, to: .archived) }
            }
        }
    }

    private func compactGoalRowLabel(_ goal: PersonalGoal) -> some View {
        let kind = goal.isGroupGoal ? "Group" : "Personal"
        let subtitle = "\(kind) · \(goal.lifecycleState.title) · \(money(goal.currentAmount, goal: goal)) recorded"
        let percentage = Int(goal.progress * 100)

        return HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 6) {
                Text(goal.title)
                    .font(.subheadline.bold())
                    .foregroundStyle(PipoTheme.ink)
                    .multilineTextAlignment(.leading)
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(PipoTheme.muted)
                    .multilineTextAlignment(.leading)
                    .lineLimit(2)
                perGoalSparkChip(goal)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 5) {
                Text("\(percentage)%")
                    .font(.headline.bold())
                    .foregroundStyle(PipoTheme.deepPink)
                Text("View goal")
                    .font(.caption2)
                    .foregroundStyle(PipoTheme.muted)
            }
        }
        .padding(14)
        .frame(minHeight: 80)
        .background(.white, in: RoundedRectangle(cornerRadius: 17))
        .overlay(RoundedRectangle(cornerRadius: 17).strokeBorder(PipoTheme.border))
        .contentShape(Rectangle())
    }

    @ViewBuilder
    private func goalLifecycleMenu(_ goal: PersonalGoal) -> some View {
        if goal.canRecordSaving {
            Button("Make focus goal", systemImage: "pin.fill") {
                makeFocusGoal(goal)
            }
            Button("Pause goal", systemImage: "pause.circle") {
                changeLifecycle(of: goal, to: .paused)
            }
        }
        if goal.lifecycleState == .paused || goal.lifecycleState == .archived {
            Button("Resume goal", systemImage: "play.circle") {
                changeLifecycle(of: goal, to: .active)
            }
        }
        if goal.lifecycleState == .active || goal.lifecycleState == .paused {
            Button("Archive goal", systemImage: "archivebox") {
                changeLifecycle(of: goal, to: .archived)
            }
        }
    }

    private func makeFocusGoal(_ goal: PersonalGoal) {
        guard AccountScope.owns(goal, userID: authStateManager.userID),
              goal.canRecordSaving else { return }
        let previous = ownedGoals.map { (goal: $0, flag: $0.isFocusPreferred) }
        for owned in ownedGoals { owned.isFocusPreferred = owned.id == goal.id }
        do {
            try modelContext.save()
            selectedPage = .home
            updateWidgetSnapshot()
        } catch {
            for old in previous { old.goal.isFocusPreferred = old.flag }
            saveErrorMessage = "Couldn't keep your focus goal. Please try again."
        }
    }

    private func changeLifecycle(of goal: PersonalGoal, to state: GoalLifecycleState) {
        guard AccountScope.owns(goal, userID: authStateManager.userID) else { return }
        let previous = goal.lifecycleRaw
        if goal.isGroupGoal, goal.lifecycleState == .archived, state == .active {
            let count = ownedGoals.filter {
                $0.id != goal.id && $0.isGroupGoal &&
                    PipoGroupCreatorCapacity.consumes(status: $0.lifecycleState.rawValue)
            }.count
            guard subscriptionManager.canCreateGoal(isGroup: true, activeCount: count) else {
                saveErrorMessage = "Your group goal capacity is full. Free a group slot before resuming this plan."
                return
            }
        }
        guard goal.transition(to: state) else { return }
        do {
            try modelContext.save()
            if !goal.canRecordSaving, goalToRecord?.id == goal.id {
                goalToRecord = nil
                isShowingSaveConfirmation = false
            }
            updateWidgetSnapshot()
        } catch {
            goal.lifecycleRaw = previous
            saveErrorMessage = "Couldn't update this goal. Please try again."
        }
    }

    private func insightCard(for goal: PersonalGoal) -> some View {
        let count = logs(for: goal).filter {
            Calendar.current.isDate($0.date, equalTo: .now, toGranularity: .month)
        }.count
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("A LITTLE INSIGHT")
                    .font(.caption2.bold())
                    .tracking(0.5)
                    .foregroundStyle(PipoTheme.deepPink)
                Spacer(minLength: 8)
                Text("Based on your logs")
                    .font(.caption2)
                    .foregroundStyle(PipoTheme.muted)
            }
            Text(count > 0 ? "You recorded \(count) \(count == 1 ? "save" : "saves") this month." : "Your plan is ready when you are.")
                .font(.subheadline.bold())
                .foregroundStyle(PipoTheme.ink)
            Text(count > 0
                 ? "Each contribution you record moves \(goal.title) forward."
                 : "No pressure. Record progress whenever you save.")
                .font(.footnote)
                .foregroundStyle(PipoTheme.muted)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(PipoTheme.border))
        .accessibilityIdentifier("pipo.dashboard.insight")
    }

    private var goalsPage: some View {
        VStack(alignment: .leading, spacing: 15) {
            Button("Create a saving goal", action: onCreateGoal)
                .buttonStyle(PrimaryActionButtonStyle())
            if !activeGoals.isEmpty {
                Text("IN PROGRESS").font(.caption.bold()).foregroundStyle(PipoTheme.muted)
                ForEach(activeGoals) { goal in compactGoalRow(goal) }
            }
            if !pausedGoals.isEmpty {
                Text("PAUSED").font(.caption.bold()).foregroundStyle(PipoTheme.muted)
                    .padding(.top, 10)
                ForEach(pausedGoals) { goal in compactGoalRow(goal) }
            }
            if !archivedGoals.isEmpty {
                Text("ARCHIVED").font(.caption.bold()).foregroundStyle(PipoTheme.muted)
                    .padding(.top, 10)
                ForEach(archivedGoals) { goal in compactGoalRow(goal) }
            }
            if !completedGoals.isEmpty {
                Text("COMPLETED").font(.caption.bold()).foregroundStyle(PipoTheme.muted)
                    .padding(.top, 10)
                ForEach(completedGoals) { goal in compactGoalRow(goal) }
            }
        }
    }

    private var journeyPage: some View {
        PipoJourneyWaveAView(
            goals: ownedGoals, transactions: ownedTransactions,
            ownerID: authStateManager.userID,
            earnedBadgeIDs: Set(currentProfile?.unlockedBadgeIds ?? []),
            onCreateGoal: onCreateGoal,
            onOpenGoal: { openGoal($0) },
            onOpenBadges: { showingAchievements = true },
            onOpenRecord: { selectedJourneyRecord = $0 }
        )
    }

    private func journeyRecordDetail(_ transaction: SavingTransaction) -> some View {
        NavigationStack {
            if let goal = ownedGoals.first(where: { $0.id == transaction.goalId }),
               AccountScope.visibleTransactions(
                   [transaction], goals: ownedGoals, userID: authStateManager.userID
               ).contains(where: { $0.id == transaction.id }) {
                let code = transaction.currencyCode ?? goal.effectiveCurrencyCode
                ScrollView {
                    VStack(alignment: .leading, spacing: 17) {
                        Text("Saved manually")
                            .font(.caption.bold())
                            .foregroundStyle(PipoTheme.deepPink)
                        Text(PipoGoalCurrency.display(
                            transaction.amount, code: code,
                            exactMinor: transaction.amountMinorUnits
                        ))
                        .font(.largeTitle.bold())
                        .foregroundStyle(PipoTheme.ink)
                        .accessibilityIdentifier("pipo.journey.recordDetail.amount")
                        LabeledContent("Goal", value: goal.title)
                        LabeledContent("Date", value: transaction.date.formatted(
                            date: .long, time: .shortened
                        ))
                        LabeledContent("Recorded XP", value: "\(transaction.xpEarned)")
                        Text("This is a saving you recorded yourself. Pipo doesn't verify or move money.")
                            .font(.footnote)
                            .foregroundStyle(PipoTheme.muted)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(22)
                }
                .navigationTitle("Saving detail")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { selectedJourneyRecord = nil }
                            .accessibilityIdentifier("pipo.journey.recordDetail.done")
                    }
                }
            } else {
                ContentUnavailableView("Entry unavailable", systemImage: "lock.shield")
            }
        }
    }

    private var profilePage: some View {
        VStack(alignment: .leading, spacing: 18) {
            TicketCard {
                VStack(alignment: .leading, spacing: 12) {
                    Text(onboardingPersonalization?.nickname.isEmpty == false
                         ? (onboardingPersonalization?.nickname ?? "")
                         : "Your Pipo profile")
                        .font(.title3.bold())
                    LabeledContent("Active goals", value: "\(activeGoals.count)")
                    LabeledContent("Completed goals", value: "\(completedGoals.count)")
                    HStack {
                        Text("Total XP")
                            .accessibilityIdentifier("pipo.dashboard.profile.xpLabel")
                        Spacer()
                        Text("\(currentProfile?.totalXP ?? 0)")
                            .fontWeight(.semibold)
                    }
                    LabeledContent("Level", value: "\(currentProfile?.currentLevel ?? 1)")
                }
                .font(.subheadline)
            }
            Text("Pipo doesn't move money. Your savings are recorded by you.")
                .font(.footnote)
                .foregroundStyle(PipoTheme.muted)
            Divider()
                .padding(.top, 6)
            VStack(alignment: .leading, spacing: 10) {
                Text("Saving reminders")
                    .font(.headline)
                    .foregroundStyle(PipoTheme.ink)
                Toggle("Remind me to save", isOn: Binding(get: { reminderPreference.enabled },
                    set: onReminderToggle))
                    .frame(minHeight: 44)
                    .disabled(reminderPermissionPending || !remindersAvailable)
                    .accessibilityIdentifier("pipo.profile.reminderToggle")
                if reminderPreference.enabled {
                    DatePicker("Reminder time", selection: Binding(get: {
                        Calendar.current.date(bySettingHour: reminderPreference.hour, minute: reminderPreference.minute,
                                              second: 0, of: Date()) ?? Date()
                    }, set: onReminderTime), displayedComponents: .hourAndMinute)
                        .frame(minHeight: 44)
                        .disabled(reminderPermissionPending || !remindersAvailable)
                        .accessibilityIdentifier("pipo.profile.reminderTime")
                }
                Text("A gentle reminder for your next scheduled personal saves. Flexible plans stay pressure-free. Open Pipo to refresh upcoming reminders.")
                    .font(.footnote)
                    .foregroundStyle(PipoTheme.muted)
                if !reminderMessage.isEmpty {
                    Text(reminderMessage)
                        .font(.footnote)
                        .foregroundStyle(PipoTheme.muted)
                        .accessibilityIdentifier("pipo.profile.reminderStatus")
                }
            }
            Divider()
            VStack(alignment: .leading, spacing: 10) {
                Text("Account & privacy")
                    .font(.headline)
                    .foregroundStyle(PipoTheme.ink)
                Text("Deleting your Pipo account permanently removes your saved goals, saving history and profile. This does not move or withdraw money.")
                    .font(.footnote)
                    .foregroundStyle(PipoTheme.muted)
                Button { showingPrivacyOverview = true } label: {
                    Label("Your data & privacy", systemImage: "hand.raised")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, 10)
                }
                .accessibilityIdentifier("pipo.profile.privacyInformation")
                Button(action: onSignOut) {
                    Label("Sign out", systemImage: "rectangle.portrait.and.arrow.right")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, 10)
                }
                .accessibilityIdentifier("pipo.profile.signOut")
                Button(role: .destructive, action: onDeleteAccount) {
                    Label("Delete my account", systemImage: "trash")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, 10)
                }
                .accessibilityIdentifier("pipo.profile.deleteAccount")
            }
        }
    }

    // In-app transparency is useful while the final public legal policy is
    // being verified. This summary is not a replacement for the App Store
    // privacy policy URL and must match the actual shipped SDK inventory.
    private var privacyOverviewSheet: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    Text("Your data in Pipo")
                        .font(.title2.bold())
                        .accessibilityAddTraits(.isHeader)
                    Text("Pipo helps you record your own savings. Pipo doesn't hold, move, or check real money.")
                        .foregroundStyle(PipoTheme.ink)
                    Text("What's saved")
                        .font(.headline)
                    Text("Your iPhone keeps your goals, contributions, progress, achievements, and optional personalization. Pipo may upload your personal goals and their entries to your account on Supabase. Group plans are device-local; a full cloud restore isn't available yet.")
                        .foregroundStyle(PipoTheme.muted)
                    Text("Your account")
                        .font(.headline)
                    Text("Email sign-in uses Supabase authentication. You can sign out or delete your account from Profile → Account & privacy. Deletion asks for explicit confirmation.")
                        .foregroundStyle(PipoTheme.muted)
                    Text("Before publishing")
                        .font(.headline)
                    Text("The full privacy policy and verified support information will be published before Pipo's App Store release.")
                        .foregroundStyle(PipoTheme.muted)
                }
                .font(.subheadline)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(24)
            }
            .navigationTitle("Privacy overview")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { showingPrivacyOverview = false }
                        .accessibilityIdentifier("pipo.privacy.done")
                }
            }
        }
    }

    // Approved Wave A collection: real earned IDs only; the current profile
    // does not store award timestamps, so never render the Figma sample dates.
    // Badge detail navigation remains Wave B (no fake tappable destinations).
    private var achievementsSheet: some View {
        let earned = Set(currentProfile?.unlockedBadgeIds ?? [])
        let earnedBadges = PipoBadge.allCases.filter { earned.contains($0.rawValue) }
        let lockedBadges = PipoBadge.allCases.filter { !earned.contains($0.rawValue) }
        let nextMilestone = [PipoBadge.quarterWay, .halfway, .almostThere, .goalAchieved]
            .first(where: { !earned.contains($0.rawValue) })
        return NavigationStack {
            ScrollView {
                // Collection is small and bounded; eager sizing avoids
                // late lazy-stack reflow hiding the milestone below the fold.
                VStack(alignment: .leading, spacing: 20) {
                    VStack(alignment: .leading, spacing: 7) {
                        Text("YOUR STORY")
                            .font(.caption2.bold())
                            .foregroundStyle(PipoTheme.deepPink)
                        Text("Achievements")
                            .font(.largeTitle.bold())
                            .foregroundStyle(PipoTheme.ink)
                            .accessibilityAddTraits(.isHeader)
                        Text("Small actions. Real recognition.")
                            .font(.subheadline)
                            .foregroundStyle(PipoTheme.muted)
                    }
                    TicketCard(style: .approvedCompact) {
                        VStack(alignment: .leading, spacing: 14) {
                            ViewThatFits(in: .horizontal) {
                                HStack {
                                    Text("YOUR COLLECTION")
                                        .foregroundStyle(PipoTheme.deepPink)
                                        .fixedSize(horizontal: true, vertical: false)
                                    Spacer(minLength: 8)
                                    Text("ALL TIME")
                                        .foregroundStyle(PipoTheme.muted)
                                        .fixedSize(horizontal: true, vertical: false)
                                }
                                VStack(alignment: .leading, spacing: 4) {
                                    Text("YOUR COLLECTION")
                                        .foregroundStyle(PipoTheme.deepPink)
                                    Text("ALL TIME")
                                        .foregroundStyle(PipoTheme.muted)
                                }
                            }
                            .font(.caption2.bold())
                            Text("\(earnedBadges.count) earned badges")
                                .font(.headline.bold())
                                .foregroundStyle(PipoTheme.ink)
                            if earnedBadges.isEmpty {
                                Text("Your first badge is waiting for a recorded saving.")
                                    .font(.subheadline)
                                    .foregroundStyle(PipoTheme.muted)
                                    .fixedSize(horizontal: false, vertical: true)
                            } else {
                                LazyVGrid(
                                    columns: [GridItem(.adaptive(minimum: 125), spacing: 10)],
                                    spacing: 10
                                ) {
                                    ForEach(earnedBadges) { badge in
                                        VStack(spacing: 8) {
                                            Image("PipoBadge_\(badge.rawValue)")
                                                .resizable()
                                                .scaledToFit()
                                                .frame(height: 86)
                                                .accessibilityHidden(true)
                                            Text(badge.title)
                                                .font(.subheadline.bold())
                                                .foregroundStyle(PipoTheme.ink)
                                                .multilineTextAlignment(.center)
                                                .fixedSize(horizontal: false, vertical: true)
                                            Text("Earned")
                                                .font(.caption)
                                                .foregroundStyle(PipoTheme.muted)
                                        }
                                        .frame(maxWidth: .infinity, minHeight: 140)
                                        .padding(10)
                                        .background(PipoTheme.palePink,
                                                    in: RoundedRectangle(cornerRadius: 14))
                                        .accessibilityElement(children: .ignore)
                                        .accessibilityLabel("\(badge.title), earned. \(badge.description)")
                                    }
                                }
                            }
                            Text("These badges came from your recorded saving activity.")
                                .font(.footnote)
                                .foregroundStyle(PipoTheme.muted)
                        }
                    }
                    Text("\(earnedBadgeCount) of \(PipoBadge.allCases.count) badges collected")
                        .font(.subheadline)
                        .foregroundStyle(PipoTheme.muted)
                        .accessibilityIdentifier("pipo.achievements.count")
                    if let milestone = nextMilestone {
                        VStack(alignment: .leading, spacing: 12) {
                            Text("NEXT MILESTONE")
                                .font(.caption.bold())
                                .foregroundStyle(PipoTheme.muted)
                            Text(milestone.title)
                                .font(.headline.bold())
                                .foregroundStyle(PipoTheme.ink)
                                .fixedSize(horizontal: false, vertical: true)
                            Text("Not earned. Keep going in your own time.")
                                .font(.subheadline)
                                .foregroundStyle(PipoTheme.muted)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityElement(children: .contain)
                        .accessibilityIdentifier("pipo.achievements.nextMilestone")
                    }
                    if !lockedBadges.isEmpty {
                        Text("MORE TO DISCOVER")
                            .font(.caption.bold())
                            .foregroundStyle(PipoTheme.muted)
                        ForEach(lockedBadges) { badge in
                            HStack(spacing: 12) {
                                Image("PipoBadge_\(badge.rawValue)")
                                    .resizable()
                                    .scaledToFit()
                                    .frame(width: 62, height: 62)
                                    .opacity(0.3)
                                    .accessibilityHidden(true)
                                VStack(alignment: .leading, spacing: 5) {
                                    Text(badge.title)
                                        .font(.subheadline.bold())
                                        .foregroundStyle(PipoTheme.ink)
                                    Text(badge.description)
                                        .font(.caption)
                                        .foregroundStyle(PipoTheme.muted)
                                        .fixedSize(horizontal: false, vertical: true)
                                    Text(badge.isImplemented ? "Locked" : "Coming later")
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(PipoTheme.muted)
                                }
                                Spacer(minLength: 0)
                                Image(systemName: "lock.fill")
                                    .foregroundStyle(PipoTheme.muted)
                                    .accessibilityHidden(true)
                            }
                            .padding(12)
                            .background(PipoTheme.cream,
                                        in: RoundedRectangle(cornerRadius: 16))
                            .accessibilityElement(children: .combine)
                            .accessibilityLabel("\(badge.title). \(badge.isImplemented ? "Locked" : "Coming later"). \(badge.description)")
                        }
                    }
                    Text("Some badge designs belong to future features. No rewards are granted just by viewing this page.")
                        .font(.footnote)
                        .foregroundStyle(PipoTheme.muted)
                }
                .padding(.horizontal, 20)
                .padding(.top, 20)
                // The collection, milestone and locked rows must scroll fully
                // above the home indicator on compact and large-text screens.
                .padding(.bottom, 56)
                .frame(maxWidth: 520)
                .frame(maxWidth: .infinity)
            }
            .scrollBounceBehavior(.basedOnSize)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { showingAchievements = false }
                }
            }
        }
    }

    private func groupGoalDetail(_ goal: PersonalGoal) -> some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text(goal.title)
                        .font(.title2.bold())
                        .accessibilityAddTraits(.isHeader)
                    Text("Group saving · manually recorded progress")
                        .font(.subheadline)
                        .foregroundStyle(PipoTheme.muted)
                    PipoPlanOverviewBCard(
                        goal: goal,
                        preparedMembers: goal.groupDetails.flatMap {
                            try? JSONDecoder().decode(GroupPlanDetails.self, from: $0)
                        }?.preparedMembers ?? []
                    )
                    LabeledContent("Status", value: goal.lifecycleState.title)
                    LabeledContent("Target date", value: goal.targetDate.formatted(date: .abbreviated, time: .omitted))
                        .font(.subheadline)
                    Text("This screen shows recorded goal progress, not verified contributions from individual members.")
                        .font(.footnote)
                        .foregroundStyle(PipoTheme.muted)
                    if goal.canRecordSaving {
                        Button("Pause group goal") {
                            changeLifecycle(of: goal, to: .paused)
                        }
                        .accessibilityIdentifier("pipo.goal.pause")
                    } else if goal.lifecycleState == .paused || goal.lifecycleState == .archived {
                        Button("Resume group goal") {
                            changeLifecycle(of: goal, to: .active)
                        }
                        .accessibilityIdentifier("pipo.goal.resume")
                    }
                }
                .padding(20)
            }
            .navigationTitle("Group goal")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { selectedGroupGoal = nil }
                }
            }
        }
    }

    private func openGoal(_ goal: PersonalGoal) {
        guard AccountScope.owns(goal, userID: authStateManager.userID) else { return }
        if goal.isGroupGoal {
            selectedGroupGoal = goal
        } else {
            navigationManager.navigate(to: .personalGoal(goal.id))
        }
    }

    private func beginRecording(_ goal: PersonalGoal) {
        guard AccountScope.owns(goal, userID: authStateManager.userID),
              goal.canRecordSaving else { return }
        goalToRecord = goal
        savingAmount = ""
        savingInlineError = nil
        isShowingSaveConfirmation = true
    }

    private func rhythmTag(_ rhythm: SavingRhythm) -> String {
        switch rhythm {
        case .daily: "DAILY"
        case .weekly: "WEEKLY"
        case .biWeekly: "EVERY 2 WEEKS"
        case .monthly: "MONTHLY"
        case .flexible: "FLEXIBLE"
        }
    }

    private func money(_ amount: Double, goal: PersonalGoal) -> String {
        PipoGoalCurrency.display(amount, code: goal.effectiveCurrencyCode,
            exactMinor: amount == goal.targetAmount ? goal.exactTargetMinor :
                amount == goal.currentAmount ? goal.exactRecordedMinor : nil)
    }

    private func remainingMoney(for goal: PersonalGoal) -> String {
        if let minor = goal.exactRemainingMinor {
            return PipoGoalCurrency.formatted(minor, code: goal.effectiveCurrencyCode)
        }
        return money(goal.remainingAmount, goal: goal)
    }

    private func money(_ amount: Double) -> String {
        "Rp" + amount.formatted(
            .number.precision(.fractionLength(0)).locale(Locale(identifier: "id_ID"))
        )
    }

    private func logs(for goal: PersonalGoal) -> [SavingTransaction] {
        guard AccountScope.owns(goal, userID: authStateManager.userID) else { return [] }
        return ownedTransactions.filter { $0.goalId == goal.id }
    }

    private func plannedMoney(for goal: PersonalGoal) -> String? {
        guard goal.rhythm != .flexible else { return nil }
        if let amount = goal.plannedContributionOverride, amount > 0 {
            return PipoGoalCurrency.formatted(Int64(amount), code: goal.effectiveCurrencyCode)
        }
        guard !goal.isGroupGoal,
              let targetMinor = goal.exactTargetMinor,
              targetMinor > 0,
              let scheduledTarget = Int(exactly: targetMinor) else { return nil }
        return PersonalSavingSchedule(
            targetAmount: scheduledTarget,
            startDate: goal.startDate,
            targetDate: goal.targetDate,
            rhythm: goal.rhythm,
            preferredDay: goal.preferredSavingDay
        ).map { PipoGoalCurrency.formatted(Int64($0.amount), code: goal.effectiveCurrencyCode) }
    }

    private var bottomNavigation: some View {
        HStack(spacing: 0) {
            ForEach(DashboardPage.allCases) { page in
                Button {
                    guard selectedPage != page else { return }
                    selectedPage = page
                    mascotReply = nil
                } label: {
                    VStack(spacing: 5) {
                        Image(systemName: page.symbol)
                            .font(.system(size: 18, weight: .medium))
                            .pipoTabSelection(selectedPage == page)
                        Text(page.rawValue)
                            .font(.caption2.weight(selectedPage == page ? .bold : .medium))
                    }
                    .foregroundStyle(selectedPage == page ? PipoTheme.deepPink : PipoTheme.muted)
                    .frame(maxWidth: .infinity, minHeight: 52)
                    .contentShape(Rectangle())
                }
                .buttonStyle(PipoQuietButtonStyle())
                .accessibilityAddTraits(selectedPage == page ? .isSelected : [])
                .accessibilityIdentifier("pipo.dashboard.tab.\(page.rawValue.lowercased())")
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 8)
        .background(.white)
        .overlay(alignment: .top) {
            Rectangle().fill(PipoTheme.border).frame(height: 1)
        }
    }

    /// First Save V1: a branded native sheet, not a generic editable Form.
    /// Keep the amount editable and locally owned. This screen never moves
    /// money and a failed SwiftData save must retain the user's typed value.
    private var saveConfirmation: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Record a saving")
                            .font(.system(size: 28, weight: .bold, design: .rounded))
                            .foregroundStyle(PipoTheme.ink)
                            .accessibilityAddTraits(.isHeader)
                        Text(goalToRecord?.rhythm == .flexible
                             ? "Log an amount whenever it works for you. No saving day is required."
                             : "Already saved money? Let's log that progress.")
                            .font(.subheadline)
                            .foregroundStyle(PipoTheme.muted)
                    }

                    VStack(alignment: .leading, spacing: 8) {
                        Text("AMOUNT (\(goalToRecord?.effectiveCurrencyCode ?? "IDR"))")
                            .font(.caption2.bold())
                            .foregroundStyle(PipoTheme.muted)
                        HStack(spacing: 10) {
                            Text(goalToRecord?.effectiveCurrencyCode == "IDR"
                                 ? "Rp" : (goalToRecord?.effectiveCurrencyCode ?? "IDR"))
                                .font(.title3.bold())
                                .foregroundStyle(PipoTheme.ink)
                                .accessibilityHidden(true)
                            TextField(
                                "Amount in " + (goalToRecord?.effectiveCurrencyCode ?? "IDR"),
                                text: $savingAmount
                            )
                            .font(.title3.bold())
                            .foregroundStyle(PipoTheme.ink)
                            .keyboardType(.decimalPad)
                            .accessibilityIdentifier("pipo.currency.recordSavingAmount")
                            .onChange(of: savingAmount) { _, _ in
                                savingInlineError = nil
                            }
                        }
                        .padding(.horizontal, 16)
                        .frame(minHeight: 64)
                        .background(Color(.secondarySystemGroupedBackground),
                                    in: RoundedRectangle(cornerRadius: 16))
                    }

                    if let goalToRecord {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("GOAL")
                                .font(.caption2.bold())
                                .foregroundStyle(PipoTheme.muted)
                            Text(goalToRecord.title)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(PipoTheme.ink)
                                .frame(maxWidth: .infinity, minHeight: 50,
                                       alignment: .leading)
                                .padding(.horizontal, 16)
                                .background(Color(.secondarySystemGroupedBackground),
                                            in: RoundedRectangle(cornerRadius: 14))
                            if goalToRecord.rhythm == .flexible {
                                Text("Flexible goal · no saving schedule or streak required.")
                                    .font(.footnote)
                                    .foregroundStyle(PipoTheme.muted)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .accessibilityIdentifier("pipo.flex.v2.manualPace")
                            }
                        }
                    }

                    Text("Pipo records savings you make elsewhere. No money moves here, and bank balances aren't verified.")
                        .font(.footnote)
                        .foregroundStyle(PipoTheme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(14)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(PipoTheme.palePink,
                                    in: RoundedRectangle(cornerRadius: 14))
                        .accessibilityIdentifier("pipo.firstSave.manualDisclosure")

                    if let savingInlineError {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(savingInlineError)
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(.red)
                                .fixedSize(horizontal: false, vertical: true)
                                .accessibilityFocused($savingInlineErrorFocused)
                                .accessibilityIdentifier("pipo.firstSave.saveError")
                            Text("Your amount is still here. You can retry or cancel.")
                                .font(.footnote)
                                .foregroundStyle(PipoTheme.muted)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .padding(.horizontal, 24)
                .padding(.top, 26)
                .padding(.bottom, 12)
                .frame(maxWidth: 560)
                .frame(maxWidth: .infinity)
            }
            .scrollDismissesKeyboard(.interactively)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                VStack(spacing: 8) {
                    Button("Save") { confirmSaving() }
                        .buttonStyle(PrimaryActionButtonStyle())
                        .disabled(parsedSavingAmount == nil
                                  || goalToRecord?.canRecordSaving != true
                                  || isSubmittingSaving || completedSavingReward != nil)
                        .frame(minHeight: 48)
                        .accessibilityHint("Record the amount you've already saved, without moving money")
                    Button("Cancel") { isShowingSaveConfirmation = false }
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(PipoTheme.muted)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .padding(.horizontal, 24)
                .padding(.top, 12)
                .padding(.bottom, 8)
                .background(.white)
            }
            .background(.white)
            .navigationTitle("Record a saving")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar(.hidden, for: .navigationBar)
        }
    }

    private var parsedSavingMinor: Int64? {
        guard let goalToRecord else { return nil }
        return PipoGoalCurrency.parseMinor(
            savingAmount, code: goalToRecord.effectiveCurrencyCode
        )
    }

    private var parsedSavingAmount: Double? {
        guard let goalToRecord, let minor = parsedSavingMinor else { return nil }
        return NSDecimalNumber(decimal:
            PipoGoalCurrency.decimal(minor, code: goalToRecord.effectiveCurrencyCode)
        ).doubleValue
    }

    private func confirmSaving() {
        guard !isSubmittingSaving, completedSavingReward == nil else { return }
        isSubmittingSaving = true
        defer { isSubmittingSaving = false }
        savingInlineError = nil
        guard let goal = goalToRecord,
              let userID = authStateManager.userID,
              authStateManager.authState == .authenticated,
              AccountScope.owns(goal, userID: userID),
              goal.canRecordSaving,
              let amount = parsedSavingAmount,
              let exactMinor = parsedSavingMinor,
              let oldExactMinor = goal.exactRecordedMinor,
              exactMinor > 0 else {
            savingInlineError = "This saving couldn't be verified. Check the amount and goal."
            savingInlineErrorFocused = true
            return
        }

        let existingProfile = UserProfile.existing(for: userID, in: profiles)
        let profile = existingProfile ?? UserProfile(userID: userID)
        let previousCurrentAmount = goal.currentAmount
        let previousRecordedMinorUnits = goal.recordedMinorUnits
        let (nextMinorUnits, minorOverflow) = oldExactMinor.addingReportingOverflow(exactMinor)
        guard !minorOverflow,
              nextMinorUnits >= 0,
              PipoGoalCurrency.decimal(nextMinorUnits, code: goal.effectiveCurrencyCode)
                <= PipoGoalCurrency.serverMaximum
        else {
            savingInlineError = "This amount would exceed the supported goal limit."
            savingInlineErrorFocused = true
            return
        }
        let previousTotalXP = profile.totalXP
        let previousCurrentLevel = profile.currentLevel
        let previousStreakDays = profile.streakDays
        let previousLastSavingDate = profile.lastSavingDate
        let previousUserID = profile.userID
        let previousBadges = profile.unlockedBadgeIds
        let priorGoalTransactions = logs(for: goal)
        let transaction: SavingTransaction
        let newlyUnlocked: [PipoBadge]

        do {
            profile.userID = userID
            transaction = try GamificationManager().recordSaving(
                amount: amount,
                goal: goal,
                profile: profile,
                priorTransactions: priorGoalTransactions
            )
            transaction.userID = userID
            transaction.currencyCode = goal.effectiveCurrencyCode
            transaction.amountMinorUnits = exactMinor
            goal.recordedMinorUnits = nextMinorUnits
            goal.currentAmount = NSDecimalNumber(decimal:
                PipoGoalCurrency.decimal(nextMinorUnits, code: goal.effectiveCurrencyCode)
            ).doubleValue
            newlyUnlocked = AchievementEngine.grant(
                profile: profile, goal: goal, transaction: transaction,
                history: ownedTransactions, previousAmount: previousCurrentAmount
            )
        } catch {
            profile.userID = previousUserID
            goal.currentAmount = previousCurrentAmount
            goal.recordedMinorUnits = previousRecordedMinorUnits
            profile.totalXP = previousTotalXP
            profile.currentLevel = previousCurrentLevel
            profile.streakDays = previousStreakDays
            profile.lastSavingDate = previousLastSavingDate
            profile.unlockedBadgeIds = previousBadges
            savingInlineError = "Couldn't record this saving. Your amount is still here. Try again."
            savingInlineErrorFocused = true
            return
        }

        if existingProfile == nil {
            modelContext.insert(profile)
        }
        modelContext.insert(transaction)
        do {
            #if DEBUG
            // Only the isolated synthetic QA account can force a failed write.
            if ProcessInfo.processInfo.arguments.contains("-pipo-global-currency-qa")
                && ProcessInfo.processInfo.arguments.contains("-pipo-first-save-force-persist-error") {
                throw NSError(domain: "PipoFirstSaveSyntheticQA", code: 40)
            }
            #endif
            try modelContext.save()
        } catch {
            modelContext.delete(transaction)
            profile.userID = previousUserID
            goal.currentAmount = previousCurrentAmount
            goal.recordedMinorUnits = previousRecordedMinorUnits
            profile.totalXP = previousTotalXP
            profile.currentLevel = previousCurrentLevel
            profile.streakDays = previousStreakDays
            profile.lastSavingDate = previousLastSavingDate
            profile.unlockedBadgeIds = previousBadges
            if existingProfile == nil {
                modelContext.delete(profile)
            }
            savingInlineError = "Couldn't record this saving. Your amount is still here. Try again."
            savingInlineErrorFocused = true
            return
        }

        // Only an actually committed first scheduled-period entry may present
        // First Spark. Never infer this from goal creation or a badge alone.
        let firstSparkEligible = PipoFirstSparkEligibility.forCommittedFirstPeriod(
            transaction, goal: goal, ownerID: userID,
            priorTransactions: priorGoalTransactions
        )
        completedSavingReward = (
            transaction,
            goal,
            transaction.xpEarned,
            profile.streakDays,
            newlyUnlocked,
            firstSparkEligible
        )
        updateWidgetSnapshot(latestTransaction: transaction)
        isShowingSaveConfirmation = false
    }

    private func openPendingDepositRequest() {
        guard let goalID = navigationManager.pendingDepositGoalID else { return }
        guard let ownerID = authStateManager.userID else {
            _ = navigationManager.consumeDepositRequest()
            return
        }
        // Do not consume a freshly created goal request while SwiftData @Query
        // is still updating. We retry on the ownedGoals ID change above.
        guard let goal = ownedGoals.first(where: { $0.id == goalID }) else { return }
        guard AccountScope.owns(goal, userID: ownerID),
              !goal.isGroupGoal, goal.canRecordSaving else {
            _ = navigationManager.consumeDepositRequest()
            saveErrorMessage = "That personal goal is no longer active."
            return
        }
        _ = navigationManager.consumeDepositRequest()
        goalToRecord = goal
        savingAmount = ""
        savingInlineError = nil
        isShowingSaveConfirmation = true
    }

    private func makeWidgetSnapshot(latestTransaction: SavingTransaction? = nil) -> WidgetSnapshot? {
        guard let userID = authStateManager.userID else { return nil }
        let profile = currentProfile
        let goal = (focusGoal?.isGroupGoal == false ? focusGoal : nil)
            ?? activeGoals.first(where: { !$0.isGroupGoal })
        let widgetHistory: [SavingTransaction] = goal.map { goal in
            var history = logs(for: goal)
            if let latestTransaction,
               latestTransaction.userID == userID,
               latestTransaction.goalId == goal.id,
               !history.contains(where: { $0.id == latestTransaction.id }) {
                // @Query can publish after the save callback; include it once now.
                history.append(latestTransaction)
            }
            return history
        } ?? []
        let lastSavingDate = widgetHistory.map(\.date).max()

        return WidgetSnapshot(
            streakDays: goal.map {
                SavingConsistency.consecutivePeriods(
                    dates: widgetHistory.map(\.date),
                    rhythm: $0.rhythm, startDate: $0.startDate
                )
            } ?? 0,
            totalXP: profile?.totalXP ?? 0,
            currentLevel: profile?.currentLevel ?? 1,
            goalID: goal?.id,
            goalTitle: goal?.title,
            goalProgress: goal?.progress ?? 0,
            nextDepositDate: goal.flatMap {
                nextDepositDate(for: $0, lastSavingDate: lastSavingDate)
            },
            ownerUserID: userID,
            consistencyUnit: goal.flatMap { goal in
                switch goal.rhythm {
                case .daily: "day"
                case .weekly: "week"
                case .biWeekly: "2-week period"
                case .monthly: "month"
                case .flexible: nil
                }
            },
            recordedCount: widgetHistory.count
        )

    }

    private func updateWidgetSnapshot(latestTransaction: SavingTransaction? = nil) {
        guard let snapshot = makeWidgetSnapshot(latestTransaction: latestTransaction) else { return }
        publishWidgetSnapshot(snapshot)
    }

    private func publishWidgetSnapshot(_ snapshot: WidgetSnapshot) {
        guard let owner = snapshot.ownerUserID, authStateManager.userID == owner else { return }
        do {
            try WidgetSharedData.activate(userID: owner)
            try WidgetSharedData.save(snapshot)
        } catch {
            saveErrorMessage = "The widget could not update: \(error.localizedDescription)"
        }
        WidgetCenter.shared.reloadAllTimelines()
    }

    private func nextDepositDate(for goal: PersonalGoal, lastSavingDate: Date?) -> Date? {
        guard let next = DashboardSchedule.nextDate(for: goal, asOf: .now) else { return nil }
        // A contribution on the scheduled day counts for that planned period.
        // Extra early contributions do not silently move the selected weekday.
        if let lastSavingDate, Calendar.current.isDate(lastSavingDate, inSameDayAs: next) {
            let followingDay = Calendar.current.date(byAdding: .day, value: 1, to: next) ?? next
            return DashboardSchedule.nextDate(for: goal, asOf: followingDay)
        }
        return next
    }

    private func clearPendingSaving() {
        if let reward = completedSavingReward,
           reward.transaction.userID == authStateManager.userID,
           AccountScope.owns(reward.goal, userID: authStateManager.userID) {
            onSavingCompleted(
                reward.transaction,
                reward.goal,
                reward.xpEarned,
                reward.streakDays,
                reward.unlockedBadges,
                reward.firstSparkEligible
            )
            completedSavingReward = nil
        }
        goalToRecord = nil
        savingAmount = ""
        savingInlineError = nil
        savingInlineErrorFocused = false
    }
}

#Preview {
    NavigationStack {
        DashboardView(onCreateGoal: {})
    }
    .environment(AuthStateManager())
    .environment(NavigationManager())
    .environment(SubscriptionManager())
    .modelContainer(
        for: [PersonalGoal.self, SubItem.self, SavingTransaction.self, UserProfile.self],
        inMemory: true
    )
}


// Compatibility entry point; one canonical cadence implementation.
enum DashboardActivity {
    static func consecutivePeriods(
        dates: [Date], rhythm: SavingRhythm, startDate: Date,
        asOf now: Date = .now, calendar: Calendar = .current
    ) -> Int {
        SavingConsistency.consecutivePeriods(
            dates: dates, rhythm: rhythm, startDate: startDate,
            asOf: now, calendar: calendar
        )
    }
}

/// A date derived from the user's selected saving rhythm and preferred day,
/// not from the date of the last (possibly extra) contribution.
enum DashboardSchedule {
    static func nextDate(
        for goal: PersonalGoal,
        asOf now: Date,
        calendar: Calendar = .current
    ) -> Date? {
        guard goal.canRecordSaving, goal.rhythm != .flexible,
              let targetMinor = goal.exactTargetMinor,
              targetMinor > 0,
              let scheduledTarget = Int(exactly: targetMinor),
              let schedule = PersonalSavingSchedule(
                  targetAmount: scheduledTarget,
                  startDate: goal.startDate,
                  targetDate: goal.targetDate,
                  rhythm: goal.rhythm,
                  preferredDay: goal.preferredSavingDay,
                  calendar: calendar
              )
        else { return nil }

        return schedule.nextDate(asOf: now, rhythm: goal.rhythm, startDate: goal.startDate,
                                 preferredDay: goal.preferredSavingDay, calendar: calendar)
    }
}
