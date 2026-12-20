import Foundation

// What the network filter enforces: every gated site's domains and whether
// it is open right now. The app owns timing and pushes a fresh policy over
// XPC whenever a status changes; the filter only matches hosts against it.
struct FilterPolicy: Codable, Equatable {
    struct Site: Codable, Equatable {
        var id: String
        var name: String
        var domains: [String]
        var open: Bool
    }

    var sites: [Site]

    // Enforced before the app has ever pushed a policy, and whenever the
    // stored one cannot be read: the defaults, all closed.
    static let fallback = FilterPolicy(sites: SiteRule.defaults.map {
        Site(id: $0.id.uuidString, name: $0.name, domains: $0.domains, open: false)
    })

    // The app pushes at least every few seconds while it runs. A policy
    // older than this means the app quit, crashed or lost its link, and
    // every site closes until it pushes again.
    static let staleAfter: TimeInterval = 30

    // What the filter enforces given when the app last pushed this policy
    // (nil when it has not pushed since the filter started).
    func enforced(pushedAt: Date?, now: Date) -> FilterPolicy {
        guard let pushedAt, now.timeIntervalSince(pushedAt) <= Self.staleAfter else {
            return FilterPolicy(sites: sites.map { site in
                var site = site
                site.open = false
                return site
            })
        }
        return self
    }

    func site(for host: String) -> Site? {
        let host = host.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
        guard !SiteRule.neverGated.contains(host) else { return nil }
        return sites.first { site in site.domains.contains { host == $0 || host.hasSuffix("." + $0) } }
    }
}

// XPC between the app and the filter. The filter listens on its Mach
// service; the app connects, pushes policies, and is told when a flow to a
// closed site is dropped so it can start that site's countdown.
@objc protocol FilterControl {
    func update(policy: Data, reply: @escaping (Bool) -> Void)
}

@objc protocol FilterEvents {
    func blocked(siteId: String)
}

enum FilterIPC {
    // Carries the build number: macOS keeps a replaced filter's service
    // name registered until restart, so each build needs a name of its own.
    // The app and the filter share CFBundleVersion.
    static let machService = "76DJ96729W.com.riverray.plusone.mac.filter."
        + (Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "0")
}
