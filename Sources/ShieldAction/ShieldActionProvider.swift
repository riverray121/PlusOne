import Foundation
import ManagedSettings

// Handles the shield's unlock button. Extensions cannot launch the app, so
// this records the request and posts a notification whose tap opens PlusOne.
// Hard-blocked and out-of-time items have no unlock: every tap just closes.
class ShieldActionProvider: ShieldActionDelegate {

    // A second tap on the same item within this window posts nothing: the
    // first request's notification is still on its way, and each post
    // removes and re-adds notifications, so rapid taps stack that work.
    private static let repeatWindow: TimeInterval = 10

    // The shield stays on screen, unresponsive, until the completion handler
    // runs. When the notification system stalls, the shield answers anyway
    // after this long rather than waiting on it.
    private static let responseDeadline: TimeInterval = 1

    private func requestUnlock(_ target: UnlockTarget, completionHandler: @escaping (ShieldActionResponse) -> Void) {
        let store = SharedStore.shared
        let now = Date()
        if store.pendingUnlock == target,
           let last = store.lastUnlockRequestAt,
           now.timeIntervalSince(last) < Self.repeatWindow {
            DiagLog.logNow("shield action: repeat unlock tap on \(target.displayNoun) ignored")
            completionHandler(.close)
            return
        }
        store.pendingUnlock = target
        store.lastUnlockRequestAt = now
        DiagLog.logNow("shield action: unlock requested for \(target.displayNoun)")
        let respond = Once { completionHandler(.close) }
        DispatchQueue.global().asyncAfter(deadline: .now() + Self.responseDeadline) {
            if respond.run() { DiagLog.logNow("shield action: notification system slow; closed the shield without waiting") }
        }
        Notifier.post(
            kind: AppGroup.unlockNotificationId,
            title: "Unlock with a selfie",
            body: "Tap to take a selfie with someone and unlock this \(target.displayNoun)."
        ) {
            DiagLog.logNow(String(format: "shield action: unlock notification posted after %.0f ms", Date().timeIntervalSince(now) * 1000))
            respond.run()
        }
    }

    override func handle(action: ShieldAction, for application: ApplicationToken, completionHandler: @escaping (ShieldActionResponse) -> Void) {
        let locked = SharedStore.shared.hardSelection.applicationTokens.contains(application)
            || TimeLimitManager.shared.exhaustedRule(containing: application) != nil
        DiagLog.logNow("shield action: \(action == .primaryButtonPressed ? "primary" : "secondary") tap on app, locked=\(locked)")
        switch action {
        case .primaryButtonPressed where !locked:
            requestUnlock(.application(application), completionHandler: completionHandler)
        default:
            completionHandler(.close)
        }
    }

    override func handle(action: ShieldAction, for webDomain: WebDomainToken, completionHandler: @escaping (ShieldActionResponse) -> Void) {
        let locked = SharedStore.shared.hardSelection.webDomainTokens.contains(webDomain)
            || TimeLimitManager.shared.exhaustedRule(containing: webDomain) != nil
        DiagLog.logNow("shield action: \(action == .primaryButtonPressed ? "primary" : "secondary") tap on website, locked=\(locked)")
        switch action {
        case .primaryButtonPressed where !locked:
            requestUnlock(.webDomain(webDomain), completionHandler: completionHandler)
        default:
            completionHandler(.close)
        }
    }

    override func handle(action: ShieldAction, for category: ActivityCategoryToken, completionHandler: @escaping (ShieldActionResponse) -> Void) {
        let locked = SharedStore.shared.hardSelection.categoryTokens.contains(category)
            || TimeLimitManager.shared.exhaustedRule(containing: category) != nil
        DiagLog.logNow("shield action: \(action == .primaryButtonPressed ? "primary" : "secondary") tap on category, locked=\(locked)")
        switch action {
        case .primaryButtonPressed where !locked:
            requestUnlock(.category(category), completionHandler: completionHandler)
        default:
            completionHandler(.close)
        }
    }
}

// Runs its action the first time `run` is called, from any thread.
private final class Once: @unchecked Sendable {
    private let lock = NSLock()
    private var action: (() -> Void)?
    init(_ action: @escaping () -> Void) { self.action = action }

    // True when this call ran the action.
    @discardableResult
    func run() -> Bool {
        lock.lock()
        let action = self.action
        self.action = nil
        lock.unlock()
        action?()
        return action != nil
    }
}
