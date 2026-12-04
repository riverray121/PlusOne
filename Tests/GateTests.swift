import XCTest

// Which changes count as loosening protection and wait out the delay.
final class GateTests: XCTestCase {
    private let gate = ProtectionGate.shared
    private let store = SharedStore.shared

    override func setUp() {
        Fixture.resetStore()
        // Protection off keeps applied changes away from Screen Time; the
        // delay alone turns gating on.
        store.protectionEnabled = false
        store.delayMinutes = 60
    }

    private func queues(_ kind: PendingChange.Kind) -> Bool {
        if case .queued = gate.propose(kind) { return true }
        return false
    }

    private func savedBreak() -> BreakRule {
        var rule = BreakRule()
        rule.selection = Fixture.selection(apps: [1])
        rule.startMinuteOfDay = 18 * 60
        rule.windowMinutes = 120
        rule.minutes = 10
        store.breakRules = [rule]
        return rule
    }

    private func savedSelfieRule() -> SelfieRule {
        var rule = SelfieRule()
        rule.selection = Fixture.selection(apps: [1, 2])
        rule.durationMinutes = 10
        rule.cooldownMinutes = 30
        rule.dailyCap = 3
        store.selfieRules = [rule]
        return rule
    }

    func testNewBreakQueues() {
        var rule = BreakRule()
        rule.selection = Fixture.selection(apps: [1])
        XCTAssertTrue(queues(.upsertBreakRule(rule)))
        XCTAssertEqual(store.pendingChanges.count, 1)
    }

    func testLongerOrMovedBreakQueues() {
        let saved = savedBreak()
        var longer = saved; longer.windowMinutes = 240
        var moreUse = saved; moreUse.minutes = 20
        var moved = saved; moved.startMinuteOfDay = 17 * 60
        var moreItems = saved; moreItems.selection = Fixture.selection(apps: [1, 2])
        XCTAssertTrue(queues(.upsertBreakRule(longer)))
        XCTAssertTrue(queues(.upsertBreakRule(moreUse)))
        XCTAssertTrue(queues(.upsertBreakRule(moved)))
        XCTAssertTrue(queues(.upsertBreakRule(moreItems)))
    }

    func testShorterBreakAndDeletionApplyImmediately() {
        let saved = savedBreak()
        var shorter = saved; shorter.minutes = 5
        XCTAssertFalse(queues(.upsertBreakRule(shorter)))
        XCTAssertEqual(store.breakRules.first?.minutes, 5)
        XCTAssertFalse(queues(.deleteBreakRule(saved.id)))
        XCTAssertTrue(store.breakRules.isEmpty)
    }

    func testRepeatedEditsOfOneBreakKeepOnePendingChange() {
        let saved = savedBreak()
        var first = saved; first.minutes = 20
        var second = saved; second.minutes = 30
        _ = gate.propose(.upsertBreakRule(first))
        _ = gate.propose(.upsertBreakRule(second))
        XCTAssertEqual(store.pendingChanges.count, 1)
    }

    func testSelfieRuleLoosenersQueue() {
        let saved = savedSelfieRule()
        var longer = saved; longer.durationMinutes = 600
        var shorterCooldown = saved; shorterCooldown.cooldownMinutes = 0
        var noCap = saved; noCap.dailyCap = 0
        var fewerItems = saved; fewerItems.selection = Fixture.selection(apps: [1])
        XCTAssertTrue(queues(.upsertSelfieRule(longer)))
        XCTAssertTrue(queues(.upsertSelfieRule(shorterCooldown)))
        XCTAssertTrue(queues(.upsertSelfieRule(noCap)))
        XCTAssertTrue(queues(.upsertSelfieRule(fewerItems)))
    }

    func testSelfieRuleTighteningsApply() {
        let saved = savedSelfieRule()
        var tighter = saved
        tighter.durationMinutes = 5
        tighter.cooldownMinutes = 60
        tighter.dailyCap = 2
        tighter.selection = Fixture.selection(apps: [1, 2, 3])
        XCTAssertFalse(queues(.upsertSelfieRule(tighter)))
        var brandNew = SelfieRule()
        brandNew.selection = Fixture.selection(apps: [9])
        XCTAssertFalse(queues(.upsertSelfieRule(brandNew)))
    }

    func testTimeLimitLoosenersQueue() {
        var saved = TimeLimitRule()
        saved.selection = Fixture.selection(apps: [1])
        saved.minutes = 30
        saved.period = .day
        store.timeLimitRules = [saved]
        var more = saved; more.minutes = 60
        var hourly = saved; hourly.period = .hour
        XCTAssertTrue(queues(.upsertTimeLimitRule(more)))
        XCTAssertTrue(queues(.upsertTimeLimitRule(hourly)))
        var less = saved; less.minutes = 10
        XCTAssertFalse(queues(.upsertTimeLimitRule(less)))
    }

    func testDelayChanges() {
        XCTAssertTrue(queues(.setDelay(30)))
        XCTAssertFalse(queues(.setDelay(24 * 60)))
        XCTAssertEqual(store.delayMinutes, 24 * 60)
    }

    func testDueChangesApplyAndFutureOnesWait() {
        let saved = savedBreak()
        var longer = saved; longer.minutes = 20
        _ = gate.propose(.upsertBreakRule(longer), now: Fixture.date(hour: 12))
        gate.applyDue(now: Fixture.date(hour: 12, minute: 59))
        XCTAssertEqual(store.breakRules.first?.minutes, 10)
        gate.applyDue(now: Fixture.date(hour: 13, minute: 1))
        XCTAssertEqual(store.breakRules.first?.minutes, 20)
        XCTAssertTrue(store.pendingChanges.isEmpty)
    }

    func testNoDelayAndNoFriendMeansEverythingApplies() {
        store.delayMinutes = 0
        var rule = BreakRule()
        rule.selection = Fixture.selection(apps: [1])
        XCTAssertFalse(queues(.upsertBreakRule(rule)))
    }
}
