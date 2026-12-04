import CoreGraphics
import CoreVideo
import XCTest

// The 3D liveness math on synthetic depth maps: faces must pass, flat and
// tilted surfaces must fail, in every pixel format the sensor delivers.
final class DepthMetricsTests: XCTestCase {
    private static let width = 480
    private static let height = 640
    private static let faceRect = CGRect(x: 0.3, y: 0.3, width: 0.4, height: 0.3)

    // Builds a map where `depth(x, y)` gives meters at normalized coordinates.
    private func map(format: OSType = kCVPixelFormatType_DepthFloat32, _ depth: (CGFloat, CGFloat) -> Float) -> CVPixelBuffer {
        var buffer: CVPixelBuffer?
        CVPixelBufferCreate(nil, Self.width, Self.height, format, nil, &buffer)
        let pixels = buffer!
        CVPixelBufferLockBaseAddress(pixels, [])
        let base = CVPixelBufferGetBaseAddress(pixels)!
        let rowBytes = CVPixelBufferGetBytesPerRow(pixels)
        let disparity = format == kCVPixelFormatType_DisparityFloat32 || format == kCVPixelFormatType_DisparityFloat16
        let half = format == kCVPixelFormatType_DepthFloat16 || format == kCVPixelFormatType_DisparityFloat16
        for y in 0..<Self.height {
            let row = base.advanced(by: y * rowBytes)
            for x in 0..<Self.width {
                let meters = depth(CGFloat(x) / CGFloat(Self.width), CGFloat(y) / CGFloat(Self.height))
                let value = disparity ? (meters.isFinite ? 1 / meters : 0) : meters
                if half {
                    row.assumingMemoryBound(to: Float16.self)[x] = Float16(value)
                } else {
                    row.assumingMemoryBound(to: Float32.self)[x] = value
                }
            }
        }
        CVPixelBufferUnlockBaseAddress(pixels, [])
        return pixels
    }

    // A face: a rounded bulge whose center (the nose) sits `relief` meters
    // closer than its edge, at `distance` meters, on a far background.
    private func faceDepth(distance: Float = 0.45, relief: Float = 0.03) -> (CGFloat, CGFloat) -> Float {
        { x, y in
            let rect = Self.faceRect
            guard rect.contains(CGPoint(x: x, y: y)) else { return 2.5 }
            let dx = Float((x - rect.midX) / (rect.width / 2))
            let dy = Float((y - rect.midY) / (rect.height / 2))
            let r2 = min(1, dx * dx + dy * dy)
            return distance - relief * (1 - r2)
        }
    }

    private func passes(_ metrics: DepthMetrics) -> Bool {
        metrics.residual >= FaceDecision.minDepthResidual && metrics.bump >= FaceDecision.minDepthBump
    }

    func testRealFacePasses() {
        let metrics = DepthMetrics.measure(in: Self.faceRect, depth: map(faceDepth()))
        XCTAssertTrue(passes(metrics), "\(metrics)")
        XCTAssertEqual(metrics.distance ?? 0, 0.43, accuracy: 0.03)
    }

    func testFaceFurtherBackStillPasses() {
        let metrics = DepthMetrics.measure(in: Self.faceRect, depth: map(faceDepth(distance: 1.2, relief: 0.025)))
        XCTAssertTrue(passes(metrics), "\(metrics)")
    }

    func testFlatPhotoFails() {
        let metrics = DepthMetrics.measure(in: Self.faceRect, depth: map { _, _ in 0.45 })
        XCTAssertFalse(passes(metrics), "\(metrics)")
    }

    func testTiltedScreenFails() {
        let metrics = DepthMetrics.measure(in: Self.faceRect, depth: map { x, y in 0.4 + Float(x) * 0.2 + Float(y) * 0.1 })
        XCTAssertFalse(passes(metrics), "\(metrics)")
    }

    func testConcaveSurfaceFails() {
        let metrics = DepthMetrics.measure(in: Self.faceRect, depth: map(faceDepth(relief: -0.03)))
        XCTAssertFalse(passes(metrics), "\(metrics)")
    }

    func testNoDepthIsUnmeasured() {
        let metrics = DepthMetrics.measure(in: Self.faceRect, depth: map { _, _ in .nan })
        XCTAssertEqual(metrics, .unmeasured)
    }

    func testFaceBoxHangingOffTheFrameIsClipped() {
        let rect = CGRect(x: 0.85, y: 0.3, width: 0.4, height: 0.3)
        let metrics = DepthMetrics.measure(in: rect, depth: map { _, _ in 0.45 })
        XCTAssertFalse(passes(metrics))
    }

    func testEveryPixelFormatAgrees() {
        for format in [kCVPixelFormatType_DepthFloat16, kCVPixelFormatType_DisparityFloat32, kCVPixelFormatType_DisparityFloat16] {
            XCTAssertTrue(passes(DepthMetrics.measure(in: Self.faceRect, depth: map(format: format, faceDepth()))), "format \(format)")
            XCTAssertFalse(passes(DepthMetrics.measure(in: Self.faceRect, depth: map(format: format) { _, _ in 0.45 })), "format \(format)")
        }
    }
}
