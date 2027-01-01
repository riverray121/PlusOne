import Foundation

// One gated website: its domains and how access to it is paced. Times are in
// seconds so the countdown can be short; the editor shows minutes where a
// setting is naturally in minutes.
struct SiteRule: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
    // Registrable domains; subdomains match too (m.youtube.com).
    var domains: [String]
    var countdownSeconds: Int
    // Continuous use that starts a break. 0 = no breaks.
    var useBeforeBreakSeconds: Int
    var breakSeconds: Int
    // Use allowed per clock hour. 0 = no allowance limit.
    var hourlyAllowanceSeconds: Int
    // A shorter break after this much use since the last break of either
    // kind. 0 = none.
    var shortUseBeforeBreakSeconds = 0
    var shortBreakSeconds = 0
    // Off: the site is never blocked, counted or covered; the rule and its
    // settings stay for when it is turned back on.
    var enabled = true

    // A trailing dot is the same host ("x.com." is x.com), as the filter
    // treats it.
    func matches(host: String) -> Bool {
        let host = host.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
        guard !Self.neverGated.contains(host) else { return false }
        return domains.contains { host == $0 || host.hasSuffix("." + $0) }
    }

    // Hosts no rule gates. Signing in to any Google account, on any site,
    // passes through accounts.youtube.com to set the YouTube session; gating
    // it breaks Google sign-in everywhere while YouTube is closed.
    static let neverGated: Set<String> = ["accounts.youtube.com"]

    // Domains typed into the rule editor, separated by commas, spaces or
    // lines. Accepts pasted addresses (https://www.x.com/home) and keeps
    // only their domain; drops "www." and anything that is not a domain
    // with at least one dot, so a stray word cannot gate a whole TLD.
    static func domains(from text: String) -> [String] {
        var seen = Set<String>()
        return text.split(whereSeparator: { $0 == "," || $0.isWhitespace }).compactMap { token -> String? in
            var domain = token.lowercased()
            if let scheme = domain.range(of: "://") { domain = String(domain[scheme.upperBound...]) }
            domain = String(domain.prefix { $0 != "/" && $0 != ":" && $0 != "?" && $0 != "#" })
            domain = domain.trimmingCharacters(in: CharacterSet(charactersIn: "."))
            if domain.hasPrefix("www.") { domain.removeFirst(4) }
            let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyz0123456789.-")
            guard domain.contains("."), !domain.contains(".."),
                  domain.unicodeScalars.allSatisfy(allowed.contains),
                  seen.insert(domain).inserted else { return nil }
            return domain
        }
    }

    static let defaults: [SiteRule] = [
        SiteRule(
            name: "X",
            domains: ["x.com", "twitter.com"],
            countdownSeconds: 30,
            useBeforeBreakSeconds: 3 * 60,
            breakSeconds: 3 * 60,
            hourlyAllowanceSeconds: 10 * 60
        ),
        SiteRule(
            name: "YouTube",
            domains: ["youtube.com", "youtu.be"],
            countdownSeconds: 30,
            useBeforeBreakSeconds: 20 * 60,
            breakSeconds: 60,
            hourlyAllowanceSeconds: 0
        ),
    ]
}

// Rules saved before the short break existed decode with it off.
extension SiteRule {
    private enum CodingKeys: String, CodingKey {
        case id, name, domains, countdownSeconds, useBeforeBreakSeconds, breakSeconds,
             hourlyAllowanceSeconds, shortUseBeforeBreakSeconds, shortBreakSeconds, enabled
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        domains = try c.decode([String].self, forKey: .domains)
        countdownSeconds = try c.decode(Int.self, forKey: .countdownSeconds)
        useBeforeBreakSeconds = try c.decode(Int.self, forKey: .useBeforeBreakSeconds)
        breakSeconds = try c.decode(Int.self, forKey: .breakSeconds)
        hourlyAllowanceSeconds = try c.decode(Int.self, forKey: .hourlyAllowanceSeconds)
        shortUseBeforeBreakSeconds = try c.decodeIfPresent(Int.self, forKey: .shortUseBeforeBreakSeconds) ?? 0
        shortBreakSeconds = try c.decodeIfPresent(Int.self, forKey: .shortBreakSeconds) ?? 0
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
    }
}
