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

    func matches(host: String) -> Bool {
        let host = host.lowercased()
        return domains.contains { host == $0 || host.hasSuffix("." + $0) }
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
             hourlyAllowanceSeconds, shortUseBeforeBreakSeconds, shortBreakSeconds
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
    }
}
