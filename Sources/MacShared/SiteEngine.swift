import Foundation

// Pacing state for one site rule, advanced by use reports from the browser
// extensions. Pure: every call takes the current time, so tests drive it
// with a simulated clock.
struct SiteState: Codable, Equatable {
    // Use banked in the clock hour that `hourStart` begins.
    var hourStart: Date?
    var usedThisHour: TimeInterval = 0
    // Use since the last break, or since a gap long enough to count as one.
    var continuousUse: TimeInterval = 0
    // Use since the last break of either kind, for the short break.
    var sinceShortBreak: TimeInterval = 0
    var breakUntil: Date?
    // When the last use report arrived.
    var lastUse: Date?
    // Countdown in progress, and an open session once it completes.
    var countdownEnds: Date?
    var open = false
}

enum SiteStatus: Equatable {
    // Gated: the visitor must start a countdown.
    case closed
    case countingDown(remaining: TimeInterval)
    case open
    case onBreak(remaining: TimeInterval)
    case allowanceSpent(until: Date)

    var allowsUse: Bool { self == .open }
}

struct SiteEngine {
    // An open site with no use for this long closes; the next visit counts
    // down again.
    static let idleClose: TimeInterval = 10 * 60
    // Longest gap one use report may bank. Reports arrive every few seconds;
    // a longer gap is sleep, a pause or a closed browser, and banks nothing.
    static let maxReportGap: TimeInterval = 15

    let rule: SiteRule

    func status(_ state: SiteState, at now: Date) -> SiteStatus {
        let state = normalized(state, at: now)
        if rule.hourlyAllowanceSeconds > 0,
           state.usedThisHour >= TimeInterval(rule.hourlyAllowanceSeconds) {
            return .allowanceSpent(until: Self.nextHour(after: now))
        }
        if let until = state.breakUntil, until > now {
            return .onBreak(remaining: until.timeIntervalSince(now))
        }
        if state.open { return .open }
        if let ends = state.countdownEnds {
            return .countingDown(remaining: ends.timeIntervalSince(now))
        }
        return .closed
    }

    // Starts the opening countdown. No effect unless the site is closed.
    func startCountdown(_ state: SiteState, at now: Date) -> SiteState {
        var state = normalized(state, at: now)
        guard status(state, at: now) == .closed else { return state }
        state.countdownEnds = now.addingTimeInterval(TimeInterval(rule.countdownSeconds))
        // No countdown opens the site now. Opening counts as use, or an old
        // last use would read as idle time and close it again at once.
        if rule.countdownSeconds == 0 {
            state.open = true
            state.countdownEnds = nil
            state.lastUse = now
        }
        return state
    }

    // Opening needs no request of its own: an ended countdown opens the
    // site (see normalized). This only applies that, so a page cannot open
    // a site early.
    func finishCountdown(_ state: SiteState, at now: Date) -> SiteState {
        normalized(state, at: now)
    }

    // Banks use since the previous report while the site is open, and starts
    // a break or closes the site when a limit is reached.
    func recordUse(_ state: SiteState, at now: Date) -> SiteState {
        var state = normalized(state, at: now)
        guard status(state, at: now) == .open else { return state }
        let gap = state.lastUse.map { now.timeIntervalSince($0) }
            .flatMap { $0 >= 0 && $0 <= Self.maxReportGap ? $0 : nil } ?? 0
        state.lastUse = now
        state.usedThisHour += gap
        state.continuousUse += gap
        state.sinceShortBreak += gap
        if rule.useBeforeBreakSeconds > 0,
           state.continuousUse >= TimeInterval(rule.useBeforeBreakSeconds) {
            state.breakUntil = now.addingTimeInterval(TimeInterval(rule.breakSeconds))
            state.continuousUse = 0
            state.sinceShortBreak = 0
            state.open = false
        } else if rule.shortUseBeforeBreakSeconds > 0,
                  state.sinceShortBreak >= TimeInterval(rule.shortUseBeforeBreakSeconds) {
            state.breakUntil = now.addingTimeInterval(TimeInterval(rule.shortBreakSeconds))
            state.sinceShortBreak = 0
            state.open = false
        }
        if rule.hourlyAllowanceSeconds > 0,
           state.usedThisHour >= TimeInterval(rule.hourlyAllowanceSeconds) {
            // The rest of the hour is longer than any break, so the next
            // session starts with the full use allowance.
            state.open = false
            state.continuousUse = 0
            state.sinceShortBreak = 0
        }
        return state
    }

    // Applies the passage of time: a new clock hour clears the allowance, an
    // ended countdown or break opens the site, a gap at least as long as a
    // break counts as one, and an idle open site closes.
    func normalized(_ state: SiteState, at now: Date) -> SiteState {
        var state = state
        let hour = Self.hourStart(of: now)
        if state.hourStart != hour {
            state.hourStart = hour
            state.usedThisHour = 0
        }
        // An ended break opens the site on its own: the break already paced
        // the visitor, so no countdown follows it. Unused, it closes after
        // the idle time like any open site.
        if let until = state.breakUntil, until <= now {
            state.breakUntil = nil
            state.open = true
            state.lastUse = until
        }
        // An ended countdown opens the site on its own: a page that misses
        // the moment and polls late must find the site open, not closed.
        if let ends = state.countdownEnds, ends <= now {
            state.countdownEnds = nil
            state.open = true
            state.lastUse = ends
        }
        if let last = state.lastUse {
            let idle = now.timeIntervalSince(last)
            if idle >= TimeInterval(rule.breakSeconds) { state.continuousUse = 0 }
            if idle >= TimeInterval(rule.shortBreakSeconds) { state.sinceShortBreak = 0 }
            // Closing for idleness ends the session: the next visit counts
            // down again and starts with the full use allowance.
            if state.open, idle >= Self.idleClose {
                state.open = false
                state.continuousUse = 0
                state.sinceShortBreak = 0
            }
        }
        return state
    }

    static func hourStart(of date: Date) -> Date {
        Calendar.current.dateInterval(of: .hour, for: date)?.start ?? date
    }

    static func nextHour(after date: Date) -> Date {
        hourStart(of: date).addingTimeInterval(3600)
    }
}

// States saved before the short break existed decode with nothing counted
// toward it.
extension SiteState {
    private enum CodingKeys: String, CodingKey {
        case hourStart, usedThisHour, continuousUse, sinceShortBreak, breakUntil, lastUse, countdownEnds, open
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        hourStart = try c.decodeIfPresent(Date.self, forKey: .hourStart)
        usedThisHour = try c.decodeIfPresent(TimeInterval.self, forKey: .usedThisHour) ?? 0
        continuousUse = try c.decodeIfPresent(TimeInterval.self, forKey: .continuousUse) ?? 0
        sinceShortBreak = try c.decodeIfPresent(TimeInterval.self, forKey: .sinceShortBreak) ?? 0
        breakUntil = try c.decodeIfPresent(Date.self, forKey: .breakUntil)
        lastUse = try c.decodeIfPresent(Date.self, forKey: .lastUse)
        countdownEnds = try c.decodeIfPresent(Date.self, forKey: .countdownEnds)
        open = try c.decodeIfPresent(Bool.self, forKey: .open) ?? false
    }
}
