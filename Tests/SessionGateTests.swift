import XCTest

// Whether a selfie unlock may start: cooldown, daily cap, running session.
final class SessionGateTests: XCTestCase {
    private let sessions = SessionManager.shared
    private let store = SharedStore.shared

    override func setUp() {
        Fixture.resetStore()
    }

    private func savedRule(cooldown: Int = 0, cap: Int = 0) -> SelfieRule {
        var rule = SelfieRule()
        rule.selection = Fixture.selection(apps: [1, 2])
        rule.cooldownMinutes = cooldown
        rule.dailyCap = cap
        store.selfieRules = [rule]
        return rule
    }

    private let youtube = UnlockTarget.application(Fixture.app(1))

    func testFreshRuleAllows() {
        _ = savedRule()
        XCTAssertEqual(sessions.gateCheck(for: youtube), .allowed)
    }

    func testCooldownRefusesUntilItLapses() {
        let rule = savedRule(cooldown: 30)
        store.sessionEnds = [rule.id.uuidString: Fixture.date(hour: 12)]
        guard case .coolingDown(let remaining) = sessions.gateCheck(for: youtube, now: Fixture.date(hour: 12, minute: 10)) else {
            return XCTFail("expected cooldown")
        }
        XCTAssertEqual(remaining, 20 * 60, accuracy: 1)
        XCTAssertEqual(sessions.gateCheck(for: youtube, now: Fixture.date(hour: 12, minute: 31)), .allowed)
    }

    func testDailyCapRefusesAndResetsNextDay() {
        let rule = savedRule(cap: 2)
        store.incrementSessionsToday(ruleId: rule.id, now: Fixture.date(hour: 9))
        store.incrementSessionsToday(ruleId: rule.id, now: Fixture.date(hour: 10))
        XCTAssertEqual(sessions.gateCheck(for: youtube, now: Fixture.date(hour: 11)), .capReached(cap: 2))
        XCTAssertEqual(sessions.gateCheck(for: youtube, now: Fixture.date(day: 5, hour: 9)), .allowed)
    }

    func testRunningSessionOnTheSameRuleRefuses() {
        let rule = savedRule()
        store.activeSessions = [UnlockSession(
            id: "s1",
            target: .application(Fixture.app(2)),
            startedAt: Fixture.date(hour: 12),
            usageMinutes: 5,
            wallClockEnd: Fixture.date(hour: 12, minute: 15),
            ruleId: rule.id,
            warnMinutes: 1
        )]
        XCTAssertEqual(sessions.gateCheck(for: youtube, now: Fixture.date(hour: 12, minute: 5)), .sessionActive)
        XCTAssertEqual(sessions.gateCheck(for: youtube, now: Fixture.date(hour: 12, minute: 16)), .allowed)
    }
}
