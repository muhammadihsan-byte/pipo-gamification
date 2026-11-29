import Foundation
import Supabase
import SwiftData

/// Social providers are intentionally not offered until Apple token
/// revocation, credentials and real-device provider QA are all complete.
enum AuthProviderAvailability {
    static let socialSignInEnabled = false
}

struct SupabaseConfiguration: Sendable {
    let url: URL
    let anonKey: String
    let redirectURL: URL

    static func load(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        infoDictionary: [String: Any] = Bundle.main.infoDictionary ?? [:]
    ) throws -> SupabaseConfiguration {
        guard let urlValue = configuredValue(
            "SUPABASE_URL",
            environment: environment,
            infoDictionary: infoDictionary
        ) else {
            throw SupabaseConfigurationError.missingURL
        }
        guard
            let url = URL(string: urlValue),
            let scheme = url.scheme?.lowercased(),
            let host = url.host,
            scheme == "https" || (scheme == "http" && isLocalHost(host))
        else {
            throw SupabaseConfigurationError.invalidURL
        }
        guard let anonKey = configuredValue(
            "SUPABASE_ANON_KEY",
            environment: environment,
            infoDictionary: infoDictionary
        ) else {
            throw SupabaseConfigurationError.missingAnonKey
        }

        let redirectValue = configuredValue(
            "SUPABASE_REDIRECT_URL",
            environment: environment,
            infoDictionary: infoDictionary
        ) ?? "pipo://login-callback"
        guard let redirectURL = URL(string: redirectValue), redirectURL.scheme != nil else {
            throw SupabaseConfigurationError.invalidRedirectURL
        }

        return SupabaseConfiguration(url: url, anonKey: anonKey, redirectURL: redirectURL)
    }

    /// Use a distinct callback path so password recovery never
    /// silently becomes a normal sign-in.
    var passwordRecoveryRedirectURL: URL {
        redirectURL.appendingPathComponent("reset-password")
    }

    func isSignInCallback(_ url: URL) -> Bool {
        matchesCallback(url, expected: redirectURL)
    }

    func isPasswordRecoveryCallback(_ url: URL) -> Bool {
        matchesCallback(url, expected: passwordRecoveryRedirectURL)
    }

    private func matchesCallback(_ url: URL, expected: URL) -> Bool {
        url.scheme?.lowercased() == expected.scheme?.lowercased()
            && url.host?.lowercased() == expected.host?.lowercased()
            && url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                == expected.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    }

    private static func configuredValue(
        _ key: String,
        environment: [String: String],
        infoDictionary: [String: Any]
    ) -> String? {
        let candidates = [environment[key], infoDictionary[key] as? String]
        return candidates
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty && !$0.contains("$(") }
    }

    private static func isLocalHost(_ host: String) -> Bool {
        ["localhost", "127.0.0.1", "::1"].contains(host.lowercased())
    }
}

enum SupabaseConfigurationError: LocalizedError {
    case missingURL
    case invalidURL
    case missingAnonKey
    case invalidRedirectURL

    var errorDescription: String? {
        switch self {
        case .missingURL:
            "Set SUPABASE_URL in the app build settings or environment."
        case .invalidURL:
            "SUPABASE_URL must be an HTTPS URL (HTTP is allowed for localhost only)."
        case .missingAnonKey:
            "Set SUPABASE_ANON_KEY in the app build settings or environment."
        case .invalidRedirectURL:
            "SUPABASE_REDIRECT_URL must be a valid URL with a scheme."
        }
    }
}

struct SavingTransactionPayload: Encodable, Equatable, Sendable {
    let id: UUID
    let goalID: UUID
    let userID: UUID
    let amount: Double // legacy display/test compatibility; never used for wire encoding
    let xpEarned: Int
    let date: String
    private let wireAmount: Decimal

    init(id: UUID, goalID: UUID, userID: UUID,
         amount: Double, xpEarned: Int, date: Date) {
        self.id = id
        self.goalID = goalID
        self.userID = userID
        self.amount = amount
        wireAmount = Decimal(string: String(amount), locale: Locale(identifier: "en_US_POSIX")) ?? 0
        self.xpEarned = xpEarned
        self.date = ISO8601DateFormatter().string(from: date)
    }

    init(transaction: SavingTransaction, userID: UUID) {
        id = transaction.id
        goalID = transaction.goalId
        self.userID = userID
        amount = transaction.amount
        wireAmount = transaction.amountMinorUnits.map {
            PipoGoalCurrency.decimal($0, code: transaction.currencyCode ?? "IDR")
        } ?? Decimal(string: String(transaction.amount), locale: Locale(identifier: "en_US_POSIX")) ?? 0
        xpEarned = transaction.xpEarned
        date = ISO8601DateFormatter().string(from: transaction.date)
    }

    static func makeBatch(from transactions: [SavingTransaction],
                          authenticatedUserID: UUID) throws -> [SavingTransactionPayload] {
        guard transactions.allSatisfy({ $0.userID == authenticatedUserID })
        else { throw SupabaseServiceError.transactionBelongsToAnotherUser }
        // Two local rows with a reused UUID are ambiguous, even when their
        // goal and amount appear identical. Fail the complete upload batch.
        // Do not let Postgres ON CONFLICT choose which entry becomes canonical.
        guard Set(transactions.map(\.id)).count == transactions.count else {
            throw SupabaseServiceError.invalidOrUnownedTransaction
        }
        return transactions.map { SavingTransactionPayload(transaction: $0, userID: authenticatedUserID) }
    }

    enum CodingKeys: String, CodingKey {
        case id, amount, date
        case goalID = "goal_id"
        case userID = "user_id"
        case xpEarned = "xp_earned"
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(goalID, forKey: .goalID)
        try c.encode(userID, forKey: .userID)
        try c.encode(wireAmount, forKey: .amount)
        try c.encode(xpEarned, forKey: .xpEarned)
        try c.encode(date, forKey: .date)
    }
}

/// Exact numeric payload for public.saving_goals. The currency is per goal,
/// never a mutable account-wide preference, and PostgREST receives a Decimal.
struct SavingGoalPayload: Encodable, Equatable, Sendable {
    let id: UUID
    let userID: UUID
    let title: String
    let category: String
    let customCategory: String?
    let targetAmount: Double // legacy test/view compatibility
    let currencyCode: String
    let startDate: String
    let targetDate: String
    let rhythm: String
    let preferredSavingDay: Int?
    let plannedContributionOverride: Int?
    private let wireTarget: Decimal

    init(goal: PersonalGoal, userID: UUID) {
        id = goal.id
        self.userID = userID
        title = goal.title
        category = goal.category.rawValue
        customCategory = goal.customCategory
        targetAmount = goal.targetAmount
        currencyCode = goal.effectiveCurrencyCode
        wireTarget = goal.exactTargetMinor.map {
            PipoGoalCurrency.decimal($0, code: goal.effectiveCurrencyCode)
        } ?? Decimal(string: String(goal.targetAmount), locale: Locale(identifier: "en_US_POSIX")) ?? 0
        startDate = ISO8601DateFormatter().string(from: goal.startDate)
        targetDate = ISO8601DateFormatter().string(from: goal.targetDate)
        rhythm = goal.rhythm.rawValue
        preferredSavingDay = goal.preferredSavingDay
        plannedContributionOverride = goal.plannedContributionOverride
    }

    enum CodingKeys: String, CodingKey {
        case id, title, category, rhythm
        case userID = "user_id"
        case customCategory = "custom_category"
        case targetAmount = "target_amount"
        case currencyCode = "currency_code"
        case startDate = "start_date"
        case targetDate = "target_date"
        case preferredSavingDay = "preferred_saving_day"
        case plannedContributionOverride = "planned_contribution_override"
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(userID, forKey: .userID)
        try c.encode(title, forKey: .title)
        try c.encode(category, forKey: .category)
        try c.encodeIfPresent(customCategory, forKey: .customCategory)
        try c.encode(wireTarget, forKey: .targetAmount)
        try c.encode(currencyCode, forKey: .currencyCode)
        try c.encode(startDate, forKey: .startDate)
        try c.encode(targetDate, forKey: .targetDate)
        try c.encode(rhythm, forKey: .rhythm)
        try c.encodeIfPresent(preferredSavingDay, forKey: .preferredSavingDay)
        if let plannedContributionOverride {
            // The local schedule stores minor units; Postgres numeric(15,2)
            // stores major currency units, never a cent count.
            try c.encode(PipoGoalCurrency.decimal(
                Int64(plannedContributionOverride), code: currencyCode
            ), forKey: .plannedContributionOverride)
        }
    }
}

/// An immutable, validated batch means the remote goal always exists before
/// the matching transaction. Reusing UUID IDs makes retries idempotent.
/// Only account-owned personal plans are eligible for cloud backup.
struct PersonalSavingSyncBatch {
    let goals: [SavingGoalPayload]
    let transactions: [SavingTransactionPayload]

    static func make(
        goals: [PersonalGoal],
        transactions: [SavingTransaction],
        authenticatedUserID: UUID
    ) throws -> PersonalSavingSyncBatch {
        guard goals.allSatisfy({
            $0.ownerUserID == authenticatedUserID && !$0.isGroupGoal
        }) else {
            throw SupabaseServiceError.goalNotOwnedOrNotPersonal
        }
        guard goals.allSatisfy({
            !$0.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
            $0.title.count <= 120 && $0.targetAmount.isFinite &&
            $0.targetAmount > 0 && $0.targetDate >= $0.startDate &&
            ($0.plannedContributionOverride == nil || $0.plannedContributionOverride! > 0)
        }) else {
            throw SupabaseServiceError.invalidSavingGoal
        }
        let allowedIDs = Set(goals.map(\.id))
        // Duplicate identifiers must fail closed, not trap in a Dictionary
        // initializer while preparing an authenticated sync batch.
        guard allowedIDs.count == goals.count else {
            throw SupabaseServiceError.invalidSavingGoal
        }
        let byGoal = Dictionary(uniqueKeysWithValues: goals.map { ($0.id, $0) })
        guard goals.allSatisfy({
            PipoGoalCurrency.isSupported($0.effectiveCurrencyCode) &&
            ($0.effectiveCurrencyCode == "IDR" || $0.targetMinorUnits != nil) &&
            ($0.exactTargetMinor ?? 0) > 0 &&
            PipoGoalCurrency.legacyMinor(
                $0.targetAmount, code: $0.effectiveCurrencyCode
            ) == $0.exactTargetMinor
        }) else { throw SupabaseServiceError.invalidSavingGoal }
        guard transactions.allSatisfy({ tx in
            guard tx.userID == authenticatedUserID,
                  allowedIDs.contains(tx.goalId),
                  let goal = byGoal[tx.goalId], tx.amount.isFinite, tx.amount > 0
            else { return false }
            let code = goal.effectiveCurrencyCode
            guard tx.currencyCode == nil || tx.currencyCode == code else { return false }
            if code != "IDR" && tx.amountMinorUnits == nil { return false }
            let parsed = PipoGoalCurrency.legacyMinor(tx.amount, code: code)
            let minor = tx.amountMinorUnits ?? parsed ?? 0
            return minor > 0 && parsed == minor
        }) else {
            throw SupabaseServiceError.invalidOrUnownedTransaction
        }
        return PersonalSavingSyncBatch(
            goals: goals.map { SavingGoalPayload(goal: $0, userID: authenticatedUserID) },
            transactions: try SavingTransactionPayload.makeBatch(
                from: transactions, authenticatedUserID: authenticatedUserID
            )
        )
    }
}

/// Rows are decoded from an account-restricted Supabase SELECT only.
/// The server uses numeric(18,2); the app requires exact whole IDR amounts
/// until fractional-currency support is formally designed.
struct SavingLedgerCloudContribution: Decodable, Sendable {
    let id: UUID
    let goalID: UUID
    let userID: UUID
    let amount: Double
    let xpEarned: Int
    let date: String

    enum CodingKeys: String, CodingKey {
        case id, amount, date
        case goalID = "goal_id"
        case userID = "user_id"
        case xpEarned = "xp_earned"
    }
}

struct SavingLedgerCloudAdjustment: Codable, Equatable, Sendable {
    let id: UUID
    let goalID: UUID
    let userID: UUID
    let kind: String
    let amount: Double
    let correctsEventID: UUID?
    let createdAt: String
    var correctedAmount: Double? = nil
    var note: String? = nil

    enum CodingKeys: String, CodingKey {
        case id, kind, amount
        case goalID = "goal_id"
        case userID = "user_id"
        case correctsEventID = "corrects_event_id"
        case createdAt = "created_at"
        case correctedAmount = "corrected_amount"
        case note
    }
}

// MARK: - #80: Inactive, server-revisioned Manage Plan contract
//
// Prepared for the staged CAS backend, but deliberately NOT wired to a
// production Supabase RPC or to any Manage Plan Save button. Current
// goal-first UPSERT is incompatible with the proposed revocation of UPDATE.
// Do not activate until signed-old-client migration and backend review pass.

enum SavingPlanCASContractError: Error, Equatable {
    case invalidRevision
    case invalidGoalAmount
    case invalidSchedule
    case invalidServerResponse
}

/// Owns a stable request UUID across offline retries. Encodes only the
/// allowlisted p_* RPC parameters, never a user_id or currency override.
/// Target and future contribution use exact Decimal major units, not Double.
struct SavingPlanCASRequest: Encodable, Equatable, Sendable {
    let requestID: UUID
    let goalID: UUID
    let expectedRevision: Int64
    let targetAmount: Decimal
    let targetDate: String
    let rhythm: String
    let preferredSavingDay: Int?
    let plannedContributionOverride: Decimal?

    // Local-only evidence used to validate the server's immutable goal code.
    // This MUST NOT be sent to the RPC as a currency-setting argument.
    let currencyCode: String

    init(
        requestID: UUID, goalID: UUID, expectedRevision: Int64,
        targetMinorUnits: Int64, currencyCode: String, targetDate: Date,
        rhythm: String, preferredSavingDay: Int?,
        plannedContributionMinorUnits: Int64?
    ) throws {
        guard expectedRevision >= 0 && expectedRevision < Int64.max else {
            throw SavingPlanCASContractError.invalidRevision
        }
        guard PipoGoalCurrency.isSupported(currencyCode) &&
                currencyCode == currencyCode.uppercased(),
              targetMinorUnits > 0
        else { throw SavingPlanCASContractError.invalidGoalAmount }
        let target = PipoGoalCurrency.decimal(targetMinorUnits, code: currencyCode)
        guard PipoGoalCurrency.minorUnits(target, code: currencyCode) == targetMinorUnits
        else { throw SavingPlanCASContractError.invalidGoalAmount }

        let cadence = ["daily", "weekly", "biWeekly", "monthly", "flexible"]
        guard cadence.contains(rhythm), targetDate.timeIntervalSince1970.isFinite,
              (preferredSavingDay == nil || (1...31).contains(preferredSavingDay!)),
              (rhythm != "daily" && rhythm != "flexible" || preferredSavingDay == nil),
              (rhythm != "weekly" && rhythm != "biWeekly"
                || preferredSavingDay == nil || preferredSavingDay! <= 7),
              (rhythm != "flexible" || plannedContributionMinorUnits == nil)
        else { throw SavingPlanCASContractError.invalidSchedule }

        let contribution: Decimal?
        if let plannedContributionMinorUnits {
            guard plannedContributionMinorUnits > 0 else {
                throw SavingPlanCASContractError.invalidGoalAmount
            }
            let amount = PipoGoalCurrency.decimal(
                plannedContributionMinorUnits, code: currencyCode
            )
            guard PipoGoalCurrency.minorUnits(amount, code: currencyCode)
                    == plannedContributionMinorUnits else {
                throw SavingPlanCASContractError.invalidGoalAmount
            }
            contribution = amount
        } else {
            contribution = nil
        }

        self.requestID = requestID
        self.goalID = goalID
        self.expectedRevision = expectedRevision
        self.targetAmount = target
        self.targetDate = ISO8601DateFormatter().string(from: targetDate)
        self.rhythm = rhythm
        self.preferredSavingDay = preferredSavingDay
        self.plannedContributionOverride = contribution
        self.currencyCode = currencyCode
    }

    enum CodingKeys: String, CodingKey {
        case requestID = "p_request_id"
        case goalID = "p_goal_id"
        case expectedRevision = "p_expected_revision"
        case targetAmount = "p_target_amount"
        case targetDate = "p_target_date"
        case rhythm = "p_rhythm"
        case preferredSavingDay = "p_preferred_saving_day"
        case plannedContributionOverride = "p_planned_contribution_override"
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(requestID, forKey: .requestID)
        try c.encode(goalID, forKey: .goalID)
        try c.encode(expectedRevision, forKey: .expectedRevision)
        try c.encode(targetAmount, forKey: .targetAmount)
        try c.encode(targetDate, forKey: .targetDate)
        try c.encode(rhythm, forKey: .rhythm)
        // The SQL function requires all nullable arguments to be present.
        try c.encode(preferredSavingDay, forKey: .preferredSavingDay)
        try c.encode(plannedContributionOverride, forKey: .plannedContributionOverride)
    }
}

struct SavingPlanCASWireResponse: Decodable, Sendable {
    let status: String
    let goalID: UUID
    let requestID: UUID?
    let acceptedRevision: Int64?
    let currentRevision: Int64?
    let currencyCode: String?
    let targetAmount: Decimal?
    let targetDate: String?
    let rhythm: String?
    let preferredSavingDay: Int?
    let plannedContributionOverride: Decimal?

    enum CodingKeys: String, CodingKey {
        case status, rhythm
        case goalID = "goal_id"
        case requestID = "request_id"
        case acceptedRevision = "accepted_revision"
        case currentRevision = "current_revision"
        case currencyCode = "currency_code"
        case targetAmount = "target_amount"
        case targetDate = "target_date"
        case preferredSavingDay = "preferred_saving_day"
        case plannedContributionOverride = "planned_contribution_override"
    }
}

/// This result NEVER writes SwiftData, XP, saving entries, or achievements.
/// A verified applied receipt is not necessarily the most recent plan:
/// a later successful edit may follow an idempotent replay of an older UUID.
enum SavingPlanCASOutcome: Equatable, Sendable {
    case applied(requestID: UUID, acceptedRevision: Int64)
    case conflict(currentRevision: Int64)
}

enum SavingPlanCASReceiptValidator {
    static func verify(
        _ response: SavingPlanCASWireResponse,
        for request: SavingPlanCASRequest
    ) throws -> SavingPlanCASOutcome {
        guard response.goalID == request.goalID else {
            throw SavingPlanCASContractError.invalidServerResponse
        }
        if response.status == "conflict" {
            guard let current = response.currentRevision,
                  current >= 0 && current != request.expectedRevision,
                  response.requestID == nil, response.acceptedRevision == nil,
                  response.currencyCode == nil, response.targetAmount == nil,
                  response.targetDate == nil
            else { throw SavingPlanCASContractError.invalidServerResponse }
            return .conflict(currentRevision: current)
        }
        guard response.status == "applied",
              response.requestID == request.requestID,
              response.currentRevision == nil,
              response.acceptedRevision == request.expectedRevision + 1,
              response.currencyCode == request.currencyCode,
              response.targetAmount == request.targetAmount,
              response.rhythm == request.rhythm,
              response.preferredSavingDay == request.preferredSavingDay,
              response.plannedContributionOverride == request.plannedContributionOverride,
              let date = response.targetDate
        else { throw SavingPlanCASContractError.invalidServerResponse }

        // PostgreSQL JSON timestamps can have a timezone offset and/or
        // fractional seconds. Compare the instant, not its textual timezone.
        let whole = ISO8601DateFormatter()
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        guard let reported = fractional.date(from: date) ?? whole.date(from: date),
              let requested = whole.date(from: request.targetDate),
              abs(reported.timeIntervalSince1970 - requested.timeIntervalSince1970) < 0.001
        else { throw SavingPlanCASContractError.invalidServerResponse }

        return .applied(
            requestID: request.requestID,
            acceptedRevision: request.expectedRevision + 1
        )
    }
}

// MARK: - #80: Dormant *atomic* target + budget CAS V2 wire contract
//
// V1 does not synchronize SwiftData SubItem. This V2 request is a distinct,
// currently UNWIRED protocol: it replaces target, schedule and complete
// ordered budget in one authenticated RPC transaction. It never sends user_id,
// goal currency, ledger history or XP. No production call site uses this.

enum SavingPlanBudgetV2ContractError: Error, Equatable {
    case invalidPlan
    case invalidBudget
    case userReviewRequired
    case invalidServerResponse
}

struct SavingPlanBudgetV2Item: Codable, Equatable, Sendable {
    let id: UUID
    let title: String
    let amount: Decimal
    let isCompleted: Bool

    init(id: UUID, title: String, minorUnits: Int64,
         currencyCode: String, isCompleted: Bool) throws {
        let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name.count <= 80, minorUnits > 0,
              PipoGoalCurrency.isSupported(currencyCode),
              PipoGoalCurrency.minorUnits(
                PipoGoalCurrency.decimal(minorUnits, code: currencyCode),
                code: currencyCode
              ) == minorUnits
        else { throw SavingPlanBudgetV2ContractError.invalidBudget }
        self.id = id
        self.title = name
        amount = PipoGoalCurrency.decimal(minorUnits, code: currencyCode)
        self.isCompleted = isCompleted
    }

    enum CodingKeys: String, CodingKey {
        case id, title, amount
        case isCompleted = "is_completed"
    }
}

struct SavingPlanBudgetV2Request: Encodable, Equatable, Sendable {
    let requestID: UUID
    let goalID: UUID
    let expectedRevision: Int64
    let expectedOwnerID: UUID // local Auth guard only, NEVER transmitted.
    let currencyCode: String  // immutable existing goal, NEVER transmitted.
    let targetAmount: Decimal
    let targetDate: String
    let rhythm: String
    let preferredSavingDay: Int?
    let plannedContributionOverride: Decimal?
    let items: [SavingPlanBudgetV2Item]
    let budgetImportConfirmed: Bool

    init(requestID: UUID, goalID: UUID, expectedRevision: Int64,
         ownerID: UUID, currencyCode: String, targetMinorUnits: Int64,
         targetDate: Date, rhythm: String, preferredSavingDay: Int?,
         plannedContributionMinorUnits: Int64?,
         items: [SavingPlanBudgetV2Item],
         cloudBudgetNeedsReview: Bool, userReviewedBudget: Bool) throws {
        guard expectedRevision >= 0 && expectedRevision < Int64.max,
              currencyCode == currencyCode.uppercased(),
              PipoGoalCurrency.isSupported(currencyCode),
              targetMinorUnits > 0,
              PipoGoalCurrency.minorUnits(
                PipoGoalCurrency.decimal(targetMinorUnits, code: currencyCode),
                code: currencyCode
              ) == targetMinorUnits,
              targetDate.timeIntervalSince1970.isFinite,
              ["daily", "weekly", "biWeekly", "monthly", "flexible"].contains(rhythm),
              preferredSavingDay == nil || (1...31).contains(preferredSavingDay!),
              (rhythm != "daily" && rhythm != "flexible"
                || preferredSavingDay == nil),
              (rhythm != "weekly" && rhythm != "biWeekly"
                || preferredSavingDay == nil || preferredSavingDay! <= 7),
              (rhythm != "flexible" || plannedContributionMinorUnits == nil)
        else { throw SavingPlanBudgetV2ContractError.invalidPlan }

        if cloudBudgetNeedsReview && !userReviewedBudget {
            throw SavingPlanBudgetV2ContractError.userReviewRequired
        }
        var future: Decimal?
        if let plannedContributionMinorUnits {
            guard plannedContributionMinorUnits > 0,
                  PipoGoalCurrency.minorUnits(
                    PipoGoalCurrency.decimal(
                      plannedContributionMinorUnits, code: currencyCode),
                    code: currencyCode
                  ) == plannedContributionMinorUnits
            else { throw SavingPlanBudgetV2ContractError.invalidPlan }
            future = PipoGoalCurrency.decimal(
                plannedContributionMinorUnits, code: currencyCode
            )
        }

        guard items.count <= 64 else {
            throw SavingPlanBudgetV2ContractError.invalidBudget
        }
        var ids = Set<UUID>()
        var allocated: Int64 = 0
        for item in items {
            guard ids.insert(item.id).inserted,
                  !item.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  item.title == item.title.trimmingCharacters(in: .whitespacesAndNewlines),
                  item.title.count <= 80,
                  let units = PipoGoalCurrency.minorUnits(
                    item.amount, code: currencyCode
                  ) else { throw SavingPlanBudgetV2ContractError.invalidBudget }
            let (next, overflow) = allocated.addingReportingOverflow(units)
            guard !overflow else { throw SavingPlanBudgetV2ContractError.invalidBudget }
            allocated = next
        }
        guard items.isEmpty || allocated == targetMinorUnits else {
            throw SavingPlanBudgetV2ContractError.invalidBudget
        }
        self.requestID = requestID
        self.goalID = goalID
        self.expectedRevision = expectedRevision
        expectedOwnerID = ownerID
        self.currencyCode = currencyCode
        targetAmount = PipoGoalCurrency.decimal(
            targetMinorUnits, code: currencyCode
        )
        self.targetDate = ISO8601DateFormatter().string(from: targetDate)
        self.rhythm = rhythm
        self.preferredSavingDay = preferredSavingDay
        plannedContributionOverride = future
        self.items = items
        budgetImportConfirmed = userReviewedBudget
    }

    enum CodingKeys: String, CodingKey {
        case requestID = "p_request_id"
        case goalID = "p_goal_id"
        case expectedRevision = "p_expected_revision"
        case targetAmount = "p_target_amount"
        case targetDate = "p_target_date"
        case rhythm = "p_rhythm"
        case preferredSavingDay = "p_preferred_saving_day"
        case plannedContributionOverride = "p_planned_contribution_override"
        case items = "p_items"
        case budgetImportConfirmed = "p_budget_import_confirmed"
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(requestID, forKey: .requestID)
        try c.encode(goalID, forKey: .goalID)
        try c.encode(expectedRevision, forKey: .expectedRevision)
        try c.encode(targetAmount, forKey: .targetAmount)
        try c.encode(targetDate, forKey: .targetDate)
        try c.encode(rhythm, forKey: .rhythm)
        try c.encode(preferredSavingDay, forKey: .preferredSavingDay)
        try c.encode(plannedContributionOverride, forKey: .plannedContributionOverride)
        try c.encode(items, forKey: .items)
        try c.encode(budgetImportConfirmed, forKey: .budgetImportConfirmed)
    }
}

struct SavingPlanBudgetV2WireResponse: Decodable, Sendable {
    let status: String
    let requestID: UUID?
    let goalID: UUID?
    let acceptedRevision: Int64?
    let currentRevision: Int64?
    let currencyCode: String?
    let budgetSnapshotState: String?
    let targetAmount: Decimal?
    let targetDate: String?
    let rhythm: String?
    let preferredSavingDay: Int?
    let plannedContributionOverride: Decimal?
    let items: [SavingPlanBudgetV2Item]?

    enum CodingKeys: String, CodingKey {
        case status, rhythm, items
        case requestID = "request_id"
        case goalID = "goal_id"
        case acceptedRevision = "accepted_revision"
        case currentRevision = "current_revision"
        case currencyCode = "currency_code"
        case budgetSnapshotState = "budget_snapshot_state"
        case targetAmount = "target_amount"
        case targetDate = "target_date"
        case preferredSavingDay = "preferred_saving_day"
        case plannedContributionOverride = "planned_contribution_override"
    }
}

enum SavingPlanBudgetV2Outcome: Equatable, Sendable {
    case applied(requestID: UUID, revision: Int64)
    case conflict(currentRevision: Int64)
}

enum SavingPlanBudgetV2ReceiptValidator {
    private static func parseDate(_ raw: String) -> Date? {
        let standard = ISO8601DateFormatter()
        if let date = standard.date(from: raw) { return date }
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return fractional.date(from: raw)
    }

    /// A receipt alone is NOT proof the goal still matches after later
    /// writes; a freshly authenticated, owner-filtered V2 readback and local
    /// reconciliation are also required before marking this edit complete.
    static func verify(_ response: SavingPlanBudgetV2WireResponse,
                       for request: SavingPlanBudgetV2Request)
        throws -> SavingPlanBudgetV2Outcome {
        guard response.goalID == request.goalID else {
            throw SavingPlanBudgetV2ContractError.invalidServerResponse
        }
        switch response.status {
        case "conflict":
            guard let revision = response.currentRevision,
                  revision >= 0 && revision != request.expectedRevision,
                  response.acceptedRevision == nil,
                  response.items == nil else {
                throw SavingPlanBudgetV2ContractError.invalidServerResponse
            }
            return .conflict(currentRevision: revision)
        case "applied":
            guard response.requestID == request.requestID,
                  response.acceptedRevision == request.expectedRevision + 1,
                  response.currentRevision == nil,
                  response.currencyCode == request.currencyCode,
                  response.budgetSnapshotState == "synced",
                  response.targetAmount == request.targetAmount,
                  response.rhythm == request.rhythm,
                  response.preferredSavingDay == request.preferredSavingDay,
                  response.plannedContributionOverride ==
                    request.plannedContributionOverride,
                  let serverDate = response.targetDate.flatMap(parseDate),
                  let requestedDate = parseDate(request.targetDate),
                  abs(serverDate.timeIntervalSince1970
                        - requestedDate.timeIntervalSince1970) < 0.001,
                  response.items == request.items else {
                throw SavingPlanBudgetV2ContractError.invalidServerResponse
            }
            return .applied(requestID: request.requestID,
                            revision: request.expectedRevision + 1)
        default:
            throw SavingPlanBudgetV2ContractError.invalidServerResponse
        }
    }
}

// MARK: - #80: Budget CAS V2 durable intent + owner-verified readback (DORMANT)
//
// Distinct from the old *target-only* V1 journal. No RPC or UI calls this
// component. An acknowledged RPC is NOT sufficient to resolve a local draft.
// There is intentionally no "finish" method: native SwiftData merge, release
// bridge, authenticated network fetch and owner approval are still required.

enum SavingPlanBudgetV2JournalError: Error, Equatable {
    case invalidJournal
    case accountChanged
    case idempotencyConflict
    case goalAlreadyPending
    case tooManyIntents
    case unknownIntent
    case invalidTransition
    case unverifiedReadback
    case userDecisionRequired
    case localNotReady
}

/// Canonical local plan fields only; never includes contributions, XP,
/// photos, lifecycle, account preferences or other unrelated metadata.
/// Sorted UUIDs avoid relying on SwiftData relationship iteration order.
struct SavingPlanBudgetV2LocalProjection: Codable, Equatable, Sendable {
    let ownerID: UUID
    let goalID: UUID
    let currencyCode: String
    let targetMinor: Int64
    let targetDate: String
    let rhythm: String
    let preferredDay: Int?
    let overrideMinor: Int64?
    let items: [SavingPlanBudgetV2Item]

    init(ownerID: UUID, goalID: UUID, currencyCode: String, targetMinor: Int64,
         targetDate: String, rhythm: String, preferredDay: Int?,
         overrideMinor: Int64?, items: [SavingPlanBudgetV2Item]) throws {
        self.ownerID = ownerID
        self.goalID = goalID
        self.currencyCode = currencyCode
        self.targetMinor = targetMinor
        self.targetDate = targetDate
        self.rhythm = rhythm
        self.preferredDay = preferredDay
        self.overrideMinor = overrideMinor
        self.items = items.sorted { $0.id.uuidString < $1.id.uuidString }
        try validate()
    }

    func validate() throws {
        guard currencyCode == currencyCode.uppercased(), PipoGoalCurrency.isSupported(currencyCode),
              targetMinor > 0,
              PipoGoalCurrency.minorUnits(PipoGoalCurrency.decimal(targetMinor, code: currencyCode),
                                           code: currencyCode) == targetMinor,
              ISO8601DateFormatter().date(from: targetDate) != nil,
              ["daily","weekly","biWeekly","monthly","flexible"].contains(rhythm),
              preferredDay == nil || (1...31).contains(preferredDay!),
              items.count <= 64,
              Set(items.map(\.id)).count == items.count,
              items == items.sorted(by: { $0.id.uuidString < $1.id.uuidString }),
              items.allSatisfy({ item in
                  !item.title.isEmpty && item.title.count <= 80
                    && item.title == item.title.trimmingCharacters(in: .whitespacesAndNewlines)
                    && PipoGoalCurrency.minorUnits(item.amount, code: currencyCode) != nil
              })
        else { throw SavingPlanBudgetV2JournalError.localNotReady }
        if let overrideMinor {
            guard overrideMinor > 0,
                  PipoGoalCurrency.minorUnits(PipoGoalCurrency.decimal(overrideMinor, code: currencyCode),
                                               code: currencyCode) == overrideMinor
            else { throw SavingPlanBudgetV2JournalError.localNotReady }
        }
    }

    static func desired(_ request: SavingPlanBudgetV2Request) throws -> Self {
        guard let target = PipoGoalCurrency.minorUnits(request.targetAmount, code: request.currencyCode)
        else { throw SavingPlanBudgetV2JournalError.localNotReady }
        let future = request.plannedContributionOverride.flatMap {
            PipoGoalCurrency.minorUnits($0, code: request.currencyCode)
        }
        return try .init(ownerID: request.expectedOwnerID, goalID: request.goalID,
            currencyCode: request.currencyCode, targetMinor: target, targetDate: request.targetDate,
            rhythm: request.rhythm, preferredDay: request.preferredSavingDay,
            overrideMinor: future, items: request.items)
    }
}



struct SavingPlanBudgetV2CloudSnapshot: Decodable, Sendable {
    let status: String
    let goalID: UUID
    let planRevision: Int64
    let currencyCode: String
    let budgetSnapshotState: String
    let targetAmount: Decimal
    let targetDate: String
    let rhythm: String
    let preferredSavingDay: Int?
    let plannedContributionOverride: Decimal?
    let items: [SavingPlanBudgetV2Item]

    enum CodingKeys: String, CodingKey {
        case status, rhythm, items
        case goalID = "goal_id"
        case planRevision = "plan_revision"
        case currencyCode = "currency_code"
        case budgetSnapshotState = "budget_snapshot_state"
        case targetAmount = "target_amount"
        case targetDate = "target_date"
        case preferredSavingDay = "preferred_saving_day"
        case plannedContributionOverride = "planned_contribution_override"
    }
}

/// This verifies CONTENT only. Caller must first get the snapshot from a
/// fresh authenticated pipo_read_plan_budget_v2 RPC, checking currentUser
/// equals the expected owner both BEFORE and AFTER the awaited request.
enum SavingPlanBudgetV2SnapshotVerifier {
    static func matchesCurrent(
        _ snapshot: SavingPlanBudgetV2CloudSnapshot,
        request: SavingPlanBudgetV2Request,
        authenticatedOwnerID: UUID
    ) -> Bool {
        let standard = ISO8601DateFormatter()
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        guard let serverDate = fractional.date(from: snapshot.targetDate)
                ?? standard.date(from: snapshot.targetDate),
              let wantedDate = standard.date(from: request.targetDate)
        else { return false }
        return authenticatedOwnerID == request.expectedOwnerID
            && snapshot.status == "snapshot"
            && snapshot.goalID == request.goalID
            && snapshot.planRevision == request.expectedRevision + 1
            && snapshot.currencyCode == request.currencyCode
            && snapshot.budgetSnapshotState == "synced"
            && snapshot.targetAmount == request.targetAmount
            && abs(serverDate.timeIntervalSince1970
                   - wantedDate.timeIntervalSince1970) < 0.001
            && snapshot.rhythm == request.rhythm
            && snapshot.preferredSavingDay == request.preferredSavingDay
            && snapshot.plannedContributionOverride
                == request.plannedContributionOverride
            && snapshot.items == request.items
    }
}

struct PendingSavingPlanBudgetV2Intent: Codable, Equatable, Sendable {
    struct StoredItem: Codable, Equatable, Sendable {
        let id: UUID
        let title: String
        let minorUnits: Int64
        let isCompleted: Bool
    }

    enum State: String, Codable, Sendable {
        case staged          // Original request retained across timeout/relaunch
        case acknowledged    // Receipt checked; still need FRESH cloud read
        case verified        // Cloud read checked; local SwiftData NOT merged
        case reconciled      // Exact local plan persisted and freshly verified
        case conflicted      // Must obtain explicit decision on stale edit
        case discarded       // Durable terminal UUID tombstone after decision
    }

    let ownerID: UUID
    let requestID: UUID
    let goalID: UUID
    let expectedRevision: Int64
    let targetMinorUnits: Int64
    let currencyCode: String
    let targetDate: String
    let rhythm: String
    let preferredSavingDay: Int?
    let plannedContributionMinorUnits: Int64?
    let items: [StoredItem]
    let budgetImportConfirmed: Bool
    let createdAt: Date
    var state: State
    var responseRevision: Int64?
    var localBaseline: SavingPlanBudgetV2LocalProjection?

    init(request: SavingPlanBudgetV2Request, ownerID: UUID,
         createdAt: Date = .now) throws {
        guard request.expectedOwnerID == ownerID,
              let target = PipoGoalCurrency.minorUnits(
                request.targetAmount, code: request.currencyCode),
              target > 0, request.targetDate.count <= 40,
              createdAt.timeIntervalSince1970.isFinite
        else { throw SavingPlanBudgetV2JournalError.invalidJournal }
        self.ownerID = ownerID
        requestID = request.requestID
        goalID = request.goalID
        expectedRevision = request.expectedRevision
        targetMinorUnits = target
        currencyCode = request.currencyCode
        targetDate = request.targetDate
        rhythm = request.rhythm
        preferredSavingDay = request.preferredSavingDay
        plannedContributionMinorUnits = request.plannedContributionOverride.flatMap {
            PipoGoalCurrency.minorUnits($0, code: request.currencyCode)
        }
        items = try request.items.map { item in
            guard let minor = PipoGoalCurrency.minorUnits(
                item.amount, code: request.currencyCode), minor > 0
            else { throw SavingPlanBudgetV2JournalError.invalidJournal }
            return StoredItem(id: item.id, title: item.title,
                              minorUnits: minor, isCompleted: item.isCompleted)
        }
        budgetImportConfirmed = request.budgetImportConfirmed
        self.createdAt = createdAt
        state = .staged
        responseRevision = nil
    }

    /// All JSON is UNTRUSTED on relaunch. Reconstruct the canonical V2 RPC
    /// request rather than trusting decoded item totals/UUIDs/currency.
    func checkedRequest(for expectedOwnerID: UUID) throws
        -> SavingPlanBudgetV2Request {
        guard ownerID == expectedOwnerID,
              let date = ISO8601DateFormatter().date(from: targetDate),
              createdAt.timeIntervalSince1970.isFinite
        else { throw SavingPlanBudgetV2JournalError.invalidJournal }
        do {
            let budget = try items.map {
                try SavingPlanBudgetV2Item(
                    id: $0.id, title: $0.title, minorUnits: $0.minorUnits,
                    currencyCode: currencyCode, isCompleted: $0.isCompleted
                )
            }
            let reconstructed = try SavingPlanBudgetV2Request(
                requestID: requestID, goalID: goalID,
                expectedRevision: expectedRevision,
                ownerID: expectedOwnerID, currencyCode: currencyCode,
                targetMinorUnits: targetMinorUnits, targetDate: date,
                rhythm: rhythm, preferredSavingDay: preferredSavingDay,
                plannedContributionMinorUnits: plannedContributionMinorUnits,
                items: budget,
                cloudBudgetNeedsReview: budgetImportConfirmed,
                userReviewedBudget: budgetImportConfirmed
            )
            guard reconstructed.targetDate == targetDate,
                  reconstructed.items == budget,
                  reconstructed.budgetImportConfirmed == budgetImportConfirmed
            else { throw SavingPlanBudgetV2JournalError.invalidJournal }
            if let localBaseline {
                try localBaseline.validate()
                guard localBaseline.ownerID == ownerID, localBaseline.goalID == goalID,
                      localBaseline.currencyCode == currencyCode
                else { throw SavingPlanBudgetV2JournalError.invalidJournal }
            }
            if state == .reconciled && localBaseline == nil {
                throw SavingPlanBudgetV2JournalError.invalidJournal
            }
            switch state {
            case .staged:
                guard responseRevision == nil else {
                    throw SavingPlanBudgetV2JournalError.invalidJournal
                }
            case .acknowledged, .verified, .reconciled:
                guard responseRevision == expectedRevision + 1 else {
                    throw SavingPlanBudgetV2JournalError.invalidJournal
                }
            case .conflicted, .discarded:
                guard let responseRevision,
                      responseRevision >= 0,
                      responseRevision != expectedRevision else {
                    throw SavingPlanBudgetV2JournalError.invalidJournal
                }
            }
            return reconstructed
        } catch {
            throw SavingPlanBudgetV2JournalError.invalidJournal
        }
    }
}

/// No production call site. No automatic retry/rebase, no clearing of a
/// verified V2 intent before separately reviewed SwiftData reconciliation.
@MainActor
final class SavingPlanBudgetV2IntentJournal {
    private let directory: URL
    private let files: FileManager
    private let maximumEntries = 100 // no silent eviction/compaction

    init(directory: URL, fileManager: FileManager = .default) {
        self.directory = directory
        files = fileManager
    }

    static func inApplicationSupport() throws -> SavingPlanBudgetV2IntentJournal {
        let root = try FileManager.default.url(
            for: .applicationSupportDirectory, in: .userDomainMask,
            appropriateFor: nil, create: true
        )
        return SavingPlanBudgetV2IntentJournal(
            directory: root.appendingPathComponent(
                "PipoPendingBudgetCASV2", isDirectory: true
            )
        )
    }

    func all(for ownerID: UUID) throws -> [PendingSavingPlanBudgetV2Intent] {
        let url = fileURL(for: ownerID)
        guard files.fileExists(atPath: url.path) else { return [] }
        let entries: [PendingSavingPlanBudgetV2Intent]
        do {
            entries = try JSONDecoder().decode(
                [PendingSavingPlanBudgetV2Intent].self, from: Data(contentsOf: url)
            )
        } catch {
            throw SavingPlanBudgetV2JournalError.invalidJournal
        }
        guard entries.count <= maximumEntries else {
            throw SavingPlanBudgetV2JournalError.tooManyIntents
        }
        var ids = Set<UUID>(), activeGoals = Set<UUID>()
        for entry in entries {
            guard ids.insert(entry.requestID).inserted else {
                throw SavingPlanBudgetV2JournalError.invalidJournal
            }
            if entry.state != .discarded && entry.state != .reconciled {
                guard activeGoals.insert(entry.goalID).inserted else {
                    throw SavingPlanBudgetV2JournalError.invalidJournal
                }
            }
            _ = try entry.checkedRequest(for: ownerID)
        }
        return entries
    }

    func pending(for ownerID: UUID) throws -> [PendingSavingPlanBudgetV2Intent] {
        try all(for: ownerID).filter { $0.state != .discarded && $0.state != .reconciled }
    }

    /// Staging must precede network I/O; an exact retry keeps the UUID and
    /// immutable budget. A different payload with the same UUID fails.
    @discardableResult
    func stage(_ request: SavingPlanBudgetV2Request, ownerID: UUID) throws
        -> PendingSavingPlanBudgetV2Intent {
        guard request.expectedOwnerID == ownerID else {
            throw SavingPlanBudgetV2JournalError.accountChanged
        }
        var entries = try all(for: ownerID)
        if let previous = entries.first(where: { $0.requestID == request.requestID }) {
            guard try previous.checkedRequest(for: ownerID) == request else {
                throw SavingPlanBudgetV2JournalError.idempotencyConflict
            }
            return previous
        }
        guard !entries.contains(where: {
            $0.goalID == request.goalID && $0.state != .discarded && $0.state != .reconciled
        }) else { throw SavingPlanBudgetV2JournalError.goalAlreadyPending }
        guard entries.count < maximumEntries else {
            throw SavingPlanBudgetV2JournalError.tooManyIntents
        }
        let pending = try PendingSavingPlanBudgetV2Intent(
            request: request, ownerID: ownerID
        )
        entries.append(pending)
        try persist(entries, for: ownerID)
        return pending
    }

    /// Capture the reviewed local baseline BEFORE network delivery. Never
    /// replace it after a receipt, conflict or relaunch.
    func recordLocalBaseline(_ baseline: SavingPlanBudgetV2LocalProjection,
                             request: SavingPlanBudgetV2Request, ownerID: UUID) throws {
        try baseline.validate()
        guard baseline.ownerID == ownerID, baseline.goalID == request.goalID,
              baseline.currencyCode == request.currencyCode,
              request.expectedOwnerID == ownerID
        else { throw SavingPlanBudgetV2JournalError.localNotReady }
        _ = try stage(request, ownerID: ownerID)
        var entries = try all(for: ownerID)
        guard let i = entries.firstIndex(where: { $0.requestID == request.requestID })
        else { throw SavingPlanBudgetV2JournalError.unknownIntent }
        if let existing = entries[i].localBaseline {
            guard existing == baseline else { throw SavingPlanBudgetV2JournalError.localNotReady }
            return
        }
        guard entries[i].state == .staged else { throw SavingPlanBudgetV2JournalError.invalidTransition }
        entries[i].localBaseline = baseline
        try persist(entries, for: ownerID)
    }

    /// The caller reads the persisted model through a fresh context; the
    /// journal validates the entire expected local projection and retains
    /// the terminal UUID tombstone. Never mark a mismatched save complete.
    func recordLocalCommit(_ local: SavingPlanBudgetV2LocalProjection,
                           requestID: UUID, ownerID: UUID) throws {
        var entries = try all(for: ownerID)
        guard let i = entries.firstIndex(where: { $0.requestID == requestID })
        else { throw SavingPlanBudgetV2JournalError.unknownIntent }
        guard entries[i].state == .verified || entries[i].state == .reconciled,
              entries[i].localBaseline != nil,
              local == (try SavingPlanBudgetV2LocalProjection.desired(entries[i].checkedRequest(for: ownerID)))
        else { throw SavingPlanBudgetV2JournalError.localNotReady }
        if entries[i].state == .reconciled { return }
        entries[i].state = .reconciled
        try persist(entries, for: ownerID)
    }

    /// Caller must validate Auth before AND after the awaited RPC, and pass
    /// only the exact decoded response from the authenticated server.
    func recordVerifiedResponse(
        _ response: SavingPlanBudgetV2WireResponse,
        requestID: UUID, ownerID: UUID, authenticatedOwnerID: UUID
    ) throws {
        guard ownerID == authenticatedOwnerID else {
            throw SavingPlanBudgetV2JournalError.accountChanged
        }
        var entries = try all(for: ownerID)
        guard let i = entries.firstIndex(where: { $0.requestID == requestID })
        else { throw SavingPlanBudgetV2JournalError.unknownIntent }
        let request = try entries[i].checkedRequest(for: ownerID)
        let outcome = try SavingPlanBudgetV2ReceiptValidator.verify(
            response, for: request
        )
        let next: PendingSavingPlanBudgetV2Intent.State
        let revision: Int64
        switch outcome {
        case .applied(_, let accepted):
            next = .acknowledged
            revision = accepted
        case .conflict(let current):
            next = .conflicted
            revision = current
        }
        if entries[i].state != .staged {
            let isExactRepeat = entries[i].state == next
                || (entries[i].state == .verified && next == .acknowledged)
            guard isExactRepeat,
                  entries[i].responseRevision == revision
            else { throw SavingPlanBudgetV2JournalError.invalidTransition }
            return
        }
        entries[i].state = next
        entries[i].responseRevision = revision
        try persist(entries, for: ownerID)
    }

    /// Never mark a receipt completed on response alone. This stage still
    /// does NOT change any SwiftData, savings, XP, achievements or local items.
    func recordAuthenticatedCurrentReadback(
        _ snapshot: SavingPlanBudgetV2CloudSnapshot,
        requestID: UUID, ownerID: UUID, authenticatedOwnerID: UUID
    ) throws {
        guard ownerID == authenticatedOwnerID else {
            throw SavingPlanBudgetV2JournalError.accountChanged
        }
        var entries = try all(for: ownerID)
        guard let i = entries.firstIndex(where: { $0.requestID == requestID })
        else { throw SavingPlanBudgetV2JournalError.unknownIntent }
        guard entries[i].state == .acknowledged || entries[i].state == .verified
        else { throw SavingPlanBudgetV2JournalError.invalidTransition }
        let request = try entries[i].checkedRequest(for: ownerID)
        guard SavingPlanBudgetV2SnapshotVerifier.matchesCurrent(
            snapshot, request: request, authenticatedOwnerID: authenticatedOwnerID
        ) else { throw SavingPlanBudgetV2JournalError.unverifiedReadback }
        if entries[i].state == .verified { return }
        entries[i].state = .verified
        try persist(entries, for: ownerID)
    }

    /// User chooses to DISCARD after a stale conflict; keep an immutable
    /// tombstone to prevent accidental UUID reuse during later restarts.
    func discardConflictedAfterUserDecision(
        requestID: UUID, ownerID: UUID, userConfirmedDiscard: Bool
    ) throws {
        guard userConfirmedDiscard else {
            throw SavingPlanBudgetV2JournalError.userDecisionRequired
        }
        var entries = try all(for: ownerID)
        guard let i = entries.firstIndex(where: { $0.requestID == requestID })
        else { throw SavingPlanBudgetV2JournalError.unknownIntent }
        guard entries[i].state == .conflicted else {
            throw SavingPlanBudgetV2JournalError.invalidTransition
        }
        entries[i].state = .discarded
        try persist(entries, for: ownerID)
    }

    private func fileURL(for ownerID: UUID) -> URL {
        directory.appendingPathComponent(
            ownerID.uuidString.lowercased() + ".json", isDirectory: false
        )
    }

    private func persist(
        _ entries: [PendingSavingPlanBudgetV2Intent], for ownerID: UUID
    ) throws {
        try files.createDirectory(
            at: directory, withIntermediateDirectories: true
        )
        let data = try JSONEncoder().encode(entries)
        #if os(iOS)
        try data.write(
            to: fileURL(for: ownerID),
            options: [.atomic, .completeFileProtectionUnlessOpen]
        )
        #else
        try data.write(to: fileURL(for: ownerID), options: [.atomic])
        #endif
    }
}

// MARK: - #80 staged remote submission orchestration
// A verified cloud readback is NOT a local SwiftData save. The production UI
// remains review-only and no normal build defines the staging flag.
@MainActor
enum SavingPlanBudgetV2Submission {
    static func reconcile(
        request: SavingPlanBudgetV2Request,
        journal: SavingPlanBudgetV2IntentJournal,
        currentOwner: () -> UUID?,
        apply: (SavingPlanBudgetV2Request) async throws -> SavingPlanBudgetV2WireResponse,
        read: (UUID) async throws -> SavingPlanBudgetV2CloudSnapshot
    ) async throws -> PendingSavingPlanBudgetV2Intent.State {
        let owner = request.expectedOwnerID
        func checkOwner() throws {
            try Task.checkCancellation()
            guard currentOwner() == owner else {
                throw SavingPlanBudgetV2JournalError.accountChanged
            }
        }
        func intent() throws -> PendingSavingPlanBudgetV2Intent {
            guard let entry = try journal.all(for: owner).first(where: {
                $0.requestID == request.requestID
            }) else { throw SavingPlanBudgetV2JournalError.unknownIntent }
            return entry
        }
        try checkOwner()
        var entry = try journal.stage(request, ownerID: owner)
        switch entry.state {
        case .discarded:
            throw SavingPlanBudgetV2JournalError.invalidTransition
        case .reconciled:
            return .reconciled // Terminal UUID; never resend.
        case .conflicted:
            return .conflicted
        case .staged:
            // The durable exact UUID and payload exist before network I/O.
            // A timeout leaves the request staged; explicit retry reuses it.
            let response = try await apply(try entry.checkedRequest(for: owner))
            try checkOwner()
            try journal.recordVerifiedResponse(response, requestID: request.requestID,
                ownerID: owner, authenticatedOwnerID: owner)
            entry = try intent()
        case .acknowledged, .verified:
            break // Never issue another write after a receipt.
        }
        if entry.state == .conflicted { return .conflicted }
        guard entry.state == .acknowledged || entry.state == .verified else {
            throw SavingPlanBudgetV2JournalError.invalidTransition
        }
        try checkOwner()
        let snapshot = try await read(request.goalID)
        try checkOwner()
        try journal.recordAuthenticatedCurrentReadback(snapshot,
            requestID: request.requestID, ownerID: owner, authenticatedOwnerID: owner)
        return try intent().state
    }
}

// MARK: - #80: Dormant insert-only goal and authoritative readback contract
//
// This is an unconnected contract, NOT a network operation. The live app
// continues its old goal UPSERT until the signed-client compatibility gate.
// Never treat INSERT conflict/timeout as success without a verified SELECT.

enum SavingGoalCreateContractError: Error, Equatable {
    case invalidGoal
    case invalidAmount
    case invalidSchedule
    case accountChanged
    case missingOrInvisible
    case mismatchedRemoteGoal
    case remotelyRevised
}

/// INSERT-only payload: stable UUID and exact goal amounts. user_id is
/// intentionally omitted so PostgreSQL defaults it to auth.uid() under RLS.
/// The expected owner exists only in local verification, not the wire JSON.
struct SavingGoalCreateOnlyRequest: Encodable, Equatable, Sendable {
    let goalID: UUID
    let expectedOwnerID: UUID
    let title: String
    let category: String
    let customCategory: String?
    let targetAmount: Decimal
    let currencyCode: String
    let startDate: String
    let targetDate: String
    let rhythm: String
    let preferredSavingDay: Int?
    let plannedContributionOverride: Decimal?

    init(
        goalID: UUID, ownerID: UUID, title: String, category: String,
        customCategory: String?, targetMinorUnits: Int64,
        currencyCode: String, startDate: Date, targetDate: Date,
        rhythm: String, preferredSavingDay: Int?,
        plannedContributionMinorUnits: Int64?
    ) throws {
        let normalizedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedCustom = customCategory?.trimmingCharacters(
            in: .whitespacesAndNewlines
        )
        guard !normalizedTitle.isEmpty && normalizedTitle.count <= 120,
              ["gadget", "trip", "gift", "debt", "automotive", "house", "other"]
                .contains(category),
              normalizedCustom == nil || (normalizedCustom!.count > 0
                && normalizedCustom!.count <= 80)
        else { throw SavingGoalCreateContractError.invalidGoal }

        guard currencyCode == currencyCode.uppercased(),
              PipoGoalCurrency.isSupported(currencyCode),
              targetMinorUnits > 0,
              PipoGoalCurrency.minorUnits(
                PipoGoalCurrency.decimal(targetMinorUnits, code: currencyCode),
                code: currencyCode
              ) == targetMinorUnits
        else { throw SavingGoalCreateContractError.invalidAmount }

        var override: Decimal?
        if let plannedContributionMinorUnits {
            guard plannedContributionMinorUnits > 0,
                  PipoGoalCurrency.minorUnits(
                    PipoGoalCurrency.decimal(
                        plannedContributionMinorUnits, code: currencyCode
                    ), code: currencyCode
                  ) == plannedContributionMinorUnits
            else { throw SavingGoalCreateContractError.invalidAmount }
            override = PipoGoalCurrency.decimal(
                plannedContributionMinorUnits, code: currencyCode
            )
        }
        guard startDate.timeIntervalSince1970.isFinite,
              targetDate.timeIntervalSince1970.isFinite,
              targetDate >= startDate,
              ["daily", "weekly", "biWeekly", "monthly", "flexible"].contains(rhythm),
              preferredSavingDay == nil || (1...31).contains(preferredSavingDay!),
              (rhythm != "daily" && rhythm != "flexible"
                || preferredSavingDay == nil),
              (rhythm != "weekly" && rhythm != "biWeekly"
                || preferredSavingDay == nil || preferredSavingDay! <= 7),
              rhythm != "flexible" || override == nil
        else { throw SavingGoalCreateContractError.invalidSchedule }

        self.goalID = goalID
        expectedOwnerID = ownerID
        self.title = normalizedTitle
        self.category = category
        self.customCategory = normalizedCustom
        targetAmount = PipoGoalCurrency.decimal(
            targetMinorUnits, code: currencyCode
        )
        self.currencyCode = currencyCode
        let timestamp = ISO8601DateFormatter()
        self.startDate = timestamp.string(from: startDate)
        self.targetDate = timestamp.string(from: targetDate)
        self.rhythm = rhythm
        self.preferredSavingDay = preferredSavingDay
        plannedContributionOverride = override
    }

    enum CodingKeys: String, CodingKey {
        case title, category, rhythm
        case goalID = "id"
        case customCategory = "custom_category"
        case targetAmount = "target_amount"
        case currencyCode = "currency_code"
        case startDate = "start_date"
        case targetDate = "target_date"
        case preferredSavingDay = "preferred_saving_day"
        case plannedContributionOverride = "planned_contribution_override"
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(goalID, forKey: .goalID)
        try c.encode(title, forKey: .title)
        try c.encode(category, forKey: .category)
        try c.encode(customCategory, forKey: .customCategory)
        try c.encode(targetAmount, forKey: .targetAmount)
        try c.encode(currencyCode, forKey: .currencyCode)
        try c.encode(startDate, forKey: .startDate)
        try c.encode(targetDate, forKey: .targetDate)
        try c.encode(rhythm, forKey: .rhythm)
        try c.encode(preferredSavingDay, forKey: .preferredSavingDay)
        try c.encode(plannedContributionOverride, forKey: .plannedContributionOverride)
    }
}

/// A *fresh* SELECT from the RLS-filtered goal table. This DTO is not
/// itself proof the query was authenticated; verify the session before and
/// after fetching and pass only rows from that confirmed owner-scoped read.
struct SavingGoalAuthoritativeCloudRow: Decodable, Sendable {
    let goalID: UUID
    let ownerID: UUID
    let title: String
    let category: String
    let customCategory: String?
    let targetAmount: Decimal
    let currencyCode: String
    let startDate: String
    let targetDate: String
    let rhythm: String
    let preferredSavingDay: Int?
    let plannedContributionOverride: Decimal?
    let planRevision: Int64

    enum CodingKeys: String, CodingKey {
        case title, category, rhythm
        case goalID = "id"
        case ownerID = "user_id"
        case customCategory = "custom_category"
        case targetAmount = "target_amount"
        case currencyCode = "currency_code"
        case startDate = "start_date"
        case targetDate = "target_date"
        case preferredSavingDay = "preferred_saving_day"
        case plannedContributionOverride = "planned_contribution_override"
        case planRevision = "plan_revision"
    }
}

/// Bounded account inventory for recovery review. This is not proof of a
/// complete account backup: profile, groups, photos, lifecycle and history
/// are intentionally not inferred from goal metadata. No local data changes.
enum SavingAccountRecoveryInventoryError: Error, Equatable {
    case accountChanged
    case tooManyGoals
    case invalidMetadata
    case duplicateGoal
    case conflictingLocalOwner
}

struct SavingAccountRecoveryInventory {
    struct LocalIdentity {
        let goalID: UUID
        let ownerID: UUID?
        let isGroup: Bool
    }
    struct Candidate {
        let metadata: SavingGoalAuthoritativeCloudRow
        let targetMinor: Int64
        let startDate: Date
        let targetDate: Date
        let plannedMinor: Int64?
    }
    let cloudOnly: [Candidate]
    let sharedIDs: [UUID]
    let localOnlyIDs: [UUID]

    static func prepare(owner: UUID, authenticatedOwner: UUID?,
                        remote: [SavingGoalAuthoritativeCloudRow],
                        local: [LocalIdentity]) throws -> Self {
        guard authenticatedOwner == owner else { throw SavingAccountRecoveryInventoryError.accountChanged }
        guard remote.count <= 500, local.count <= 10_000 else {
            throw SavingAccountRecoveryInventoryError.tooManyGoals
        }
        var remoteIDs = Set<UUID>(), localIDs = Set<UUID>()
        let localPersonal = local.filter { $0.ownerID == owner && !$0.isGroup }
        for item in localPersonal {
            guard localIDs.insert(item.goalID).inserted else { throw SavingAccountRecoveryInventoryError.duplicateGoal }
        }
        func parse(_ value: String) -> Date? {
            let formatter = ISO8601DateFormatter()
            formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            if let date = formatter.date(from: value) { return date }
            formatter.formatOptions = [.withInternetDateTime]
            return formatter.date(from: value)
        }
        var missing = [Candidate](), shared = [UUID]()
        for row in remote {
            guard row.ownerID == owner, row.planRevision >= 0,
                  row.currencyCode == row.currencyCode.uppercased(),
                  let target = PipoGoalCurrency.minorUnits(row.targetAmount, code: row.currencyCode),
                  target > 0, let start = parse(row.startDate), let due = parse(row.targetDate)
            else { throw SavingAccountRecoveryInventoryError.invalidMetadata }
            guard remoteIDs.insert(row.goalID).inserted else { throw SavingAccountRecoveryInventoryError.duplicateGoal }
            let matches = local.filter { $0.goalID == row.goalID }
            guard matches.count <= 1, matches.allSatisfy({ $0.ownerID == owner && !$0.isGroup })
            else { throw SavingAccountRecoveryInventoryError.conflictingLocalOwner }
            let planned = row.plannedContributionOverride.flatMap {
                PipoGoalCurrency.minorUnits($0, code: row.currencyCode)
            }
            guard row.plannedContributionOverride == nil || (planned ?? 0) > 0
            else { throw SavingAccountRecoveryInventoryError.invalidMetadata }
            // Reuse the existing canonical currency and scheduling contract.
            let checked = try SavingGoalCreateOnlyRequest(goalID: row.goalID, ownerID: owner,
                title: row.title, category: row.category, customCategory: row.customCategory,
                targetMinorUnits: target, currencyCode: row.currencyCode, startDate: start,
                targetDate: due, rhythm: row.rhythm, preferredSavingDay: row.preferredSavingDay,
                plannedContributionMinorUnits: planned)
            guard checked.title == row.title, checked.customCategory == row.customCategory
            else { throw SavingAccountRecoveryInventoryError.invalidMetadata }
            if localIDs.contains(row.goalID) { shared.append(row.goalID) }
            else { missing.append(.init(metadata: row, targetMinor: target, startDate: start,
                                        targetDate: due, plannedMinor: planned)) }
        }
        let order: (UUID, UUID) -> Bool = { $0.uuidString < $1.uuidString }
        return .init(cloudOnly: missing.sorted { order($0.metadata.goalID, $1.metadata.goalID) },
                     sharedIDs: shared.sorted(by: order),
                     localOnlyIDs: localIDs.subtracting(remoteIDs).sorted(by: order))
    }
}

/// Exact-currency, contribution-only recovery from the same atomic RPC.
/// A distinct DTO keeps the existing IDR-only adjustment client unchanged.
/// No exchange rates, Double accumulation or implicit adjustment migration.
struct SavingExactContributionSnapshot: Decodable, Sendable {
    struct Row: Decodable, Sendable {
        let id: UUID
        let goalID: UUID
        let userID: UUID
        let amount: Decimal
        let xpEarned: Int
        let date: String
        enum CodingKeys: String, CodingKey {
            case id, amount, date
            case goalID = "goal_id"
            case userID = "user_id"
            case xpEarned = "xp_earned"
        }
    }
    struct AdjustmentMarker: Decodable, Sendable { let id: UUID }
    let goalID: UUID
    let userID: UUID
    let currencyCode: String
    let contributions: [Row]
    let adjustments: [AdjustmentMarker]
    enum CodingKeys: String, CodingKey {
        case goalID = "goal_id"
        case userID = "user_id"
        case currencyCode = "currency_code"
        case contributions, adjustments
    }
}

enum SavingExactRecoveryError: Error, Equatable {
    case accountChanged
    case invalidSnapshot
    case adjustmentReviewRequired
    case invalidAmount
    case invalidDate
    case duplicateEvent
    case conflictingLocalEvent
}

struct SavingExactRecoveryPreview: Equatable {
    struct Entry: Equatable {
        let id: UUID
        let goalID: UUID
        let ownerID: UUID
        let currencyCode: String
        let minor: Int64
        let xp: Int
        let date: Date
    }
    let remoteOnly: [Entry]
    let localOnly: [Entry]
    let matchedIDs: [UUID]
    let verifiedRemoteMinor: Int64
    let unionMinor: Int64
    let historicalXP: Int

    static func prepare(goalID: UUID, owner: UUID, authenticatedOwner: UUID?,
                        currency: String, remote: SavingExactContributionSnapshot,
                        local: [Entry]) throws -> Self {
        guard authenticatedOwner == owner else { throw SavingExactRecoveryError.accountChanged }
        guard remote.goalID == goalID, remote.userID == owner,
              currency == currency.uppercased(), PipoGoalCurrency.isSupported(currency),
              remote.currencyCode == currency,
              remote.contributions.count <= 10_000, local.count <= 10_000
        else { throw SavingExactRecoveryError.invalidSnapshot }
        guard remote.adjustments.isEmpty else { throw SavingExactRecoveryError.adjustmentReviewRequired }
        func parse(_ date: String) throws -> Date {
            let formatter = ISO8601DateFormatter()
            formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            if let instant = formatter.date(from: date) { return instant }
            formatter.formatOptions = [.withInternetDateTime]
            guard let instant = formatter.date(from: date) else { throw SavingExactRecoveryError.invalidDate }
            return instant
        }
        func validate(_ entry: Entry) throws {
            guard entry.goalID == goalID, entry.ownerID == owner, entry.currencyCode == currency,
                  entry.minor > 0, entry.xp >= 0, entry.date.timeIntervalSince1970.isFinite,
                  PipoGoalCurrency.minorUnits(PipoGoalCurrency.decimal(entry.minor, code: currency),
                                              code: currency) == entry.minor
            else { throw SavingExactRecoveryError.invalidSnapshot }
        }
        var byRemote = [UUID: Entry](), byLocal = [UUID: Entry]()
        var cloudMinor: Int64 = 0, cloudXP = 0
        for row in remote.contributions {
            guard let minor = PipoGoalCurrency.minorUnits(row.amount, code: currency)
            else { throw SavingExactRecoveryError.invalidAmount }
            let entry = Entry(id: row.id, goalID: row.goalID, ownerID: row.userID,
                              currencyCode: currency, minor: minor, xp: row.xpEarned,
                              date: try parse(row.date))
            try validate(entry)
            guard byRemote.updateValue(entry, forKey: entry.id) == nil else { throw SavingExactRecoveryError.duplicateEvent }
            let (sum, overflow) = cloudMinor.addingReportingOverflow(minor)
            let (xp, xpOverflow) = cloudXP.addingReportingOverflow(entry.xp)
            guard !overflow, !xpOverflow,
                  PipoGoalCurrency.minorUnits(PipoGoalCurrency.decimal(sum, code: currency),
                                              code: currency) == sum
            else { throw SavingExactRecoveryError.invalidAmount }
            cloudMinor = sum; cloudXP = xp
        }
        var union = cloudMinor, xp = cloudXP
        let timestamp = ISO8601DateFormatter()
        for entry in local {
            try validate(entry)
            guard byLocal.updateValue(entry, forKey: entry.id) == nil else { throw SavingExactRecoveryError.duplicateEvent }
            if let other = byRemote[entry.id] {
                guard other.minor == entry.minor, other.xp == entry.xp,
                      timestamp.string(from: other.date) == timestamp.string(from: entry.date)
                else { throw SavingExactRecoveryError.conflictingLocalEvent }
            } else {
                let (sum, overflow) = union.addingReportingOverflow(entry.minor)
                let (nextXP, xpOverflow) = xp.addingReportingOverflow(entry.xp)
                guard !overflow, !xpOverflow,
                      PipoGoalCurrency.minorUnits(PipoGoalCurrency.decimal(sum, code: currency),
                                                  code: currency) == sum
                else { throw SavingExactRecoveryError.invalidAmount }
                union = sum; xp = nextXP
            }
        }
        let order: (Entry, Entry) -> Bool = { $0.id.uuidString < $1.id.uuidString }
        return .init(remoteOnly: byRemote.values.filter { byLocal[$0.id] == nil }.sorted(by: order),
                     localOnly: byLocal.values.filter { byRemote[$0.id] == nil }.sorted(by: order),
                     matchedIDs: byRemote.keys.filter { byLocal[$0] != nil }.sorted { $0.uuidString < $1.uuidString },
                     verifiedRemoteMinor: cloudMinor, unionMinor: union, historicalXP: xp)
    }
}

enum SavingGoalCreateReadbackVerifier {
    private static func parseInstant(_ value: String) -> Date? {
        let seconds = ISO8601DateFormatter()
        if let instant = seconds.date(from: value) { return instant }
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return fractional.date(from: value)
    }

    /// Do NOT retry INSERT or mark the goal cloud-saved when readback is
    /// nil, foreign, changed, malformed, or revision > 0. In particular,
    /// a duplicate-key 409 is not evidence that the payload is identical.
    static func verify(
        _ row: SavingGoalAuthoritativeCloudRow?,
        for request: SavingGoalCreateOnlyRequest,
        authenticatedOwnerID: UUID
    ) throws {
        guard authenticatedOwnerID == request.expectedOwnerID else {
            throw SavingGoalCreateContractError.accountChanged
        }
        guard let row else {
            throw SavingGoalCreateContractError.missingOrInvisible
        }
        guard row.ownerID == authenticatedOwnerID,
              row.goalID == request.goalID
        else { throw SavingGoalCreateContractError.mismatchedRemoteGoal }
        guard row.planRevision == 0 else {
            throw SavingGoalCreateContractError.remotelyRevised
        }
        guard row.title == request.title,
              row.category == request.category,
              row.customCategory == request.customCategory,
              row.targetAmount == request.targetAmount,
              row.currencyCode == request.currencyCode,
              row.rhythm == request.rhythm,
              row.preferredSavingDay == request.preferredSavingDay,
              row.plannedContributionOverride == request.plannedContributionOverride,
              let start = parseInstant(row.startDate),
              let target = parseInstant(row.targetDate),
              let expectedStart = parseInstant(request.startDate),
              let expectedTarget = parseInstant(request.targetDate),
              start == expectedStart, target == expectedTarget
        else { throw SavingGoalCreateContractError.mismatchedRemoteGoal }
    }
}

// MARK: - #80: Durable first-goal create journal (inactive, NO network)
//
// Separate from the pending *plan-edit* journal. A goal's UUID itself is
// the stable INSERT idempotency key, including across timeout and relaunch.
// No automatic retries, live calls, SwiftData mutation, XP, or money movement.

enum SavingGoalCreateJournalError: Error, Equatable {
    case invalidJournal
    case idempotencyConflict
    case tooManyPendingGoals
    case unknownGoal
    case accountChanged
    case untrustedReadback
    case invalidTransition
    case userDecisionRequired
    case localNotReady
}

struct PendingSavingGoalCreateIntent: Codable, Equatable, Sendable {
    enum State: String, Codable, Sendable {
        case staged       // Persisted but no INSERT has been attempted.
        case attempted    // INSERT may have committed; MUST read before retry.
        case verified     // Exact owner/goal/revision-zero readback; local merge pending.
        case conflicted   // Owned goal exists but differs; user decision required.
        case reconciled   // Persisted local goal verified; durable terminal receipt.
    }

    let ownerID: UUID
    let goalID: UUID
    let title: String
    let category: String
    let customCategory: String?
    let targetMinorUnits: Int64
    let currencyCode: String
    let startDate: String
    let targetDate: String
    let rhythm: String
    let preferredSavingDay: Int?
    let plannedContributionMinorUnits: Int64?
    let createdAt: Date
    var state: State
    var observedRevision: Int64?

    init(request: SavingGoalCreateOnlyRequest, createdAt: Date = .now) throws {
        guard let amount = PipoGoalCurrency.minorUnits(
                request.targetAmount, code: request.currencyCode),
              createdAt.timeIntervalSince1970.isFinite,
              (request.plannedContributionOverride == nil ||
               PipoGoalCurrency.minorUnits(
                 request.plannedContributionOverride!, code: request.currencyCode) != nil)
        else { throw SavingGoalCreateJournalError.invalidJournal }

        ownerID = request.expectedOwnerID
        goalID = request.goalID
        title = request.title
        category = request.category
        customCategory = request.customCategory
        targetMinorUnits = amount
        currencyCode = request.currencyCode
        startDate = request.startDate
        targetDate = request.targetDate
        rhythm = request.rhythm
        preferredSavingDay = request.preferredSavingDay
        plannedContributionMinorUnits = request.plannedContributionOverride.flatMap {
            PipoGoalCurrency.minorUnits($0, code: request.currencyCode)
        }
        self.createdAt = createdAt
        state = .staged
        observedRevision = nil
    }

    /// An on-disk JSON file is untrusted even when named after this user.
    /// Reconstruct the canonical request and check every immutable field.
    func checkedRequest(for ownerID: UUID) throws -> SavingGoalCreateOnlyRequest {
        guard self.ownerID == ownerID,
              createdAt.timeIntervalSince1970.isFinite,
              startDate.count <= 40, targetDate.count <= 40,
              let start = ISO8601DateFormatter().date(from: startDate),
              let target = ISO8601DateFormatter().date(from: targetDate)
        else { throw SavingGoalCreateJournalError.invalidJournal }
        let canonical: SavingGoalCreateOnlyRequest
        do {
            canonical = try SavingGoalCreateOnlyRequest(
                goalID: goalID, ownerID: ownerID,
                title: title, category: category, customCategory: customCategory,
                targetMinorUnits: targetMinorUnits, currencyCode: currencyCode,
                startDate: start, targetDate: target, rhythm: rhythm,
                preferredSavingDay: preferredSavingDay,
                plannedContributionMinorUnits: plannedContributionMinorUnits
            )
        } catch {
            throw SavingGoalCreateJournalError.invalidJournal
        }
        guard canonical.title == title,
              canonical.customCategory == customCategory,
              canonical.startDate == startDate, canonical.targetDate == targetDate
        else { throw SavingGoalCreateJournalError.invalidJournal }
        switch state {
        case .staged, .attempted:
            guard observedRevision == nil else {
                throw SavingGoalCreateJournalError.invalidJournal
            }
        case .verified, .reconciled:
            guard observedRevision == 0 else {
                throw SavingGoalCreateJournalError.invalidJournal
            }
        case .conflicted:
            guard let observedRevision, observedRevision >= 0 else {
                throw SavingGoalCreateJournalError.invalidJournal
            }
        }
        return canonical
    }
}

/// The journal itself NEVER treats an INSERT success, HTTP 409 or timeout as
/// a verified create. Only a FRESH, session-checked, owner-filtered SELECT
/// may be passed to recordReadback. This trust boundary is caller-enforced.
@MainActor
final class SavingGoalCreateIntentJournal {
    private let directory: URL
    private let files: FileManager
    private let maximumEntries = 100

    init(directory: URL, fileManager: FileManager = .default) {
        self.directory = directory
        self.files = fileManager
    }

    static func inApplicationSupport() throws -> SavingGoalCreateIntentJournal {
        let root = try FileManager.default.url(
            for: .applicationSupportDirectory, in: .userDomainMask,
            appropriateFor: nil, create: true
        )
        return SavingGoalCreateIntentJournal(
            directory: root.appendingPathComponent(
                "PipoPendingGoalCreates", isDirectory: true
            )
        )
    }

    func all(for ownerID: UUID) throws -> [PendingSavingGoalCreateIntent] {
        let path = fileURL(for: ownerID)
        guard files.fileExists(atPath: path.path) else { return [] }
        let entries: [PendingSavingGoalCreateIntent]
        do {
            entries = try JSONDecoder().decode(
                [PendingSavingGoalCreateIntent].self,
                from: Data(contentsOf: path)
            )
        } catch {
            throw SavingGoalCreateJournalError.invalidJournal
        }
        guard entries.count <= maximumEntries else {
            throw SavingGoalCreateJournalError.tooManyPendingGoals
        }
        var ids = Set<UUID>()
        for entry in entries {
            guard ids.insert(entry.goalID).inserted else {
                throw SavingGoalCreateJournalError.invalidJournal
            }
            _ = try entry.checkedRequest(for: ownerID)
        }
        return entries
    }

    /// Only unresolved entries are shown as pending; reconciled entries
    /// remain as durable receipts so an app relaunch cannot re-create a goal.
    func pending(for ownerID: UUID) throws -> [PendingSavingGoalCreateIntent] {
        try all(for: ownerID).filter { $0.state != .reconciled }
    }

    /// Persist BEFORE attempting a future authenticated INSERT. Never
    /// regenerate the goal UUID on relaunch or after an ambiguous timeout.
    @discardableResult
    func stage(_ request: SavingGoalCreateOnlyRequest, ownerID: UUID) throws
        -> PendingSavingGoalCreateIntent {
        guard request.expectedOwnerID == ownerID else {
            throw SavingGoalCreateJournalError.accountChanged
        }
        var entries = try all(for: ownerID)
        if let earlier = entries.first(where: { $0.goalID == request.goalID }) {
            guard try earlier.checkedRequest(for: ownerID) == request else {
                throw SavingGoalCreateJournalError.idempotencyConflict
            }
            return earlier
        }
        guard entries.count < maximumEntries else {
            throw SavingGoalCreateJournalError.tooManyPendingGoals
        }
        let entry = try PendingSavingGoalCreateIntent(request: request)
        entries.append(entry)
        try persist(entries, for: ownerID)
        return entry
    }

    /// Persist BEFORE the first network INSERT. On timeout or crash, read back
    /// the original UUID instead of automatically issuing another INSERT.
    @discardableResult
    func markInsertAttempted(goalID: UUID, ownerID: UUID)
        throws -> SavingGoalCreateOnlyRequest {
        var entries = try all(for: ownerID)
        guard let index = entries.firstIndex(where: { $0.goalID == goalID }) else {
            throw SavingGoalCreateJournalError.unknownGoal
        }
        guard entries[index].state == .staged else {
            throw SavingGoalCreateJournalError.invalidTransition
        }
        let request = try entries[index].checkedRequest(for: ownerID)
        entries[index].state = .attempted
        try persist(entries, for: ownerID)
        return request
    }

    /// Nil/unauthorized readback never changes state. An owned mismatching
    /// row becomes a CONFLICT rather than a new INSERT or an overwrite.
    /// No state transition performs a network request or changes SwiftData.
    @discardableResult
    func recordReadback(
        _ row: SavingGoalAuthoritativeCloudRow?,
        goalID: UUID,
        ownerID: UUID,
        authenticatedOwnerID: UUID
    ) throws -> PendingSavingGoalCreateIntent.State {
        guard authenticatedOwnerID == ownerID else {
            throw SavingGoalCreateJournalError.accountChanged
        }
        var entries = try all(for: ownerID)
        guard let i = entries.firstIndex(where: { $0.goalID == goalID }) else {
            throw SavingGoalCreateJournalError.unknownGoal
        }
        let request = try entries[i].checkedRequest(for: ownerID)

        // Missing row means unknown/invisible, NOT a safe reason to create
        // another UUID or drop the pending entry.
        guard let row else {
            throw SavingGoalCreateContractError.missingOrInvisible
        }
        guard row.ownerID == ownerID, row.goalID == goalID,
              row.planRevision >= 0 else {
            throw SavingGoalCreateJournalError.untrustedReadback
        }
        let next: PendingSavingGoalCreateIntent.State
        do {
            try SavingGoalCreateReadbackVerifier.verify(
                row, for: request, authenticatedOwnerID: authenticatedOwnerID
            )
            next = .verified
        } catch SavingGoalCreateContractError.remotelyRevised {
            next = .conflicted
        } catch SavingGoalCreateContractError.mismatchedRemoteGoal {
            next = .conflicted
        }
        let observed = row.planRevision
        if entries[i].state == .reconciled {
            guard next == .verified, observed == 0 else {
                throw SavingGoalCreateJournalError.invalidTransition
            }
            return .reconciled
        }
        if entries[i].state != .staged && entries[i].state != .attempted {
            guard entries[i].state == next,
                  entries[i].observedRevision == observed else {
                throw SavingGoalCreateJournalError.invalidTransition
            }
            return next
        }
        entries[i].state = next
        entries[i].observedRevision = observed
        try persist(entries, for: ownerID)
        return next
    }

    /// This method is not automatically called from app lifecycle. A future
    /// staging-only SwiftData adapter must first read a FRESH persisted goal
    /// from a separate ModelContext and prove that local records/budget/XP
    /// have not been modified. This writes ONLY a durable terminal receipt
    /// into the create journal: it never edits SwiftData, history, or XP.
    @discardableResult
    func markLocalCommitVerified(
        goalID: UUID, ownerID: UUID, authenticatedOwnerID: UUID,
        local: SavingGoalCreateLocalSnapshot
    ) throws -> PendingSavingGoalCreateIntent.State {
        guard ownerID == authenticatedOwnerID else {
            throw SavingGoalCreateJournalError.accountChanged
        }
        var entries = try all(for: ownerID)
        guard let index = entries.firstIndex(where: { $0.goalID == goalID }) else {
            throw SavingGoalCreateJournalError.unknownGoal
        }
        let pending = entries[index]
        let expected = try pending.checkedRequest(for: ownerID)
        guard expected == local.request else {
            throw SavingGoalCreateJournalError.localNotReady
        }
        // Repeat after an interrupted app cleanup is idempotent and never
        // creates a second goal or changes the already recorded history.
        if pending.state == .reconciled {
            guard pending.observedRevision == 0,
                  local.ownerID == ownerID, local.pendingSavingEventCount == 0,
                  !local.hasLocalOnlyBudgetItems,
                  !local.hasUnresolvedPlanChanges else {
                throw SavingGoalCreateJournalError.localNotReady
            }
            return .reconciled
        }
        guard try SavingGoalCreateLocalReconciler.assess(
            pending: pending, local: local,
            authenticatedOwnerID: authenticatedOwnerID
        ) == .eligibleForExplicitReconciliation else {
            throw SavingGoalCreateJournalError.localNotReady
        }
        entries[index].state = .reconciled
        // Atomic write is the commit. Crash before => verified can retry;
        // crash after => reconciled survives and is hidden from pending().
        try persist(entries, for: ownerID)
        return .reconciled
    }

    func discardConflictedAfterUserDecision(
        goalID: UUID, ownerID: UUID, userConfirmedDiscard: Bool
    ) throws {
        guard userConfirmedDiscard else {
            throw SavingGoalCreateJournalError.userDecisionRequired
        }
        var entries = try all(for: ownerID)
        guard let i = entries.firstIndex(where: { $0.goalID == goalID }) else {
            throw SavingGoalCreateJournalError.unknownGoal
        }
        guard entries[i].state == .conflicted else {
            throw SavingGoalCreateJournalError.invalidTransition
        }
        entries.remove(at: i)
        try persist(entries, for: ownerID)
    }

    private func fileURL(for ownerID: UUID) -> URL {
        directory.appendingPathComponent(
            ownerID.uuidString.lowercased() + ".json", isDirectory: false
        )
    }

    private func persist(
        _ entries: [PendingSavingGoalCreateIntent], for ownerID: UUID
    ) throws {
        try files.createDirectory(
            at: directory, withIntermediateDirectories: true
        )
        let data = try JSONEncoder().encode(entries)
        #if os(iOS)
        try data.write(
            to: fileURL(for: ownerID),
            options: [.atomic, .completeFileProtectionUnlessOpen]
        )
        #else
        // Ephemeral, isolated Linux Swift harness only.
        try data.write(to: fileURL(for: ownerID), options: [.atomic])
        #endif
    }
}

// MARK: - #80: Candidate legacy-schema signed bridge (REVIEW ONLY)
//
// Unlike CAS create readback, this intentionally omits plan_revision because
// the currently deployed backend does not have that column. A legacy readback
// never claims a verified server-owned revision. No old-client UPDATE/UPSERT
// permission is changed and this bridge is NOT compiled into Release unless
// a separately approved signed build defines PIPO_ISSUE80_BRIDGE.

enum LegacyGoalBridgeError: Error, Equatable, LocalizedError {
    case invalidJournal
    case accountChanged
    case pendingConfirmation
    case cloudConflict
    case untrustedReadback
    case tooManyIntents

    var errorDescription: String? {
        switch self {
        case .invalidJournal:
            "Goal backup is paused because its local delivery record needs review."
        case .accountChanged:
            "The signed-in account changed. Goal backup was safely stopped."
        case .pendingConfirmation:
            "Goal backup is still unconfirmed. Your device keeps the original goal."
        case .cloudConflict:
            "Your device and cloud goal details differ. No cloud goal was overwritten."
        case .untrustedReadback:
            "The cloud goal could not be verified. Your local saving records remain unchanged."
        case .tooManyIntents:
            "Goal backup history needs review before more changes can be queued."
        }
    }
}

/// Legacy schema has NO plan_revision. The row MUST originate from a fresh,
/// authenticated owner-filtered SELECT; a decoded struct alone is not proof.
struct LegacyGoalBridgeCloudRow: Decodable, Sendable {
    let goalID: UUID
    let ownerID: UUID
    let title: String
    let category: String
    let customCategory: String?
    let targetAmount: Decimal
    let currencyCode: String
    let startDate: String
    let targetDate: String
    let rhythm: String
    let preferredSavingDay: Int?
    let plannedContributionOverride: Decimal?

    enum CodingKeys: String, CodingKey {
        case title, category, rhythm
        case goalID = "id"
        case ownerID = "user_id"
        case customCategory = "custom_category"
        case targetAmount = "target_amount"
        case currencyCode = "currency_code"
        case startDate = "start_date"
        case targetDate = "target_date"
        case preferredSavingDay = "preferred_saving_day"
        case plannedContributionOverride = "planned_contribution_override"
    }
}

enum LegacyGoalBridgeReadbackVerifier {
    private static func date(_ value: String) -> Date? {
        let whole = ISO8601DateFormatter()
        let fractions = ISO8601DateFormatter()
        fractions.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return fractions.date(from: value) ?? whole.date(from: value)
    }

    /// A match proves only current goal metadata equality, NEVER revision
    /// protection or itemized-budget cloud backup on the legacy backend.
    static func verify(_ row: LegacyGoalBridgeCloudRow?,
                       request: SavingGoalCreateOnlyRequest,
                       authenticatedOwnerID: UUID) throws {
        guard request.expectedOwnerID == authenticatedOwnerID else {
            throw LegacyGoalBridgeError.accountChanged
        }
        guard let row else { throw LegacyGoalBridgeError.pendingConfirmation }
        guard row.goalID == request.goalID,
              row.ownerID == authenticatedOwnerID else {
            throw LegacyGoalBridgeError.untrustedReadback
        }
        guard row.title == request.title,
              row.category == request.category,
              row.customCategory == request.customCategory,
              row.targetAmount == request.targetAmount,
              row.currencyCode == request.currencyCode,
              row.rhythm == request.rhythm,
              row.preferredSavingDay == request.preferredSavingDay,
              row.plannedContributionOverride == request.plannedContributionOverride,
              let actualStart = date(row.startDate),
              let actualTarget = date(row.targetDate),
              let expectedStart = date(request.startDate),
              let expectedTarget = date(request.targetDate),
              actualStart == expectedStart, actualTarget == expectedTarget
        else { throw LegacyGoalBridgeError.cloudConflict }
    }
}

/// Reuse the rigorously checked create-only request storage, WITHOUT forging
/// an unavailable plan_revision. Inner create intent always remains .staged;
/// this independent state tracks the legacy schema bridge lifecycle.
struct PendingLegacyGoalBridgeIntent: Codable, Equatable, Sendable {
    enum State: String, Codable, Sendable {
        case staged
        case attempted     // Network may have committed; no automatic second INSERT
        case verified      // Fresh legacy owner readback; never a CAS revision
    }
    let original: PendingSavingGoalCreateIntent
    var state: State

    init(request: SavingGoalCreateOnlyRequest) throws {
        original = try PendingSavingGoalCreateIntent(request: request)
        state = .staged
    }

    func checkedRequest(for ownerID: UUID) throws -> SavingGoalCreateOnlyRequest {
        guard original.ownerID == ownerID,
              original.state == .staged,
              original.observedRevision == nil
        else { throw LegacyGoalBridgeError.invalidJournal }
        do {
            return try original.checkedRequest(for: ownerID)
        } catch {
            throw LegacyGoalBridgeError.invalidJournal
        }
    }
}

/// No auto retry if INSERT timed out: a *known missing* SELECT could still
/// race an in-flight request. A signed app will need explicit recovery UX.
/// This journal never removes verified UUIDs automatically.
@MainActor
final class LegacyGoalBridgeIntentJournal {
    private let directory: URL
    private let files: FileManager
    private let maximumEntries = 100

    init(directory: URL, fileManager: FileManager = .default) {
        self.directory = directory
        files = fileManager
    }

    static func inApplicationSupport() throws -> LegacyGoalBridgeIntentJournal {
        let root = try FileManager.default.url(
            for: .applicationSupportDirectory, in: .userDomainMask,
            appropriateFor: nil, create: true
        )
        return LegacyGoalBridgeIntentJournal(
            directory: root.appendingPathComponent(
                "PipoLegacyGoalBridge", isDirectory: true
            )
        )
    }

    func all(for ownerID: UUID) throws -> [PendingLegacyGoalBridgeIntent] {
        let url = fileURL(for: ownerID)
        guard files.fileExists(atPath: url.path) else { return [] }
        let entries: [PendingLegacyGoalBridgeIntent]
        do {
            entries = try JSONDecoder().decode(
                [PendingLegacyGoalBridgeIntent].self,
                from: Data(contentsOf: url)
            )
        } catch { throw LegacyGoalBridgeError.invalidJournal }
        guard entries.count <= maximumEntries else {
            throw LegacyGoalBridgeError.tooManyIntents
        }
        var ids = Set<UUID>()
        for entry in entries {
            guard ids.insert(entry.original.goalID).inserted else {
                throw LegacyGoalBridgeError.invalidJournal
            }
            _ = try entry.checkedRequest(for: ownerID)
        }
        return entries
    }

    func intent(goalID: UUID, ownerID: UUID) throws
        -> PendingLegacyGoalBridgeIntent? {
        try all(for: ownerID).first { $0.original.goalID == goalID }
    }

    @discardableResult
    func stage(_ request: SavingGoalCreateOnlyRequest, ownerID: UUID) throws
        -> PendingLegacyGoalBridgeIntent {
        guard request.expectedOwnerID == ownerID else {
            throw LegacyGoalBridgeError.accountChanged
        }
        var entries = try all(for: ownerID)
        if let old = entries.first(where: { $0.original.goalID == request.goalID }) {
            guard try old.checkedRequest(for: ownerID) == request else {
                throw LegacyGoalBridgeError.cloudConflict
            }
            return old
        }
        guard entries.count < maximumEntries else {
            throw LegacyGoalBridgeError.tooManyIntents
        }
        let item = try PendingLegacyGoalBridgeIntent(request: request)
        entries.append(item)
        try persist(entries, ownerID: ownerID)
        return item
    }

    /// Persist BEFORE attempting the only INSERT. Once attempted, no second
    /// request is sent automatically after a timeout or relaunch.
    func markAttempted(goalID: UUID, ownerID: UUID) throws {
        try transition(goalID: goalID, ownerID: ownerID,
                       from: .staged, to: .attempted)
    }

    /// Call ONLY after matching a FRESH owner-scoped SELECT against the
    /// original immutable create payload. It does not change local SwiftData.
    func recordVerifiedReadback(_ row: LegacyGoalBridgeCloudRow,
                                goalID: UUID, ownerID: UUID,
                                authenticatedOwnerID: UUID) throws {
        guard ownerID == authenticatedOwnerID else {
            throw LegacyGoalBridgeError.accountChanged
        }
        var entries = try all(for: ownerID)
        guard let index = entries.firstIndex(where: {
            $0.original.goalID == goalID
        }) else { throw LegacyGoalBridgeError.invalidJournal }
        let request = try entries[index].checkedRequest(for: ownerID)
        try LegacyGoalBridgeReadbackVerifier.verify(
            row, request: request, authenticatedOwnerID: authenticatedOwnerID
        )
        guard entries[index].state == .attempted
                || entries[index].state == .verified else {
            throw LegacyGoalBridgeError.invalidJournal
        }
        if entries[index].state == .verified { return }
        entries[index].state = .verified
        try persist(entries, ownerID: ownerID)
    }

    private func transition(goalID: UUID, ownerID: UUID,
                            from: PendingLegacyGoalBridgeIntent.State,
                            to: PendingLegacyGoalBridgeIntent.State) throws {
        var entries = try all(for: ownerID)
        guard let index = entries.firstIndex(where: {
            $0.original.goalID == goalID
        }), entries[index].state == from else {
            throw LegacyGoalBridgeError.pendingConfirmation
        }
        entries[index].state = to
        try persist(entries, ownerID: ownerID)
    }

    private func fileURL(for ownerID: UUID) -> URL {
        directory.appendingPathComponent(
            ownerID.uuidString.lowercased() + ".json", isDirectory: false
        )
    }

    private func persist(_ entries: [PendingLegacyGoalBridgeIntent],
                         ownerID: UUID) throws {
        try files.createDirectory(
            at: directory, withIntermediateDirectories: true
        )
        let data = try JSONEncoder().encode(entries)
        #if os(iOS)
        try data.write(
            to: fileURL(for: ownerID),
            options: [.atomic, .completeFileProtectionUnlessOpen]
        )
        #else
        try data.write(to: fileURL(for: ownerID), options: [.atomic])
        #endif
    }
}

// MARK: - #80: Pure local reconcile decision (NO SwiftData writes)
//
// A verified CREATE does not certify that saving events, XP, budget subitems
// and device-local edits have been safely reconciled. This checker returns
// *advice only*, never removes a journal row or rewrites any financial data.

struct SavingGoalCreateLocalSnapshot: Sendable {
    let ownerID: UUID
    let request: SavingGoalCreateOnlyRequest
    let pendingSavingEventCount: Int
    let hasLocalOnlyBudgetItems: Bool
    let hasUnresolvedPlanChanges: Bool
}

enum SavingGoalCreateReconcileDecision: Equatable, Sendable {
    case holdForAuthenticatedReadback
    case holdForLocalConflict
    case goalVerifiedSavingEntriesPending
    case goalVerifiedBudgetSyncPending
    case eligibleForExplicitReconciliation
}

enum SavingGoalCreateLocalReconciler {
    static func assess(
        pending: PendingSavingGoalCreateIntent,
        local: SavingGoalCreateLocalSnapshot,
        authenticatedOwnerID: UUID
    ) throws -> SavingGoalCreateReconcileDecision {
        guard authenticatedOwnerID == pending.ownerID,
              local.ownerID == authenticatedOwnerID,
              local.request.expectedOwnerID == authenticatedOwnerID
        else { throw SavingGoalCreateJournalError.accountChanged }
        guard local.pendingSavingEventCount >= 0 else {
            throw SavingGoalCreateJournalError.invalidJournal
        }
        // A conflict cannot be safely resolved by comparing only a saved
        // stale snapshot. Require a fresh server fetch + explicit user input.
        guard pending.state == .verified, pending.observedRevision == 0 else {
            return .holdForAuthenticatedReadback
        }
        let expected = try pending.checkedRequest(for: authenticatedOwnerID)
        guard expected == local.request,
              !local.hasUnresolvedPlanChanges
        else { return .holdForLocalConflict }

        // The user's new goal can be known on cloud while saving events
        // remain offline. Do not grant XP or copy balances during recovery.
        if local.pendingSavingEventCount > 0 {
            return .goalVerifiedSavingEntriesPending
        }
        if local.hasLocalOnlyBudgetItems {
            return .goalVerifiedBudgetSyncPending
        }
        // This is a planning decision, NOT permission to automatically
        // remove a verified journal. A separately reviewed app integration
        // must commit local reconciliation and its receipt first.
        return .eligibleForExplicitReconciliation
    }
}

// MARK: - #80: Durable local plan-edit intent (inactive, NO network send)
//
// Stored separately per authenticated owner using an atomic write, without a
// SwiftData schema migration. This is a delivery journal, not a second source
// of financial truth. A staged/acknowledged entry NEVER updates goal totals,
// XP, badges, currency or the current SwiftData plan. All transitions are
// called explicitly; there is no automatic retry or background task.

enum SavingPlanCASJournalError: Error, Equatable {
    case invalidJournal
    case idempotencyConflict
    case goalAlreadyPending
    case tooManyIntents
    case unknownIntent
    case invalidTransition
    case unverifiedReadback
    case userDecisionRequired
}

struct PendingSavingPlanCASIntent: Codable, Equatable, Sendable {
    enum State: String, Codable, Sendable {
        case staged       // Not confirmed: timeout and offline remain here.
        case acknowledged // Exact RPC receipt verified, readback still needed.
        case conflicted   // Latest server revision differs; user must decide.
    }

    let ownerID: UUID
    let requestID: UUID
    let goalID: UUID
    let expectedRevision: Int64
    let targetMinorUnits: Int64
    let currencyCode: String
    let targetDate: String
    let rhythm: String
    let preferredSavingDay: Int?
    let plannedContributionMinorUnits: Int64?
    let createdAt: Date
    var state: State
    var responseRevision: Int64?

    init(request: SavingPlanCASRequest, ownerID: UUID, createdAt: Date = .now) throws {
        guard let target = PipoGoalCurrency.minorUnits(
                request.targetAmount, code: request.currencyCode),
              request.targetDate.count <= 40,
              (request.plannedContributionOverride == nil ||
               PipoGoalCurrency.minorUnits(
                 request.plannedContributionOverride!, code: request.currencyCode) != nil)
        else { throw SavingPlanCASJournalError.invalidJournal }
        self.ownerID = ownerID
        requestID = request.requestID
        goalID = request.goalID
        expectedRevision = request.expectedRevision
        targetMinorUnits = target
        currencyCode = request.currencyCode
        targetDate = request.targetDate
        rhythm = request.rhythm
        preferredSavingDay = request.preferredSavingDay
        plannedContributionMinorUnits = request.plannedContributionOverride.flatMap {
            PipoGoalCurrency.minorUnits($0, code: request.currencyCode)
        }
        self.createdAt = createdAt
        state = .staged
        responseRevision = nil
    }

    /// Treat every on-disk entry as untrusted after relaunch. A malformed
    /// payload fails the whole journal closed, never silently drops edits.
    func checkedRequest(for ownerID: UUID) throws -> SavingPlanCASRequest {
        guard self.ownerID == ownerID,
              expectedRevision >= 0 && expectedRevision < Int64.max,
              let date = ISO8601DateFormatter().date(from: targetDate),
              createdAt.timeIntervalSince1970.isFinite
        else { throw SavingPlanCASJournalError.invalidJournal }
        let canonical = try SavingPlanCASRequest(
            requestID: requestID, goalID: goalID, expectedRevision: expectedRevision,
            targetMinorUnits: targetMinorUnits, currencyCode: currencyCode,
            targetDate: date, rhythm: rhythm,
            preferredSavingDay: preferredSavingDay,
            plannedContributionMinorUnits: plannedContributionMinorUnits
        )
        guard canonical.targetDate == targetDate else {
            throw SavingPlanCASJournalError.invalidJournal
        }
        switch state {
        case .staged:
            guard responseRevision == nil else {
                throw SavingPlanCASJournalError.invalidJournal
            }
        case .acknowledged:
            guard responseRevision == expectedRevision + 1 else {
                throw SavingPlanCASJournalError.invalidJournal
            }
        case .conflicted:
            guard let responseRevision, responseRevision >= 0,
                  responseRevision != expectedRevision else {
                throw SavingPlanCASJournalError.invalidJournal
            }
        }
        return canonical
    }
}

/// Must be constructed ONLY from an authenticated, RLS-authorized server
/// current-goal fetch; this structure alone does not prove authorization.
struct SavingPlanCASGoalReadback: Equatable, Sendable {
    let ownerID: UUID
    let goalID: UUID
    let revision: Int64
    let targetMinorUnits: Int64
    let currencyCode: String
    let targetDate: Date
    let rhythm: String
    let preferredSavingDay: Int?
    let plannedContributionMinorUnits: Int64?
}

/// No caller automatically drains this queue. No app production action is
/// currently wired to stage, acknowledge, resolve, or finish an intent.
@MainActor
final class SavingPlanCASIntentJournal {
    private let directory: URL
    private let files: FileManager
    private let maximumEntries = 100

    init(directory: URL, fileManager: FileManager = .default) {
        self.directory = directory
        files = fileManager
    }

    static func inApplicationSupport() throws -> SavingPlanCASIntentJournal {
        let root = try FileManager.default.url(
            for: .applicationSupportDirectory, in: .userDomainMask,
            appropriateFor: nil, create: true
        )
        return SavingPlanCASIntentJournal(
            directory: root.appendingPathComponent(
                "PipoPendingPlanCAS", isDirectory: true
            )
        )
    }

    func all(for ownerID: UUID) throws -> [PendingSavingPlanCASIntent] {
        let url = fileURL(for: ownerID)
        guard files.fileExists(atPath: url.path) else { return [] }
        let entries: [PendingSavingPlanCASIntent]
        do {
            entries = try JSONDecoder().decode(
                [PendingSavingPlanCASIntent].self, from: Data(contentsOf: url)
            )
        } catch {
            throw SavingPlanCASJournalError.invalidJournal
        }
        guard entries.count <= maximumEntries else {
            throw SavingPlanCASJournalError.tooManyIntents
        }
        var ids = Set<UUID>(), goals = Set<UUID>()
        for entry in entries {
            guard ids.insert(entry.requestID).inserted,
                  goals.insert(entry.goalID).inserted
            else { throw SavingPlanCASJournalError.invalidJournal }
            do { _ = try entry.checkedRequest(for: ownerID) }
            catch { throw SavingPlanCASJournalError.invalidJournal }
        }
        return entries
    }

    /// Must run BEFORE any attempted RPC, with one stable UUID. Blocks a
    /// second unresolved edit to the same goal (including a conflict).
    @discardableResult
    func stage(_ request: SavingPlanCASRequest, ownerID: UUID) throws
        -> PendingSavingPlanCASIntent {
        var entries = try all(for: ownerID)
        if let previous = entries.first(where: { $0.requestID == request.requestID }) {
            guard try previous.checkedRequest(for: ownerID) == request else {
                throw SavingPlanCASJournalError.idempotencyConflict
            }
            return previous
        }
        guard !entries.contains(where: { $0.goalID == request.goalID }) else {
            throw SavingPlanCASJournalError.goalAlreadyPending
        }
        guard entries.count < maximumEntries else {
            throw SavingPlanCASJournalError.tooManyIntents
        }
        let intent = try PendingSavingPlanCASIntent(request: request, ownerID: ownerID)
        entries.append(intent)
        try persist(entries, for: ownerID)
        return intent
    }

    /// Accept no success or conflict merely from HTTP 200. The receipt
    /// validator compares exact goal/UUID/amount/date/currency/revision.
    func recordVerifiedResponse(
        _ response: SavingPlanCASWireResponse, requestID: UUID, ownerID: UUID
    ) throws {
        var entries = try all(for: ownerID)
        guard let index = entries.firstIndex(where: { $0.requestID == requestID })
        else { throw SavingPlanCASJournalError.unknownIntent }
        let expected = try entries[index].checkedRequest(for: ownerID)
        let result = try SavingPlanCASReceiptValidator.verify(response, for: expected)
        let nextState: PendingSavingPlanCASIntent.State
        let revision: Int64
        switch result {
        case .applied(_, let accepted):
            nextState = .acknowledged
            revision = accepted
        case .conflict(let current):
            nextState = .conflicted
            revision = current
        }
        if entries[index].state != .staged {
            guard entries[index].state == nextState,
                  entries[index].responseRevision == revision
            else { throw SavingPlanCASJournalError.invalidTransition }
            return
        }
        entries[index].state = nextState
        entries[index].responseRevision = revision
        try persist(entries, for: ownerID)
    }

    /// Receipt alone is insufficient: a replayed receipt might refer to an
    /// older state. Only remove after a fresh, owner-scoped CURRENT server
    /// readback matches the entire original amendment and exact revision.
    func finishVerifiedCurrentReadback(
        requestID: UUID, ownerID: UUID, current: SavingPlanCASGoalReadback
    ) throws {
        var entries = try all(for: ownerID)
        guard let index = entries.firstIndex(where: { $0.requestID == requestID })
        else { throw SavingPlanCASJournalError.unknownIntent }
        let item = entries[index]
        guard item.state == .acknowledged,
              item.ownerID == ownerID, current.ownerID == ownerID,
              current.goalID == item.goalID,
              current.revision == item.responseRevision,
              current.targetMinorUnits == item.targetMinorUnits,
              current.currencyCode == item.currencyCode,
              ISO8601DateFormatter().string(from: current.targetDate) == item.targetDate,
              current.rhythm == item.rhythm,
              current.preferredSavingDay == item.preferredSavingDay,
              current.plannedContributionMinorUnits == item.plannedContributionMinorUnits
        else { throw SavingPlanCASJournalError.unverifiedReadback }
        entries.remove(at: index)
        try persist(entries, for: ownerID)
    }

    /// No silent last-write-wins. A conflict stays until the user explicitly
    /// discards/rebases the draft in a future reviewed UI.
    func discardConflictedAfterUserDecision(
        requestID: UUID, ownerID: UUID, userConfirmedDiscard: Bool
    ) throws {
        guard userConfirmedDiscard else {
            throw SavingPlanCASJournalError.userDecisionRequired
        }
        var entries = try all(for: ownerID)
        guard let index = entries.firstIndex(where: { $0.requestID == requestID })
        else { throw SavingPlanCASJournalError.unknownIntent }
        guard entries[index].state == .conflicted else {
            throw SavingPlanCASJournalError.invalidTransition
        }
        entries.remove(at: index)
        try persist(entries, for: ownerID)
    }

    private func fileURL(for ownerID: UUID) -> URL {
        directory.appendingPathComponent(
            ownerID.uuidString.lowercased() + ".json", isDirectory: false
        )
    }

    private func persist(
        _ entries: [PendingSavingPlanCASIntent], for ownerID: UUID
    ) throws {
        try files.createDirectory(
            at: directory, withIntermediateDirectories: true
        )
        let bytes = try JSONEncoder().encode(entries)
        #if os(iOS)
        // Protected while the device is locked; use a strong iOS data-
        // protection class rather than writing an unprotected JSON queue.
        try bytes.write(to: fileURL(for: ownerID),
                        options: [.atomic, .completeFileProtectionUnlessOpen])
        #else
        // Linux-only isolated contract harness, never an app delivery path.
        try bytes.write(to: fileURL(for: ownerID), options: [.atomic])
        #endif
    }
}

enum SavingMoneyOutRequestError: Error, Equatable {
    case invalidAmount
    case invalidNote
    case invalidPreference
    case mismatchedServerReceipt
}

/// Stable idempotency key must be created before the first send and reused
/// unchanged after a timeout or a relaunch. NEVER regenerate it on retry.
/// This does not move bank money; the server only records manual saving usage.
struct SavingMoneyOutRPCRequest: Codable, Sendable {
    let requestID: UUID
    let goalID: UUID
    let amount: Int
    let note: String?
    let preference: String

    init(requestID: UUID, goalID: UUID, amount: Int, note: String?,
         preference: String) throws {
        guard amount > 0, amount <= SavingsAmountSafety.maxExactWholeIDR else {
            throw SavingMoneyOutRequestError.invalidAmount
        }
        guard ["keep_date", "keep_amount"].contains(preference) else {
            throw SavingMoneyOutRequestError.invalidPreference
        }
        let trimmed = note?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (trimmed?.count ?? 0) <= 240 else {
            throw SavingMoneyOutRequestError.invalidNote
        }
        self.requestID = requestID
        self.goalID = goalID
        self.amount = amount
        self.note = trimmed?.isEmpty == true ? nil : trimmed
        self.preference = preference
    }

    enum CodingKeys: String, CodingKey {
        case requestID = "p_id"
        case goalID = "p_goal_id"
        case amount = "p_amount"
        case note = "p_note"
        case preference = "p_preference"
    }
}

/// Crash-safe local delivery intent, never a declaration that money has moved.
/// A pending request remains pending after a network timeout and must be retried
/// with its original ID. Acknowledged requests remain until cloud readback.
struct PendingMoneyOutIntent: Codable, Equatable, Sendable {
    enum State: String, Codable, Sendable {
        case staged
        case acknowledged
    }

    let ownerID: UUID
    let request: SavingMoneyOutRPCRequest
    let createdAt: Date
    var state: State

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.ownerID == rhs.ownerID &&
        lhs.request.requestID == rhs.request.requestID &&
        lhs.request.goalID == rhs.request.goalID &&
        lhs.request.amount == rhs.request.amount &&
        lhs.request.note == rhs.request.note &&
        lhs.request.preference == rhs.request.preference &&
        lhs.createdAt == rhs.createdAt && lhs.state == rhs.state
    }
}

enum MoneyOutJournalError: Error, Equatable {
    case idempotencyConflict
    case unknownIntent
    case notAcknowledged
    case unverifiedCloudReceipt
    case invalidJournal
    case tooManyPendingIntents
}

/// The application-support journal is separate from SwiftData migrations.
/// It deliberately does not auto-retry or modify balance; those operations
/// require the approved server rollout and explicit account/session guards.
/// MainActor serializes journal read/modify/write on the current device.
@MainActor
final class MoneyOutIntentJournal {
    private let directory: URL
    private let files: FileManager
    private let maximumEntries = 500

    init(directory: URL, fileManager: FileManager = .default) {
        self.directory = directory
        self.files = fileManager
    }

    static func inApplicationSupport() throws -> MoneyOutIntentJournal {
        let root = try FileManager.default.url(
            for: .applicationSupportDirectory, in: .userDomainMask,
            appropriateFor: nil, create: true
        )
        return MoneyOutIntentJournal(
            directory: root.appendingPathComponent(
                "PipoMoneyOutIntents", isDirectory: true
            )
        )
    }

    func all(for ownerID: UUID) throws -> [PendingMoneyOutIntent] {
        let path = fileURL(for: ownerID)
        guard files.fileExists(atPath: path.path) else { return [] }
        let data = try Data(contentsOf: path)
        let entries: [PendingMoneyOutIntent]
        do {
            entries = try JSONDecoder().decode(
                [PendingMoneyOutIntent].self, from: data
            )
        } catch {
            throw MoneyOutJournalError.invalidJournal
        }
        guard entries.count <= maximumEntries else {
            throw MoneyOutJournalError.tooManyPendingIntents
        }
        var ids = Set<UUID>()
        for entry in entries {
            guard entry.ownerID == ownerID,
                  ids.insert(entry.request.requestID).inserted,
                  let canonical = try? SavingMoneyOutRPCRequest(
                    requestID: entry.request.requestID,
                    goalID: entry.request.goalID,
                    amount: entry.request.amount,
                    note: entry.request.note,
                    preference: entry.request.preference
                  ),
                  canonical.note == entry.request.note
            else { throw MoneyOutJournalError.invalidJournal }
        }
        return entries
    }

    @discardableResult
    func stage(
        _ request: SavingMoneyOutRPCRequest,
        ownerID: UUID
    ) throws -> PendingMoneyOutIntent {
        var entries = try all(for: ownerID)
        if let existing = entries.first(where: {
            $0.request.requestID == request.requestID
        }) {
            guard existing.request.goalID == request.goalID,
                  existing.request.amount == request.amount,
                  existing.request.note == request.note,
                  existing.request.preference == request.preference
            else { throw MoneyOutJournalError.idempotencyConflict }
            return existing
        }
        guard entries.count < maximumEntries else {
            throw MoneyOutJournalError.tooManyPendingIntents
        }
        let entry = PendingMoneyOutIntent(
            ownerID: ownerID, request: request,
            createdAt: .now, state: .staged
        )
        entries.append(entry)
        try persist(entries, ownerID: ownerID)
        return entry
    }

    /// Call only after submitVerifiedMoneyOut has checked the actual receipt.
    func acknowledge(
        requestID: UUID, receipt: SavingMoneyOutRPCReceipt,
        ownerID: UUID
    ) throws {
        var entries = try all(for: ownerID)
        guard let index = entries.firstIndex(where: {
            $0.request.requestID == requestID
        }) else { throw MoneyOutJournalError.unknownIntent }
        try receipt.verify(request: entries[index].request, ownerID: ownerID)
        entries[index].state = .acknowledged
        try persist(entries, ownerID: ownerID)
    }

    /// Readback proves the cloud adjustment, not a local persistence commit.
    /// Keep the acknowledged intent until a separately verified SwiftData
    /// reconciliation is implemented. A crash must never lose the UUID.
    @discardableResult
    func verifiedReadback(
        requestID: UUID,
        cloud: SavingLedgerCloudSnapshotEnvelope,
        ownerID: UUID
    ) throws -> SavingLedgerSnapshot {
        let entries = try all(for: ownerID)
        guard let entry = entries.first(where: {
            $0.request.requestID == requestID
        }) else { throw MoneyOutJournalError.unknownIntent }
        guard entry.state == .acknowledged else {
            throw MoneyOutJournalError.notAcknowledged
        }
        guard cloud.goalID == entry.request.goalID,
              cloud.userID == ownerID,
              cloud.adjustments.contains(where: {
                $0.id == requestID && $0.goalID == entry.request.goalID &&
                $0.userID == ownerID && $0.kind == "money_out" &&
                $0.amount.isFinite &&
                Int(exactly: $0.amount) == entry.request.amount
              })
        else { throw MoneyOutJournalError.unverifiedCloudReceipt }
        let snapshot = try SavingCloudLedgerReconciler.reconstruct(
            goalID: cloud.goalID, ownerID: ownerID,
            contributions: cloud.contributions, adjustments: cloud.adjustments
        )
        return snapshot
    }

    private func fileURL(for ownerID: UUID) -> URL {
        directory.appendingPathComponent(
            ownerID.uuidString.lowercased() + ".json", isDirectory: false
        )
    }

    private func persist(
        _ entries: [PendingMoneyOutIntent], ownerID: UUID
    ) throws {
        try files.createDirectory(
            at: directory, withIntermediateDirectories: true
        )
        let payload = try JSONEncoder().encode(entries)
        #if os(iOS)
        try payload.write(
            to: fileURL(for: ownerID),
            options: [.atomic, .completeFileProtectionUnlessOpen]
        )
        #else
        try payload.write(to: fileURL(for: ownerID), options: [.atomic])
        #endif
    }
}

struct SavingMoneyOutRPCReceipt: Decodable, Sendable {
    let id: UUID
    let goalID: UUID
    let userID: UUID
    let kind: String
    let amount: Double
    let preference: String
    let note: String?

    enum CodingKeys: String, CodingKey {
        case id, kind, amount, preference, note
        case goalID = "goal_id"
        case userID = "user_id"
    }

    func verify(request: SavingMoneyOutRPCRequest, ownerID: UUID) throws {
        guard id == request.requestID, goalID == request.goalID, userID == ownerID,
              kind == "money_out", amount.isFinite,
              amount <= Double(SavingsAmountSafety.maxExactWholeIDR),
              Int(exactly: amount) == request.amount,
              preference == request.preference,
              note == request.note
        else { throw SavingMoneyOutRequestError.mismatchedServerReceipt }
    }
}

/// A single PostgreSQL statement snapshot prevents torn cross-device reads.
/// The RPC enforces owner RLS; the client independently validates identity.
struct SavingLedgerCloudSnapshotEnvelope: Decodable, Sendable {
    let goalID: UUID
    let userID: UUID
    let contributions: [SavingLedgerCloudContribution]
    let adjustments: [SavingLedgerCloudAdjustment]

    enum CodingKeys: String, CodingKey {
        case goalID = "goal_id"
        case userID = "user_id"
        case contributions, adjustments
    }
}

enum SavingCloudRecoveryError: Error, Equatable {
    case invalidServerEntry
    case accountChanged
    case tooManyEntries
}

/// Strict, pure reconstruction of independently fetched cloud rows.
/// No local SwiftData changes occur until an explicit reconciliation policy
/// for unsynced contributions has been reviewed and approved.
enum SavingCloudLedgerReconciler {
    /// PostgreSQL timestamptz may include fractional seconds; accepting only
    /// a strict ISO8601 timestamp prevents locale-dependent recovery.
    static func decodeTimestamp(_ source: String) throws -> Date {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let timestamp = formatter.date(from: source) { return timestamp }
        formatter.formatOptions = [.withInternetDateTime]
        if let timestamp = formatter.date(from: source) { return timestamp }
        throw SavingCloudRecoveryError.invalidServerEntry
    }

    static func reconstruct(
        goalID: UUID, ownerID: UUID,
        contributions: [SavingLedgerCloudContribution],
        adjustments: [SavingLedgerCloudAdjustment]
    ) throws -> SavingLedgerSnapshot {
        guard contributions.count <= 10_000, adjustments.count <= 10_000 else {
            throw SavingCloudRecoveryError.tooManyEntries
        }
        let savings: [SavingTransaction] = try contributions.map { entry in
            guard entry.goalID == goalID, entry.userID == ownerID,
                  entry.amount.isFinite, let amount = Int(exactly: entry.amount),
                  amount > 0,
                  amount <= SavingsAmountSafety.maxExactWholeIDR,
                  entry.xpEarned >= 0
            else { throw SavingCloudRecoveryError.invalidServerEntry }
            return SavingTransaction(
                id: entry.id, goalId: entry.goalID, amount: Double(amount),
                xpEarned: entry.xpEarned, date: try decodeTimestamp(entry.date), userID: entry.userID
            )
        }
        let events: [SavingAdjustmentEvent] = try adjustments.map { entry in
            guard entry.goalID == goalID, entry.userID == ownerID,
                  let kind = SavingAdjustmentKind(rawValue: entry.kind),
                  entry.amount.isFinite, let amount = Int(exactly: entry.amount),
                  amount != 0,
                  amount >= -SavingsAmountSafety.maxExactWholeIDR,
                  amount <= SavingsAmountSafety.maxExactWholeIDR
            else { throw SavingCloudRecoveryError.invalidServerEntry }
            return SavingAdjustmentEvent(
                id: entry.id, goalID: entry.goalID, userID: entry.userID,
                kind: kind, amount: amount,
                correctsEventID: entry.correctsEventID, date: try decodeTimestamp(entry.createdAt)
            )
        }
        return try SavingLedgerSnapshot.reconstruct(
            goalID: goalID, ownerID: ownerID, savings: savings,
            adjustments: events
        )
    }
}

// MARK: - Review-only money-out recovery and cloud reconciliation
@MainActor
enum MoneyOutSubmission {
    static func reconcile(
        request: SavingMoneyOutRPCRequest, ownerID: UUID,
        journal: MoneyOutIntentJournal, currentOwner: () -> UUID?,
        submit: (SavingMoneyOutRPCRequest) async throws -> SavingMoneyOutRPCReceipt,
        read: (UUID) async throws -> SavingLedgerCloudSnapshotEnvelope
    ) async throws -> SavingLedgerSnapshot {
        func checkOwner() throws {
            try Task.checkCancellation()
            guard currentOwner() == ownerID else { throw SavingCloudRecoveryError.accountChanged }
        }
        try checkOwner()
        let entry = try journal.stage(request, ownerID: ownerID)
        if entry.state == .staged {
            let receipt = try await submit(entry.request)
            try checkOwner()
            try journal.acknowledge(requestID: request.requestID, receipt: receipt, ownerID: ownerID)
        }
        try checkOwner()
        let snapshot = try await read(request.goalID)
        try checkOwner()
        // Do not delete the intent or change balances after a remote receipt.
        return try journal.verifiedReadback(requestID: request.requestID, cloud: snapshot, ownerID: ownerID)
    }
}

/// An explicit diff, not a write or an optimistic union of financial balances.
/// Whole-IDR only until the adjustment ledger supports per-goal currencies.
/// Keep pending local entries distinct from the verified remote balance.
struct SavingCloudRestorePreview: Equatable {
    let verifiedRemote: SavingLedgerSnapshot
    let remoteOnly: [UUID]
    let localOnly: [UUID]
    let matched: [UUID]
}

enum SavingCloudRestoreDiffError: Error, Equatable {
    case unsupportedCurrency
    case invalidLocalEntry
    case conflictingEvent
    case userReviewRequired
    case adjustmentsRequireReconciliation
    case localBalanceConflict
}

enum SavingCloudRestoreDiff {
    static func prepare(goalID: UUID, ownerID: UUID, currency: String,
                        local: [SavingTransaction], cloud: SavingLedgerCloudSnapshotEnvelope)
        throws -> SavingCloudRestorePreview {
        guard currency == "IDR" else { throw SavingCloudRestoreDiffError.unsupportedCurrency }
        guard cloud.goalID == goalID, cloud.userID == ownerID else {
            throw SavingCloudRecoveryError.invalidServerEntry
        }
        let verified = try SavingCloudLedgerReconciler.reconstruct(goalID: goalID,
            ownerID: ownerID, contributions: cloud.contributions, adjustments: cloud.adjustments)
        guard local.count <= 10_000 else { throw SavingCloudRecoveryError.tooManyEntries }
        let remote = Dictionary(uniqueKeysWithValues: cloud.contributions.map { ($0.id, $0) })
        let adjustmentIDs = Set(cloud.adjustments.map(\.id))
        var localIDs = Set<UUID>(), matched = [UUID](), pending = [UUID]()
        for entry in local {
            guard entry.goalId == goalID, entry.userID == ownerID,
                  (entry.currencyCode ?? "IDR") == "IDR",
                  entry.date.timeIntervalSince1970.isFinite,
                  let amount = Int(exactly: entry.amount), amount > 0,
                  amount <= SavingsAmountSafety.maxExactWholeIDR, entry.xpEarned >= 0,
                  entry.amountMinorUnits == nil || entry.amountMinorUnits == Int64(amount),
                  localIDs.insert(entry.id).inserted else {
                throw SavingCloudRestoreDiffError.invalidLocalEntry
            }
            if adjustmentIDs.contains(entry.id) { throw SavingCloudRestoreDiffError.conflictingEvent }
            if let same = remote[entry.id] {
                let date = try SavingCloudLedgerReconciler.decodeTimestamp(same.date)
                // Existing upload payload serializes whole seconds. Compare
                // the same canonical wire precision, not local subsecond bits.
                let iso = ISO8601DateFormatter()
                guard Int(exactly: same.amount) == amount, same.xpEarned == entry.xpEarned,
                      iso.string(from: date) == iso.string(from: entry.date)
                else { throw SavingCloudRestoreDiffError.conflictingEvent }
                matched.append(entry.id)
            } else { pending.append(entry.id) }
        }
        let order: (UUID, UUID) -> Bool = { $0.uuidString < $1.uuidString }
        return SavingCloudRestorePreview(verifiedRemote: verified,
            remoteOnly: remote.keys.filter { !localIDs.contains($0) }.sorted(by: order),
            localOnly: pending.sorted(by: order), matched: matched.sorted(by: order))
    }
}

/// A correction is a new immutable server event, not a modification of the
/// original contribution or XP. Only whole IDR is supported by this candidate.
struct SavingMoneyOutCorrectionRequest: Codable, Equatable, Sendable {
    let requestID: UUID
    let goalID: UUID
    let originalID: UUID
    let correctedAmount: Int
    let note: String?
    init(requestID: UUID, goalID: UUID, originalID: UUID, correctedAmount: Int, note: String?) throws {
        guard requestID != originalID, correctedAmount > 0,
              correctedAmount <= SavingsAmountSafety.maxExactWholeIDR
        else { throw SavingMoneyOutRequestError.invalidAmount }
        let clean = note?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (clean?.count ?? 0) <= 240 else { throw SavingMoneyOutRequestError.invalidNote }
        self.requestID = requestID; self.goalID = goalID; self.originalID = originalID
        self.correctedAmount = correctedAmount; self.note = clean?.isEmpty == true ? nil : clean
    }
    struct RPC: Encodable, Sendable {
        let p_id: UUID
        let p_original_id: UUID
        let p_corrected_amount: Int
        let p_note: String?
        enum CodingKeys: String, CodingKey { case p_id, p_original_id, p_corrected_amount, p_note }
        func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(p_id, forKey: .p_id)
            try c.encode(p_original_id, forKey: .p_original_id)
            try c.encode(p_corrected_amount, forKey: .p_corrected_amount)
            try c.encode(p_note, forKey: .p_note)
        }
    }
    var rpc: RPC { .init(p_id: requestID, p_original_id: originalID, p_corrected_amount: correctedAmount, p_note: note) }
    func verify(_ row: SavingLedgerCloudAdjustment, ownerID: UUID) throws {
        guard row.id == requestID, row.goalID == goalID, row.userID == ownerID,
              row.kind == "correction", row.correctsEventID == originalID,
              row.correctedAmount.flatMap({ Int(exactly: $0) }) == correctedAmount,
              row.note == note, let delta = Int(exactly: row.amount), delta != 0,
              delta >= -SavingsAmountSafety.maxExactWholeIDR, delta <= SavingsAmountSafety.maxExactWholeIDR
        else { throw SavingMoneyOutRequestError.mismatchedServerReceipt }
        _ = try SavingCloudLedgerReconciler.decodeTimestamp(row.createdAt)
    }
}

/// Retained, owner-scoped correction request/receipt. A lost response can
/// retry only the original payload; once acknowledged, recovery is read-only.
struct PendingMoneyOutCorrection: Codable, Equatable, Sendable {
    let ownerID: UUID
    let request: SavingMoneyOutCorrectionRequest
    var receipt: SavingLedgerCloudAdjustment? = nil
}

@MainActor
final class MoneyOutCorrectionJournal {
    private let directory: URL
    init(directory: URL) { self.directory = directory }
    private func file(_ owner: UUID) -> URL {
        directory.appendingPathComponent(owner.uuidString.lowercased() + ".json")
    }
    func all(for owner: UUID) throws -> [PendingMoneyOutCorrection] {
        let url = file(owner)
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        guard let entries = try? JSONDecoder().decode([PendingMoneyOutCorrection].self, from: Data(contentsOf: url)),
              entries.count <= 500, Set(entries.map { $0.request.requestID }).count == entries.count
        else { throw MoneyOutJournalError.invalidJournal }
        for entry in entries {
            let r = entry.request
            guard entry.ownerID == owner,
                  let checked = try? SavingMoneyOutCorrectionRequest(requestID: r.requestID, goalID: r.goalID,
                      originalID: r.originalID, correctedAmount: r.correctedAmount, note: r.note),
                  checked == r else { throw MoneyOutJournalError.invalidJournal }
            if let receipt = entry.receipt { try r.verify(receipt, ownerID: owner) }
        }
        return entries
    }
    private func persist(_ entries: [PendingMoneyOutCorrection], owner: UUID) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let data = try JSONEncoder().encode(entries)
        #if os(iOS)
        try data.write(to: file(owner), options: [.atomic, .completeFileProtectionUnlessOpen])
        #else
        try data.write(to: file(owner), options: [.atomic])
        #endif
    }
    func stage(_ request: SavingMoneyOutCorrectionRequest, owner: UUID) throws -> PendingMoneyOutCorrection {
        let checked = try SavingMoneyOutCorrectionRequest(requestID: request.requestID, goalID: request.goalID,
            originalID: request.originalID, correctedAmount: request.correctedAmount, note: request.note)
        guard checked == request else { throw MoneyOutJournalError.invalidJournal }
        var entries = try all(for: owner)
        if let entry = entries.first(where: { $0.request.requestID == request.requestID }) {
            guard entry.request == request else { throw MoneyOutJournalError.idempotencyConflict }
            return entry
        }
        guard entries.count < 500 else { throw MoneyOutJournalError.tooManyPendingIntents }
        let entry = PendingMoneyOutCorrection(ownerID: owner, request: request)
        entries.append(entry)
        try persist(entries, owner: owner)
        return entry
    }
    func acknowledge(_ request: SavingMoneyOutCorrectionRequest, receipt: SavingLedgerCloudAdjustment, owner: UUID) throws {
        try request.verify(receipt, ownerID: owner)
        var entries = try all(for: owner)
        guard let i = entries.firstIndex(where: { $0.request == request }) else { throw MoneyOutJournalError.unknownIntent }
        if let prior = entries[i].receipt {
            guard prior == receipt else { throw MoneyOutJournalError.idempotencyConflict }
            return
        }
        entries[i].receipt = receipt
        try persist(entries, owner: owner)
    }
}

@MainActor
enum MoneyOutCorrectionDelivery {
    static func reconcile(request: SavingMoneyOutCorrectionRequest, owner: UUID,
                          journal: MoneyOutCorrectionJournal, currentOwner: () -> UUID?,
                          submit: (SavingMoneyOutCorrectionRequest) async throws -> SavingLedgerCloudAdjustment,
                          read: (UUID) async throws -> SavingLedgerCloudSnapshotEnvelope) async throws -> SavingLedgerSnapshot {
        func checkOwner() throws {
            try Task.checkCancellation()
            guard currentOwner() == owner else { throw SavingCloudRecoveryError.accountChanged }
        }
        try checkOwner()
        let entry = try journal.stage(request, owner: owner)
        let receipt: SavingLedgerCloudAdjustment
        if let stored = entry.receipt { receipt = stored }
        else {
            receipt = try await submit(entry.request)
            try checkOwner()
            try journal.acknowledge(request, receipt: receipt, owner: owner)
        }
        try checkOwner()
        let snapshot = try await read(request.goalID)
        try checkOwner()
        guard snapshot.goalID == request.goalID, snapshot.userID == owner,
              snapshot.adjustments.contains(receipt)
        else { throw MoneyOutJournalError.unverifiedCloudReceipt }
        return try SavingCloudLedgerReconciler.reconstruct(goalID: request.goalID, ownerID: owner,
            contributions: snapshot.contributions, adjustments: snapshot.adjustments)
    }
}

/// Append-only remote history projection. No stale snapshot may remove or
/// alter a previously persisted adjustment, even when its net total matches.
enum SavingAdjustmentRestorePlan {
    static func verifiedEvents(goalID: UUID, ownerID: UUID,
                               previous: [SavingLedgerCloudAdjustment],
                               cloud: SavingLedgerCloudSnapshotEnvelope) throws -> [SavingLedgerCloudAdjustment] {
        guard cloud.goalID == goalID, cloud.userID == ownerID else {
            throw SavingCloudRecoveryError.invalidServerEntry
        }
        _ = try SavingCloudLedgerReconciler.reconstruct(goalID: goalID, ownerID: ownerID,
            contributions: cloud.contributions, adjustments: cloud.adjustments)
        guard previous.count <= 10_000, Set(previous.map(\.id)).count == previous.count
        else { throw SavingCloudRestoreDiffError.invalidLocalEntry }
        let byID = Dictionary(uniqueKeysWithValues: cloud.adjustments.map { ($0.id, $0) })
        for old in previous {
            guard old.goalID == goalID, old.userID == ownerID, byID[old.id] == old
            else { throw SavingCloudRestoreDiffError.conflictingEvent }
        }
        return cloud.adjustments
    }

    static func events(_ rows: [SavingLedgerCloudAdjustment], goalID: UUID,
                       ownerID: UUID) throws -> [SavingAdjustmentEvent] {
        guard rows.count <= 10_000 else { throw SavingCloudRecoveryError.tooManyEntries }
        return try rows.map { row in
            guard row.goalID == goalID, row.userID == ownerID,
                  let kind = SavingAdjustmentKind(rawValue: row.kind),
                  let amount = Int(exactly: row.amount), amount != 0,
                  amount >= -SavingsAmountSafety.maxExactWholeIDR, amount <= SavingsAmountSafety.maxExactWholeIDR
            else { throw SavingCloudRecoveryError.invalidServerEntry }
            return SavingAdjustmentEvent(id: row.id, goalID: goalID, userID: ownerID, kind: kind,
                amount: amount, correctsEventID: row.correctsEventID,
                date: try SavingCloudLedgerReconciler.decodeTimestamp(row.createdAt))
        }
    }
}

struct GroupGoalProgressUpdate: Codable, Equatable, Sendable {
    let goalID: UUID
    let userID: UUID
    let currentAmount: Double
    let targetAmount: Double
    let updatedAt: Date

    enum CodingKeys: String, CodingKey {
        case goalID = "goal_id"
        case userID = "user_id"
        case currentAmount = "current_amount"
        case targetAmount = "target_amount"
        case updatedAt = "updated_at"
    }
}

/// The server function must verify a live user session and derive the user ID
/// from Supabase Auth. A response alone does not represent local cleanup.
struct AccountDeletionResponse: Decodable, Sendable {
    let deleted: Bool
    let userID: UUID

    enum CodingKeys: String, CodingKey {
        case deleted
        case userID = "user_id"
    }
}

struct UserProfileSlotBalancePayload: Codable, Equatable, Sendable {
    let userID: UUID
    let purchasedPersonalSlots: Int
    let purchasedGroupSlots: Int

    enum CodingKeys: String, CodingKey {
        case userID = "user_id"
        case purchasedPersonalSlots = "purchased_personal_slots"
        case purchasedGroupSlots = "purchased_group_slots"
    }
}

enum SupabaseServiceError: LocalizedError {
    case notAuthenticated
    case transactionBelongsToAnotherUser
    case profileBelongsToAnotherUser
    case invalidGroupGoalProgress
    case goalNotOwnedOrNotPersonal
    case invalidSavingGoal
    case invalidOrUnownedTransaction
    case deletionNotConfirmed
    case socialSignInUnavailable

    var errorDescription: String? {
        switch self {
        case .notAuthenticated:
            "Sign in before syncing data or broadcasting group progress."
        case .transactionBelongsToAnotherUser:
            "A transaction is not owned by the current account and was not synced."
        case .profileBelongsToAnotherUser:
            "The profile is not owned by the current account and was not synced."
        case .invalidGroupGoalProgress:
            "Group goal progress must contain finite, non-negative amounts."
        case .goalNotOwnedOrNotPersonal:
            "Only goals owned by this account can be backed up. Group plans remain on this device."
        case .invalidSavingGoal:
            "This goal has invalid details and cannot be backed up yet."
        case .invalidOrUnownedTransaction:
            "A saving entry is invalid or does not belong to an owned personal goal."
        case .deletionNotConfirmed:
            "Pipo could not confirm account deletion. Your local data was not removed."
        case .socialSignInUnavailable:
            "Social sign-in is not available yet. Use your email address."
        }
    }
}

@MainActor
final class SupabaseService {
    let configuration: SupabaseConfiguration

    private let client: SupabaseClient
    private var groupChannels: [UUID: RealtimeChannelV2] = [:]

    init(configuration: SupabaseConfiguration) {
        self.configuration = configuration
        client = SupabaseClient(
            supabaseURL: configuration.url,
            supabaseKey: configuration.anonKey,
            options: SupabaseClientOptions(
                auth: .init(
                    redirectToURL: configuration.redirectURL,
                    flowType: .pkce,
                    emitLocalSessionAsInitialSession: true
                )
            )
        )
    }

    static func fromEnvironment() throws -> SupabaseService {
        SupabaseService(configuration: try SupabaseConfiguration.load())
    }

    func signIn(
        email: String,
        password: String,
        authStateManager: AuthStateManager
    ) async throws {
        let session = try await client.auth.signIn(email: email, password: password)
        authStateManager.signIn(userID: session.user.id)
    }

    func signUp(
        email: String,
        password: String,
        authStateManager: AuthStateManager
    ) async throws -> Bool {
        let response = try await client.auth.signUp(
            email: email,
            password: password,
            redirectTo: configuration.redirectURL
        )
        guard let session = response.session else { return true }
        authStateManager.signIn(userID: session.user.id)
        return false
    }

    func signInWithOAuth(
        provider: Provider,
        authStateManager: AuthStateManager
    ) async throws {
        guard AuthProviderAvailability.socialSignInEnabled else {
            throw SupabaseServiceError.socialSignInUnavailable
        }
        let session = try await client.auth.signInWithOAuth(
            provider: provider,
            redirectTo: configuration.redirectURL
        )
        authStateManager.signIn(userID: session.user.id)
    }

    /// Never use a service-role key in the app. The backend's authenticated
    /// delete-account function chooses the user from the verified bearer token.
    func requestPasswordReset(email: String) async throws {
        try await client.auth.resetPasswordForEmail(
            email, redirectTo: configuration.passwordRecoveryRedirectURL
        )
    }

    func updateRecoveredPassword(_ password: String) async throws {
        guard client.auth.currentUser != nil else {
            throw SupabaseServiceError.notAuthenticated
        }
        try await client.auth.update(user: UserAttributes(password: password))
    }

    func deleteCurrentAccount(accountID: UUID) async throws {
        guard client.auth.currentUser?.id == accountID else {
            throw SupabaseServiceError.notAuthenticated
        }
        // The expected UUID is only a fail-closed consistency check. The
        // server MUST derive deletion authority from the verified bearer JWT.
        let result: AccountDeletionResponse = try await client.functions.invoke(
            "delete-account",
            options: FunctionInvokeOptions(
                body: ["expected_user_id": accountID.uuidString.lowercased()]
            )
        )
        guard result.deleted, result.userID == accountID else {
            throw SupabaseServiceError.deletionNotConfirmed
        }
    }

    /// Auth user has been deleted server-side; sign out the cached SDK session
    /// best-effort even if Auth no longer recognizes the deleted identity.
    func discardDeletedSession(using authStateManager: AuthStateManager) async {
        try? await client.auth.signOut()
        authStateManager.signOut()
    }

    func signOut(authStateManager: AuthStateManager) async throws {
        try await client.auth.signOut()
        authStateManager.signOut()
    }

    func handleAuthCallback(
        _ url: URL,
        authStateManager: AuthStateManager
    ) async throws {
        let session = try await client.auth.session(from: url)
        authStateManager.signIn(userID: session.user.id)
    }

    func observeAuthStateChanges(using authStateManager: AuthStateManager) async {
        for await (_, session) in client.auth.authStateChanges {
            guard !Task.isCancelled else { return }
            if let session {
                authStateManager.signIn(userID: session.user.id)
            } else {
                authStateManager.signOut()
            }
        }
    }

    /// Fail closed if the authenticated account changes between network calls.
    /// Group plans remain local-only until real membership policies are shipped.
    func syncPersonalSavings(
        goals: [PersonalGoal],
        transactions: [SavingTransaction],
        authenticatedUserID: UUID
    ) async throws {
        guard client.auth.currentUser?.id == authenticatedUserID else {
            throw SupabaseServiceError.notAuthenticated
        }
        let batch = try PersonalSavingSyncBatch.make(
            goals: goals,
            transactions: transactions,
            authenticatedUserID: authenticatedUserID
        )
        guard !batch.goals.isEmpty else { return }
        // The composite FK requires goals before their saving entries.
        // The reviewed signed bridge has no direct UPDATE/UPSERT path.
        // Normal Release remains unchanged until rollout is approved.
        #if PIPO_ISSUE80_BRIDGE
        try await issue80BridgeLegacyGoals(goals, authenticatedUserID: authenticatedUserID)
        #else
        try await upsertGoalPayloads(batch.goals)
        #endif
        guard client.auth.currentUser?.id == authenticatedUserID else {
            throw SupabaseServiceError.notAuthenticated
        }
        guard !batch.transactions.isEmpty else { return }
        try await upsertTransactionPayloads(batch.transactions)
    }

    #if PIPO_ISSUE80_BRIDGE
    // REVIEW-ONLY candidate for the old installed-version migration window.
    // Compiled only when the signed bridge target explicitly opts in. No
    // production pbxproj sets this flag and it never enables Manage Plan Save.
    private func issue80BridgeLegacyGoals(
        _ goals: [PersonalGoal], authenticatedUserID: UUID
    ) async throws {
        let journal = try LegacyGoalBridgeIntentJournal.inApplicationSupport()
        // Freeze every goal into a canonical immutable request BEFORE any
        // await. SwiftData models may change while a network request runs.
        let requests: [SavingGoalCreateOnlyRequest] = try goals.map { goal in
            guard let minor = goal.exactTargetMinor else {
                throw SupabaseServiceError.invalidSavingGoal
            }
            return try SavingGoalCreateOnlyRequest(
                goalID: goal.id, ownerID: authenticatedUserID,
                title: goal.title, category: goal.category.rawValue,
                customCategory: goal.customCategory,
                targetMinorUnits: minor, currencyCode: goal.effectiveCurrencyCode,
                startDate: goal.startDate, targetDate: goal.targetDate,
                rhythm: goal.rhythm.rawValue,
                preferredSavingDay: goal.preferredSavingDay,
                plannedContributionMinorUnits: goal.plannedContributionOverride.map(Int64.init)
            )
        }
        for request in requests {
            guard client.auth.currentUser?.id == authenticatedUserID else {
                throw LegacyGoalBridgeError.accountChanged
            }
            // READ FIRST on every retry, app relaunch and existing goal. This
            // legacy SELECT deliberately does not require plan_revision.
            var rows = try await issue80BridgeFetchOwnedLegacyGoal(
                goalID: request.goalID, ownerID: authenticatedUserID
            )
            guard client.auth.currentUser?.id == authenticatedUserID else {
                throw LegacyGoalBridgeError.accountChanged
            }
            guard rows.count <= 1 else {
                throw LegacyGoalBridgeError.untrustedReadback
            }
            if let existing = rows.first {
                try LegacyGoalBridgeReadbackVerifier.verify(
                    existing, request: request, authenticatedOwnerID: authenticatedUserID
                )
                if let local = try journal.intent(
                    goalID: request.goalID, ownerID: authenticatedUserID
                ) {
                    guard try local.checkedRequest(for: authenticatedUserID)
                            == request else { throw LegacyGoalBridgeError.cloudConflict }
                    if local.state == .staged {
                        // A second client may have created this UUID. The
                        // exact authenticated row is already equal; no INSERT.
                        try journal.markAttempted(
                            goalID: request.goalID, ownerID: authenticatedUserID
                        )
                    }
                    try journal.recordVerifiedReadback(
                        existing, goalID: request.goalID, ownerID: authenticatedUserID,
                        authenticatedOwnerID: authenticatedUserID
                    )
                }
                continue
            }

            // Unknown/missing row: persist the stable create payload before
            // the FIRST INSERT. Never blindly UPDATE an existing plan.
            let intent = try journal.stage(request, ownerID: authenticatedUserID)
            guard intent.state == .staged else {
                // An earlier insert may still be in flight or hidden by RLS:
                // never claim success and never regenerate a new goal UUID.
                throw LegacyGoalBridgeError.pendingConfirmation
            }
            try journal.markAttempted(
                goalID: request.goalID, ownerID: authenticatedUserID
            )
            guard client.auth.currentUser?.id == authenticatedUserID else {
                throw LegacyGoalBridgeError.accountChanged
            }
            do {
                try await issue80BridgeInsertGoalOnly(request)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                guard client.auth.currentUser?.id == authenticatedUserID else {
                    throw LegacyGoalBridgeError.accountChanged
                }
                // HTTP failure can arrive AFTER INSERT committed. A fresh
                // RLS-filtered SELECT must confirm the unchanged goal.
            }
            rows = try await issue80BridgeFetchOwnedLegacyGoal(
                goalID: request.goalID, ownerID: authenticatedUserID
            )
            guard client.auth.currentUser?.id == authenticatedUserID else {
                throw LegacyGoalBridgeError.accountChanged
            }
            guard rows.count == 1, let row = rows.first else {
                throw LegacyGoalBridgeError.pendingConfirmation
            }
            try LegacyGoalBridgeReadbackVerifier.verify(
                row, request: request, authenticatedOwnerID: authenticatedUserID
            )
            try journal.recordVerifiedReadback(
                row, goalID: request.goalID, ownerID: authenticatedUserID,
                authenticatedOwnerID: authenticatedUserID
            )
        }
    }

    private nonisolated func issue80BridgeInsertGoalOnly(
        _ request: SavingGoalCreateOnlyRequest
    ) async throws {
        try await client.from("saving_goals")
            .insert(request)
            .execute()
    }

    private nonisolated func issue80BridgeFetchOwnedLegacyGoal(
        goalID: UUID, ownerID: UUID
    ) async throws -> [LegacyGoalBridgeCloudRow] {
        try await client.from("saving_goals")
            .select("id,user_id,title,category,custom_category,target_amount,currency_code,start_date,target_date,rhythm,preferred_saving_day,planned_contribution_override")
            .eq("id", value: goalID.uuidString)
            .eq("user_id", value: ownerID.uuidString)
            .limit(2)
            .execute()
            .value
    }
    #endif

    // The Supabase SDK's PostgrestResponse<Void> is not Sendable in Swift 6.
    // Keep that response fully inside nonisolated async helpers returning Void,
    // following the same pattern as the pre-existing transaction writer.
    private nonisolated func upsertGoalPayloads(_ payloads: [SavingGoalPayload]) async throws {
        try await client
            .from("saving_goals")
            .upsert(payloads, onConflict: "id")
            .execute()
    }

    private nonisolated func upsertTransactionPayloads(_ payloads: [SavingTransactionPayload]) async throws {
        // Historical contributions are immutable events. A retry with the
        // same UUID must NEVER update amount, goal, date or awarded XP in
        // the cloud, regardless of which device sent the retry.
        //
        // PostgREST ignore-duplicates is an atomic INSERT ... ON CONFLICT
        // DO NOTHING, preserving offline UUID idempotency. This is a client
        // guard only; server-side UPDATE/DELETE grants and conflict-aware
        // read reconciliation remain release blockers (#29/#16/#42).
        try await client
            .from("saving_transactions")
            .upsert(payloads, onConflict: "id", ignoreDuplicates: true)
            .execute()
    }

    /// Authenticated, idempotent RPC adapter for the proposed atomic server
    /// function. NOT connected to any production button until DB migration,
    /// crash-safe intent persistence and verified reconciliation are complete.
    func submitVerifiedMoneyOut(
        _ request: SavingMoneyOutRPCRequest, authenticatedUserID: UUID
    ) async throws -> SavingMoneyOutRPCReceipt {
        guard client.auth.currentUser?.id == authenticatedUserID else {
            throw SupabaseServiceError.notAuthenticated
        }
        let receipt = try await performMoneyOutRPC(request)
        guard client.auth.currentUser?.id == authenticatedUserID else {
            throw SavingCloudRecoveryError.accountChanged
        }
        try receipt.verify(request: request, ownerID: authenticatedUserID)
        return receipt
    }

    private nonisolated func performMoneyOutRPC(
        _ request: SavingMoneyOutRPCRequest
    ) async throws -> SavingMoneyOutRPCReceipt {
        try await client.rpc("record_money_out", params: request)
            .execute().value
    }

    /// Reads one RLS-authorized database snapshot instead of racing two
    /// independent requests. Never overwrites device-only unsynced entries.
    /// Unavailable until the proposed database RPC is deployed and tested.
    func fetchVerifiedSavingLedger(
        goalID: UUID,
        authenticatedUserID: UUID
    ) async throws -> SavingLedgerSnapshot {
        guard client.auth.currentUser?.id == authenticatedUserID else {
            throw SupabaseServiceError.notAuthenticated
        }
        let cloud = try await fetchAtomicSavingLedgerSnapshot(goalID: goalID)
        guard client.auth.currentUser?.id == authenticatedUserID else {
            throw SavingCloudRecoveryError.accountChanged
        }
        guard cloud.goalID == goalID, cloud.userID == authenticatedUserID else {
            throw SavingCloudRecoveryError.invalidServerEntry
        }
        return try SavingCloudLedgerReconciler.reconstruct(
            goalID: goalID, ownerID: authenticatedUserID,
            contributions: cloud.contributions, adjustments: cloud.adjustments
        )
    }

    private nonisolated func fetchAtomicSavingLedgerSnapshot(
        goalID: UUID
    ) async throws -> SavingLedgerCloudSnapshotEnvelope {
        try await client.rpc(
            "get_saving_ledger_snapshot",
            params: ["p_goal_id": goalID.uuidString]
        ).execute().value
    }

    // ISSUE #80 STAGING ONLY. The project does not define this compilation
    // flag. Neither method exists in the production app build. A later signed
    // client + audited server migration MUST approve any activation.
    #if PIPO_ISSUE80_STAGING
    private func stageOnlyCheckGroupOwner(_ ownerID: UUID) throws {
        try Task.checkCancellation()
        guard client.auth.currentUser?.id == ownerID else { throw PipoGroupCloudError.accountChanged }
    }

    /// Staging RPCs only. No local mock member or pending name is silently
    /// converted to a real user. UI and persistent delivery journal pending.
    func stageOnlyCreateGroup(_ request: PipoGroupCreateRequest, ownerID: UUID) async throws -> PipoGroupCloudSnapshot {
        try stageOnlyCheckGroupOwner(ownerID)
        let result: UUID = try await stageOnlyGroupCreateRPC(request)
        try stageOnlyCheckGroupOwner(ownerID)
        guard result == request.p_id else { throw PipoGroupCloudError.invalidSnapshot }
        let snapshot = try await stageOnlyReadGroup(planID: result, ownerID: ownerID)
        guard snapshot.creatorID == ownerID, snapshot.title == request.p_title,
              snapshot.targetMinor == request.p_target else { throw PipoGroupCloudError.invalidSnapshot }
        return snapshot
    }

    func stageOnlyReadGroup(planID: UUID, ownerID: UUID) async throws -> PipoGroupCloudSnapshot {
        try stageOnlyCheckGroupOwner(ownerID)
        let snapshot = try await stageOnlyGroupReadRPC(planID)
        try stageOnlyCheckGroupOwner(ownerID)
        try snapshot.validate(planID: planID, ownerID: ownerID)
        return snapshot
    }

    func stageOnlyPendingGroupInvites(ownerID: UUID) async throws -> [PipoGroupCloudInvite] {
        try stageOnlyCheckGroupOwner(ownerID)
        let invites = try await stageOnlyGroupPendingRPC()
        try stageOnlyCheckGroupOwner(ownerID)
        guard invites.count <= 10_000, Set(invites.map(\.planID)).count == invites.count,
              invites.allSatisfy({ $0.creatorID != ownerID && !$0.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && $0.title.count <= 120 })
        else { throw PipoGroupCloudError.invalidSnapshot }
        return invites
    }

    func stageOnlyInviteGroupMember(planID: UUID, recipientID: UUID, ownerID: UUID) async throws -> String {
        try stageOnlyCheckGroupOwner(ownerID)
        guard recipientID != ownerID else { throw PipoGroupCloudError.invalidRequest }
        let state = try await stageOnlyGroupInviteRPC(planID, recipientID)
        try stageOnlyCheckGroupOwner(ownerID)
        guard ["pending","accepted","declined","revoked"].contains(state)
        else { throw PipoGroupCloudError.invalidSnapshot }
        return state
    }

    func stageOnlyRespondToGroupInvite(planID: UUID, accept: Bool, ownerID: UUID) async throws -> PipoGroupCloudSnapshot? {
        try stageOnlyCheckGroupOwner(ownerID)
        let state = try await stageOnlyGroupRespondRPC(.init(p_plan: planID, p_accept: accept))
        try stageOnlyCheckGroupOwner(ownerID)
        guard state == (accept ? "accepted" : "declined") else { throw PipoGroupCloudError.invalidSnapshot }
        if accept { return try await stageOnlyReadGroup(planID: planID, ownerID: ownerID) }
        return nil
    }

    func stageOnlyRevokeGroupInvite(planID: UUID, recipientID: UUID, ownerID: UUID) async throws {
        try stageOnlyCheckGroupOwner(ownerID)
        let state = try await stageOnlyGroupRevokeRPC(planID, recipientID)
        try stageOnlyCheckGroupOwner(ownerID)
        guard state == "revoked" else { throw PipoGroupCloudError.invalidSnapshot }
    }

    /// Persist the owner-bound UUID before RPC delivery. Acknowledged
    /// contributions recover by readback only, without another server write.
    func stageOnlyRecordGroupContribution(_ request: PipoGroupContributionRequest, ownerID: UUID,
        journal: PipoGroupContributionJournal) async throws -> PipoGroupCloudSnapshot {
        try await PipoGroupContributionDelivery.reconcile(request: request, owner: ownerID,
            journal: journal, currentOwner: { self.client.auth.currentUser?.id },
            submit: { try await self.stageOnlyGroupRecordRPC($0) },
            read: { try await self.stageOnlyReadGroup(planID: $0, ownerID: ownerID) })
    }

    private nonisolated func stageOnlyGroupCreateRPC(_ request: PipoGroupCreateRequest) async throws -> UUID {
        try await client.rpc("pipo_group_create_v1", params: request).execute().value
    }
    private nonisolated func stageOnlyGroupReadRPC(_ id: UUID) async throws -> PipoGroupCloudSnapshot {
        try await client.rpc("pipo_group_read_v1", params: ["p_plan": id.uuidString]).execute().value
    }
    private nonisolated func stageOnlyGroupPendingRPC() async throws -> [PipoGroupCloudInvite] {
        try await client.rpc("pipo_group_pending_v1").execute().value
    }
    private nonisolated func stageOnlyGroupInviteRPC(_ id: UUID, _ recipient: UUID) async throws -> String {
        try await client.rpc("pipo_group_invite_v1", params: ["p_plan": id.uuidString, "p_recipient": recipient.uuidString]).execute().value
    }
    private nonisolated func stageOnlyGroupRevokeRPC(_ id: UUID, _ recipient: UUID) async throws -> String {
        try await client.rpc("pipo_group_revoke_v1", params: ["p_plan": id.uuidString, "p_recipient": recipient.uuidString]).execute().value
    }
    private nonisolated func stageOnlyGroupRespondRPC(_ request: PipoGroupRespondRequest) async throws -> String {
        try await client.rpc("pipo_group_respond_v1", params: request).execute().value
    }
    private nonisolated func stageOnlyGroupRecordRPC(_ request: PipoGroupContributionRequest) async throws -> UUID {
        try await client.rpc("pipo_group_record_v1", params: request).execute().value
    }

    /// Staging only: refresh the owner-bound V2 entitlement projection.
    /// Never fall back to local paid counters or mutate the existing profile.
    func stageOnlyRefreshEntitlements(
        ownerID: UUID, session: PipoEntitlementV2Session
    ) async throws -> Bool {
        guard client.auth.currentUser?.id == ownerID,
              let refresh = session.beginRefresh(for: ownerID) else {
            throw SupabaseServiceError.notAuthenticated
        }
        let rows = try await stageOnlyFetchEntitlements()
        try Task.checkCancellation()
        guard client.auth.currentUser?.id == ownerID else {
            throw SavingCloudRecoveryError.accountChanged
        }
        return session.accept(rows, ownerID: ownerID, refresh: refresh,
                              currentOwner: client.auth.currentUser?.id)
    }

    private nonisolated func stageOnlyFetchEntitlements() async throws -> [PipoVerifiedEntitlementSnapshot] {
        try await client.rpc("pipo_read_entitlements_v2").execute().value
    }

    /// Staging only: a verified remote money-out still needs local reconciliation.
    func stageOnlyReconcileMoneyOut(
        _ request: SavingMoneyOutRPCRequest, ownerID: UUID,
        journal: MoneyOutIntentJournal
    ) async throws -> SavingLedgerSnapshot {
        try await MoneyOutSubmission.reconcile(request: request, ownerID: ownerID,
            journal: journal, currentOwner: { self.client.auth.currentUser?.id },
            submit: { try await self.submitVerifiedMoneyOut($0, authenticatedUserID: ownerID) },
            read: { try await self.fetchAtomicSavingLedgerSnapshot(goalID: $0) })
    }

    /// Staging only: read and compare local records; never overwrite or upload.
    func stageOnlyPreviewCloudRestore(
        goalID: UUID, ownerID: UUID, currency: String, local: [SavingTransaction]
    ) async throws -> SavingCloudRestorePreview {
        guard client.auth.currentUser?.id == ownerID else {
            throw SupabaseServiceError.notAuthenticated
        }
        let cloud = try await fetchAtomicSavingLedgerSnapshot(goalID: goalID)
        try Task.checkCancellation()
        guard client.auth.currentUser?.id == ownerID else {
            throw SavingCloudRecoveryError.accountChanged
        }
        return try SavingCloudRestoreDiff.prepare(goalID: goalID, ownerID: ownerID,
            currency: currency, local: local, cloud: cloud)
    }

    /// Staging only: correction delivery retains its exact UUID and receipt.
    func stageOnlyReconcileCorrection(_ request: SavingMoneyOutCorrectionRequest, ownerID: UUID,
                                      journal: MoneyOutCorrectionJournal) async throws -> SavingLedgerSnapshot {
        try await MoneyOutCorrectionDelivery.reconcile(request: request, owner: ownerID,
            journal: journal, currentOwner: { self.client.auth.currentUser?.id },
            submit: { try await self.stageOnlyCorrectionRPC($0) },
            read: { try await self.fetchAtomicSavingLedgerSnapshot(goalID: $0) })
    }

    private nonisolated func stageOnlyCorrectionRPC(_ request: SavingMoneyOutCorrectionRequest) async throws -> SavingLedgerCloudAdjustment {
        try await client.rpc("correct_money_out", params: request.rpc).execute().value
    }

    /// Staging only: approved adjustment persistence after fresh owner read.
    func stageOnlyCommitAdjustments(goalID: UUID, ownerID: UUID, approved: Bool,
                                    container: ModelContainer) async throws -> SavingLedgerSnapshot {
        guard approved else { throw SavingCloudRestoreDiffError.userReviewRequired }
        guard client.auth.currentUser?.id == ownerID else { throw SavingCloudRecoveryError.accountChanged }
        let cloud = try await fetchAtomicSavingLedgerSnapshot(goalID: goalID)
        try Task.checkCancellation()
        guard client.auth.currentUser?.id == ownerID else { throw SavingCloudRecoveryError.accountChanged }
        return try SavingAdjustmentLocalCommit.commit(cloud: cloud, goalID: goalID, ownerID: ownerID,
            currentOwner: { self.client.auth.currentUser?.id }, approved: approved, container: container)
    }

    /// Staging only: restore verified contribution history for an existing
    /// personal IDR goal. Explicit review and a fresh owner snapshot are
    /// mandatory; adjustments and full-account restoration remain blocked.
    func stageOnlyCommitContributionRestore(
        goalID: UUID, ownerID: UUID, approved: Bool, container: ModelContainer
    ) async throws -> SavingCloudRestorePreview {
        guard approved else { throw SavingCloudRestoreDiffError.userReviewRequired }
        guard client.auth.currentUser?.id == ownerID else { throw SavingCloudRecoveryError.accountChanged }
        let cloud = try await fetchAtomicSavingLedgerSnapshot(goalID: goalID)
        try Task.checkCancellation()
        guard client.auth.currentUser?.id == ownerID else { throw SavingCloudRecoveryError.accountChanged }
        return try SavingContributionRestoreCommit.commit(cloud: cloud, goalID: goalID,
            ownerID: ownerID, currentOwner: { self.client.auth.currentUser?.id },
            approved: approved, container: container)
    }

    /// Staging only. No production caller, no local plan or history mutation.
    /// The caller must supply the reviewed owner-bound immutable V2 request.
    func issue80StageOnlyReconcilePlanBudget(
        _ request: SavingPlanBudgetV2Request,
        journal: SavingPlanBudgetV2IntentJournal
    ) async throws -> PendingSavingPlanBudgetV2Intent.State {
        try await SavingPlanBudgetV2Submission.reconcile(
            request: request, journal: journal,
            currentOwner: { self.client.auth.currentUser?.id },
            apply: { try await self.issue80ApplyBudget($0) },
            read: { try await self.issue80ReadBudget($0) }
        )
    }

    /// Staging: fresh authenticated read before local commit. Never
    /// auto-apply a stale draft if the on-device plan has changed.
    func stageOnlyCommitVerifiedBudget(_ request: SavingPlanBudgetV2Request,
        journal: SavingPlanBudgetV2IntentJournal, container: ModelContainer) async throws {
        let owner = request.expectedOwnerID
        guard client.auth.currentUser?.id == owner else { throw SavingPlanBudgetV2JournalError.accountChanged }
        let snapshot = try await issue80ReadBudget(request.goalID)
        try Task.checkCancellation()
        guard client.auth.currentUser?.id == owner else { throw SavingPlanBudgetV2JournalError.accountChanged }
        try SavingPlanBudgetV2LocalCommit.commitVerified(request: request, cloud: snapshot,
            ownerID: owner, currentOwner: { self.client.auth.currentUser?.id },
            container: container, journal: journal)
    }

    private nonisolated func issue80ApplyBudget(
        _ request: SavingPlanBudgetV2Request
    ) async throws -> SavingPlanBudgetV2WireResponse {
        try await client.rpc("pipo_apply_plan_budget_v2", params: request)
            .execute().value
    }

    private nonisolated func issue80ReadBudget(
        _ goalID: UUID
    ) async throws -> SavingPlanBudgetV2CloudSnapshot {
        try await client.rpc("pipo_read_plan_budget_v2", params: ["p_goal_id": goalID.uuidString])
            .execute().value
    }

    /// First attempt is persisted BEFORE the authenticated INSERT. If the
    /// request was previously attempted, this method refuses a second INSERT.
    /// Ambiguous insert errors always reconcile by authoritative SELECT.
    func issue80StageOnlySubmitInitialGoal(
        goalID: UUID, authenticatedUserID: UUID,
        journal: SavingGoalCreateIntentJournal
    ) async throws -> PendingSavingGoalCreateIntent.State {
        guard client.auth.currentUser?.id == authenticatedUserID else {
            throw SavingGoalCreateJournalError.accountChanged
        }
        let request = try journal.markInsertAttempted(
            goalID: goalID, ownerID: authenticatedUserID
        )
        guard client.auth.currentUser?.id == authenticatedUserID else {
            throw SavingGoalCreateJournalError.accountChanged
        }

        // A timeout, PostgREST 409, or dropped socket can occur AFTER the
        // INSERT committed. Never create a fresh UUID or issue an UPSERT.
        // Even on error, proceed to owner-filtered readback; a read error
        // propagates as UNKNOWN while the journal stays attempted.
        do {
            try await issue80InsertGoalOnly(request)
        } catch {
            guard client.auth.currentUser?.id == authenticatedUserID else {
                throw SavingGoalCreateJournalError.accountChanged
            }
            // Intentionally retain exact request and reconcile by SELECT.
        }
        return try await issue80StageOnlyRecoverInitialGoal(
            goalID: goalID, authenticatedUserID: authenticatedUserID,
            journal: journal
        )
    }

    /// After a timeout or relaunch, READ FIRST; never repeat the INSERT.
    /// The caller must not treat a thrown error as cloud-saved.
    func issue80StageOnlyRecoverInitialGoal(
        goalID: UUID, authenticatedUserID: UUID,
        journal: SavingGoalCreateIntentJournal
    ) async throws -> PendingSavingGoalCreateIntent.State {
        guard client.auth.currentUser?.id == authenticatedUserID else {
            throw SavingGoalCreateJournalError.accountChanged
        }
        guard try journal.all(for: authenticatedUserID).contains(where: {
            $0.goalID == goalID
        }) else { throw SavingGoalCreateJournalError.unknownGoal }

        let rows = try await issue80FetchOwnedCreateGoal(
            goalID: goalID, ownerID: authenticatedUserID
        )
        guard client.auth.currentUser?.id == authenticatedUserID else {
            throw SavingGoalCreateJournalError.accountChanged
        }
        guard rows.count <= 1 else {
            throw SavingGoalCreateJournalError.untrustedReadback
        }
        return try journal.recordReadback(
            rows.first, goalID: goalID, ownerID: authenticatedUserID,
            authenticatedOwnerID: authenticatedUserID
        )
    }

    private nonisolated func issue80InsertGoalOnly(
        _ request: SavingGoalCreateOnlyRequest
    ) async throws {
        try await client.from("saving_goals")
            .insert(request)
            .execute()
    }

    /// Staging-only bounded metadata inventory. This never restores, uploads,
    /// deletes, grants XP or treats missing cloud rows as deleted goals.
    func stageOnlyAccountRecoveryInventory(ownerID: UUID, local: [SavingAccountRecoveryInventory.LocalIdentity]) async throws -> SavingAccountRecoveryInventory {
        guard client.auth.currentUser?.id == ownerID else { throw SavingAccountRecoveryInventoryError.accountChanged }
        let remote = try await stageOnlyFetchGoalInventory(ownerID: ownerID)
        try Task.checkCancellation()
        return try SavingAccountRecoveryInventory.prepare(owner: ownerID,
            authenticatedOwner: client.auth.currentUser?.id, remote: remote, local: local)
    }

    /// Read-only exact-currency recovery preview; never enables saving or
    /// adjusts profile XP. Rejects any adjustment until its own currency-safe
    /// replay contract is approved.
    func stageOnlyExactContributionRecovery(goalID: UUID, ownerID: UUID, currency: String,
        local: [SavingExactRecoveryPreview.Entry]) async throws -> SavingExactRecoveryPreview {
        guard client.auth.currentUser?.id == ownerID else { throw SavingExactRecoveryError.accountChanged }
        let snapshot = try await stageOnlyFetchExactContributions(goalID: goalID)
        try Task.checkCancellation()
        return try SavingExactRecoveryPreview.prepare(goalID: goalID, owner: ownerID,
            authenticatedOwner: client.auth.currentUser?.id, currency: currency,
            remote: snapshot, local: local)
    }

    /// Staging-only explicit local reconciliation. Still no production route.
    func stageOnlyCommitExactContributions(goalID: UUID, ownerID: UUID, approved: Bool,
                                           container: ModelContainer) async throws -> SavingExactRecoveryPreview {
        guard approved else { throw SavingCloudRestoreDiffError.userReviewRequired }
        guard client.auth.currentUser?.id == ownerID else { throw SavingExactRecoveryError.accountChanged }
        let snapshot = try await stageOnlyFetchExactContributions(goalID: goalID)
        try Task.checkCancellation()
        return try SavingExactContributionCommit.commit(snapshot: snapshot, goalID: goalID,
            ownerID: ownerID, currentOwner: { self.client.auth.currentUser?.id },
            approved: approved, container: container)
    }

    private nonisolated func stageOnlyFetchExactContributions(goalID: UUID) async throws -> SavingExactContributionSnapshot {
        try await client.rpc("get_saving_ledger_snapshot", params: ["p_goal_id": goalID.uuidString]).execute().value
    }

    private nonisolated func stageOnlyFetchGoalInventory(ownerID: UUID) async throws -> [SavingGoalAuthoritativeCloudRow] {
        try await client.from("saving_goals")
            .select("id,user_id,title,category,custom_category,target_amount,currency_code,start_date,target_date,rhythm,preferred_saving_day,planned_contribution_override,plan_revision")
            .eq("user_id", value: ownerID.uuidString)
            .order("id", ascending: true)
            .limit(501)
            .execute().value
    }

    private nonisolated func issue80FetchOwnedCreateGoal(
        goalID: UUID, ownerID: UUID
    ) async throws -> [SavingGoalAuthoritativeCloudRow] {
        // Decode an array, not single()/maybeSingle(), to distinguish 0
        // matching rows from unexpected duplicates without 406 semantics.
        try await client.from("saving_goals")
            .select("id,user_id,title,category,custom_category,target_amount,currency_code,start_date,target_date,rhythm,preferred_saving_day,planned_contribution_override,plan_revision")
            .eq("id", value: goalID.uuidString)
            .eq("user_id", value: ownerID.uuidString)
            .limit(2)
            .execute()
            .value
    }
    #endif

    // Purchased slot counts are authoritative server state. In particular,
    // the iOS app must never UPSERT public.user_profiles or inflate counters.

    nonisolated func fetchUserProfileSlots(userID: UUID) async throws -> UserProfileSlotBalancePayload? {
        guard client.auth.currentUser?.id == userID else {
            throw SupabaseServiceError.notAuthenticated
        }
        let profiles: [UserProfileSlotBalancePayload] = try await client
            .from("user_profiles")
            .select("user_id,purchased_personal_slots,purchased_group_slots")
            .eq("user_id", value: userID.uuidString)
            .limit(1)
            .execute()
            .value
        return profiles.first
    }

    func subscribeToGroupGoalProgress(
        goalID: UUID
    ) async throws -> AsyncThrowingStream<GroupGoalProgressUpdate, Error> {
        if let oldChannel = groupChannels.removeValue(forKey: goalID) {
            await client.removeChannel(oldChannel)
        }
        let channel = client.channel(channelName(for: goalID)) {
            $0.isPrivate = true
            $0.broadcast.acknowledgeBroadcasts = true
        }
        let messages = channel.broadcastStream(event: "progress_update")
        try await channel.subscribeWithError()
        groupChannels[goalID] = channel

        return AsyncThrowingStream { continuation in
            let receiveTask = Task {
                do {
                    for await message in messages {
                        guard let payload = message["payload"] else { continue }
                        let update = try payload.decode(as: GroupGoalProgressUpdate.self)
                        continuation.yield(update)
                    }
                    continuation.finish()
                } catch is CancellationError {
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { @Sendable _ in
                receiveTask.cancel()
            }
        }
    }

    func broadcastGroupGoalProgress(
        goalID: UUID,
        currentAmount: Double,
        targetAmount: Double
    ) async throws {
        guard
            currentAmount.isFinite,
            currentAmount >= 0,
            targetAmount.isFinite,
            targetAmount >= 0
        else {
            throw SupabaseServiceError.invalidGroupGoalProgress
        }
        guard let userID = client.auth.currentUser?.id else {
            throw SupabaseServiceError.notAuthenticated
        }

        let channel = try await groupProgressChannel(for: goalID)
        let update = GroupGoalProgressUpdate(
            goalID: goalID,
            userID: userID,
            currentAmount: currentAmount,
            targetAmount: targetAmount,
            updatedAt: .now
        )
        try await channel.broadcast(event: "progress_update", message: update)
    }

    func unsubscribeFromGroupGoalProgress(goalID: UUID) async {
        guard let channel = groupChannels.removeValue(forKey: goalID) else { return }
        await client.removeChannel(channel)
    }

    private func groupProgressChannel(for goalID: UUID) async throws -> RealtimeChannelV2 {
        if let channel = groupChannels[goalID], channel.status == .subscribed {
            return channel
        }
        if let channel = groupChannels.removeValue(forKey: goalID) {
            await client.removeChannel(channel)
        }

        let channel = client.channel(channelName(for: goalID)) {
            $0.isPrivate = true
            $0.broadcast.acknowledgeBroadcasts = true
        }
        try await channel.subscribeWithError()
        groupChannels[goalID] = channel
        return channel
    }

    private func channelName(for goalID: UUID) -> String {
        "group-goal:\(goalID.uuidString.lowercased())"
    }
}
