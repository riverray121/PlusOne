import CoreGraphics
import XCTest

// The pass decision frame by frame, at 30 fps, for every situation seen on
// device: two people up close, someone standing back, depth flicker,
// photos, motion, faces leaving and returning, and a depth stall.
final class FaceDecisionTests: XCTestCase {
    private static let fps = 30.0
    private let start = Date(timeIntervalSinceReferenceDate: 0)

    // Readings measured on an iPhone 18 Pro (step-back test, December 2026).
    private static let liveClose = DepthMetrics(residual: 0.010, bump: 0.020, distance: 0.45)
    private static let liveFar = DepthMetrics(residual: 0.012, bump: 0.010, distance: 1.1)
    private static let flatClose = DepthMetrics(residual: 0.001, bump: 0.000, distance: 0.45)
    private static let flatFar = DepthMetrics(residual: 0.020, bump: -0.030, distance: 1.9)

    private func face(x: CGFloat, y: CGFloat = 0.4, size: CGFloat = 0.3, _ depth: DepthMetrics?) -> FaceReading {
        FaceReading(rect: CGRect(x: x, y: y, width: size, height: size), depth: depth)
    }

    // Feeds `frames(i)` for `seconds` of video and returns the last result.
    @discardableResult
    private func run(
        _ decision: inout FaceDecision,
        from offset: TimeInterval = 0,
        seconds: TimeInterval,
        _ frames: (Int) -> [FaceReading]
    ) -> FaceDecision.Result {
        var result = decision.evaluate([], at: start.addingTimeInterval(offset))
        let count = Int(seconds * Self.fps)
        for i in 0...count {
            result = decision.evaluate(frames(i), at: start.addingTimeInterval(offset + Double(i) / Self.fps))
        }
        return result
    }

    func testTwoPeopleUpClosePassAfterTheHold() {
        var decision = FaceDecision()
        let early = run(&decision, seconds: 1.3) { _ in [self.face(x: 0.1, Self.liveClose), self.face(x: 0.6, Self.liveClose)] }
        XCTAssertFalse(early.passed)
        XCTAssertEqual(early.counted, 2)
        let late = run(&decision, from: 1.3, seconds: 0.4) { _ in [self.face(x: 0.1, Self.liveClose), self.face(x: 0.6, Self.liveClose)] }
        XCTAssertTrue(late.passed)
    }

    func testOnePersonNeverPasses() {
        var decision = FaceDecision()
        let result = run(&decision, seconds: 5) { _ in [self.face(x: 0.3, Self.liveClose)] }
        XCTAssertFalse(result.passed)
        XCTAssertEqual(result.counted, 1)
    }

    func testPersonStandingBackBeyondDepthRangeCounts() {
        var decision = FaceDecision()
        let result = run(&decision, seconds: 2) { _ in
            [self.face(x: 0.1, Self.liveClose), self.face(x: 0.7, y: 0.2, size: 0.07, Self.flatFar)]
        }
        XCTAssertEqual(result.verdicts, [.live, .distant])
        XCTAssertTrue(result.passed)
    }

    func testPersonBehindWithinRangeCountsWhenTheirDepthPasses() {
        var decision = FaceDecision()
        let result = run(&decision, seconds: 2) { _ in
            [self.face(x: 0.1, Self.liveClose), self.face(x: 0.7, size: 0.12, Self.liveFar)]
        }
        XCTAssertTrue(result.passed)
    }

    func testOnlyDistantFacesNeverCount() {
        var decision = FaceDecision()
        let result = run(&decision, seconds: 3) { _ in
            [self.face(x: 0.1, size: 0.08, Self.flatFar), self.face(x: 0.6, size: 0.08, Self.flatFar)]
        }
        XCTAssertEqual(result.counted, 0)
        XCTAssertFalse(result.passed)
    }

    func testPhotoOfTwoPeopleUpCloseFails() {
        var decision = FaceDecision()
        let result = run(&decision, seconds: 3) { _ in [self.face(x: 0.1, Self.flatClose), self.face(x: 0.6, Self.flatClose)] }
        XCTAssertEqual(result.verdicts, [.flat, .flat])
        XCTAssertFalse(result.passed)
    }

    func testRealFaceNextToAPhotoFails() {
        var decision = FaceDecision()
        let result = run(&decision, seconds: 3) { _ in [self.face(x: 0.1, Self.liveClose), self.face(x: 0.6, Self.flatClose)] }
        XCTAssertFalse(result.passed)
    }

    // Depth on a real face fails most frames when it turns or moves; the
    // half-second memory keeps the face counted through runs of failures
    // longer than the hold's blink allowance.
    func testDepthFlickerDoesNotBreakTheHold() {
        var decision = FaceDecision()
        let result = run(&decision, seconds: 2) { i in
            let second = i % 12 == 0 ? Self.liveClose : Self.flatClose
            return [self.face(x: 0.1, Self.liveClose), self.face(x: 0.6, second)]
        }
        XCTAssertTrue(result.passed)
    }

    func testDepthFailingLongerThanTheMemoryDropsTheFace() {
        var decision = FaceDecision()
        run(&decision, seconds: 0.5) { _ in [self.face(x: 0.1, Self.liveClose), self.face(x: 0.6, Self.liveClose)] }
        let result = run(&decision, from: 0.5, seconds: 0.8) { _ in [self.face(x: 0.1, Self.liveClose), self.face(x: 0.6, Self.flatClose)] }
        XCTAssertEqual(result.counted, 1)
    }

    func testFastMotionCountsAsMoving() {
        var decision = FaceDecision()
        let result = run(&decision, seconds: 1) { i in
            [self.face(x: 0.1, Self.liveClose), self.face(x: CGFloat(i % 2) * 0.4 + 0.2, Self.liveClose)]
        }
        XCTAssertEqual(result.verdicts.last, .moving)
        XCTAssertFalse(result.passed)
    }

    func testFirstSightingDoesNotCountYet() {
        var decision = FaceDecision()
        let result = decision.evaluate([face(x: 0.1, Self.liveClose)], at: start)
        XCTAssertEqual(result.verdicts, [.moving])
    }

    func testBlinkLengthGapKeepsTheHold() {
        var decision = FaceDecision()
        run(&decision, seconds: 1) { _ in [self.face(x: 0.1, Self.liveClose), self.face(x: 0.6, Self.liveClose)] }
        run(&decision, from: 1, seconds: 0.2) { _ in [self.face(x: 0.1, Self.liveClose)] }
        let result = run(&decision, from: 1.25, seconds: 0.4) { _ in [self.face(x: 0.1, Self.liveClose), self.face(x: 0.6, Self.liveClose)] }
        XCTAssertTrue(result.passed)
    }

    func testLeavingTheFrameRestartsTheHold() {
        var decision = FaceDecision()
        run(&decision, seconds: 1.2) { _ in [self.face(x: 0.1, Self.liveClose), self.face(x: 0.6, Self.liveClose)] }
        run(&decision, from: 1.2, seconds: 1) { _ in [self.face(x: 0.1, Self.liveClose)] }
        let result = run(&decision, from: 2.2, seconds: 0.5) { _ in [self.face(x: 0.1, Self.liveClose), self.face(x: 0.6, Self.liveClose)] }
        XCTAssertFalse(result.passed)
        XCTAssertLessThan(result.progress, 0.5)
    }

    func testDepthStallResetForgetsProgress() {
        var decision = FaceDecision()
        run(&decision, seconds: 1.2) { _ in [self.face(x: 0.1, Self.liveClose), self.face(x: 0.6, Self.liveClose)] }
        decision.reset()
        let result = decision.evaluate([face(x: 0.1, Self.liveClose), face(x: 0.6, Self.liveClose)], at: start.addingTimeInterval(1.3))
        XCTAssertEqual(result.progress, 0)
        XCTAssertEqual(result.verdicts, [.moving, .moving])
    }

    func testTinyDetectionsAreIgnored() {
        var decision = FaceDecision()
        let result = decision.evaluate([face(x: 0.1, size: 0.03, Self.liveClose)], at: start)
        XCTAssertEqual(result.verdicts, [.small])
    }

    // A large face with no measurable depth is a glossy screen up close;
    // a small one is a person beyond the sensor.
    func testMissingDepthCountsAsDistantOnlyWhenSmall() {
        let noDepth = DepthMetrics.unmeasured
        var decision = FaceDecision()
        let result = run(&decision, seconds: 0.2) { _ in
            [self.face(x: 0.1, size: 0.3, noDepth), self.face(x: 0.6, size: 0.1, noDepth)]
        }
        XCTAssertEqual(result.verdicts, [.flat, .distant])
    }

    func testPassStaysPassed() {
        var decision = FaceDecision()
        run(&decision, seconds: 2) { _ in [self.face(x: 0.1, Self.liveClose), self.face(x: 0.6, Self.liveClose)] }
        let after = decision.evaluate([], at: start.addingTimeInterval(5))
        XCTAssertTrue(after.passed)
    }

    func testTwoDimensionalPathPassesOnCountAlone() {
        var decision = FaceDecision()
        var result = decision.evaluate(count: 2, at: start)
        for i in 1...50 {
            result = decision.evaluate(count: 2, at: start.addingTimeInterval(Double(i) / Self.fps))
        }
        XCTAssertTrue(result.passed)
    }
}
