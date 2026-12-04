import ManagedSettings
import ManagedSettingsUI
import UIKit

// Renders the block screen shown over shielded apps and websites. Hard-blocked
// items and spent time limits get variants with no unlock path.
class ShieldConfigurationProvider: ShieldConfigurationDataSource {

    // The shield draws template symbols in black; the background is dark.
    private static func icon(_ name: String) -> UIImage? {
        UIImage(systemName: name)?.withTintColor(.white, renderingMode: .alwaysOriginal)
    }

    private func unlockable(minutes: Int) -> ShieldConfiguration {
        ShieldConfiguration(
            backgroundBlurStyle: .systemUltraThinMaterialDark,
            backgroundColor: UIColor.black.withAlphaComponent(0.4),
            icon: Self.icon("person.2.fill"),
            title: .init(text: "Blocked by PlusOne", color: .white),
            subtitle: .init(
                text: "Take a selfie with someone to unlock \(durationLabel(minutes)).",
                color: UIColor.white.withAlphaComponent(0.8)
            ),
            // iOS 27 sizes the button to its label and wraps longer text
            // onto left-aligned lines, so the label stays one short word.
            primaryButtonLabel: .init(text: "Unlock", color: .black),
            primaryButtonBackgroundColor: .white,
            secondaryButtonLabel: nil
        )
    }

    private func noUnlock(icon: String, title: String, subtitle: String) -> ShieldConfiguration {
        ShieldConfiguration(
            backgroundBlurStyle: .systemUltraThinMaterialDark,
            backgroundColor: UIColor.black.withAlphaComponent(0.5),
            icon: Self.icon(icon),
            title: .init(text: title, color: .white),
            subtitle: .init(text: subtitle, color: UIColor.white.withAlphaComponent(0.8)),
            primaryButtonLabel: .init(text: "Close", color: .white),
            primaryButtonBackgroundColor: UIColor.white.withAlphaComponent(0.2),
            secondaryButtonLabel: nil
        )
    }

    private func hardBlocked() -> ShieldConfiguration {
        noUnlock(
            icon: "nosign",
            title: "Hard blocked",
            subtitle: "You put this here for a reason. There is no unlock."
        )
    }

    private func outOfTime(_ rule: TimeLimitRule) -> ShieldConfiguration {
        noUnlock(
            icon: "hourglass",
            title: "Out of time",
            subtitle: "You've used your \(durationLabel(rule.minutes)) this \(rule.period.label). Back \(resetText(for: rule))."
        )
    }

    private func resetText(for rule: TimeLimitRule) -> String {
        switch rule.period {
        case .day:
            return "at midnight"
        case .hour:
            let formatter = DateFormatter()
            formatter.timeStyle = .short
            return "at \(formatter.string(from: rule.nextReset()))"
        }
    }

    // nil means the item has an unlock path.
    private func lockedConfiguration(_ token: ApplicationToken?) -> ShieldConfiguration? {
        guard let token else { return nil }
        if SharedStore.shared.hardSelection.applicationTokens.contains(token) { return hardBlocked() }
        if let rule = TimeLimitManager.shared.exhaustedRule(containing: token) { return outOfTime(rule) }
        return nil
    }

    private func lockedConfiguration(_ token: WebDomainToken?) -> ShieldConfiguration? {
        guard let token else { return nil }
        if SharedStore.shared.hardSelection.webDomainTokens.contains(token) { return hardBlocked() }
        if let rule = TimeLimitManager.shared.exhaustedRule(containing: token) { return outOfTime(rule) }
        return nil
    }

    private func lockedConfiguration(_ token: ActivityCategoryToken?) -> ShieldConfiguration? {
        guard let token else { return nil }
        if SharedStore.shared.hardSelection.categoryTokens.contains(token) { return hardBlocked() }
        if let rule = TimeLimitManager.shared.exhaustedRule(containing: token) { return outOfTime(rule) }
        return nil
    }

    // Duration shown on the shield comes from the rule governing the token.
    private func unlockMinutes(_ token: ApplicationToken?) -> Int {
        token.flatMap { t in SharedStore.shared.selfieRules.first { $0.contains(t) } }?.durationMinutes ?? 5
    }

    private func unlockMinutes(_ token: WebDomainToken?) -> Int {
        token.flatMap { t in SharedStore.shared.selfieRules.first { $0.contains(t) } }?.durationMinutes ?? 5
    }

    override func configuration(shielding application: Application) -> ShieldConfiguration {
        let locked = lockedConfiguration(application.token)
        DiagLog.logNow("shield shown: app \(application.bundleIdentifier ?? "unknown"), locked=\(locked != nil)")
        return locked ?? unlockable(minutes: unlockMinutes(application.token))
    }

    override func configuration(shielding application: Application, in category: ActivityCategory) -> ShieldConfiguration {
        let locked = lockedConfiguration(application.token) ?? lockedConfiguration(category.token)
        DiagLog.logNow("shield shown: app \(application.bundleIdentifier ?? "unknown") by category, locked=\(locked != nil)")
        return locked ?? unlockable(minutes: unlockMinutes(application.token))
    }

    override func configuration(shielding webDomain: WebDomain) -> ShieldConfiguration {
        let locked = lockedConfiguration(webDomain.token)
        DiagLog.logNow("shield shown: website \(webDomain.domain ?? "unknown"), locked=\(locked != nil)")
        return locked ?? unlockable(minutes: unlockMinutes(webDomain.token))
    }

    override func configuration(shielding webDomain: WebDomain, in category: ActivityCategory) -> ShieldConfiguration {
        let locked = lockedConfiguration(webDomain.token) ?? lockedConfiguration(category.token)
        DiagLog.logNow("shield shown: website \(webDomain.domain ?? "unknown") by category, locked=\(locked != nil)")
        return locked ?? unlockable(minutes: unlockMinutes(webDomain.token))
    }
}
