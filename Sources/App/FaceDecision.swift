import CoreGraphics
import Foundation

// One detected face in a frame: its rect in normalized top-left-origin
// buffer coordinates, and the depth metrics of its region on TrueDepth
// hardware (nil on the 2D path).
struct FaceReading {
    var rect: CGRect
    var depth: DepthMetrics?
}

// How one face was judged in one frame.
enum FaceVerdict: String {
    case small = "SMALL"   // below the size floor, ignored
    case moving = "MOVE"   // no match in the previous frame within drift
    case live = "PASS"     // depth verified within the liveness memory
    case distant = "FAR"   // beyond depth range, counts alongside a live face
    case flat = "FAIL"     // in range and not verified as 3D
}

// The pass decision for the face check, frame by frame, as a pure state
// machine: no camera, no clock of its own. Pass requires `requiredFaces`
// faces held for `holdDuration` of continuous video. On TrueDepth hardware
// each face within depth range must also deviate from a flat plane, which
// rejects faces shown on photos and screens; faces beyond that range (a
// person standing back) count without it, as long as one face in range
// passes.
struct FaceDecision {
    static let requiredFaces = 2
    // Normalized face extent below which a detection is ignored. Low enough
    // for a person a few meters behind the phone's owner.
    static let minFaceExtent: CGFloat = 0.05
    static let holdDuration: TimeInterval = 1.5
    // Longest gap in qualifying frames the hold survives. A blink, a blurred
    // frame or a dropped buffer is shorter than this; losing a face for real
    // is longer, and starts the hold over.
    static let holdGrace: TimeInterval = 0.35
    // Minimum deviation (meters) of a face region from its best-fit
    // plane. A tilted screen has depth spread but is still planar; a real
    // face has a nose. Screens and photos land near sensor noise.
    static let minDepthResidual: Float = 0.004
    // Minimum convexity (meters): how much closer the face's center sits than
    // its periphery. Real noses bulge toward the camera; flat and waved
    // screens don't, and curved photos rarely bulge in the right place.
    static let minDepthBump: Float = 0.005
    // Max frame-to-frame drift (normalized) for a face to count. Fast motion
    // smears depth/video alignment into fake curvature; a smear needs speed,
    // and speed means drift. Still-but-flat surfaces fail the metrics anyway,
    // so this only has to catch a swing fast enough to smear a frame, not
    // ordinary hand shake.
    static let maxDrift: CGFloat = 0.08
    // Distance (meters) past which a face is not held to the depth metrics.
    // TrueDepth on an iPhone 18 Pro still resolves a nose at about 1.9 m;
    // the margin keeps a person standing further back from depending on
    // its noisiest readings. A face with too little depth to measure is
    // treated as distant only when it is also small, so a large glossy
    // screen that scatters the sensor still fails.
    static let livenessRange: Float = 1.5
    static let distantFaceExtent: CGFloat = 0.15
    // How long a face keeps counting after its last depth pass. Depth on a
    // moving or partly turned face flickers between pass and fail frame to
    // frame; requiring every frame to pass makes a two-face hold rare.
    static let livenessMemory: TimeInterval = 0.5

    struct Result {
        var verdicts: [FaceVerdict]
        var counted: Int
        var progress: Double
        var passed: Bool
    }

    private struct Track {
        var center: CGPoint
        var lastLive: Date?
    }

    private var tracks: [Track] = []
    // Qualifying time banked so far, and when the last qualifying frame
    // arrived. Only time between two qualifying frames is banked, so a gap
    // never counts toward the hold.
    private var heldDuration: TimeInterval = 0
    private var lastQualifyingFrame: Date?
    private(set) var passed = false

    // Depth path: every face carries depth metrics.
    mutating func evaluate(_ faces: [FaceReading], at now: Date) -> Result {
        var verdicts: [FaceVerdict] = []
        var qualifying = 0
        var liveInRange = 0
        var next: [Track] = []
        for face in faces {
            // Face height can land on either buffer axis depending on the
            // sensor's native orientation; use the larger extent.
            let extent = max(face.rect.width, face.rect.height)
            guard extent >= Self.minFaceExtent else {
                verdicts.append(.small)
                continue
            }
            let metrics = face.depth ?? .unmeasured
            let solid = metrics.residual >= Self.minDepthResidual && metrics.bump >= Self.minDepthBump
            let distant = metrics.distance.map { $0 > Self.livenessRange } ?? (extent < Self.distantFaceExtent)

            // Stability: the face must match one from the previous frame
            // within the drift limit. First sighting doesn't count yet.
            let center = CGPoint(x: face.rect.midX, y: face.rect.midY)
            let gap = { (track: Track) in hypot(track.center.x - center.x, track.center.y - center.y) }
            let match = tracks
                .filter { gap($0) <= Self.maxDrift }
                .min { gap($0) < gap($1) }
            let lastLive = solid ? now : match?.lastLive
            next.append(Track(center: center, lastLive: lastLive))
            let live = lastLive.map { now.timeIntervalSince($0) <= Self.livenessMemory } ?? false

            let verdict: FaceVerdict = match == nil ? .moving : live ? .live : distant ? .distant : .flat
            verdicts.append(verdict)
            if verdict == .live || verdict == .distant { qualifying += 1 }
            if verdict == .live && !distant { liveInRange += 1 }
        }
        tracks = next
        // Distant faces only count alongside a face the depth check verified,
        // so a photo held out of depth range cannot stand in for everyone.
        let counted = liveInRange > 0 ? qualifying : 0
        return hold(counted: counted, verdicts: verdicts, at: now)
    }

    // 2D path: faces already filtered by size, no depth to judge.
    mutating func evaluate(count: Int, at now: Date) -> Result {
        hold(counted: count, verdicts: [], at: now)
    }

    // Depth stopped arriving: nothing seen so far can be trusted.
    mutating func reset() {
        tracks = []
        heldDuration = 0
        lastQualifyingFrame = nil
    }

    // The hold banks qualifying time rather than measuring elapsed time since
    // it began, so a gap shorter than `holdGrace` pauses it and anything
    // longer clears it. Resetting on the first imperfect frame would make a
    // blink cost the whole hold and force both people to hold unnaturally
    // still.
    private mutating func hold(counted: Int, verdicts: [FaceVerdict], at now: Date) -> Result {
        if counted >= Self.requiredFaces {
            if let gap = lastQualifyingFrame.map({ now.timeIntervalSince($0) }) {
                heldDuration = gap <= Self.holdGrace ? heldDuration + gap : 0
            }
            lastQualifyingFrame = now
        } else if let last = lastQualifyingFrame, now.timeIntervalSince(last) > Self.holdGrace {
            heldDuration = 0
            lastQualifyingFrame = nil
        }
        if heldDuration >= Self.holdDuration { passed = true }
        return Result(
            verdicts: verdicts,
            counted: counted,
            progress: min(1, heldDuration / Self.holdDuration),
            passed: passed
        )
    }
}
