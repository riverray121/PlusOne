import Foundation
import FamilyControls
import ManagedSettings

// Applies and clears shields on the one named store all processes share.
// Idempotent: callers re-apply freely; the store settles to the same state.
struct ShieldController {
    static let shared = ShieldController()

    private let store = ManagedSettingsStore(named: .init(AppGroup.managedSettingsStoreName))

    // Shields every selfie rule's selection, minus excluded (unlocked) items.
    // Category-shielded items are excluded via the policy's `except` sets.
    func applyShields(excluding excluded: [UnlockTarget] = []) {
        let plan = ShieldPlan.make(
            selfieRules: SharedStore.shared.selfieRules,
            hardSelection: SharedStore.shared.hardSelection,
            spentLimits: TimeLimitManager.shared.exhaustedRules,
            openBreaks: BreakManager.shared.activeRules,
            excluded: excluded
        )
        let apps = plan.apps
        let domains = plan.domains
        let categories = plan.categories
        let exceptApps = plan.exceptApps
        let exceptDomains = plan.exceptDomains

        store.shield.applications = apps.isEmpty ? nil : apps
        store.shield.webDomains = domains.isEmpty ? nil : domains
        store.shield.applicationCategories = categories.isEmpty
            ? nil
            : .specific(categories, except: exceptApps)
        store.shield.webDomainCategories = categories.isEmpty
            ? nil
            : .specific(categories, except: exceptDomains)
        DiagLog.logNow("shields applied: apps=\(apps.count) websites=\(domains.count) categories=\(categories.count) unlocked=\(excluded.count) openBreaks=\(BreakManager.shared.activeRules.map { $0.id.uuidString.prefix(8) }) spentLimits=\(TimeLimitManager.shared.exhaustedRules.count)")
        // The web filter serves ONLY the adult toggle. Any filter policy on
        // iOS implies adult filtering (there is no pure blocklist mode), so
        // custom hard blocks go through shields above, never through here.
        store.webContent.blockedByFilter = SharedStore.shared.adultFilterEnabled
            ? .auto([], except: [])
            : WebContentSettings.FilterPolicy.none
    }

    // The OS app-removal restriction, device-wide by design. Independent of
    // shields: clearShields leaves it alone. Releasing it clears the value to
    // nil so the store stops asserting a removal policy at all.
    func setDenyAppRemoval(_ deny: Bool) {
        store.application.denyAppRemoval = deny ? true : nil
    }

    // Removes all shields (protection toggled off).
    func clearShields() {
        store.shield.applications = nil
        store.shield.webDomains = nil
        store.shield.applicationCategories = nil
        store.shield.webDomainCategories = nil
        store.webContent.blockedByFilter = WebContentSettings.FilterPolicy.none
    }
}

// What should be shielded, computed from the rules alone so it can be
// checked without Screen Time. Shield order: selfie rules minus unlocked
// items, then hard blocks and spent limits that no session can lift, then
// open breaks, which lift everything in them.
struct ShieldPlan: Equatable {
    var apps: Set<ApplicationToken>
    var domains: Set<WebDomainToken>
    var categories: Set<ActivityCategoryToken>
    var exceptApps: Set<ApplicationToken>
    var exceptDomains: Set<WebDomainToken>

    static func make(
        selfieRules: [SelfieRule],
        hardSelection hard: FamilyActivitySelection,
        spentLimits: [TimeLimitRule],
        openBreaks: [BreakRule],
        excluded: [UnlockTarget]
    ) -> ShieldPlan {
        var apps: Set<ApplicationToken> = []
        var domains: Set<WebDomainToken> = []
        var categories: Set<ActivityCategoryToken> = []
        var exceptApps: Set<ApplicationToken> = []
        var exceptDomains: Set<WebDomainToken> = []
        for rule in selfieRules {
            apps.formUnion(rule.selection.applicationTokens)
            domains.formUnion(rule.selection.webDomainTokens)
            categories.formUnion(rule.selection.categoryTokens)
        }

        for target in excluded {
            switch target {
            case .application(let token):
                apps.remove(token)
                exceptApps.insert(token)
            case .webDomain(let token):
                domains.remove(token)
                exceptDomains.insert(token)
            case .category(let token):
                categories.remove(token)
            }
        }

        // Hard-blocked items join after session exclusions so a session can
        // never unshield them.
        apps.formUnion(hard.applicationTokens)
        domains.formUnion(hard.webDomainTokens)
        categories.formUnion(hard.categoryTokens)
        exceptApps.subtract(hard.applicationTokens)
        exceptDomains.subtract(hard.webDomainTokens)

        // Spent time-limit rules shield the same way until their period
        // resets: no session can unshield them either.
        for rule in spentLimits {
            apps.formUnion(rule.selection.applicationTokens)
            domains.formUnion(rule.selection.webDomainTokens)
            categories.formUnion(rule.selection.categoryTokens)
            exceptApps.subtract(rule.selection.applicationTokens)
            exceptDomains.subtract(rule.selection.webDomainTokens)
        }

        // An open scheduled break subtracts last: it opens its items
        // regardless of any other block, hard blocks and spent limits
        // included.
        for rule in openBreaks {
            let breakDomains = rule.selection.webDomainTokens
                .union(companionDomains(of: rule.selection.applicationTokens, in: selfieRules))
            apps.subtract(rule.selection.applicationTokens)
            domains.subtract(breakDomains)
            categories.subtract(rule.selection.categoryTokens)
            exceptApps.formUnion(rule.selection.applicationTokens)
            exceptDomains.formUnion(breakDomains)
        }

        return ShieldPlan(apps: apps, domains: domains, categories: categories, exceptApps: exceptApps, exceptDomains: exceptDomains)
    }

    // Web domains that share a selfie rule with any of `apps`. iOS shields
    // an app whose own domain is shielded (the X app under x.com) with the
    // system "Restricted" screen, so opening the app alone leaves it
    // blocked. Tokens are opaque and cannot be matched to apps directly; a
    // shared rule is the link the user drew between them.
    private static func companionDomains(of apps: Set<ApplicationToken>, in selfieRules: [SelfieRule]) -> Set<WebDomainToken> {
        guard !apps.isEmpty else { return [] }
        return Set(
            selfieRules
                .filter { !$0.selection.applicationTokens.isDisjoint(with: apps) }
                .flatMap(\.selection.webDomainTokens)
        )
    }
}
