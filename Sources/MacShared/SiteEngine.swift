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
    static let idleClose: TimeInterval = 2 * 60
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
            return ends > now ? .countingDown(remaining: ends.timeIntervalSince(now)) : .closed
        }
        return .closed
    }

    // Starts the opening countdown. No effect unless the site is closed.
    func startCountdown(_ state: SiteState, at now: Date) -> SiteState {
        var state = normalized(state, at: now)
        guard status(state, at: now) == .closed else { return state }
        state.countdownEnds = now.addingTimeInterval(TimeInterval(rule.countdownSeconds))
        if rule.countdownSeconds == 0 { state.open = true; state.countdownEnds = nil }
        return state
    }

    // Opens the site once its countdown has run. Returns the state unchanged
    // if the countdown has not finished; the extension's page cannot open a
    // site early.
    func finishCountdown(_ state: SiteState, at now: Date) -> SiteState {
        var state = normalized(state, at: now)
        guard let ends = state.countdownEnds, ends <= now else { return state }
        guard case .closed = status(state, at: now) else { return state }
        state.countdownEnds = nil
        state.open = true
        state.lastUse = now
        return state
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
        if rule.useBeforeBreakSeconds > 0,
           state.continuousUse >= TimeInterval(rule.useBeforeBreakSeconds) {
            state.breakUntil = now.addingTimeInterval(TimeInterval(rule.breakSeconds))
            state.continuousUse = 0
            state.open = false
        }
        if rule.hourlyAllowanceSeconds > 0,
           state.usedThisHour >= TimeInterval(rule.hourlyAllowanceSeconds) {
            state.open = false
        }
        return state
    }

    // Applies the passage of time: a new clock hour clears the allowance, a
    // gap at least as long as a break counts as one, and an idle open site
    // closes.
    func normalized(_ state: SiteState, at now: Date) -> SiteState {
        var state = state
        let hour = Self.hourStart(of: now)
        if state.hourStart != hour {
            state.hourStart = hour
            state.usedThisHour = 0
        }
        if let until = state.breakUntil, until <= now {
            state.breakUntil = nil
        }
        if let last = state.lastUse {
            let idle = now.timeIntervalSince(last)
            if idle >= TimeInterval(rule.breakSeconds) { state.continuousUse = 0 }
            if state.open, idle >= Self.idleClose { state.open = false }
        }
        if let ends = state.countdownEnds, ends.addingTimeInterval(Self.idleClose) < now {
            state.countdownEnds = nil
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
