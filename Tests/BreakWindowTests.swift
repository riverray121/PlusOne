import XCTest

// Break window bookkeeping: when a break counts as open, until when, and
// whether a budget-spent callback is believable.
final class BreakWindowTests: XCTestCase {
    private let manager = BreakManager.shared
    private let store = SharedStore.shared

    override func setUp() {
        Fixture.resetStore()
    }

    private func addBreak(start hour: Int, window: Int, minutes: Int) -> BreakRule {
        var rule = BreakRule()
        rule.selection = Fixture.selection(apps: [1])
        rule.startMinuteOfDay = hour * 60
        rule.windowMinutes = window
        rule.minutes = minutes
        store.breakRules += [rule]
        return rule
    }

    func testLateStartCallbackStillEndsOnTheScheduledMinute() {
        let rule = addBreak(start: 18, window: 120, minutes: 10)
        manager.markActive(rule.id, now: Fixture.date(hour: 18, minute: 7))
        XCTAssertEqual(store.activeBreaks[rule.id.uuidString], Fixture.date(hour: 20))
    }

    func testWindowCrossingMidnightIsOpenAfterMidnight() {
        let rule = addBreak(start: 22, window: 180, minutes: 20)
        manager.openDueActive(now: Fixture.date(day: 5, hour: 0, minute: 30))
        XCTAssertEqual(store.activeBreaks[rule.id.uuidString], Fixture.date(day: 5, hour: 1))
    }

    func testMissedStartOpensOnForeground() {
        let rule = addBreak(start: 8, window: 120, minutes: 15)
        manager.openDueActive(now: Fixture.date(hour: 9))
        XCTAssertNotNil(store.activeBreaks[rule.id.uuidString])
    }

    func testOutsideWindowNothingOpens() {
        _ = addBreak(start: 8, window: 120, minutes: 15)
        manager.openDueActive(now: Fixture.date(hour: 11))
        XCTAssertTrue(store.activeBreaks.isEmpty)
    }

    func testSpentWindowDoesNotReopenTheSameDay() {
        let rule = addBreak(start: 8, window: 120, minutes: 15)
        manager.markActive(rule.id, now: Fixture.date(hour: 8))
        manager.clearActive(rule.id)
        manager.openDueActive(now: Fixture.date(hour: 9))
        XCTAssertTrue(store.activeBreaks.isEmpty)
    }

    func testLapsedWindowIsNotActive() {
        let rule = addBreak(start: 8, window: 120, minutes: 15)
        manager.markActive(rule.id, now: Fixture.date(hour: 8))
        XCTAssertEqual(manager.activeRules(now: Fixture.date(hour: 9)).map(\.id), [rule.id])
        XCTAssertTrue(manager.activeRules(now: Fixture.date(hour: 10, minute: 1)).isEmpty)
        manager.clearLapsedActive(now: Fixture.date(hour: 10, minute: 1))
        XCTAssertTrue(store.activeBreaks.isEmpty)
    }

    func testTickStepKeepsProgressEventsBounded() {
        XCTAssertEqual(BreakManager.tickStep(forBudget: 1), 1)
        XCTAssertEqual(BreakManager.tickStep(forBudget: 20), 1)
        XCTAssertEqual(BreakManager.tickStep(forBudget: 90), 5)
        XCTAssertEqual(BreakManager.tickStep(forBudget: 600), 30)
    }

    // The December 8 YouTube break, replayed from the device log: the Mac's
    // youtube.com time synced in at 00:03:49 as minutes 1 to 11 within
    // milliseconds, then the phone's own viewing arrived a minute apart.
    func testSyncedBurstDoesNotSpendTheBreak() {
        let rule = addBreak(start: 22, window: 180, minutes: 20)
        manager.markActive(rule.id, now: Fixture.date(hour: 22))
        let burst = Fixture.date(day: 5, hour: 0, minute: 3)
        for i in 0..<11 {
            XCTAssertFalse(manager.recordProgress(rule.id, now: burst.addingTimeInterval(Double(i) * 0.01)))
        }
        for minute in 0..<8 {
            XCTAssertFalse(manager.recordProgress(rule.id, now: Fixture.date(day: 5, hour: 0, minute: 27 + minute)))
        }
        XCTAssertEqual(store.breakUsage[rule.id.uuidString]?.countedMinutes, 8)
        XCTAssertEqual(store.breakUsage[rule.id.uuidString]?.ignoredMinutes, 11)
    }

    func testRealUseSpendsTheBreakAtItsBudget() {
        let rule = addBreak(start: 22, window: 180, minutes: 20)
        manager.markActive(rule.id, now: Fixture.date(hour: 22))
        for minute in 1..<20 {
            XCTAssertFalse(manager.recordProgress(rule.id, now: Fixture.date(hour: 22, minute: minute)))
        }
        XCTAssertTrue(manager.recordProgress(rule.id, now: Fixture.date(hour: 22, minute: 20)))
    }

    func testRealUseAfterABurstStillSpendsTheBreak() {
        let rule = addBreak(start: 18, window: 240, minutes: 10)
        manager.markActive(rule.id, now: Fixture.date(hour: 18))
        let burst = Fixture.date(hour: 19, minute: 3)
        for i in 0..<9 {
            _ = manager.recordProgress(rule.id, now: burst.addingTimeInterval(Double(i) * 0.01))
        }
        var spent = false
        for minute in 1...10 {
            spent = manager.recordProgress(rule.id, now: Fixture.date(hour: 19, minute: 10 + minute))
        }
        XCTAssertTrue(spent)
    }

    func testReopeningAWindowForgetsEarlierUse() {
        let rule = addBreak(start: 22, window: 180, minutes: 20)
        _ = manager.recordProgress(rule.id, now: Fixture.date(hour: 21))
        manager.markActive(rule.id, now: Fixture.date(hour: 22))
        XCTAssertNil(store.breakUsage[rule.id.uuidString])
    }
}
