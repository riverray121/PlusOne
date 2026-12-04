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
        XCTAssertEqual(BreakManager.tickStep(forBudget: 90), 3)
        XCTAssertEqual(BreakManager.tickStep(forBudget: 600), 20)
    }

    // The YouTube case: a spend with no progress behind it is iOS
    // misreporting, not twenty minutes of use.
    func testSpendWithoutProgressIsSpurious() {
        let rule = addBreak(start: 22, window: 180, minutes: 20)
        manager.markActive(rule.id, now: Fixture.date(hour: 22))
        XCTAssertFalse(manager.spendIsGenuine(rule.id, now: Fixture.date(hour: 22, minute: 30)))
    }

    func testSpendFasterThanTheClockIsSpurious() {
        let rule = addBreak(start: 22, window: 180, minutes: 20)
        manager.markActive(rule.id, now: Fixture.date(hour: 22))
        manager.recordTick(rule.id, now: Fixture.date(hour: 22, minute: 10))
        XCTAssertFalse(manager.spendIsGenuine(rule.id, now: Fixture.date(hour: 22, minute: 12)))
    }

    func testSpendAfterRealUseIsGenuine() {
        let rule = addBreak(start: 22, window: 180, minutes: 20)
        manager.markActive(rule.id, now: Fixture.date(hour: 22))
        manager.recordTick(rule.id, now: Fixture.date(hour: 22, minute: 10))
        manager.recordTick(rule.id, now: Fixture.date(hour: 22, minute: 11))
        XCTAssertTrue(manager.spendIsGenuine(rule.id, now: Fixture.date(hour: 22, minute: 29)))
    }

    func testOneMinuteBudgetHasNoTicksToRequire() {
        let rule = addBreak(start: 22, window: 60, minutes: 1)
        manager.markActive(rule.id, now: Fixture.date(hour: 22))
        XCTAssertTrue(manager.spendIsGenuine(rule.id, now: Fixture.date(hour: 22, minute: 1)))
    }

    func testReopeningAWindowForgetsEarlierProgress() {
        let rule = addBreak(start: 22, window: 180, minutes: 20)
        manager.recordTick(rule.id, now: Fixture.date(hour: 21))
        manager.markActive(rule.id, now: Fixture.date(hour: 22))
        XCTAssertNil(store.breakFirstTicks[rule.id.uuidString])
    }
}
