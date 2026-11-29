import Foundation

enum InvitationStatus: String, CaseIterable, Hashable, Sendable {
    case invited
    case accepted
    case declined
}

extension InvitationStatus {
    var title: String {
        switch self {
        case .invited: "Invited"
        case .accepted: "Accepted"
        case .declined: "Declined"
        }
    }
}

struct GroupMember: Identifiable, Sendable {
    let id: String
    var name: String
    var handle: String?
    var role: String
    var status: InvitationStatus

    init(
        id: String = UUID().uuidString,
        name: String,
        handle: String? = nil,
        role: String = "Squad member",
        status: InvitationStatus
    ) {
        self.id = id
        self.name = name
        self.handle = handle
        self.role = role
        self.status = status
    }
}

struct GroupGoalTarget: Identifiable, Sendable {
    let id: String
    let title: String
    let amount: Double
}

struct GroupSubContribution: Identifiable, Sendable {
    let id: UUID
    let memberID: String
    let amount: Double
    let date: Date

    init(id: UUID = UUID(), memberID: String, amount: Double, date: Date = .now) {
        self.id = id
        self.memberID = memberID
        self.amount = amount
        self.date = date
    }
}

struct GroupSavingPlan: Sendable {
    let title: String
    var breakdown: [GroupGoalTarget]
    var members: [GroupMember]
    var contributions: [GroupSubContribution] = []
}

enum GroupSavingError: LocalizedError {
    case emptyMemberName
    case duplicateMember
    case memberNotFound
    case memberNotAccepted
    case invalidContribution
    case totalOutOfRange

    var errorDescription: String? {
        switch self {
        case .emptyMemberName:
            return "Enter a member name or handle."
        case .duplicateMember:
            return "That member has already been added."
        case .memberNotFound:
            return "That member is no longer in this group."
        case .memberNotAccepted:
            return "Only accepted members can record contributions."
        case .invalidContribution:
            return "Enter a contribution greater than zero."
        case .totalOutOfRange:
            return "The group target or contribution total is too large."
        }
    }
}

struct GroupSavingManager {
    func inviteMember(nameOrHandle: String, to plan: inout GroupSavingPlan) throws -> GroupMember {
        let value = nameOrHandle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { throw GroupSavingError.emptyMemberName }
        let canonicalValue = canonicalMemberIdentifier(value)
        guard !plan.members.contains(where: {
            canonicalMemberIdentifier($0.name).caseInsensitiveCompare(canonicalValue) == .orderedSame
                || $0.handle.map(canonicalMemberIdentifier)?.caseInsensitiveCompare(canonicalValue) == .orderedSame
        }) else {
            throw GroupSavingError.duplicateMember
        }

        let member = GroupMember(
            name: value,
            handle: value.hasPrefix("@") ? value : nil,
            status: .invited
        )
        plan.members.append(member)
        return member
    }

    private func canonicalMemberIdentifier(_ value: String) -> String {
        value.hasPrefix("@") ? String(value.dropFirst()) : value
    }

    func updateInvitation(
        memberID: String,
        to status: InvitationStatus,
        in plan: inout GroupSavingPlan
    ) throws {
        guard let index = plan.members.firstIndex(where: { $0.id == memberID }) else {
            throw GroupSavingError.memberNotFound
        }
        plan.members[index].status = status
    }

    func totalSquadTarget(for plan: GroupSavingPlan) -> Double {
        plan.breakdown.reduce(0) { $0 + $1.amount }
    }

    func memberContributionSplits(for plan: GroupSavingPlan) -> [String: Double] {
        let contributors = plan.members.filter { $0.status != .declined }
        guard !contributors.isEmpty else { return [:] }
        let share = totalSquadTarget(for: plan) / Double(contributors.count)
        return Dictionary(uniqueKeysWithValues: contributors.map { ($0.id, share) })
    }

    func totalContributed(in plan: GroupSavingPlan) -> Double {
        plan.contributions.reduce(0) { $0 + $1.amount }
    }

    func recordContribution(
        amount: Double,
        from memberID: String,
        in plan: inout GroupSavingPlan,
        date: Date = .now
    ) throws -> GroupSubContribution {
        guard amount.isFinite, amount > 0 else {
            throw GroupSavingError.invalidContribution
        }
        guard let member = plan.members.first(where: { $0.id == memberID }) else {
            throw GroupSavingError.memberNotFound
        }
        guard member.status == .accepted else {
            throw GroupSavingError.memberNotAccepted
        }
        guard (totalContributed(in: plan) + amount).isFinite else {
            throw GroupSavingError.totalOutOfRange
        }

        let contribution = GroupSubContribution(memberID: memberID, amount: amount, date: date)
        plan.contributions.append(contribution)
        return contribution
    }
}

// MARK: - Group V1 server contract (staging only, no local-plan migration)
enum PipoGroupCloudError: Error, Equatable {
    case invalidRequest
    case invalidSnapshot
    case accountChanged
}

struct PipoGroupCloudSnapshot: Decodable, Equatable, Sendable {
    struct Member: Decodable, Equatable, Sendable {
        let userID: UUID
        let role: String
        let state: String
        enum CodingKeys: String, CodingKey {
            case userID = "user_id"
            case role, state
        }
    }

    struct Contribution: Decodable, Equatable, Sendable {
        let id: UUID
        let memberID: UUID
        let amountMinor: Int64
        let createdAt: String
        enum CodingKeys: String, CodingKey {
            case id
            case memberID = "member_id"
            case amountMinor = "amount_minor"
            case createdAt = "created_at"
        }
    }

    static let maximumMinor: Int64 = 9_999_999_999_999
    let id: UUID
    let title: String
    let creatorID: UUID
    let currencyCode: String
    let targetMinor: Int64
    let status: String
    let members: [Member]
    let recordedMinor: Int64
    let contributions: [Contribution]
    enum CodingKeys: String, CodingKey {
        case id, title, status, members, contributions
        case creatorID = "creator_id"
        case currencyCode = "currency_code"
        case targetMinor = "target_minor"
        case recordedMinor = "recorded_minor"
    }

    func validate(planID: UUID, ownerID: UUID) throws {
        guard id == planID, currencyCode == "IDR",
              !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              title.count <= 120, (1...Self.maximumMinor).contains(targetMinor),
              ["active","paused","completed","archived"].contains(status),
              members.count <= 10_000, contributions.count <= 10_000,
              recordedMinor >= 0 else { throw PipoGroupCloudError.invalidSnapshot }
        var accepted = Set<UUID>(), memberIDs = Set<UUID>(), eventIDs = Set<UUID>()
        for member in members {
            guard memberIDs.insert(member.userID).inserted,
                  ["creator","member"].contains(member.role),
                  ["pending","accepted","declined","revoked"].contains(member.state),
                  (member.role == "creator") == (member.userID == creatorID),
                  member.userID != creatorID || member.state == "accepted",
                  ownerID == creatorID || member.state == "accepted"
            else { throw PipoGroupCloudError.invalidSnapshot }
            if member.state == "accepted" { accepted.insert(member.userID) }
        }
        guard accepted.contains(ownerID), accepted.contains(creatorID)
        else { throw PipoGroupCloudError.invalidSnapshot }
        var total: Int64 = 0
        for item in contributions {
            guard eventIDs.insert(item.id).inserted, accepted.contains(item.memberID),
                  (1...Self.maximumMinor).contains(item.amountMinor)
            else { throw PipoGroupCloudError.invalidSnapshot }
            let iso = ISO8601DateFormatter()
            iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            if iso.date(from: item.createdAt) == nil {
                iso.formatOptions = [.withInternetDateTime]
                guard iso.date(from: item.createdAt) != nil else { throw PipoGroupCloudError.invalidSnapshot }
            }
            let (next, overflow) = total.addingReportingOverflow(item.amountMinor)
            guard !overflow else { throw PipoGroupCloudError.invalidSnapshot }
            total = next
        }
        guard total == recordedMinor else { throw PipoGroupCloudError.invalidSnapshot }
    }
}

struct PipoGroupCloudInvite: Decodable, Equatable, Sendable {
    let planID: UUID
    let title: String
    let creatorID: UUID
    enum CodingKeys: String, CodingKey {
        case planID = "plan_id"
        case title
        case creatorID = "creator_id"
    }
}

struct PipoGroupCreateRequest: Encodable, Sendable {
    let p_id: UUID
    let p_title: String
    let p_currency: String
    let p_target: Int64

    init(id: UUID, title: String, targetMinor: Int64) throws {
        let clean = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty, clean.count <= 120,
              (1...PipoGroupCloudSnapshot.maximumMinor).contains(targetMinor)
        else { throw PipoGroupCloudError.invalidRequest }
        p_id = id; p_title = clean; p_currency = "IDR"; p_target = targetMinor
    }
}

struct PipoGroupContributionRequest: Codable, Equatable, Sendable {
    let p_plan: UUID
    let p_id: UUID
    let p_amount: Int64

    init(planID: UUID, eventID: UUID, amountMinor: Int64) throws {
        guard (1...PipoGroupCloudSnapshot.maximumMinor).contains(amountMinor)
        else { throw PipoGroupCloudError.invalidRequest }
        p_plan = planID; p_id = eventID; p_amount = amountMinor
    }
}

struct PipoGroupRespondRequest: Encodable, Sendable {
    let p_plan: UUID
    let p_accept: Bool
}

// MARK: - Group contribution durable delivery (staging only)
// An acknowledgement is retained across a crash. An exact retry never uses a
// new UUID; successful readback never overwrites local/mock plan history.
enum PipoGroupDeliveryError: Error, Equatable {
    case invalidJournal
    case conflictingRequest
    case missingIntent
    case invalidReceipt
    case journalFull
}

struct PipoGroupPendingContribution: Codable, Equatable, Sendable {
    let ownerID: UUID
    let request: PipoGroupContributionRequest
    var acknowledged: Bool = false
}

@MainActor
final class PipoGroupContributionJournal {
    private let directory: URL
    init(directory: URL) { self.directory = directory }
    private func path(_ owner: UUID) -> URL {
        directory.appendingPathComponent(owner.uuidString.lowercased() + ".json")
    }
    func all(for owner: UUID) throws -> [PipoGroupPendingContribution] {
        let url = path(owner)
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        guard let rows = try? JSONDecoder().decode([PipoGroupPendingContribution].self, from: Data(contentsOf: url)),
              rows.count <= 500, Set(rows.map { $0.request.p_id }).count == rows.count,
              rows.allSatisfy({ $0.ownerID == owner && (1...PipoGroupCloudSnapshot.maximumMinor).contains($0.request.p_amount) })
        else { throw PipoGroupDeliveryError.invalidJournal }
        return rows
    }
    private func persist(_ rows: [PipoGroupPendingContribution], owner: UUID) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let data = try JSONEncoder().encode(rows)
        #if os(iOS)
        try data.write(to: path(owner), options: [.atomic, .completeFileProtectionUnlessOpen])
        #else
        try data.write(to: path(owner), options: [.atomic])
        #endif
    }
    func stage(_ request: PipoGroupContributionRequest, owner: UUID) throws -> PipoGroupPendingContribution {
        guard (1...PipoGroupCloudSnapshot.maximumMinor).contains(request.p_amount)
        else { throw PipoGroupCloudError.invalidRequest }
        var rows = try all(for: owner)
        if let previous = rows.first(where: { $0.request.p_id == request.p_id }) {
            guard previous.request == request else { throw PipoGroupDeliveryError.conflictingRequest }
            return previous
        }
        guard rows.count < 500 else { throw PipoGroupDeliveryError.journalFull }
        let row = PipoGroupPendingContribution(ownerID: owner, request: request)
        rows.append(row)
        try persist(rows, owner: owner)
        return row
    }
    func acknowledge(_ request: PipoGroupContributionRequest, receiptID: UUID, owner: UUID) throws {
        guard receiptID == request.p_id else { throw PipoGroupDeliveryError.invalidReceipt }
        var rows = try all(for: owner)
        guard let i = rows.firstIndex(where: { $0.request.p_id == request.p_id }),
              rows[i].request == request else { throw PipoGroupDeliveryError.missingIntent }
        if rows[i].acknowledged { return }
        rows[i].acknowledged = true
        try persist(rows, owner: owner)
    }
}

@MainActor
enum PipoGroupContributionDelivery {
    static func reconcile(request: PipoGroupContributionRequest, owner: UUID,
                          journal: PipoGroupContributionJournal, currentOwner: () -> UUID?,
                          submit: (PipoGroupContributionRequest) async throws -> UUID,
                          read: (UUID) async throws -> PipoGroupCloudSnapshot) async throws -> PipoGroupCloudSnapshot {
        func checkOwner() throws {
            try Task.checkCancellation()
            guard currentOwner() == owner else { throw PipoGroupCloudError.accountChanged }
        }
        try checkOwner()
        let intent = try journal.stage(request, owner: owner)
        if !intent.acknowledged {
            let receipt = try await submit(intent.request)
            try checkOwner()
            try journal.acknowledge(request, receiptID: receipt, owner: owner)
        }
        try checkOwner()
        let snapshot = try await read(request.p_plan)
        try checkOwner()
        try snapshot.validate(planID: request.p_plan, ownerID: owner)
        guard snapshot.contributions.contains(where: {
            $0.id == request.p_id && $0.memberID == owner && $0.amountMinor == request.p_amount
        }) else { throw PipoGroupDeliveryError.invalidReceipt }
        // Keep the acknowledgement until a separately reviewed local commit.
        return snapshot
    }
}
