import Foundation

struct PersonalSavingSchedule: Equatable {
    let firstDate: Date
    let lastDate: Date
    let count: Int
    let amount: Int

    init?(
        targetAmount: Int,
        startDate: Date,
        targetDate: Date,
        rhythm: SavingRhythm,
        preferredDay: Int?,
        calendar: Calendar = .current
    ) {
        let start = calendar.startOfDay(for: startDate)
        let end = calendar.startOfDay(for: targetDate)
        guard targetAmount > 0, start <= end else { return nil }

        let dates: (first: Date, last: Date, count: Int)
        switch rhythm {
        case .flexible:
            return nil
        case .monthly:
            let day = preferredDay ?? calendar.component(.day, from: start)
            guard let monthly = Self.monthlyDates(from: start, to: end, day: day, calendar: calendar) else {
                return nil
            }
            dates = monthly
        case .daily, .weekly, .biWeekly:
            let interval = rhythm == .daily ? 1 : (rhythm == .weekly ? 7 : 14)
            let startingWeekday = calendar.component(.weekday, from: start)
            let selectedWeekday = preferredDay ?? startingWeekday
            guard rhythm == .daily || (1...7).contains(selectedWeekday) else { return nil }
            let offset = rhythm == .daily ? 0 : (selectedWeekday - startingWeekday + 7) % 7
            guard
                let first = calendar.date(byAdding: .day, value: offset, to: start),
                first <= end,
                let days = calendar.dateComponents([.day], from: first, to: end).day,
                let last = calendar.date(byAdding: .day, value: (days / interval) * interval, to: first)
            else {
                return nil
            }
            dates = (first, last, days / interval + 1)
        }

        firstDate = dates.first
        lastDate = dates.last
        count = dates.count
        amount = targetAmount / count + (targetAmount.isMultiple(of: count) ? 0 : 1)
    }

    /// Canonical date used by Widget and future opt-in reminder planning.
    func nextDate(asOf now: Date, rhythm: SavingRhythm, startDate: Date,
                  preferredDay: Int?, calendar: Calendar = .current) -> Date? {
        let today = calendar.startOfDay(for: now)
        let first = calendar.startOfDay(for: firstDate)
        if first >= today { return first }

        let next: Date?
        switch rhythm {
        case .daily, .weekly, .biWeekly:
            let step = rhythm == .daily ? 1 : (rhythm == .weekly ? 7 : 14)
            let passedDays = calendar.dateComponents([.day], from: first, to: today).day ?? 0
            let periodsAhead = (passedDays + step - 1) / step
            next = calendar.date(byAdding: .day, value: periodsAhead * step, to: first)
        case .monthly:
            guard let firstMonth = calendar.dateInterval(of: .month, for: first)?.start,
                  let todayMonth = calendar.dateInterval(of: .month, for: today)?.start
            else { return nil }
            let elapsed = max(0, calendar.dateComponents([.month], from: firstMonth, to: todayMonth).month ?? 0)
            let preferred = preferredDay ?? calendar.component(.day, from: startDate)
            func candidate(inMonth offset: Int) -> Date? {
                guard let month = calendar.date(byAdding: .month, value: offset, to: firstMonth),
                      let days = calendar.range(of: .day, in: .month, for: month)
                else { return nil }
                return calendar.date(byAdding: .day, value: min(preferred, days.count) - 1, to: month)
            }
            let thisMonth = candidate(inMonth: elapsed)
            next = (thisMonth ?? first) >= today ? thisMonth : candidate(inMonth: elapsed + 1)
        case .flexible:
            return nil
        }
        guard let next, next <= lastDate else { return nil }
        return next
    }

    private static func monthlyDates(
        from start: Date,
        to end: Date,
        day: Int,
        calendar: Calendar
    ) -> (first: Date, last: Date, count: Int)? {
        guard
            (1...31).contains(day),
            var firstMonth = calendar.dateInterval(of: .month, for: start)?.start,
            var lastMonth = calendar.dateInterval(of: .month, for: end)?.start,
            var first = date(inMonth: firstMonth, day: day, calendar: calendar),
            var last = date(inMonth: lastMonth, day: day, calendar: calendar)
        else {
            return nil
        }

        if first < start {
            guard
                let month = calendar.date(byAdding: .month, value: 1, to: firstMonth),
                let date = date(inMonth: month, day: day, calendar: calendar)
            else {
                return nil
            }
            firstMonth = month
            first = date
        }
        if last > end {
            guard
                let month = calendar.date(byAdding: .month, value: -1, to: lastMonth),
                let date = date(inMonth: month, day: day, calendar: calendar)
            else {
                return nil
            }
            lastMonth = month
            last = date
        }

        guard
            first <= last,
            let months = calendar.dateComponents([.month], from: firstMonth, to: lastMonth).month
        else {
            return nil
        }
        return (first, last, months + 1)
    }

    private static func date(inMonth month: Date, day: Int, calendar: Calendar) -> Date? {
        guard let days = calendar.range(of: .day, in: .month, for: month) else { return nil }
        return calendar.date(byAdding: .day, value: min(day, days.count) - 1, to: month)
    }
}

// MARK: - Opt-in reminder planning foundation (no system notification side effects)
struct PipoReminderPlan: Equatable {
    let identifier: String
    let fireDate: Date

    /// No request for notification permission, no sensitive goal title or
    /// amount in the identifier. The caller must have explicit opt-in and
    /// the current authenticated account. Flexible plans are never pressured.
    static func next(ownerID: UUID, authenticatedOwnerID: UUID?, goalID: UUID,
                     active: Bool, optedIn: Bool, rhythm: SavingRhythm,
                     targetMinor: Int, startDate: Date, targetDate: Date,
                     preferredDay: Int?, hour: Int, minute: Int,
                     lastSavingDate: Date?, now: Date,
                     calendar: Calendar = .current) -> PipoReminderPlan? {
        guard optedIn, active, authenticatedOwnerID == ownerID,
              rhythm != .flexible, (0...23).contains(hour), (0...59).contains(minute),
              let schedule = PersonalSavingSchedule(targetAmount: targetMinor, startDate: startDate,
                  targetDate: targetDate, rhythm: rhythm, preferredDay: preferredDay, calendar: calendar)
        else { return nil }
        var searchDate = now
        // At most two iterations: current due day may be already recorded or
        // its selected local time may have passed. Never move a schedule
        // anchor because of an extra early contribution.
        for _ in 0..<2 {
            guard let due = schedule.nextDate(asOf: searchDate, rhythm: rhythm,
                  startDate: startDate, preferredDay: preferredDay, calendar: calendar)
            else { return nil }
            let alreadySaved = lastSavingDate.map { calendar.isDate($0, inSameDayAs: due) } ?? false
            if !alreadySaved, let fire = calendar.date(bySettingHour: hour, minute: minute,
                    second: 0, of: due, matchingPolicy: .nextTime,
                    repeatedTimePolicy: .first, direction: .forward),
               calendar.isDate(fire, inSameDayAs: due), fire > now {
                return .init(identifier: "pipo.reminder." + ownerID.uuidString.lowercased()
                    + "." + goalID.uuidString.lowercased(), fireDate: fire)
            }
            guard let nextDay = calendar.date(byAdding: .day, value: 1, to: due) else { return nil }
            searchDate = nextDay
        }
        return nil
    }
}

// MARK: - Notification reconciliation plan (no system permission or delivery)
struct PipoReminderReconciliation: Equatable {
    let cancel: [String]
    let schedule: [PipoReminderPlan]

    /// Only touch Pipo-owned reminder identifiers. A logout, account change,
    /// permission denial or opt-out must remove stale reminders, not silently
    /// retain the previous account's goals. Limit the candidate queue to 32
    /// earliest events; this is a product safety cap, not an OS limit claim.
    static func prepare(owner: UUID?, optedIn: Bool, permissionGranted: Bool,
                        desired: [PipoReminderPlan], existing: [PipoReminderPlan],
                        now: Date) -> Self {
        func parsedOwner(_ id: String) -> UUID? {
            let parts = id.split(separator: ".", omittingEmptySubsequences: false)
            guard parts.count == 4, parts[0] == "pipo", parts[1] == "reminder",
                  let owner = UUID(uuidString: String(parts[2])),
                  UUID(uuidString: String(parts[3])) != nil
            else { return nil }
            return owner
        }
        let managed = existing.filter { parsedOwner($0.identifier) != nil }
        let allowed: [PipoReminderPlan]
        if let owner, optedIn, permissionGranted {
            let candidates = desired.filter {
                parsedOwner($0.identifier) == owner && $0.fireDate > now
                    && $0.fireDate.timeIntervalSince1970.isFinite
            }.sorted {
                if $0.fireDate == $1.fireDate { return $0.identifier < $1.identifier }
                return $0.fireDate < $1.fireDate
            }
            var seen = Set<String>()
            allowed = Array(candidates.filter { seen.insert($0.identifier).inserted }.prefix(32))
        } else { allowed = [] }
        let wanted = Dictionary(uniqueKeysWithValues: allowed.map { ($0.identifier, $0) })
        let unchanged = Set(managed.compactMap { row -> String? in
            wanted[row.identifier] == row ? row.identifier : nil
        })
        let cancel = Set(managed.map(\.identifier)).subtracting(unchanged).sorted()
        let schedule = allowed.filter { !unchanged.contains($0.identifier) }
        return .init(cancel: cancel, schedule: schedule)
    }
}

// Device-only, explicitly opted-in settings. No auth UUID or goal metadata
// leaves the device. A malformed stored value fails closed to disabled.
struct PipoReminderPreference: Equatable {
    let enabled: Bool
    let hour: Int
    let minute: Int
    static let disabled = Self(enabled: false, hour: 9, minute: 0)
}

enum PipoReminderPreferenceStore {
    static func key(_ owner: UUID) -> String {
        "pipo.reminder.preference." + owner.uuidString.lowercased()
    }

    static func load(for owner: UUID, in defaults: UserDefaults = .standard) -> PipoReminderPreference {
        guard let record = defaults.dictionary(forKey: key(owner)),
              let enabled = record["enabled"] as? Bool,
              let hour = record["hour"] as? Int, let minute = record["minute"] as? Int,
              (0...23).contains(hour), (0...59).contains(minute)
        else { return .disabled }
        return .init(enabled: enabled, hour: hour, minute: minute)
    }

    static func save(_ value: PipoReminderPreference, for owner: UUID, in defaults: UserDefaults = .standard) {
        guard (0...23).contains(value.hour), (0...59).contains(value.minute) else { return }
        defaults.set(["enabled": value.enabled, "hour": value.hour, "minute": value.minute], forKey: key(owner))
    }

    static func delete(for owner: UUID, in defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: key(owner))
    }
}

struct PipoReminderRefreshInput: Equatable {
    let owner: UUID?
    let enabled: Bool
    let desired: [PipoReminderPlan]
    let active: Bool
    let revision: Int
}

enum PersonalPlanFormatting {
    static let dateStyle = Date.FormatStyle.dateTime
        .day().month(.wide).year()
        .locale(Locale(identifier: "en_GB"))

    static func rupiah(_ amount: Int) -> String {
        "Rp" + digits(amount)
    }

    static func digits(_ amount: Int) -> String {
        amount.formatted(.number.locale(Locale(identifier: "id_ID")))
    }

    static func parseRupiah(_ input: String) -> Int? {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        let number = text.hasPrefix("Rp")
            ? String(text.dropFirst(2)).trimmingCharacters(in: .whitespaces)
            : text
        let groups = number.split(separator: ".", omittingEmptySubsequences: false)
        guard
            let first = groups.first,
            groups.allSatisfy({ !$0.isEmpty && $0.utf8.allSatisfy { (48...57).contains($0) } }),
            groups.count == 1 || ((1...3).contains(first.count) && groups.dropFirst().allSatisfy { $0.count == 3 }),
            let amount = Int(groups.joined()),
            amount > 0,
            Double(exactly: amount) != nil
        else {
            return nil
        }
        return amount
    }

    static func rhythmLabel(_ rhythm: SavingRhythm, day: Int?, calendar: Calendar = .current) -> String {
        switch rhythm {
        case .monthly:
            day.map { "Monthly · on the \(ordinal($0))" } ?? "Monthly"
        case .weekly, .biWeekly:
            day.flatMap { (1...7).contains($0) ? calendar.weekdaySymbols[$0 - 1] : nil }
                .map { "\(rhythm.title) · \($0)" } ?? rhythm.title
        case .daily:
            rhythm.title
        case .flexible:
            "Flexible"
        }
    }

    static func ordinal(_ day: Int) -> String {
        let style = IntegerFormatStyle<Int>.number.locale(Locale(identifier: "en_GB"))
        let suffix = switch day {
        case 1, 21, 31: "st"
        case 2, 22: "nd"
        case 3, 23: "rd"
        default: "th"
        }
        return day.formatted(style) + suffix
    }
}

struct GoalBreakdownDraft: Identifiable, Sendable {
    let id: UUID
    var title: String
    var amount: String

    init(id: UUID = UUID(), title: String = "", amount: String = "") {
        self.id = id
        self.title = title
        self.amount = amount
    }

    var cleanTitle: String { title.trimmingCharacters(in: .whitespacesAndNewlines) }
    var rupiah: Int? { PersonalPlanFormatting.parseRupiah(amount) }
}

extension Collection where Element == GoalBreakdownDraft {
    var validBreakdownTotal: Int? {
        var total = 0
        for row in self {
            guard !row.cleanTitle.isEmpty, let amount = row.rupiah else { return nil }
            let (sum, overflow) = total.addingReportingOverflow(amount)
            guard !overflow, Double(exactly: sum) != nil else { return nil }
            total = sum
        }
        return total
    }
}

struct SavingDateEntry {
    var day: String
    var month: String
    var year: String

    init(_ date: Date, calendar: Calendar) {
        let parts = calendar.dateComponents([.day, .month, .year], from: date)
        day = String(format: "%02d", parts.day ?? 1)
        month = String(format: "%02d", parts.month ?? 1)
        year = String(parts.year ?? 1)
    }

    func date(in calendar: Calendar) -> Date? {
        guard let d = Int(day), let m = Int(month), let y = Int(year),
              (1...31).contains(d), (1...12).contains(m), (1...9999).contains(y) else { return nil }
        let parts = DateComponents(year: y, month: m, day: d)
        guard let date = calendar.date(from: parts),
              calendar.dateComponents([.year, .month, .day], from: date) == parts else { return nil }
        return date
    }
}
