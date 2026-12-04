import CoreGraphics
import CoreVideo

// Liveness metrics for one face region of a TrueDepth depth map, all in
// meters. Pure function of the buffer, so tests drive it with synthetic maps.
struct DepthMetrics: Equatable {
    var residual: Float
    var bump: Float
    var distance: Float?

    static let unmeasured = DepthMetrics(residual: 0, bump: 0, distance: nil)

    // Two liveness metrics for a face region, both in meters:
    // - residual: robust deviation from the best-fit plane. Separates a 3D
    //   face from any flat surface at any tilt.
    // - bump: median depth of the periphery minus the center. Positive
    //   when the region bulges toward the camera, as a nose does.
    // `normRect` is normalized with a top-left origin, matching buffer rows.
    // `distance` is the median depth (meters) of the region, nil when too
    // little valid depth was found to measure.
    static func measure(in normRect: CGRect, depth: CVPixelBuffer) -> DepthMetrics {
        CVPixelBufferLockBaseAddress(depth, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(depth, .readOnly) }

        guard let base = CVPixelBufferGetBaseAddress(depth) else { return .unmeasured }
        let width = CVPixelBufferGetWidth(depth)
        let height = CVPixelBufferGetHeight(depth)
        let rowBytes = CVPixelBufferGetBytesPerRow(depth)
        let format = CVPixelBufferGetPixelFormatType(depth)

        // Central region only, so background pixels at the box edges don't
        // inflate the residual of a flat photo.
        let inset = normRect.insetBy(
            dx: normRect.width * 0.2,
            dy: normRect.height * 0.2
        )
        let x0 = max(0, Int(inset.minX * CGFloat(width)))
        let x1 = min(width - 1, Int(inset.maxX * CGFloat(width)))
        let y0 = max(0, Int(inset.minY * CGFloat(height)))
        let y1 = min(height - 1, Int(inset.maxY * CGFloat(height)))
        guard x1 > x0, y1 > y0 else { return .unmeasured }

        // 9x9 sample grid: (x, y, depth) triples for the plane fit.
        var samples: [(x: Float, y: Float, z: Float)] = []
        let steps = 8
        for iy in 0...steps {
            let y = y0 + (y1 - y0) * iy / steps
            let row = base.advanced(by: y * rowBytes)
            for ix in 0...steps {
                let x = x0 + (x1 - x0) * ix / steps
                var v: Float
                switch format {
                case kCVPixelFormatType_DepthFloat32, kCVPixelFormatType_DisparityFloat32:
                    v = row.assumingMemoryBound(to: Float32.self)[x]
                case kCVPixelFormatType_DepthFloat16, kCVPixelFormatType_DisparityFloat16:
                    v = Float(row.assumingMemoryBound(to: Float16.self)[x])
                default:
                    return .unmeasured
                }
                // Disparity is 1/meters; convert so the threshold is metric.
                if format == kCVPixelFormatType_DisparityFloat32 || format == kCVPixelFormatType_DisparityFloat16 {
                    v = v > 0 ? 1 / v : .nan
                }
                if v.isFinite {
                    samples.append((Float(ix) / Float(steps), Float(iy) / Float(steps), v))
                }
            }
        }
        guard samples.count > 8 else { return .unmeasured }

        // Background rejection: keep only the contiguous surface around the
        // median depth. At steep angles a face box can hang past a screen's
        // edge, and far background samples fake both metrics.
        let sorted = samples.map(\.z).sorted()
        let median = sorted[sorted.count / 2]
        samples.removeAll { abs($0.z - median) > 0.15 }
        guard samples.count > 20 else { return .unmeasured }
        let distance = median

        // Least-squares plane z = a*x + b*y + c via the 3x3 normal equations.
        let n = Float(samples.count)
        var sx: Float = 0, sy: Float = 0, sz: Float = 0
        var sxx: Float = 0, syy: Float = 0, sxy: Float = 0
        var sxz: Float = 0, syz: Float = 0
        for s in samples {
            sx += s.x; sy += s.y; sz += s.z
            sxx += s.x * s.x; syy += s.y * s.y; sxy += s.x * s.y
            sxz += s.x * s.z; syz += s.y * s.z
        }
        let det = sxx * (syy * n - sy * sy)
            - sxy * (sxy * n - sy * sx)
            + sx * (sxy * sy - syy * sx)
        guard abs(det) > .ulpOfOne else { return DepthMetrics(residual: 0, bump: 0, distance: distance) }
        let a = (sxz * (syy * n - sy * sy)
            - sxy * (syz * n - sy * sz)
            + sx * (syz * sy - syy * sz)) / det
        let b = (sxx * (syz * n - sy * sz)
            - sxz * (sxy * n - sx * sy)
            + sx * (sxy * sz - syz * sx)) / det
        let c = (sxx * (syy * sz - syz * sy)
            - sxy * (sxy * sz - syz * sx)
            + sxz * (sxy * sy - syy * sx)) / det

        // Robust residual: MAD-based sigma, not RMS. Specular noise on a
        // glossy screen shows up as scattered spikes that inflate RMS; the
        // median deviation ignores them while a face's broad smooth curvature
        // still registers.
        let deviations = samples.map { abs($0.z - (a * $0.x + b * $0.y + c)) }.sorted()
        let residual = 1.4826 * deviations[deviations.count / 2]

        // Convexity: periphery median depth minus center median depth. Grid
        // coords are normalized [0, 1]; the center block is the middle third.
        // Medians for the same spike-immunity reason.
        var center: [Float] = []
        var ring: [Float] = []
        for s in samples {
            if s.x > 0.33, s.x < 0.67, s.y > 0.33, s.y < 0.67 {
                center.append(s.z)
            } else {
                ring.append(s.z)
            }
        }
        guard !center.isEmpty, !ring.isEmpty else { return DepthMetrics(residual: residual, bump: 0, distance: distance) }
        let bump = ring.sorted()[ring.count / 2] - center.sorted()[center.count / 2]
        return DepthMetrics(residual: residual, bump: bump, distance: distance)
    }
}
