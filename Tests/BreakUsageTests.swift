import XCTest

// Telling this phone's use (events a step apart) from synced use (bursts).
final class BreakUsageTests: XCTestCase {
    private let start = Date(timeIntervalSinceReferenceDate: 0)

    func testEventsAMinuteApartAllCount() {
        var usage = BreakUsage()
        for i in 0..<5 { usage.record(step: 1, at: start.addingTimeInterval(Double(i) * 60)) }
        XCTAssertEqual(usage.countedMinutes, 5)
        XCTAssertEqual(usage.ignoredMinutes, 0)
    }

    func testABurstCountsNothing() {
        var usage = BreakUsage()
        for i in 0..<11 { usage.record(step: 1, at: start.addingTimeInterval(Double(i) * 0.009)) }
        XCTAssertEqual(usage.countedMinutes, 0)
        XCTAssertEqual(usage.ignoredMinutes, 11)
    }

    func testUseBeforeAndAfterABurstCounts() {
        var usage = BreakUsage()
        usage.record(step: 1, at: start)
        usage.record(step: 1, at: start.addingTimeInterval(60))
        for i in 0..<5 { usage.record(step: 1, at: start.addingTimeInterval(600 + Double(i) * 0.01)) }
        usage.record(step: 1, at: start.addingTimeInterval(660))
        XCTAssertEqual(usage.countedMinutes, 3)
        XCTAssertEqual(usage.ignoredMinutes, 5)
    }

    func testLargerStepsCountWholeSteps() {
        var usage = BreakUsage()
        usage.record(step: 5, at: start)
        usage.record(step: 5, at: start.addingTimeInterval(300))
        XCTAssertEqual(usage.countedMinutes, 10)
    }
}
