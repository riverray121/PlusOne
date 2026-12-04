import Foundation
import DeviceActivity
import ManagedSettings

// Owns the unlock session lifecycle: gate checks, granting, and ending.
// Sessions are concurrent, one per unlocked item, each backed by its own
// DeviceActivity. Ending is also called from the monitor extension, so this
// lives in Shared.
struct SessionManager {
    static let shared = SessionManager()

    private let store = SharedStore.shared
    private let center = DeviceActivityCenter()

    private static let usageEvent = DeviceActivityEvent.Name(AppGroup.usageEventName)
    private static let warnEvent = DeviceActivityEvent.Name(AppGroup.sessionWarnEventName)

    private func activity(for id: String) -> DeviceActivityName {
        .init("\(AppGroup.activityName)-\(id)")
    }

    // DeviceActivity rejects schedules shorter than 15 minutes, so the wall
    // clock interval is a backstop; the real limit is the usage threshold.
    private static let minIntervalMinutes = 15

    enum GateResult: Equatable {
        case allowed
        case coolingDown(remaining: TimeInterval)
        case capReached(cap: Int)
        case sessionActive
    }

    // MARK: Gates

    // First rule whose selection contains the target; stored order breaks
    // ties so an older rule keeps governing an item that appears in two.
    func rule(containing target: UnlockTarget) -> SelfieRule? {
        store.selfieRules.first { $0.contains(target) }
    }

    func gateCheck(for target: UnlockTarget, now: Date = Date()) -> GateResult {
        let sessions = store.activeSessions.filter { $0.wallClockEnd > now }
        guard let rule = rule(containing: target) else {
            return sessions.contains { $0.target == target } ? .sessionActive : .allowed
        }
        // A session frees its whole rule, so one already running covers this
        // item and there is nothing to grant.
        if sessions.contains(where: { $0.ruleId == rule.id || $0.target == target }) {
            return .sessionActive
        }
        if rule.cooldownMinutes > 0, let lastEnd = store.sessionEnds[rule.id.uuidString] {
            let readyAt = lastEnd.addingTimeInterval(TimeInterval(rule.cooldownMinutes * 60))
            if readyAt > now { return .coolingDown(remaining: readyAt.timeIntervalSince(now)) }
        }
        if rule.dailyCap > 0, store.sessionsToday(ruleId: rule.id, now: now) >= rule.dailyCap {
            return .capReached(cap: rule.dailyCap)
        }
        return .allowed
    }

    // MARK: Grant

    // Unshields the target and arms DeviceActivity: a usage threshold at the
    // rule's duration, plus an interval end as the re-lock backstop.
    func startSession(for target: UnlockTarget, now: Date = Date()) throws {
        let rule = rule(containing: target)
        let minutes = rule?.durationMinutes ?? 5
        let intervalMinutes = max(Self.minIntervalMinutes, minutes + 1)
        let end = now.addingTimeInterval(TimeInterval(intervalMinutes * 60))
        let id = UUID().uuidString

        // A pass frees the whole rule that governs the tapped item (see
        // unlockedTargets), but the usage events watch only that item. Usage
        // events spanning several tokens, armed alongside the hourly limit
        // monitors, coincide with limit thresholds crediting usage that
        // belongs to none of their tokens, so the counted set stays minimal;
        // the interval end backstops items used without counting.
        var apps: Set<ApplicationToken> = []
        var domains: Set<WebDomainToken> = []
        var categories: Set<ActivityCategoryToken> = []
        switch target {
        case .application(let token): apps.insert(token)
        case .webDomain(let token): domains.insert(token)
        case .category(let token): categories.insert(token)
        }

        let schedule = DeviceActivitySchedule(
            intervalStart: Calendar.current.dateComponents([.year, .month, .day, .hour, .minute, .second], from: now),
            intervalEnd: Calendar.current.dateComponents([.year, .month, .day, .hour, .minute, .second], from: end),
            repeats: false
        )
        var events: [DeviceActivityEvent.Name: DeviceActivityEvent] = [
            Self.usageEvent: DeviceActivityEvent(
                applications: apps,
                categories: categories,
                webDomains: domains,
                threshold: DateComponents(minute: minutes)
            )
        ]
        let warn = rule?.warnMinutes ?? 1
        if warn > 0, minutes - warn >= 1 {
            events[Self.warnEvent] = DeviceActivityEvent(
                applications: apps,
                categories: categories,
                webDomains: domains,
                threshold: DateComponents(minute: minutes - warn)
            )
        }
        try center.startMonitoring(activity(for: id), during: schedule, events: events)
        DiagLog.logNow("session \(id.prefix(8)) started for \(target.displayNoun), \(minutes) min")

        var sessions = store.activeSessions
        sessions.append(UnlockSession(
            id: id,
            target: target,
            startedAt: now,
            usageMinutes: minutes,
            wallClockEnd: end,
            ruleId: rule?.id,
            warnMinutes: warn
        ))
        store.activeSessions = sessions
        store.pendingUnlock = nil
        if let rule {
            store.incrementSessionsToday(ruleId: rule.id, now: now)
        }
        refreshShields(now: now)
    }

    // MARK: End

    // Ends one session by id. Called by the monitor extension on threshold or
    // interval end.
    func endSession(id: String, now: Date = Date()) {
        var sessions = store.activeSessions
        guard let session = sessions.first(where: { $0.id == id }) else { return }
        DiagLog.logNow("session \(id.prefix(8)) ended")
        center.stopMonitoring([activity(for: id)])
        sessions.removeAll { $0.id == id }
        store.activeSessions = sessions
        markSessionEnd(session, now: now)
        refreshShields(now: now)
    }

    // Foreground backstop: re-lock any session whose wall clock window lapsed
    // while DeviceActivity failed to fire.
    func endExpiredSessions(now: Date = Date()) {
        for session in store.activeSessions where session.wallClockEnd <= now {
            endSession(id: session.id, now: now)
        }
    }

    // Protection toggled off: tear everything down.
    func endAllSessions(now: Date = Date()) {
        let sessions = store.activeSessions
        guard !sessions.isEmpty else { return }
        center.stopMonitoring(sessions.map { activity(for: $0.id) })
        store.activeSessions = []
        for session in sessions { markSessionEnd(session, now: now) }
        refreshShields(now: now)
    }

    // MARK: Reconciliation

    // Activity names the stored sessions should have armed.
    var expectedActivityNames: Set<String> {
        Set(store.activeSessions.map { activity(for: $0.id).rawValue })
    }

    // DeviceActivity monitors an activity until it is explicitly stopped, and
    // a session's activity name lives only in its `activeSessions` record. Any
    // path that drops the record without stopping the activity strands it:
    // still armed, still holding a usage threshold on the item, and no longer
    // nameable by the code that created it. Stranded activities also count
    // against the system's monitored-activity cap. Reconciling against what
    // the system reports is the only way to reach them.
    //
    // Only session activities are swept. Time-limit and break activities keep
    // stable rule-derived names managed by their own sync paths, and a
    // transient failed read of those stores must never take a live monitor
    // down mid-interval.
    func stopOrphanedActivities() {
        let expected = expectedActivityNames
        let prefix = "\(AppGroup.activityName)-"
        let orphans = center.activities.filter {
            $0.rawValue.hasPrefix(prefix) && !expected.contains($0.rawValue)
        }
        // stopMonitoring with an empty array stops every activity.
        guard !orphans.isEmpty else { return }
        center.stopMonitoring(orphans)
    }

    // Stamps the rule's cooldown clock.
    private func markSessionEnd(_ session: UnlockSession, now: Date) {
        guard let ruleId = session.ruleId else { return }
        var ends = store.sessionEnds
        ends[ruleId.uuidString] = now
        store.sessionEnds = ends
    }

    // Shields everything except items with a live session. Callers re-apply
    // after any edit that changes what should be shielded.
    func refreshShields(now: Date = Date()) {
        guard store.protectionEnabled else { return }
        let unlocked = store.activeSessions
            .filter { $0.wallClockEnd > now }
            .flatMap(unlockedTargets)
        ShieldController.shared.applyShields(excluding: unlocked)
    }

    // What a live session frees: every item in the rule that granted it,
    // falling back to the tapped item when no rule governs it.
    private func unlockedTargets(_ session: UnlockSession) -> [UnlockTarget] {
        guard let ruleId = session.ruleId,
              let rule = store.selfieRules.first(where: { $0.id == ruleId })
        else { return [session.target] }
        return rule.selection.applicationTokens.map(UnlockTarget.application)
            + rule.selection.webDomainTokens.map(UnlockTarget.webDomain)
            + rule.selection.categoryTokens.map(UnlockTarget.category)
    }
}
