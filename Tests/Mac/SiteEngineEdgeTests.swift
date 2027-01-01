import XCTest

// Boundary behavior of site pacing: limits meeting each other, the clock
// hour turning mid-session, zero settings, a clock that steps back, and host
// matching at its edges.
final class SiteEngineEdgeTests: XCTestCase {
    private let start = Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 10, hour: 10))!

    private func at(_ seconds: TimeInterval) -> Date { start.addingTimeInterval(seconds) }

    private func rule(countdown: Int = 30, use: Int = 180, pause: Int = 180, hourly: Int = 0,
                      shortUse: Int = 0, shortPause: Int = 0) -> SiteEngine {
        var rule = SiteRule(name: "Test", domains: ["example.org"], countdownSeconds: countdown,
                            useBeforeBreakSeconds: use, breakSeconds: pause, hourlyAllowanceSeconds: hourly)
        rule.shortUseBeforeBreakSeconds = shortUse
        rule.shortBreakSeconds = shortPause
        return SiteEngine(rule: rule)
    }

    private func open(_ engine: SiteEngine, _ state: SiteState = SiteState(), at t: TimeInterval) -> (SiteState, TimeInterval) {
        let state = engine.startCountdown(state, at: at(t))
        let opens = t + TimeInterval(engine.rule.countdownSeconds)
        return (engine.finishCountdown(state, at: at(opens)), opens)
    }

    private func use(_ engine: SiteEngine, _ state: SiteState, from: TimeInterval, seconds: TimeInterval) -> SiteState {
        var state = state
        var t = from
        while t <= from + seconds {
            state = engine.recordUse(state, at: at(t))
            t += 5
        }
        return state
    }

    func testNoCountdownStartsWhileTheAllowanceIsSpent() {
        let engine = rule(use: 0, hourly: 60)
        var (state, opened) = open(engine, at: 0)
        state = use(engine, state, from: opened, seconds: 60)
        state = engine.startCountdown(state, at: at(opened + 70))
        guard case .allowanceSpent = engine.status(state, at: at(opened + 70)) else {
            return XCTFail("expected the allowance to stay spent")
        }
        XCTAssertNil(state.countdownEnds)
    }

    func testSpentAllowanceNeedsACountdownInTheNextHour() {
        let engine = rule(use: 0, hourly: 60)
        var (state, opened) = open(engine, at: 0)
        state = use(engine, state, from: opened, seconds: 60)
        XCTAssertEqual(engine.status(state, at: at(3600)), .closed)
        state = engine.startCountdown(state, at: at(3600))
        guard case .countingDown = engine.status(state, at: at(3601)) else {
            return XCTFail("the next hour starts with a countdown")
        }
    }

    func testBreakRunsAcrossTheTopOfTheHour() {
        let engine = rule(countdown: 0, use: 60, pause: 180, hourly: 600)
        var (state, opened) = open(engine, at: 3600 - 120)
        state = use(engine, state, from: opened, seconds: 60)
        guard case .onBreak = engine.status(state, at: at(3600 + 10)) else {
            return XCTFail("the new hour does not end a break")
        }
        XCTAssertEqual(engine.status(state, at: at(3600 + 125)), .open)
        XCTAssertEqual(engine.normalized(state, at: at(3600 + 125)).usedThisHour, 0)
    }

    func testZeroLengthBreakNeverLocksTheSite() {
        let engine = rule(use: 60, pause: 0)
        var (state, opened) = open(engine, at: 0)
        state = use(engine, state, from: opened, seconds: 120)
        XCTAssertEqual(engine.status(state, at: at(opened + 121)), .open)
    }

    func testRuleWithEveryLimitOffOpensAtOnceAndStaysOpen() {
        let engine = rule(countdown: 0, use: 0, pause: 0, hourly: 0)
        var state = engine.startCountdown(SiteState(), at: at(0))
        XCTAssertEqual(engine.status(state, at: at(0)), .open)
        state = use(engine, state, from: 0, seconds: 3 * 3600)
        XCTAssertEqual(engine.status(state, at: at(3 * 3600)), .open)
    }

    func testBreakEndsExactlyWhenItsTimeIsUp() {
        let engine = rule(countdown: 0, use: 60, pause: 30)
        var (state, opened) = open(engine, at: 0)
        state = use(engine, state, from: opened, seconds: 60)
        let ends = state.breakUntil!.timeIntervalSince(start)
        guard case .onBreak = engine.status(state, at: at(ends - 0.5)) else { return XCTFail("still on break") }
        XCTAssertEqual(engine.status(state, at: at(ends)), .open)
    }

    func testClockSteppingBackBanksNoUse() {
        let engine = rule(countdown: 0)
        var (state, opened) = open(engine, at: 100)
        state = engine.recordUse(state, at: at(opened))
        state = engine.recordUse(state, at: at(opened - 50))
        XCTAssertEqual(state.usedThisHour, 0)
        XCTAssertEqual(engine.status(state, at: at(opened - 50)), .open)
    }

    func testSteppingAwayForAShortBreakLengthCountsAsTheShortBreak() {
        let engine = rule(countdown: 0, use: 1200, pause: 180, shortUse: 600, shortPause: 30)
        var (state, opened) = open(engine, at: 0)
        state = use(engine, state, from: opened, seconds: 500)
        // Away for 40 s, longer than the short break but shorter than idle close.
        let back = opened + 540
        state = use(engine, state, from: back, seconds: 200)
        XCTAssertEqual(engine.status(state, at: at(back + 200)), .open,
                       "time away covered the short break, so its timer restarted")
    }

    func testOpenSiteUnusedThroughTheIdleTimeClosesEvenAfterABreak() {
        let engine = rule(countdown: 0, use: 60, pause: 30)
        var (state, opened) = open(engine, at: 0)
        state = use(engine, state, from: opened, seconds: 60)
        let ends = state.breakUntil!.timeIntervalSince(start)
        XCTAssertEqual(engine.status(state, at: at(ends + SiteEngine.idleClose - 1)), .open)
        XCTAssertEqual(engine.status(state, at: at(ends + SiteEngine.idleClose)), .closed)
    }

    func testIdleCloseStartsTheNextSessionWithTheFullUseAllowance() {
        let engine = rule(countdown: 30, use: 300, pause: 180)
        var (state, opened) = open(engine, at: 0)
        state = use(engine, state, from: opened, seconds: 120)
        // Away long enough to idle close, but shorter than a break.
        let back = opened + 120 + SiteEngine.idleClose + 10
        XCTAssertEqual(engine.status(state, at: at(back)), .closed)
        var reopened: TimeInterval
        (state, reopened) = open(engine, state, at: back)
        state = use(engine, state, from: reopened, seconds: 290)
        XCTAssertEqual(engine.status(state, at: at(reopened + 290)), .open,
                       "a new session after a countdown gets the whole 5 minutes")
    }

    // The owner's pattern: YouTube, a few minutes on X, back to YouTube.
    func testSwitchingToAnotherSiteForAFewMinutesNeedsNoNewCountdown() {
        let youtube = rule(countdown: 30, use: 600, pause: 30)
        var (state, opened) = open(youtube, at: 0)
        state = use(youtube, state, from: opened, seconds: 60)
        let back = opened + 60 + 300
        XCTAssertEqual(youtube.status(state, at: at(back)), .open, "five minutes on another site keeps YouTube open")
        state = use(youtube, state, from: back, seconds: 200)
        XCTAssertEqual(youtube.status(state, at: at(back + 200)), .open)
    }

    func testSpentAllowanceStartsTheNextHourWithTheFullUseAllowance() {
        let x = rule(countdown: 30, use: 300, pause: 180, hourly: 400)
        // A full session and its break, then the allowance runs out 100 s
        // into the next session, at 10:59:50.
        var (state, opened) = open(x, at: 2980)
        state = use(x, state, from: opened, seconds: 300)
        state = use(x, state, from: opened + 300 + 180, seconds: 100)
        guard case .allowanceSpent = x.status(state, at: at(3595)) else { return XCTFail("allowance should be spent") }
        // Back 10 s into the new hour, less than a break length later.
        var reopened: TimeInterval
        (state, reopened) = open(x, state, at: 3600)
        state = use(x, state, from: reopened, seconds: 290)
        XCTAssertEqual(x.status(state, at: at(reopened + 290)), .open, "the new hour's session gets the whole 5 minutes")
    }

    func testHostMatchingEdges() {
        let rule = SiteRule(name: "YouTube", domains: ["youtube.com", "youtu.be"], countdownSeconds: 30,
                            useBeforeBreakSeconds: 0, breakSeconds: 0, hourlyAllowanceSeconds: 0)
        for host in ["youtube.com", "WWW.YouTube.com", "m.youtube.com", "music.youtube.com", "youtu.be", "youtube.com."] {
            XCTAssertTrue(rule.matches(host: host), host)
        }
        for host in ["notyoutube.com", "youtube.com.example.org", "youtube.co", "be", "", "accounts.youtube.com", "ACCOUNTS.YOUTUBE.COM."] {
            XCTAssertFalse(rule.matches(host: host), host)
        }
    }

    func testRulesSavedBeforeTheOnOffSwitchDecodeAsOn() throws {
        let rule = #"{"id":"0FD0E1F0-6EA6-4F03-BAD0-C1F5B61865FF","name":"X","domains":["x.com"],"countdownSeconds":30,"useBeforeBreakSeconds":300,"breakSeconds":180,"hourlyAllowanceSeconds":600}"#
        XCTAssertTrue(try JSONDecoder().decode(SiteRule.self, from: Data(rule.utf8)).enabled)
    }

    func testGoogleSignInHostIsNeverGatedByTheFilter() {
        XCTAssertNil(FilterPolicy.fallback.site(for: "accounts.youtube.com"))
        XCTAssertNotNil(FilterPolicy.fallback.site(for: "www.youtube.com"))
    }

    func testOverlappingRulesResolveToTheFirstInBothAppAndFilter() {
        let a = SiteRule(name: "A", domains: ["example.org"], countdownSeconds: 0,
                         useBeforeBreakSeconds: 0, breakSeconds: 0, hourlyAllowanceSeconds: 0)
        let b = SiteRule(name: "B", domains: ["www.example.org"], countdownSeconds: 0,
                         useBeforeBreakSeconds: 0, breakSeconds: 0, hourlyAllowanceSeconds: 0)
        let policy = FilterPolicy(sites: [a, b].map {
            FilterPolicy.Site(id: $0.id.uuidString, name: $0.name, domains: $0.domains, open: false)
        })
        XCTAssertEqual(policy.site(for: "www.example.org")?.name, "A")
        XCTAssertEqual([a, b].first { $0.matches(host: "www.example.org") }?.name, "A")
    }
}
