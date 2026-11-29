import Foundation
import Observation

@MainActor
@Observable
final class SubscriptionManager {
    static let freePersonalSlots = 2
    static let freeGroupSlots = 1

    private(set) var purchasedPersonalSlots: Int
    private(set) var purchasedGroupSlots: Int

    init(purchasedPersonalSlots: Int = 0, purchasedGroupSlots: Int = 0) {
        self.purchasedPersonalSlots = max(purchasedPersonalSlots, 0)
        self.purchasedGroupSlots = max(purchasedGroupSlots, 0)
    }

    func canCreateGoal(isGroup: Bool, activeCount: Int) -> Bool {
        let freeSlots = isGroup ? Self.freeGroupSlots : Self.freePersonalSlots
        let purchasedSlots = isGroup ? purchasedGroupSlots : purchasedPersonalSlots
        // Avoid overflow from malformed or extreme legacy slot counts.
        guard activeCount >= 0 else { return false }
        return activeCount < freeSlots || activeCount - freeSlots < purchasedSlots
    }

    func updateEntitlements(
        purchasedPersonalSlots: Int,
        purchasedGroupSlots: Int
    ) {
        self.purchasedPersonalSlots = max(purchasedPersonalSlots, 0)
        self.purchasedGroupSlots = max(purchasedGroupSlots, 0)
    }

}

// Review-only server entitlement contract. Do not populate it from UserProfile
// or device StoreKit callbacks. A signed-in server read is the only input.
struct PipoVerifiedEntitlementSnapshot: Decodable, Equatable, Sendable {
    let userID: UUID
    let freePersonalSlots: Int
    let freeGroupCreatorSlots: Int
    let permanentPersonalSlots: Int
    let permanentGroupSlots: Int
    let personalLifetimePro: Bool
    let revision: Int64

    enum CodingKeys: String, CodingKey {
        case userID = "user_id"
        case freePersonalSlots = "free_personal_slots"
        case freeGroupCreatorSlots = "free_group_creator_slots"
        case permanentPersonalSlots = "permanent_personal_slots"
        case permanentGroupSlots = "permanent_group_slots"
        case personalLifetimePro = "personal_lifetime_pro"
        case revision
    }

    func isValid(for owner: UUID) -> Bool {
        userID == owner && freePersonalSlots == 2 && freeGroupCreatorSlots == 1
            && permanentPersonalSlots >= 0 && permanentGroupSlots >= 0 && revision >= 0
            && (revision > 0 || (permanentPersonalSlots == 0 && permanentGroupSlots == 0
                && !personalLifetimePro))
    }

    func canCreateGoal(isGroup: Bool, activeCount: Int, authenticatedOwner: UUID?) -> Bool {
        guard let authenticatedOwner, isValid(for: authenticatedOwner),
              activeCount >= 0 else { return false }
        if !isGroup && personalLifetimePro { return true }
        let free = isGroup ? freeGroupCreatorSlots : freePersonalSlots
        let paid = isGroup ? permanentGroupSlots : permanentPersonalSlots
        return activeCount < free || activeCount - free < paid
    }
}

/// Memory-only, account-bound receipt state for a future V2 entitlement
/// provider. A failed refresh revokes the usable snapshot, retaining only
/// the last verified revision as an anti-stale-response guard. No local
/// purchase counters or unverified client payloads can grant Lifetime Pro.
@MainActor
final class PipoEntitlementV2Session {
    private(set) var owner: UUID?
    private(set) var snapshot: PipoVerifiedEntitlementSnapshot?
    private var lastVerified: PipoVerifiedEntitlementSnapshot?
    private var refreshID: UUID?

    func activate(owner next: UUID?) {
        if owner != next {
            owner = next
            snapshot = nil
            lastVerified = nil
            refreshID = nil
        }
    }

    func beginRefresh(for ownerID: UUID) -> UUID? {
        guard owner == ownerID else { return nil }
        snapshot = nil
        let id = UUID()
        refreshID = id
        return id
    }

    @discardableResult
    func accept(_ rows: [PipoVerifiedEntitlementSnapshot], ownerID: UUID,
                refresh id: UUID, currentOwner: UUID?) -> Bool {
        guard owner == ownerID, currentOwner == ownerID, refreshID == id else { return false }
        refreshID = nil
        guard rows.count == 1, let row = rows.first, row.isValid(for: ownerID) else { return false }
        if let lastVerified {
            guard row.revision >= lastVerified.revision,
                  row.revision != lastVerified.revision || row == lastVerified else { return false }
        }
        lastVerified = row
        snapshot = row
        return true
    }

    func canCreateGoal(isGroup: Bool, activeCount: Int, currentOwner: UUID?) -> Bool {
        guard let currentOwner, currentOwner == owner, activeCount >= 0 else { return false }
        if let snapshot { return snapshot.canCreateGoal(isGroup: isGroup, activeCount: activeCount,
                                                        authenticatedOwner: currentOwner) }
        // Offline/unverified users retain only their free tier.
        return activeCount < (isGroup ? 1 : 2)
    }
}

// Product contract #87. USD is reference pricing only: purchase UI must
// display StoreKit's localized displayPrice and never this reference value.
// No product IDs are inferred and no StoreKit transaction is enabled.
enum PipoPaywallBenefit: String, CaseIterable, Sendable {
    case personalExtraSlot
    case groupExtraSlot
    case personalLifetimePro

    var referenceUSDCents: Int {
        switch self {
        case .personalExtraSlot: 399
        case .groupExtraSlot: 699
        case .personalLifetimePro: 2499
        }
    }

    static func availableBenefits(isGroup: Bool, lifetimeOwned: Bool) -> [Self] {
        if isGroup { return [.groupExtraSlot] }
        if lifetimeOwned { return [] }
        return [.personalExtraSlot, .personalLifetimePro]
    }
}

// #87 local group creator slot policy. Unknown states fail closed.
enum PipoGroupCreatorCapacity {
    static func consumes(status: String) -> Bool {
        switch status {
        case "completed", "archived": false
        default: true
        }
    }
}
