import Foundation
import SwiftData

enum GoalCategory: String, Codable, CaseIterable, Identifiable, Sendable {
    case gadget
    case trip
    case gift
    case debt
    case automotive
    case house
    case other

    var id: String { rawValue }

    var title: String { rawValue.capitalized }
}

enum SavingRhythm: String, Codable, CaseIterable, Identifiable, Sendable {
    case daily
    case weekly
    case biWeekly
    case monthly
    case flexible

    var id: String { rawValue }
}

enum GoalLifecycleState: String, Codable, CaseIterable, Sendable {
    case active, paused, archived, completed

    var title: String {
        switch self {
        case .active: "In progress"
        case .paused: "Paused"
        case .archived: "Archived"
        case .completed: "Completed"
        }
    }
}

@Model
final class SubItem {
    var id: UUID
    var title: String
    var amount: Double
    // Optional exact value for new multi-currency breakdown rows.
    var amountMinorUnits: Int64?
    var isCompleted: Bool
    var goal: PersonalGoal?

    init(
        id: UUID = UUID(),
        title: String,
        amount: Double,
        amountMinorUnits: Int64? = nil,
        isCompleted: Bool = false,
        goal: PersonalGoal? = nil
    ) {
        self.id = id
        self.title = title
        self.amount = amount
        self.amountMinorUnits = amountMinorUnits
        self.isCompleted = isCompleted
        self.goal = goal
    }
}

@Model
final class PersonalGoal {
    var id: UUID
    var title: String
    var category: GoalCategory
    var customCategory: String?
    var targetAmount: Double
    var currentAmount: Double
    // Legacy local rows predate currencies and are IDR. Optional fields
    // enable SwiftData lightweight migration without touching old history.
    var currencyCode: String?
    var targetMinorUnits: Int64?
    var recordedMinorUnits: Int64?
    // Optional migration candidate: only verified server adjustments. Never
    // exposed by production UI until signed schema/ledger QA is approved.
    var verifiedAdjustmentHistory: Data? = nil
    @Relationship(deleteRule: .cascade, inverse: \SubItem.goal)
    var subItems: [SubItem]
    var startDate: Date
    var targetDate: Date
    var rhythm: SavingRhythm
    var preferredSavingDay: Int?
    var plannedContributionOverride: Int?
    var groupDetails: Data?
    @Attribute(.externalStorage) var goalPhoto: Data?
    @Attribute(.externalStorage) var groupPhoto: Data?
    var isGroupGoal: Bool
    // Optional so older SwiftData rows migrate without being assigned to a new login.
    // A nil owner is quarantined and never displayed until ownership is verified.
    var ownerUserID: UUID?
    var createdAt: Date
    // Optional persistence fields permit lightweight migration from old rows.
    var lifecycleRaw: String?
    var isFocusPreferred: Bool?

    init(
        id: UUID = UUID(),
        title: String,
        category: GoalCategory,
        customCategory: String? = nil,
        targetAmount: Double,
        currentAmount: Double = 0,
        currencyCode: String? = nil,
        targetMinorUnits: Int64? = nil,
        recordedMinorUnits: Int64? = nil,
        subItems: [SubItem] = [],
        startDate: Date = .now,
        targetDate: Date,
        rhythm: SavingRhythm = .weekly,
        preferredSavingDay: Int? = nil,
        isGroupGoal: Bool = false,
        ownerUserID: UUID? = nil,
        createdAt: Date = .now,
        lifecycleRaw: String? = nil,
        isFocusPreferred: Bool? = nil
    ) {
        self.id = id
        self.title = title
        self.category = category
        self.customCategory = customCategory
        self.targetAmount = targetAmount
        self.currentAmount = currentAmount
        self.currencyCode = currencyCode
        self.targetMinorUnits = targetMinorUnits
        self.recordedMinorUnits = recordedMinorUnits
        self.subItems = subItems
        self.startDate = startDate
        self.targetDate = targetDate
        self.rhythm = rhythm
        self.preferredSavingDay = preferredSavingDay
        self.isGroupGoal = isGroupGoal
        self.ownerUserID = ownerUserID
        self.createdAt = createdAt
        self.lifecycleRaw = lifecycleRaw
        self.isFocusPreferred = isFocusPreferred
    }

    // Progress determines completion, independent of an earlier paused state.
    // Unrecognized legacy values revert safely to an active goal.
    var lifecycleState: GoalLifecycleState {
        // Exact minor units, not a floating-point cache, decide completion.
        // Original legacy rows fall back only if exact migration is unavailable.
        if let target = exactTargetMinor, let recorded = exactRecordedMinor {
            if target > 0 && recorded >= target { return .completed }
        } else if targetAmount > 0 && currentAmount >= targetAmount {
            return .completed
        }
        switch lifecycleRaw {
        case GoalLifecycleState.paused.rawValue: return .paused
        case GoalLifecycleState.archived.rawValue: return .archived
        default: return .active
        }
    }

    var canRecordSaving: Bool { lifecycleState == .active }

    @discardableResult
    func transition(to next: GoalLifecycleState) -> Bool {
        let allowed: Bool
        switch (lifecycleState, next) {
        case (.active, .paused), (.active, .archived),
             (.paused, .active), (.paused, .archived),
             (.archived, .active):
            allowed = true
        default:
            allowed = false
        }
        guard allowed else { return false }
        lifecycleRaw = next == .active ? nil : next.rawValue
        return true
    }

    var effectiveCurrencyCode: String {
        currencyCode == nil ? "IDR" : currencyCode!.uppercased()
    }

    var exactTargetMinor: Int64? {
        targetMinorUnits ?? PipoGoalCurrency.legacyMinor(targetAmount, code: effectiveCurrencyCode)
    }

    var exactRecordedMinor: Int64? {
        recordedMinorUnits ?? PipoGoalCurrency.legacyMinor(currentAmount, code: effectiveCurrencyCode)
    }

    var progress: Double {
        if let target = exactTargetMinor, target > 0, let recorded = exactRecordedMinor {
            let fraction = PipoGoalCurrency.decimal(recorded, code: effectiveCurrencyCode)
                / PipoGoalCurrency.decimal(target, code: effectiveCurrencyCode)
            return min(max(NSDecimalNumber(decimal: fraction).doubleValue, 0), 1)
        }
        guard targetAmount > 0 else { return 0 }
        return min(max(currentAmount / targetAmount, 0), 1)
    }

    var categoryTitle: String {
        customCategory ?? category.title
    }

    var exactRemainingMinor: Int64? {
        guard let target = exactTargetMinor, let recorded = exactRecordedMinor,
              target >= 0, recorded >= 0 else { return nil }
        // Subtracting non-negative Int64 values in this order cannot overflow.
        return target > recorded ? target - recorded : 0
    }

    var remainingAmount: Double {
        if let remaining = exactRemainingMinor {
            return NSDecimalNumber(decimal: PipoGoalCurrency.decimal(
                remaining, code: effectiveCurrencyCode
            )).doubleValue
        }
        return max(targetAmount - currentAmount, 0)
    }
}

 
// MARK: - #42 deterministic financial previews (no writes or XP awards)
//
// These pure calculations deliberately do NOT record a money-out entry.
// An account-owned, idempotent, server-validated ledger must be available
// before the confirmation control can be connected to persisted data.
enum PlanFinancialPreviewError: Error, Equatable {
    case invalidTarget
    case invalidBalance
    case invalidAmount
    case insufficientSavings
    case invalidSchedule
    case invalidBreakdown
}

struct PlanFinancialPreview: Equatable {
    let netRecorded: Int
    let target: Int
    let remaining: Int
    let futurePeriods: Int
    let proposedPerPeriod: Int

    static func revisedTarget(
        netRecorded: Int,
        target: Int,
        futurePeriods: Int,
        breakdown: [Int]? = nil
    ) throws -> PlanFinancialPreview {
        guard netRecorded >= 0,
              netRecorded <= SavingsAmountSafety.maxExactWholeIDR
        else { throw PlanFinancialPreviewError.invalidBalance }
        guard target > 0, target <= SavingsAmountSafety.maxExactWholeIDR
        else { throw PlanFinancialPreviewError.invalidTarget }
        if let breakdown {
            var budgetTotal = 0
            for item in breakdown {
                guard item > 0 else { throw PlanFinancialPreviewError.invalidBreakdown }
                let (next, overflow) = budgetTotal.addingReportingOverflow(item)
                guard !overflow else { throw PlanFinancialPreviewError.invalidBreakdown }
                budgetTotal = next
            }
            guard budgetTotal == target else {
                throw PlanFinancialPreviewError.invalidBreakdown
            }
        }
        guard futurePeriods > 0 else { throw PlanFinancialPreviewError.invalidSchedule }
        let remaining = max(target - netRecorded, 0)
        let perPeriod = remaining / futurePeriods + (remaining % futurePeriods == 0 ? 0 : 1)
        return .init(netRecorded: netRecorded, target: target,
                     remaining: remaining, futurePeriods: futurePeriods,
                     proposedPerPeriod: perPeriod)
    }
}

struct MoneyOutFinancialPreview: Equatable {
    let priorNetRecorded: Int
    let moneyTakenOut: Int
    let revisedNetRecorded: Int
    let target: Int
    let remaining: Int
    let keepDatePerPeriod: Int
    let keepAmountPeriods: Int
    let keepAmountFinalContribution: Int

    static func calculate(
        netRecorded: Int,
        target: Int,
        moneyTakenOut: Int,
        futurePeriods: Int,
        currentPerPeriod: Int
    ) throws -> MoneyOutFinancialPreview {
        guard netRecorded >= 0,
              netRecorded <= SavingsAmountSafety.maxExactWholeIDR
        else { throw PlanFinancialPreviewError.invalidBalance }
        guard target > 0, target <= SavingsAmountSafety.maxExactWholeIDR
        else { throw PlanFinancialPreviewError.invalidTarget }
        guard moneyTakenOut > 0,
              moneyTakenOut <= SavingsAmountSafety.maxExactWholeIDR
        else { throw PlanFinancialPreviewError.invalidAmount }
        guard moneyTakenOut <= netRecorded else { throw PlanFinancialPreviewError.insufficientSavings }
        guard futurePeriods > 0, currentPerPeriod > 0 else {
            throw PlanFinancialPreviewError.invalidSchedule
        }
        let revised = netRecorded - moneyTakenOut
        let remaining = max(target - revised, 0)
        let keepDate = remaining / futurePeriods + (remaining % futurePeriods == 0 ? 0 : 1)
        let periods = remaining / currentPerPeriod + (remaining % currentPerPeriod == 0 ? 0 : 1)
        let finalContribution = periods == 0 ? 0 :
            (remaining % currentPerPeriod == 0 ? currentPerPeriod : remaining % currentPerPeriod)
        return .init(priorNetRecorded: netRecorded, moneyTakenOut: moneyTakenOut,
                     revisedNetRecorded: revised, target: target, remaining: remaining,
                     keepDatePerPeriod: keepDate, keepAmountPeriods: periods,
                     keepAmountFinalContribution: finalContribution)
    }
}


/// A correction replaces the *effect* of a previous money-out entry without
/// fabricating a new saving or mutating historical XP. Preview only.
struct MoneyOutCorrectionPreview: Equatable {
    let correctedNetRecorded: Int
    let adjustmentDelta: Int

    static func calculate(
        currentNetRecorded: Int,
        originalMoneyOut: Int,
        correctedMoneyOut: Int
    ) throws -> MoneyOutCorrectionPreview {
        guard currentNetRecorded >= 0,
              currentNetRecorded <= SavingsAmountSafety.maxExactWholeIDR
        else { throw PlanFinancialPreviewError.invalidBalance }
        guard originalMoneyOut > 0, correctedMoneyOut > 0,
              originalMoneyOut <= SavingsAmountSafety.maxExactWholeIDR,
              correctedMoneyOut <= SavingsAmountSafety.maxExactWholeIDR else {
            throw PlanFinancialPreviewError.invalidAmount
        }
        // Reversal is positive when the original money-out was overstated.
        let (delta, overflow) = originalMoneyOut.subtractingReportingOverflow(correctedMoneyOut)
        guard !overflow else { throw PlanFinancialPreviewError.invalidAmount }
        let (net, netOverflow) = currentNetRecorded.addingReportingOverflow(delta)
        guard !netOverflow, net >= 0 else { throw PlanFinancialPreviewError.insufficientSavings }
        return .init(correctedNetRecorded: net, adjustmentDelta: delta)
    }
}


// MARK: - Budget V2 isolated local persistence candidate
// Compiled for native unit testing; no production view calls this adapter.
// No model schema changes. A dedicated context limits the write set to
// plan fields + owned breakdown rows, never saving history or profile XP.
@MainActor
enum SavingPlanBudgetV2LocalCommit {
    static func projection(_ goal: PersonalGoal, ownerID: UUID) throws -> SavingPlanBudgetV2LocalProjection {
        guard goal.ownerUserID == ownerID, !goal.isGroupGoal, goal.groupDetails == nil,
              let target = goal.exactTargetMinor, target > 0
        else { throw SavingPlanBudgetV2JournalError.localNotReady }
        let code = goal.effectiveCurrencyCode
        let items = try goal.subItems.map { item -> SavingPlanBudgetV2Item in
            guard item.goal?.id == goal.id,
                  let minor = item.amountMinorUnits ?? PipoGoalCurrency.legacyMinor(item.amount, code: code)
            else { throw SavingPlanBudgetV2JournalError.localNotReady }
            return try SavingPlanBudgetV2Item(id: item.id, title: item.title, minorUnits: minor,
                                              currencyCode: code, isCompleted: item.isCompleted)
        }
        return try .init(ownerID: ownerID, goalID: goal.id, currencyCode: code,
            targetMinor: target, targetDate: ISO8601DateFormatter().string(from: goal.targetDate),
            rhythm: goal.rhythm.rawValue, preferredDay: goal.preferredSavingDay,
            overrideMinor: goal.plannedContributionOverride.map(Int64.init), items: items)
    }

    static func commitVerified(request: SavingPlanBudgetV2Request,
                               cloud: SavingPlanBudgetV2CloudSnapshot,
                               ownerID: UUID, currentOwner: () -> UUID?,
                               container: ModelContainer, journal: SavingPlanBudgetV2IntentJournal) throws {
        guard currentOwner() == ownerID, request.expectedOwnerID == ownerID
        else { throw SavingPlanBudgetV2JournalError.accountChanged }
        // Verifies fresh authenticated readback again at the local boundary.
        guard SavingPlanBudgetV2SnapshotVerifier.matchesCurrent(cloud, request: request,
                                                                authenticatedOwnerID: ownerID),
              let intent = try journal.all(for: ownerID).first(where: { $0.requestID == request.requestID }),
              try intent.checkedRequest(for: ownerID) == request,
              let baseline = intent.localBaseline,
              intent.state == .verified || intent.state == .reconciled
        else { throw SavingPlanBudgetV2JournalError.localNotReady }
        let desired = try SavingPlanBudgetV2LocalProjection.desired(request)
        let writer = ModelContext(container)
        writer.autosaveEnabled = false
        func ownedGoal(_ context: ModelContext) throws -> PersonalGoal {
            let matches = try context.fetch(FetchDescriptor<PersonalGoal>()).filter { $0.id == request.goalID }
            guard matches.count == 1, let goal = matches.first,
                  goal.ownerUserID == ownerID, !goal.isGroupGoal, goal.groupDetails == nil
            else { throw SavingPlanBudgetV2JournalError.localNotReady }
            return goal
        }
        let goal = try ownedGoal(writer)
        let local = try projection(goal, ownerID: ownerID)
        if local != desired {
            guard intent.state == .verified, local == baseline,
                  let rhythm = SavingRhythm(rawValue: desired.rhythm),
                  let date = ISO8601DateFormatter().date(from: desired.targetDate)
            else { throw SavingPlanBudgetV2JournalError.localNotReady }

            // Reject any foreign/orphan row with a desired budget UUID.
            let ids = Set(desired.items.map(\.id))
            let allItems = try writer.fetch(FetchDescriptor<SubItem>())
            let matching = allItems.filter { ids.contains($0.id) }
            guard Set(matching.map(\.id)).count == matching.count,
                  matching.allSatisfy({ $0.goal?.id == goal.id && $0.goal?.ownerUserID == ownerID })
            else { throw SavingPlanBudgetV2JournalError.localNotReady }
            let existing = Dictionary(uniqueKeysWithValues: goal.subItems.map { ($0.id, $0) })
            var next: [SubItem] = []
            for item in desired.items {
                guard let minor = PipoGoalCurrency.minorUnits(item.amount, code: desired.currencyCode)
                else { throw SavingPlanBudgetV2JournalError.localNotReady }
                let amount = NSDecimalNumber(decimal: item.amount).doubleValue
                let row = existing[item.id] ?? SubItem(id: item.id, title: item.title,
                    amount: amount, amountMinorUnits: minor, isCompleted: item.isCompleted)
                row.title = item.title
                row.amount = amount
                row.amountMinorUnits = minor
                row.isCompleted = item.isCompleted
                if existing[item.id] == nil { writer.insert(row) }
                row.goal = goal
                next.append(row)
            }
            let removed = goal.subItems.filter { !ids.contains($0.id) }
            for item in removed { writer.delete(item) }
            goal.subItems = next
            goal.targetMinorUnits = desired.targetMinor
            goal.targetAmount = NSDecimalNumber(decimal: request.targetAmount).doubleValue
            goal.targetDate = date
            goal.rhythm = rhythm
            goal.preferredSavingDay = desired.preferredDay
            goal.plannedContributionOverride = desired.overrideMinor.flatMap { Int(exactly: $0) }
            guard currentOwner() == ownerID, try projection(goal, ownerID: ownerID) == desired
            else { writer.rollback(); throw SavingPlanBudgetV2JournalError.localNotReady }
            do { try writer.save() } catch { writer.rollback(); throw error }
        }
        // If the process stopped after saving but before journaling, exact
        // persisted fields allow a read-only retry without a second mutation.
        let reread = try projection(ownedGoal(ModelContext(container)), ownerID: ownerID)
        guard currentOwner() == ownerID, reread == desired
        else { throw SavingPlanBudgetV2JournalError.localNotReady }
        try journal.recordLocalCommit(reread, requestID: request.requestID, ownerID: ownerID)
    }
}

// MARK: - Contribution-only local restore candidate (never called by production UI)
// Existing owner-owned IDR goals only. Adjustment histories require a
// separate local adjustment model. No cross-goal XP/achievement re-award,
// no deletions, no remote write, and no inferred owner or goal.
@MainActor
enum SavingContributionRestoreCommit {
    static func commit(cloud: SavingLedgerCloudSnapshotEnvelope, goalID: UUID,
                       ownerID: UUID, currentOwner: () -> UUID?, approved: Bool,
                       container: ModelContainer) throws -> SavingCloudRestorePreview {
        guard approved else { throw SavingCloudRestoreDiffError.userReviewRequired }
        guard currentOwner() == ownerID else { throw SavingCloudRecoveryError.accountChanged }
        guard cloud.goalID == goalID, cloud.userID == ownerID else {
            throw SavingCloudRecoveryError.invalidServerEntry
        }
        guard cloud.adjustments.isEmpty else { throw SavingCloudRestoreDiffError.adjustmentsRequireReconciliation }
        let writer = ModelContext(container)
        writer.autosaveEnabled = false
        func ownedGoal(_ ctx: ModelContext) throws -> PersonalGoal {
            let matches = try ctx.fetch(FetchDescriptor<PersonalGoal>()).filter { $0.id == goalID }
            guard matches.count == 1, let goal = matches.first,
                  goal.ownerUserID == ownerID, !goal.isGroupGoal, goal.groupDetails == nil
            else { throw SavingCloudRestoreDiffError.invalidLocalEntry }
            guard goal.effectiveCurrencyCode == "IDR" else { throw SavingCloudRestoreDiffError.unsupportedCurrency }
            return goal
        }
        let goal = try ownedGoal(writer)
        guard goal.verifiedAdjustmentHistory == nil else { throw SavingCloudRestoreDiffError.adjustmentsRequireReconciliation }
        let all = try writer.fetch(FetchDescriptor<SavingTransaction>())
        let local = all.filter { $0.goalId == goalID }
        let cloudIDs = Set(cloud.contributions.map(\.id))
        // Never import an ID that is already present under another plan or account.
        guard !all.contains(where: { cloudIDs.contains($0.id) && ($0.goalId != goalID || $0.userID != ownerID) })
        else { throw SavingCloudRestoreDiffError.conflictingEvent }
        let preview = try SavingCloudRestoreDiff.prepare(goalID: goalID, ownerID: ownerID,
            currency: goal.effectiveCurrencyCode, local: local, cloud: cloud)
        let existing = try SavingLedgerSnapshot.reconstruct(goalID: goalID, ownerID: ownerID,
            savings: local, adjustments: [])
        guard goal.exactRecordedMinor == Int64(existing.netRecorded),
              PipoGoalCurrency.legacyMinor(goal.currentAmount, code: "IDR") == Int64(existing.netRecorded)
        else { throw SavingCloudRestoreDiffError.localBalanceConflict }

        let newIDs = Set(preview.remoteOnly)
        let missing = cloud.contributions.filter { newIDs.contains($0.id) }
        var imported = [SavingTransaction]()
        for row in missing {
            guard let amount = Int64(exactly: row.amount), amount > 0 else {
                throw SavingCloudRestoreDiffError.invalidLocalEntry
            }
            let date = try SavingCloudLedgerReconciler.decodeTimestamp(row.date)
            imported.append(SavingTransaction(id: row.id, goalId: goalID, amount: Double(amount),
                amountMinorUnits: amount, currencyCode: "IDR", xpEarned: row.xpEarned,
                date: date, userID: ownerID))
        }
        // Union only immutable, already-validated contributions. Pending
        // local rows stay local; neither remote nor local values are deleted.
        let union = try SavingLedgerSnapshot.reconstruct(goalID: goalID, ownerID: ownerID,
            savings: local + imported, adjustments: [])
        guard currentOwner() == ownerID else { throw SavingCloudRecoveryError.accountChanged }
        if !imported.isEmpty {
            for entry in imported { writer.insert(entry) }
            goal.recordedMinorUnits = Int64(union.netRecorded)
            goal.currentAmount = Double(union.netRecorded)
            do { try writer.save() } catch { writer.rollback(); throw error }
        }

        let reader = ModelContext(container)
        let persisted = try ownedGoal(reader)
        let persistedRows = try reader.fetch(FetchDescriptor<SavingTransaction>()).filter { $0.goalId == goalID }
        let verified = try SavingCloudRestoreDiff.prepare(goalID: goalID, ownerID: ownerID,
            currency: "IDR", local: persistedRows, cloud: cloud)
        let persistedLedger = try SavingLedgerSnapshot.reconstruct(goalID: goalID,
            ownerID: ownerID, savings: persistedRows, adjustments: [])
        guard currentOwner() == ownerID,
              verified.remoteOnly.isEmpty, verified.localOnly == preview.localOnly,
              persistedLedger == union, persisted.exactRecordedMinor == Int64(union.netRecorded)
        else { throw SavingCloudRestoreDiffError.localBalanceConflict }
        // Row XP is preserved as history. Never call the saving reward engine.
        // Global profile XP/streak/achievement restoration needs account-wide proof.
        return verified
    }
}

// MARK: - Exact-currency contribution-only persistence candidate
// Existing owner-owned personal goals; no adjustment history, profile
// changes, reward dispatch, uploads or automatic creation of missing goals.
@MainActor
enum SavingExactContributionCommit {
    static func commit(snapshot: SavingExactContributionSnapshot, goalID: UUID,
                       ownerID: UUID, currentOwner: () -> UUID?,
                       approved: Bool, container: ModelContainer) throws -> SavingExactRecoveryPreview {
        guard approved else { throw SavingCloudRestoreDiffError.userReviewRequired }
        guard currentOwner() == ownerID else { throw SavingExactRecoveryError.accountChanged }
        let writer = ModelContext(container)
        writer.autosaveEnabled = false
        func ownedGoal(_ context: ModelContext) throws -> PersonalGoal {
            let rows = try context.fetch(FetchDescriptor<PersonalGoal>()).filter { $0.id == goalID }
            guard rows.count == 1, let goal = rows.first, goal.ownerUserID == ownerID,
                  !goal.isGroupGoal, goal.groupDetails == nil,
                  goal.verifiedAdjustmentHistory == nil,
                  goal.effectiveCurrencyCode == snapshot.currencyCode
            else { throw SavingCloudRestoreDiffError.invalidLocalEntry }
            return goal
        }
        let goal = try ownedGoal(writer)
        let currency = goal.effectiveCurrencyCode
        func localEntries(_ context: ModelContext) throws -> [SavingExactRecoveryPreview.Entry] {
            let all = try context.fetch(FetchDescriptor<SavingTransaction>())
            let remoteIDs = Set(snapshot.contributions.map(\.id))
            guard !all.contains(where: { remoteIDs.contains($0.id) &&
                ($0.goalId != goalID || $0.userID != ownerID) })
            else { throw SavingExactRecoveryError.conflictingLocalEvent }
            return try all.filter { $0.goalId == goalID }.map { row in
                guard row.userID == ownerID, (row.currencyCode ?? "IDR") == currency,
                      let minor = row.amountMinorUnits ?? (currency == "IDR" ?
                          PipoGoalCurrency.legacyMinor(row.amount, code: currency) : nil),
                      PipoGoalCurrency.legacyMinor(row.amount, code: currency) == minor
                else { throw SavingCloudRestoreDiffError.invalidLocalEntry }
                return .init(id: row.id, goalID: goalID, ownerID: ownerID, currencyCode: currency,
                    minor: minor, xp: row.xpEarned, date: row.date)
            }
        }
        let local = try localEntries(writer)
        let preview = try SavingExactRecoveryPreview.prepare(goalID: goalID, owner: ownerID,
            authenticatedOwner: currentOwner(), currency: currency, remote: snapshot, local: local)
        var before: Int64 = 0
        for row in local {
            let (next, overflow) = before.addingReportingOverflow(row.minor)
            guard !overflow else { throw SavingExactRecoveryError.invalidAmount }
            before = next
        }
        guard goal.exactRecordedMinor == before,
              PipoGoalCurrency.legacyMinor(goal.currentAmount, code: currency) == before
        else { throw SavingCloudRestoreDiffError.localBalanceConflict }
        let balance = NSDecimalNumber(decimal: PipoGoalCurrency.decimal(preview.unionMinor, code: currency)).doubleValue
        guard PipoGoalCurrency.legacyMinor(balance, code: currency) == preview.unionMinor
        else { throw SavingExactRecoveryError.invalidAmount }
        // Refuse values that cannot round-trip through legacy view caches;
        // do not silently round a cent away during persistence.
        let imported = try preview.remoteOnly.map { entry -> SavingTransaction in
            let amount = NSDecimalNumber(decimal: PipoGoalCurrency.decimal(entry.minor, code: currency)).doubleValue
            guard PipoGoalCurrency.legacyMinor(amount, code: currency) == entry.minor
            else { throw SavingExactRecoveryError.invalidAmount }
            return SavingTransaction(id: entry.id, goalId: goalID, amount: amount,
                amountMinorUnits: entry.minor, currencyCode: currency, xpEarned: entry.xp,
                date: entry.date, userID: ownerID)
        }
        guard currentOwner() == ownerID else { throw SavingExactRecoveryError.accountChanged }
        if !imported.isEmpty {
            for row in imported { writer.insert(row) }
            goal.recordedMinorUnits = preview.unionMinor
            goal.currentAmount = balance
            do { try writer.save() } catch { writer.rollback(); throw error }
        }
        let reader = ModelContext(container)
        let persisted = try ownedGoal(reader)
        let proof = try SavingExactRecoveryPreview.prepare(goalID: goalID, owner: ownerID,
            authenticatedOwner: currentOwner(), currency: currency, remote: snapshot,
            local: localEntries(reader))
        guard proof.remoteOnly.isEmpty, proof.localOnly == preview.localOnly,
              proof.unionMinor == preview.unionMinor, proof.historicalXP == preview.historicalXP,
              persisted.exactRecordedMinor == proof.unionMinor
        else { throw SavingCloudRestoreDiffError.localBalanceConflict }
        return proof
    }
}

// MARK: - Verified adjustment reconciliation candidate
// The optional goal field and balance are saved together in one SwiftData
// transaction. No rewards, history deletion, or remote network side effects.
@MainActor
enum SavingAdjustmentLocalCommit {
    static func commit(cloud: SavingLedgerCloudSnapshotEnvelope, goalID: UUID,
                       ownerID: UUID, currentOwner: () -> UUID?, approved: Bool,
                       container: ModelContainer) throws -> SavingLedgerSnapshot {
        guard approved else { throw SavingCloudRestoreDiffError.userReviewRequired }
        guard currentOwner() == ownerID else { throw SavingCloudRecoveryError.accountChanged }
        let writer = ModelContext(container)
        writer.autosaveEnabled = false
        func goal(in context: ModelContext) throws -> PersonalGoal {
            let rows = try context.fetch(FetchDescriptor<PersonalGoal>()).filter { $0.id == goalID }
            guard rows.count == 1, let row = rows.first, row.ownerUserID == ownerID,
                  !row.isGroupGoal, row.groupDetails == nil
            else { throw SavingCloudRestoreDiffError.invalidLocalEntry }
            guard row.effectiveCurrencyCode == "IDR" else { throw SavingCloudRestoreDiffError.unsupportedCurrency }
            return row
        }
        func decode(_ row: PersonalGoal) throws -> [SavingLedgerCloudAdjustment] {
            guard let data = row.verifiedAdjustmentHistory else { return [] }
            return try JSONDecoder().decode([SavingLedgerCloudAdjustment].self, from: data)
        }
        let owned = try goal(in: writer)
        let previous = try decode(owned)
        let next = try SavingAdjustmentRestorePlan.verifiedEvents(goalID: goalID, ownerID: ownerID,
            previous: previous, cloud: cloud)
        let all = try writer.fetch(FetchDescriptor<SavingTransaction>())
        let local = all.filter { $0.goalId == goalID }
        let diff = try SavingCloudRestoreDiff.prepare(goalID: goalID, ownerID: ownerID,
            currency: "IDR", local: local, cloud: cloud)
        // Restore missing contributions in the same transaction, preserving pending
        // local contributions and rejecting reused event UUIDs in other goals.
        let eventIDs = Set(cloud.contributions.map(\.id) + next.map(\.id))
        guard !all.contains(where: { eventIDs.contains($0.id) && ($0.goalId != goalID || $0.userID != ownerID) })
        else { throw SavingCloudRestoreDiffError.conflictingEvent }
        let prior = try SavingLedgerSnapshot.reconstruct(goalID: goalID, ownerID: ownerID, savings: local,
            adjustments: SavingAdjustmentRestorePlan.events(previous, goalID: goalID, ownerID: ownerID))
        guard owned.exactRecordedMinor == Int64(prior.netRecorded),
              PipoGoalCurrency.legacyMinor(owned.currentAmount, code: "IDR") == Int64(prior.netRecorded)
        else { throw SavingCloudRestoreDiffError.localBalanceConflict }
        let missing = Set(diff.remoteOnly)
        let imported = try cloud.contributions.filter { missing.contains($0.id) }.map { row -> SavingTransaction in
            guard let amount = Int64(exactly: row.amount), amount > 0 else { throw SavingCloudRestoreDiffError.invalidLocalEntry }
            return SavingTransaction(id: row.id, goalId: goalID, amount: Double(amount),
                amountMinorUnits: amount, currencyCode: "IDR", xpEarned: row.xpEarned,
                date: try SavingCloudLedgerReconciler.decodeTimestamp(row.date), userID: ownerID)
        }
        let union = try SavingLedgerSnapshot.reconstruct(goalID: goalID, ownerID: ownerID, savings: local + imported,
            adjustments: SavingAdjustmentRestorePlan.events(next, goalID: goalID, ownerID: ownerID))
        guard currentOwner() == ownerID else { throw SavingCloudRecoveryError.accountChanged }
        if previous != next || !imported.isEmpty {
            let data = try JSONEncoder().encode(next)
            for row in imported { writer.insert(row) }
            owned.verifiedAdjustmentHistory = data
            owned.recordedMinorUnits = Int64(union.netRecorded)
            owned.currentAmount = Double(union.netRecorded)
            do { try writer.save() } catch { writer.rollback(); throw error }
        }
        let reader = ModelContext(container)
        let persisted = try goal(in: reader)
        let rows = try reader.fetch(FetchDescriptor<SavingTransaction>()).filter { $0.goalId == goalID }
        let proof = try SavingCloudRestoreDiff.prepare(goalID: goalID, ownerID: ownerID,
            currency: "IDR", local: rows, cloud: cloud)
        let readback = try SavingLedgerSnapshot.reconstruct(goalID: goalID, ownerID: ownerID, savings: rows,
            adjustments: SavingAdjustmentRestorePlan.events(try decode(persisted), goalID: goalID, ownerID: ownerID))
        guard currentOwner() == ownerID, try decode(persisted) == next,
              proof.remoteOnly.isEmpty, proof.localOnly == diff.localOnly,
              readback == union, persisted.exactRecordedMinor == Int64(union.netRecorded)
        else { throw SavingCloudRestoreDiffError.localBalanceConflict }
        return union
    }
}

// MARK: - #80 staging-only SwiftData reconciliation commit + pending cleanup
//
// Intentionally not compiled in production: this build flag is not defined.
// Never INSERT/UPSERT a goal in this path. The goal was ALREADY locally
// persisted by ReviewPlanView; the only durable write is to the owner-scoped
// create-intent journal after a fresh authenticated cloud readback.

#if PIPO_ISSUE80_STAGING
@MainActor
enum SavingGoalCreateSwiftDataCommit {
    /// A fresh server SELECT is mandatory before any terminal journal commit.
    /// If networking, account identity, local persistence or metadata checks
    /// fail, the verified/attempted journal remains untouched for recovery.
    static func finalizeAfterFreshCloudReadback(
        goalID: UUID, authenticatedOwnerID: UUID,
        cloud: SupabaseService, modelContainer: ModelContainer,
        journal: SavingGoalCreateIntentJournal
    ) async throws -> PendingSavingGoalCreateIntent.State {
        let result = try await cloud.issue80StageOnlyRecoverInitialGoal(
            goalID: goalID, authenticatedUserID: authenticatedOwnerID,
            journal: journal
        )
        guard result == .verified || result == .reconciled else {
            throw SavingGoalCreateJournalError.localNotReady
        }
        return try finalizePersistedGoal(
            goalID: goalID, authenticatedOwnerID: authenticatedOwnerID,
            modelContainer: modelContainer, journal: journal
        )
    }

    /// Offline-only native XCTest seam: no network, no mutation. This is
    /// never called from production and may only finalize a previously
    /// verified owner-scoped server receipt in the durable create journal.
    static func finalizePersistedGoal(
        goalID: UUID, authenticatedOwnerID: UUID,
        modelContainer: ModelContainer, journal: SavingGoalCreateIntentJournal
    ) throws -> PendingSavingGoalCreateIntent.State {
        // Read through a new context to prove the original local goal was
        // durably persisted. Do not save, insert, delete, or modify SwiftData
        // while reconciling cloud creation. A wrong owner or duplicate local
        // UUID must not be "fixed" by assigning owner or replacing history.
        let readContext = ModelContext(modelContainer)
        let matchingGoals = try readContext.fetch(
            FetchDescriptor<PersonalGoal>()
        ).filter { $0.id == goalID }
        guard matchingGoals.count == 1, let goal = matchingGoals.first,
              goal.ownerUserID == authenticatedOwnerID, !goal.isGroupGoal,
              goal.groupDetails == nil,
              let targetMinor = goal.exactTargetMinor, targetMinor > 0,
              let recordedMinor = goal.exactRecordedMinor, recordedMinor >= 0
        else { throw SavingGoalCreateJournalError.localNotReady }

        // Even malformed or other-owner transactions with the same goal UUID
        // block completion. Never merge, mutate, replace, or award their XP.
        let sameGoalSavings = try readContext.fetch(
            FetchDescriptor<SavingTransaction>()
        ).filter { $0.goalId == goalID }

        let snapshotRequest: SavingGoalCreateOnlyRequest
        do {
            snapshotRequest = try SavingGoalCreateOnlyRequest(
                goalID: goal.id, ownerID: authenticatedOwnerID,
                title: goal.title, category: goal.category.rawValue,
                customCategory: goal.customCategory,
                targetMinorUnits: targetMinor,
                currencyCode: goal.effectiveCurrencyCode,
                startDate: goal.startDate, targetDate: goal.targetDate,
                rhythm: goal.rhythm.rawValue,
                preferredSavingDay: goal.preferredSavingDay,
                plannedContributionMinorUnits: goal.plannedContributionOverride.map(Int64.init)
            )
        } catch {
            throw SavingGoalCreateJournalError.localNotReady
        }

        let local = SavingGoalCreateLocalSnapshot(
            ownerID: authenticatedOwnerID, request: snapshotRequest,
            pendingSavingEventCount: sameGoalSavings.count,
            hasLocalOnlyBudgetItems: !goal.subItems.isEmpty,
            hasUnresolvedPlanChanges: goal.currentAmount != 0
                || recordedMinor != 0
                || (goal.lifecycleRaw != nil
                    && goal.lifecycleRaw != GoalLifecycleState.active.rawValue)
        )

        // The atomically persisted .reconciled state is terminal. The record
        // is excluded from pending() but retained as a durable idempotency
        // receipt, so a crash after the write cannot lead to a second goal.
        return try journal.markLocalCommitVerified(
            goalID: goalID, ownerID: authenticatedOwnerID,
            authenticatedOwnerID: authenticatedOwnerID, local: local
        )
    }
}
#endif
