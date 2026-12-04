import XCTest

// What gets shielded for each combination of rules, sessions, hard blocks,
// spent limits and open breaks.
final class ShieldPlanTests: XCTestCase {
    private func rule(apps: [UInt8] = [], sites: [UInt8] = [], categories: [UInt8] = []) -> SelfieRule {
        var rule = SelfieRule()
        rule.selection = Fixture.selection(apps: apps, sites: sites, categories: categories)
        return rule
    }

    private func breakRule(apps: [UInt8] = [], sites: [UInt8] = []) -> BreakRule {
        var rule = BreakRule()
        rule.selection = Fixture.selection(apps: apps, sites: sites)
        return rule
    }

    private func limit(apps: [UInt8]) -> TimeLimitRule {
        var rule = TimeLimitRule()
        rule.selection = Fixture.selection(apps: apps)
        return rule
    }

    private func plan(
        selfie: [SelfieRule] = [],
        hard: [UInt8] = [],
        spent: [TimeLimitRule] = [],
        breaks: [BreakRule] = [],
        excluded: [UnlockTarget] = []
    ) -> ShieldPlan {
        ShieldPlan.make(
            selfieRules: selfie,
            hardSelection: Fixture.selection(apps: hard),
            spentLimits: spent,
            openBreaks: breaks,
            excluded: excluded
        )
    }

    func testSelfieRulesShieldEverythingInThem() {
        let result = plan(selfie: [rule(apps: [1, 2], sites: [10])])
        XCTAssertEqual(result.apps, [Fixture.app(1), Fixture.app(2)])
        XCTAssertEqual(result.domains, [Fixture.site(10)])
    }

    func testUnlockedSessionLiftsOnlyItsItem() {
        let result = plan(selfie: [rule(apps: [1, 2])], excluded: [.application(Fixture.app(1))])
        XCTAssertEqual(result.apps, [Fixture.app(2)])
        XCTAssertTrue(result.exceptApps.contains(Fixture.app(1)))
    }

    func testHardBlockSurvivesAnUnlockSession() {
        let result = plan(selfie: [rule(apps: [1])], hard: [1], excluded: [.application(Fixture.app(1))])
        XCTAssertTrue(result.apps.contains(Fixture.app(1)))
        XCTAssertFalse(result.exceptApps.contains(Fixture.app(1)))
    }

    func testSpentTimeLimitSurvivesAnUnlockSession() {
        let result = plan(selfie: [rule(apps: [1])], spent: [limit(apps: [1])], excluded: [.application(Fixture.app(1))])
        XCTAssertTrue(result.apps.contains(Fixture.app(1)))
    }

    func testOpenBreakOverridesHardBlockAndSpentLimit() {
        let result = plan(hard: [1], spent: [limit(apps: [2])], breaks: [breakRule(apps: [1, 2])])
        XCTAssertTrue(result.apps.isEmpty)
        XCTAssertEqual(result.exceptApps, [Fixture.app(1), Fixture.app(2)])
    }

    // The X case: a break on the X app must also open x.com from the same
    // selfie rule, or iOS keeps the app behind its Restricted screen.
    func testBreakOnAppOpensWebsitesSharingItsSelfieRule() {
        let selfie = [rule(apps: [1], sites: [10, 11]), rule(apps: [2], sites: [20])]
        let result = plan(selfie: selfie, breaks: [breakRule(apps: [1])])
        XCTAssertFalse(result.apps.contains(Fixture.app(1)))
        XCTAssertFalse(result.domains.contains(Fixture.site(10)))
        XCTAssertFalse(result.domains.contains(Fixture.site(11)))
        XCTAssertTrue(result.domains.contains(Fixture.site(20)))
        XCTAssertTrue(result.apps.contains(Fixture.app(2)))
    }

    func testBreakLeavesOtherRulesShielded() {
        let result = plan(selfie: [rule(apps: [1]), rule(apps: [2])], breaks: [breakRule(apps: [1])])
        XCTAssertEqual(result.apps, [Fixture.app(2)])
    }

    func testCategoryShieldExemptsUnlockedAndBreakApps() {
        let result = plan(
            selfie: [rule(categories: [5])],
            breaks: [breakRule(apps: [1])],
            excluded: [.application(Fixture.app(2))]
        )
        XCTAssertEqual(result.categories, [Fixture.category(5)])
        XCTAssertEqual(result.exceptApps, [Fixture.app(1), Fixture.app(2)])
    }

    func testNothingConfiguredShieldsNothing() {
        let result = plan()
        XCTAssertTrue(result.apps.isEmpty && result.domains.isEmpty && result.categories.isEmpty)
    }
}
