import DeviceActivity

// Ends unlock sessions and enforces time-limit rules from outside the app.
// For sessions, the usage threshold is the real limit and interval end is the
// backstop. For time limits, the threshold marks the rule spent and the next
// period start clears it.
class SessionMonitor: DeviceActivityMonitor {

    // Activity names are "<base>-<sessionId>"; sessions end independently.
    private func sessionId(from activity: DeviceActivityName) -> String? {
        let prefix = "\(AppGroup.activityName)-"
        guard activity.rawValue.hasPrefix(prefix) else { return nil }
        return String(activity.rawValue.dropFirst(prefix.count))
    }

    override func intervalDidStart(for activity: DeviceActivityName) {
        super.intervalDidStart(for: activity)
        SharedStore.shared.appendMonitorLog("intervalDidStart \(activity.rawValue)")
        if let ruleId = TimeLimitManager.ruleId(from: activity) {
            TimeLimitManager.shared.clearExhausted(ruleId)
            SessionManager.shared.refreshShields()
            return
        }
        if let ruleId = BreakManager.ruleId(from: activity) {
            BreakManager.shared.markActive(ruleId)
            SessionManager.shared.refreshShields()
            if let rule = BreakManager.shared.rule(withId: ruleId) {
                Notifier.post(
                    kind: AppGroup.breakStartNotificationId,
                    title: "Break time",
                    body: "\(pluralItems(rule.itemCount)) unlocked for \(durationLabel(rule.minutes)) of use, no selfie needed."
                )
            }
        }
    }

    override func eventDidReachThreshold(_ event: DeviceActivityEvent.Name, activity: DeviceActivityName) {
        super.eventDidReachThreshold(event, activity: activity)
        SharedStore.shared.appendMonitorLog(
            "threshold \(event.rawValue) \(activity.rawValue)"
        )
        if let ruleId = TimeLimitManager.ruleId(from: activity) {
            switch event {
            case TimeLimitManager.limitEvent:
                TimeLimitManager.shared.markExhausted(ruleId)
                SessionManager.shared.refreshShields()
            case TimeLimitManager.warnEvent:
                if let rule = TimeLimitManager.shared.rule(withId: ruleId) {
                    Notifier.post(
                        kind: AppGroup.limitWarningNotificationId,
                        title: "Time limit almost up",
                        body: "You have \(durationLabel(rule.warnMinutes)) left of \(durationLabel(rule.minutes)) per \(rule.period.label)."
                    )
                }
            default:
                break
            }
            return
        }
        if let ruleId = BreakManager.ruleId(from: activity) {
            if BreakManager.isTick(event) {
                BreakManager.shared.recordTick(ruleId)
            } else if event == BreakManager.spentEvent {
                if BreakManager.shared.spendIsGenuine(ruleId) {
                    BreakManager.shared.clearActive(ruleId)
                    SessionManager.shared.refreshShields()
                } else {
                    DiagLog.logNow("monitor: ignored spurious breakSpent for \(ruleId.uuidString.prefix(8))")
                }
            }
            return
        }
        guard let id = sessionId(from: activity) else { return }
        switch event.rawValue {
        case AppGroup.sessionWarnEventName:
            let warn = SharedStore.shared.activeSessions.first { $0.id == id }?.warnMinutes ?? 1
            Notifier.post(
                kind: AppGroup.sessionWarningNotificationId,
                title: "Session ending soon",
                body: "You have \(durationLabel(warn)) left on this unlock."
            )
        case AppGroup.usageEventName:
            SessionManager.shared.endSession(id: id)
        default:
            break
        }
    }

    override func intervalDidEnd(for activity: DeviceActivityName) {
        super.intervalDidEnd(for: activity)
        SharedStore.shared.appendMonitorLog("intervalDidEnd \(activity.rawValue)")
        if let ruleId = TimeLimitManager.ruleId(from: activity) {
            TimeLimitManager.shared.clearExhausted(ruleId)
            SessionManager.shared.refreshShields()
            return
        }
        if let ruleId = BreakManager.ruleId(from: activity) {
            BreakManager.shared.clearActive(ruleId)
            SessionManager.shared.refreshShields()
            return
        }
        guard let id = sessionId(from: activity) else { return }
        SessionManager.shared.endSession(id: id)
    }
}
