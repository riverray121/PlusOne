import Foundation
import DeviceActivity
import FamilyControls

// Arms DeviceActivity monitoring for scheduled breaks and tracks which are
// currently open. The monitor extension flips break state from outside the
// app: interval start opens a break, the usage threshold or interval end
// closes it.
struct BreakManager {
    static let shared = BreakManager()

    private let store = SharedStore.shared
    // stopMonitoring with an empty array stops every activity, so call sites
    // check their list for emptiness first.
    private let center = DeviceActivityCenter()


    private static let activityPrefix = "break-"

    static func ruleId(from activity: DeviceActivityName) -> UUID? {
        guard activity.rawValue.hasPrefix(activityPrefix) else { return nil }
        return UUID(uuidString: String(activity.rawValue.dropFirst(activityPrefix.count)))
    }

    private func activity(for rule: BreakRule) -> DeviceActivityName {
        .init(Self.activityPrefix + rule.id.uuidString)
    }

    // MARK: Arming

    // Rearms monitoring to match the stored rules. Diffs against the last
    // armed state and restarts only rules whose definition changed: a restart
    // mid-window drops the window until the schedule next fires. A rule the
    // system is not actually monitoring is armed even when its definition
    // matches: the armed snapshot lives in the App Group and survives a
    // backup restore onto a new device, while DeviceActivity schedules do not.
    func syncMonitoring(now: Date = Date()) {
        let rules = store.breakRules
        let armed = store.armedBreaks?.rules ?? []
        let eventsCurrent = store.armedBreaks?.eventsVersion == Self.eventsVersion
        let armedById = Dictionary(uniqueKeysWithValues: armed.map { ($0.id, $0) })
        let monitored = Set(center.activities)

        let currentIds = Set(rules.map(\.id))
        let removed = armed.filter { !currentIds.contains($0.id) }
        if !removed.isEmpty {
            center.stopMonitoring(removed.map { activity(for: $0) })
            for rule in removed {
                clearActive(rule.id)
                forgetWindow(rule.id)
            }
        }

        for rule in rules {
            let unchanged = armedById[rule.id] == rule
            if unchanged, eventsCurrent, monitored.contains(activity(for: rule)) { continue }
            center.stopMonitoring([activity(for: rule)])
            // A missing schedule never opened its current window, so the
            // foreground backstop is left free to open it.
            if !unchanged {
                clearActive(rule.id)
                suppressCurrentWindow(rule, now: now)
            }
            try? center.startMonitoring(
                activity(for: rule),
                during: schedule(for: rule),
                events: events(for: rule)
            )
        }

        store.armedBreaks = ArmedBreaks(rules: rules, eventsVersion: Self.eventsVersion)
    }

    // Protection toggled off: stop the schedules and forget open windows.
    func stopAll() {
        let rules = store.breakRules
        if !rules.isEmpty {
            center.stopMonitoring(rules.map { activity(for: $0) })
        }
        store.activeBreaks = [:]
        store.openedBreakWindows = [:]
        store.armedBreaks = nil
    }

    private func schedule(for rule: BreakRule) -> DeviceActivitySchedule {
        let end = (rule.startMinuteOfDay + rule.windowMinutes) % (24 * 60)
        return DeviceActivitySchedule(
            intervalStart: DateComponents(hour: rule.startHour, minute: rule.startMinute),
            intervalEnd: DateComponents(hour: end / 60, minute: end % 60),
            repeats: true
        )
    }

    // A break is enforced from progress events, not one budget event: iOS
    // folds other devices' synced use into the same count (see BreakUsage),
    // so the budget is reached when the counted events say so. Events run
    // to `coverage` times the budget so counting continues after a burst
    // of synced use has consumed the first ones, at most `maxTicks` events.
    static let tickPrefix = "breakTick-"
    private static let maxTicks = 60
    private static let coverage = 3
    // Bumped whenever the events change, so armed breaks are re-armed.
    static let eventsVersion = 2

    private func events(for rule: BreakRule) -> [DeviceActivityEvent.Name: DeviceActivityEvent] {
        let step = Self.tickStep(forBudget: rule.minutes)
        var events: [DeviceActivityEvent.Name: DeviceActivityEvent] = [:]
        for minutes in stride(from: step, through: rule.minutes * Self.coverage, by: step) {
            events[.init("\(Self.tickPrefix)\(minutes)")] = usageEvent(rule, minutes: minutes)
        }
        return events
    }

    static func tickStep(forBudget minutes: Int) -> Int {
        max(1, Int((Double(minutes * coverage) / Double(maxTicks)).rounded(.up)))
    }

    static func isTick(_ event: DeviceActivityEvent.Name) -> Bool {
        event.rawValue.hasPrefix(tickPrefix)
    }

    // Records one progress event and returns whether the break's budget is
    // now spent by counted use.
    func recordProgress(_ id: UUID, now: Date = Date()) -> Bool {
        guard let rule = rule(withId: id) else { return false }
        let usage = StoreLock.run {
            var all = store.breakUsage
            var usage = all[id.uuidString] ?? BreakUsage()
            usage.record(step: Self.tickStep(forBudget: rule.minutes), at: now)
            all[id.uuidString] = usage
            store.breakUsage = all
            return usage
        }
        let locked = LockProbe.isLocked.map { $0 ? "locked" : "unlocked" } ?? "lock unknown"
        DiagLog.logNow("break \(id.uuidString.prefix(8)) use: counted \(usage.countedMinutes)/\(rule.minutes) min, ignored synced \(usage.ignoredMinutes) min, phone \(locked)")
        return usage.countedMinutes >= rule.minutes
    }

    // Every event counts only usage after monitoring starts. The default
    // event also counts earlier usage in the same window, so a break armed
    // or re-armed mid-window would open with part of its minutes spent.
    private func usageEvent(_ rule: BreakRule, minutes: Int) -> DeviceActivityEvent {
        let threshold = DateComponents(minute: minutes)
        if #available(iOS 17.4, *) {
            return DeviceActivityEvent(
                applications: rule.selection.applicationTokens,
                categories: rule.selection.categoryTokens,
                webDomains: rule.selection.webDomainTokens,
                threshold: threshold,
                includesPastActivity: false
            )
        }
        return DeviceActivityEvent(
            applications: rule.selection.applicationTokens,
            categories: rule.selection.categoryTokens,
            webDomains: rule.selection.webDomainTokens,
            threshold: threshold
        )
    }

    // MARK: Window state

    func rule(withId id: UUID) -> BreakRule? {
        store.breakRules.first { $0.id == id }
    }

    // Start of the rule's window containing `now`, nil when outside it. A
    // window that runs past midnight starts on the previous day, so both days
    // are tried.
    private func windowStart(for rule: BreakRule, now: Date) -> Date? {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: now)
        for dayOffset in [0, -1] {
            guard
                let day = calendar.date(byAdding: .day, value: dayOffset, to: today),
                let start = calendar.date(byAdding: .minute, value: rule.startMinuteOfDay, to: day)
            else { continue }
            let end = start.addingTimeInterval(TimeInterval(rule.windowMinutes * 60))
            if start <= now, now < end { return start }
        }
        return nil
    }

    // The window end is wall-clock, not `now` plus the length: a callback that
    // arrives late must not push the end past the scheduled window.
    func markActive(_ id: UUID, now: Date = Date()) {
        StoreLock.run {
            guard let rule = rule(withId: id) else { return }
            let start = windowStart(for: rule, now: now)
            var active = store.activeBreaks
            active[id.uuidString] = (start ?? now)
                .addingTimeInterval(TimeInterval(rule.windowMinutes * 60))
            store.activeBreaks = active
            var opened = store.openedBreakWindows
            opened[id.uuidString] = start ?? now
            store.openedBreakWindows = opened
            var usage = store.breakUsage
            usage.removeValue(forKey: id.uuidString)
            store.breakUsage = usage
        }
    }

    func clearActive(_ id: UUID) {
        StoreLock.run {
            var active = store.activeBreaks
            guard active.removeValue(forKey: id.uuidString) != nil else { return }
            store.activeBreaks = active
        }
    }

    // Foreground backstop for a window end the monitor extension missed.
    func clearLapsedActive(now: Date = Date()) {
        StoreLock.run {
            let active = store.activeBreaks
            let live = active.filter { $0.value > now }
            if live.count != active.count {
                store.activeBreaks = live
            }
        }
    }

    // Foreground backstop for a window start the monitor extension missed: the
    // extension can be killed for memory exactly when a window opens, which
    // would otherwise cost the whole day's break with no way to recover. The
    // opened-window record keeps a window that already spent its minutes from
    // reopening here.
    func openDueActive(now: Date = Date()) {
        for rule in store.breakRules {
            guard store.activeBreaks[rule.id.uuidString] == nil else { continue }
            guard let start = windowStart(for: rule, now: now) else { continue }
            guard store.openedBreakWindows[rule.id.uuidString] != start else { continue }
            markActive(rule.id, now: now)
        }
    }

    // A re-armed rule drops the window it is in until the schedule next fires,
    // so that window counts as opened and the backstop leaves it alone.
    private func suppressCurrentWindow(_ rule: BreakRule, now: Date) {
        var opened = store.openedBreakWindows
        if let start = windowStart(for: rule, now: now) {
            opened[rule.id.uuidString] = start
        } else {
            opened.removeValue(forKey: rule.id.uuidString)
        }
        store.openedBreakWindows = opened
    }

    private func forgetWindow(_ id: UUID) {
        var opened = store.openedBreakWindows
        guard opened.removeValue(forKey: id.uuidString) != nil else { return }
        store.openedBreakWindows = opened
    }

    // MARK: Shield inputs

    // Lapsed entries are filtered here as well, so a missed end callback
    // cannot hold a shield open past the next refresh.
    var activeRules: [BreakRule] {
        activeRules(now: Date())
    }

    func activeRules(now: Date) -> [BreakRule] {
        let ids = Set(
            store.activeBreaks
                .filter { $0.value > now }
                .keys
                .compactMap { UUID(uuidString: $0) }
        )
        guard !ids.isEmpty else { return [] }
        return store.breakRules.filter { ids.contains($0.id) }
    }
}

// Snapshot of what monitoring was last armed with; syncMonitoring diffs
// against it so unchanged rules keep their schedules.
struct ArmedBreaks: Codable, Equatable {
    var rules: [BreakRule]
    // nil for snapshots saved before events were versioned.
    var eventsVersion: Int?
}
