import XCTest

// Site pacing on a simulated clock: countdowns, use reports every five
// seconds, breaks, the hourly allowance and idle closing, for the X and
// YouTube rules PlusOne for Mac starts with.
final class SiteEngineTests: XCTestCase {
    private let x = SiteEngine(rule: SiteRule.defaults[0])
    private let youtube = SiteEngine(rule: SiteRule.defaults[1])
    // 10:00:00 on a fixed day, so clock-hour boundaries are predictable.
    private let start = Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 10, hour: 10))!

    private func at(_ seconds: TimeInterval) -> Date { start.addingTimeInterval(seconds) }

    // Opens the site through its countdown starting at `t`; returns the state
    // and the time it opened.
    private func open(_ engine: SiteEngine, _ state: SiteState = SiteState(), at t: TimeInterval) -> (SiteState, TimeInterval) {
        var state = engine.startCountdown(state, at: at(t))
        let opens = t + TimeInterval(engine.rule.countdownSeconds)
        state = engine.finishCountdown(state, at: at(opens))
        return (state, opens)
    }

    // Reports use every 5 seconds from `from` for `seconds`.
    private func use(_ engine: SiteEngine, _ state: SiteState, from: TimeInterval, seconds: TimeInterval) -> SiteState {
        var state = state
        var t = from
        while t <= from + seconds {
            state = engine.recordUse(state, at: at(t))
            t += 5
        }
        return state
    }

    func testSiteStartsClosedAndOpensOnlyAfterTheCountdown() {
        var state = SiteState()
        XCTAssertEqual(x.status(state, at: at(0)), .closed)
        state = x.startCountdown(state, at: at(0))
        XCTAssertEqual(x.status(state, at: at(10)), .countingDown(remaining: 20))
        state = x.finishCountdown(state, at: at(10))
        XCTAssertEqual(x.status(state, at: at(10)), .countingDown(remaining: 20), "cannot open early")
        state = x.finishCountdown(state, at: at(30))
        XCTAssertEqual(x.status(state, at: at(30)), .open)
    }

    // The gate page polls state and starts a countdown whenever it sees a
    // closed site; an ended countdown must read as open, not closed, or the
    // page starts the next countdown instead of opening the site.
    func testEndedCountdownReadsAsOpenWithoutFinishing() {
        var state = x.startCountdown(SiteState(), at: at(0))
        XCTAssertEqual(x.status(state, at: at(30.4)), .open)
        state = x.startCountdown(state, at: at(30.4))
        XCTAssertEqual(x.status(state, at: at(31)), .open, "a late start request must not restart the countdown")
        state = x.recordUse(state, at: at(35))
        XCTAssertEqual(x.status(state, at: at(35)), .open)
    }

    func testCountdownLeftUnattendedClosesAgain() {
        let state = x.startCountdown(SiteState(), at: at(0))
        XCTAssertEqual(x.status(state, at: at(30 + SiteEngine.idleClose + 1)), .closed)
    }

    func testXBreaksAfterThreeMinutesOfUseForThreeMinutes() {
        var (state, opened) = open(x, at: 0)
        state = use(x, state, from: opened, seconds: 175)
        XCTAssertEqual(x.status(state, at: at(opened + 175)), .open)
        state = use(x, state, from: opened + 180, seconds: 0)
        guard case .onBreak(let remaining) = x.status(state, at: at(opened + 180)) else {
            return XCTFail("expected a break, got \(x.status(state, at: at(opened + 180)))")
        }
        XCTAssertEqual(remaining, 180, accuracy: 1)
        XCTAssertEqual(x.status(state, at: at(opened + 361)), .open, "the break ends with the site open")
        XCTAssertEqual(x.status(state, at: at(opened + 360 + SiteEngine.idleClose + 1)), .closed, "unused after the break, it closes")
    }

    func testXAllowsTenMinutesPerClockHour() {
        var state = SiteState()
        var t: TimeInterval = 0
        // Four rounds of 3 minutes on, 3 minutes off reach 10 minutes in round four.
        for _ in 0..<4 {
            var opened: TimeInterval
            (state, opened) = open(x, state, at: t)
            state = use(x, state, from: opened, seconds: 180)
            t = opened + 180 + 181
        }
        guard case .allowanceSpent(let until) = x.status(state, at: at(t)) else {
            return XCTFail("expected the allowance to be spent, got \(x.status(state, at: at(t)))")
        }
        XCTAssertEqual(until, at(3600))
        XCTAssertEqual(x.status(state, at: at(3601)), .closed, "a new hour reopens it")
    }

    func testYouTubeBreaksForOneMinuteAfterTwentyMinutes() {
        var (state, opened) = open(youtube, at: 0)
        state = use(youtube, state, from: opened, seconds: 20 * 60)
        guard case .onBreak(let remaining) = youtube.status(state, at: at(opened + 1200)) else {
            return XCTFail("expected a break")
        }
        XCTAssertEqual(remaining, 60, accuracy: 1)
        XCTAssertEqual(youtube.status(state, at: at(opened + 1261)), .open)
    }

    func testShortBreakComesBetweenLongBreaks() {
        var rule = SiteRule.defaults[1]
        rule.breakSeconds = 180
        rule.shortUseBeforeBreakSeconds = 600
        rule.shortBreakSeconds = 30
        let engine = SiteEngine(rule: rule)
        var (state, opened) = open(engine, at: 0)
        state = use(engine, state, from: opened, seconds: 600)
        guard case .onBreak(let short) = engine.status(state, at: at(opened + 600)) else {
            return XCTFail("expected a short break at 10 minutes")
        }
        XCTAssertEqual(short, 30, accuracy: 1)
        let resumed = opened + 630
        XCTAssertEqual(engine.status(state, at: at(resumed)), .open)
        state = use(engine, state, from: resumed, seconds: 600)
        guard case .onBreak(let long) = engine.status(state, at: at(resumed + 600)) else {
            return XCTFail("expected the long break at 20 minutes of use")
        }
        XCTAssertEqual(long, 180, accuracy: 1, "the long break wins when both are due")
    }

    func testRulesAndStatesSavedWithoutShortBreakStillDecode() throws {
        let rule = #"{"id":"0FD0E1F0-6EA6-4F03-BAD0-C1F5B61865FF","name":"X","domains":["x.com"],"countdownSeconds":30,"useBeforeBreakSeconds":300,"breakSeconds":180,"hourlyAllowanceSeconds":600}"#
        let decoded = try JSONDecoder().decode(SiteRule.self, from: Data(rule.utf8))
        XCTAssertEqual(decoded.shortUseBeforeBreakSeconds, 0)
        let state = #"{"usedThisHour":12,"continuousUse":12,"open":true}"#
        XCTAssertEqual(try JSONDecoder().decode(SiteState.self, from: Data(state.utf8)).continuousUse, 12)
    }

    func testYouTubeHasNoHourlyAllowance() {
        var state = SiteState()
        var t: TimeInterval = 0
        for _ in 0..<2 {
            var opened: TimeInterval
            (state, opened) = open(youtube, state, at: t)
            state = use(youtube, state, from: opened, seconds: 20 * 60)
            t = opened + 1200 + 61
        }
        XCTAssertEqual(youtube.status(state, at: at(t)), .open, "40 minutes in an hour leaves it open after the break")
    }

    func testSteppingAwayForABreakLengthCountsAsTheBreak() {
        var (state, opened) = open(youtube, at: 0)
        state = use(youtube, state, from: opened, seconds: 15 * 60)
        // A 70-second pause, still within the open session.
        state = use(youtube, state, from: opened + 15 * 60 + 70, seconds: 10 * 60)
        XCTAssertEqual(youtube.status(state, at: at(opened + 15 * 60 + 70 + 600)), .open)
        XCTAssertEqual(state.continuousUse, 600, accuracy: 6)
    }

    func testUnusedOpenSiteClosesAfterTheIdleTime() {
        var (state, opened) = open(x, at: 0)
        state = x.recordUse(state, at: at(opened))
        XCTAssertEqual(x.status(state, at: at(opened + SiteEngine.idleClose - 1)), .open)
        XCTAssertEqual(x.status(state, at: at(opened + SiteEngine.idleClose + 1)), .closed)
    }

    // A laptop asleep with the site open must not bank the sleep as use.
    func testLongGapsBetweenReportsAreNotUse() {
        var (state, opened) = open(youtube, at: 0)
        state = youtube.recordUse(state, at: at(opened))
        state = youtube.recordUse(state, at: at(opened + 100))
        XCTAssertEqual(state.usedThisHour, 0, accuracy: 0.001, "a 100-second gap closed the site instead")
    }

    func testUseIsIgnoredWhileClosedOrOnBreak() {
        var state = x.recordUse(SiteState(), at: at(0))
        XCTAssertEqual(state.usedThisHour, 0)
        var opened: TimeInterval
        (state, opened) = open(x, at: 0)
        state = use(x, state, from: opened, seconds: 180)
        let banked = state.usedThisHour
        state = use(x, state, from: opened + 185, seconds: 60)
        XCTAssertEqual(state.usedThisHour, banked, accuracy: 0.001)
    }

    func testDomainsMatchSubdomainsOnly() {
        let rule = SiteRule.defaults[1]
        XCTAssertTrue(rule.matches(host: "youtube.com"))
        XCTAssertTrue(rule.matches(host: "m.youtube.com"))
        XCTAssertTrue(rule.matches(host: "WWW.YOUTUBE.COM"))
        XCTAssertFalse(rule.matches(host: "notyoutube.com"))
    }

    func testZeroCountdownOpensImmediately() {
        var rule = SiteRule.defaults[0]
        rule.countdownSeconds = 0
        let engine = SiteEngine(rule: rule)
        XCTAssertEqual(engine.status(engine.startCountdown(SiteState(), at: at(0)), at: at(0)), .open)
    }

    // A site used earlier and closed for idling reopens at once with no
    // countdown, rather than counting its old use as idle time.
    func testZeroCountdownReopensAfterIdleClose() {
        var rule = SiteRule.defaults[0]
        rule.countdownSeconds = 0
        let engine = SiteEngine(rule: rule)
        var state = engine.startCountdown(SiteState(), at: at(0))
        state = engine.recordUse(state, at: at(0))
        let later = SiteEngine.idleClose + 60
        XCTAssertEqual(engine.status(state, at: at(later)), .closed)
        state = engine.startCountdown(state, at: at(later))
        XCTAssertEqual(engine.status(state, at: at(later)), .open)
    }
}
