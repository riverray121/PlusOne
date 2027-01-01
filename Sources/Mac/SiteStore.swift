import Foundation
import SafariServices
import SwiftUI

// Rules and per-site pacing state for the Mac, persisted in the app's
// defaults. Everything runs on the main actor: the local server hops here
// for every request, so state changes are serialized.
@MainActor
final class SiteStore: ObservableObject {
    static let shared = SiteStore()

    @Published var rules: [SiteRule] {
        didSet { save(rules, forKey: Self.rulesKey) }
    }
    @Published private(set) var states: [UUID: SiteState] {
        didSet { save(states, forKey: Self.statesKey) }
    }
    // Ticks once a second so status text counts down in the menu.
    @Published private(set) var now = Date()
    // Whether the Safari extension is on. Safari turns it off whenever the
    // app is replaced, and turning it off is the easiest way around the
    // rules, so the menu shows it. nil until first checked.
    @Published private(set) var safariExtensionEnabled: Bool?
    static let safariExtensionId = "com.riverray.PlusOneMac.SafariExtension"

    private static let rulesKey = "siteRules"
    private static let statesKey = "siteStates"
    private let defaults = UserDefaults.standard
    private var clock: Timer?

    private init() {
        let decoder = JSONDecoder()
        let saved = defaults.data(forKey: Self.rulesKey).flatMap { try? decoder.decode([SiteRule].self, from: $0) }
        rules = saved ?? SiteRule.defaults
        states = defaults.data(forKey: Self.statesKey).flatMap { try? decoder.decode([UUID: SiteState].self, from: $0) }
            ?? [:]
        // Property observers do not run during init, so first-run rules are
        // saved here; otherwise each launch would mint new rule ids and lose
        // the pacing state keyed by them.
        if saved == nil { save(rules, forKey: Self.rulesKey) }
        let ids = Set(rules.map(\.id))
        states = states.filter { ids.contains($0.key) }
        save(states, forKey: Self.statesKey)
        var ticks = 0
        clock = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.now = Date()
                if ticks % 10 == 0 { self?.checkSafariExtension() }
                ticks += 1
            }
        }
    }

    func checkSafariExtension() {
        SFSafariExtensionManager.getStateOfSafariExtension(withIdentifier: Self.safariExtensionId) { state, _ in
            Task { @MainActor in
                // Safari sometimes answers without a state; keep the last one.
                guard let enabled = state?.isEnabled else { return }
                if enabled != self.safariExtensionEnabled {
                    DiagLogMac.log("safari extension enabled=\(String(describing: enabled))")
                    self.safariExtensionEnabled = enabled
                }
            }
        }
    }

    private func save<T: Encodable>(_ value: T, forKey key: String) {
        defaults.set(try? JSONEncoder().encode(value), forKey: key)
    }

    func status(of rule: SiteRule, at now: Date = Date()) -> SiteStatus {
        guard rule.enabled else { return .open }
        return SiteEngine(rule: rule).status(states[rule.id] ?? SiteState(), at: now)
    }

    func usedThisHour(_ rule: SiteRule, at now: Date = Date()) -> TimeInterval {
        SiteEngine(rule: rule).normalized(states[rule.id] ?? SiteState(), at: now).usedThisHour
    }

    // MARK: Extension requests

    func recordUse(siteId: UUID, at now: Date = Date()) {
        update(siteId) { $0.recordUse($1, at: now) }
    }

    func startCountdown(siteId: UUID, at now: Date = Date()) {
        update(siteId) { $0.startCountdown($1, at: now) }
    }

    func finishCountdown(siteId: UUID, at now: Date = Date()) {
        update(siteId) { $0.finishCountdown($1, at: now) }
    }

    private func update(_ id: UUID, _ change: (SiteEngine, SiteState) -> SiteState) {
        guard let rule = rules.first(where: { $0.id == id }) else { return }
        let before = states[id] ?? SiteState()
        let after = change(SiteEngine(rule: rule), before)
        if after != before { states[id] = after }
    }

    // Drops pacing state of rules that no longer exist.
    func pruneStates() {
        let ids = Set(rules.map(\.id))
        states = states.filter { ids.contains($0.key) }
    }

    // The reply every extension request gets: each rule with its status.
    func snapshot(at now: Date = Date()) -> [String: Any] {
        let sites: [[String: Any]] = rules.map { rule in
            var status: [String: Any]
            switch self.status(of: rule, at: now) {
            case .closed: status = ["kind": "closed"]
            case .open: status = ["kind": "open"]
            case .countingDown(let remaining): status = ["kind": "countingDown", "remaining": remaining]
            case .onBreak(let remaining): status = ["kind": "onBreak", "remaining": remaining]
            case .allowanceSpent(let until): status = ["kind": "allowanceSpent", "remaining": until.timeIntervalSince(now)]
            }
            return ["id": rule.id.uuidString, "name": rule.name, "domains": rule.domains, "status": status]
        }
        return ["sites": sites]
    }
}
