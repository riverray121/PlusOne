import XCTest

// How durations and other values read, and small model rules.
final class FormattingTests: XCTestCase {
    func testDurationsReadInTheLargestUnits() {
        XCTAssertEqual(durationLabel(1), "1 minute")
        XCTAssertEqual(durationLabel(45), "45 minutes")
        XCTAssertEqual(durationLabel(60), "1 hour")
        XCTAssertEqual(durationLabel(90), "1 hour 30 minutes")
        XCTAssertEqual(durationLabel(600), "10 hours")
        XCTAssertEqual(durationLabel(24 * 60), "1 day")
        XCTAssertEqual(durationLabel(3 * 24 * 60 + 61), "3 days 1 hour 1 minute")
    }

    func testZeroReadsAsOff() {
        XCTAssertEqual(durationOrOffLabel(0), "Off")
        XCTAssertEqual(durationOrOffLabel(5), "5 minutes")
    }

    func testNotificationKindMatching() {
        XCTAssertTrue(Notifier.matches("com.x.unlock", kind: "com.x.unlock"))
        XCTAssertTrue(Notifier.matches("com.x.unlock.ABC", kind: "com.x.unlock"))
        XCTAssertFalse(Notifier.matches("com.x.unlockOther", kind: "com.x.unlock"))
    }

    func testTimeLimitResetsOnTheClock() {
        var rule = TimeLimitRule()
        rule.period = .hour
        XCTAssertEqual(rule.nextReset(after: Fixture.date(hour: 13, minute: 20)), Fixture.date(hour: 14))
        rule.period = .day
        XCTAssertEqual(rule.nextReset(after: Fixture.date(hour: 13, minute: 20)), Fixture.date(day: 5, hour: 0))
        XCTAssertEqual(TimeLimitRule.Period.hour.maxMinutes, 59)
    }

    func testBreakSavedWithoutAWindowLoads() throws {
        var saved = BreakRule()
        saved.minutes = 10
        var json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(saved)) as! [String: Any]
        json.removeValue(forKey: "windowMinutes")
        let rule = try JSONDecoder().decode(BreakRule.self, from: JSONSerialization.data(withJSONObject: json))
        XCTAssertEqual(rule.windowMinutes, 15)
        XCTAssertEqual(rule.minutes, 10)
    }
}
