import AVFoundation
import UIKit
import Vision

// Live two-face verification: runs the camera and feeds each frame's faces
// to FaceDecision, which owns the pass rules. Frames never leave the
// capture pipeline; with `savesPhoto` on, the pass also triggers one
// full-resolution still, published as `capturedPhoto` for the owner to store.
//
// Rotation: video and depth buffers are pinned to the sensor's native
// orientation, which differs between camera modules and is not assumed. On
// iOS 17+ a RotationCoordinator supplies the preview and capture angles for
// the actual device.
//
// Depth path: faces come from AVCaptureMetadataOutput, whose rects convert
// into video-buffer pixel space via outputRectConverted, the same space the
// depth map is aligned to because both connections share one rotation.
// 2D path (no TrueDepth: Macs, older devices): Vision detection only.
final class FaceCheck: NSObject, ObservableObject {
    // No depth frame for this long while video keeps arriving means the
    // depth camera has stopped; the check reports it instead of freezing.
    static let depthStallTimeout: TimeInterval = 2

    @Published var validFaceCount = 0
    @Published var progress: Double = 0
    @Published var passed = false
    @Published var cameraUnavailable = false
    @Published var depthActive = false
    @Published var depthStalled = false
    // JPEG of the still taken at the pass. Only set when `savesPhoto` was on
    // before `start()`.
    @Published var capturedPhoto: Data?
    var savesPhoto = false
    #if DEBUG
    // Per-face depth metrics, for threshold tuning on device.
    @Published var debugDepthInfo = ""
    #endif

    let session = AVCaptureSession()
    private let videoOutput = AVCaptureVideoDataOutput()
    private let depthOutput = AVCaptureDepthDataOutput()
    private let metadataOutput = AVCaptureMetadataOutput()
    private let photoOutput = AVCapturePhotoOutput()
    // A still in flight when stop() is called: stopping the session would
    // cancel it, so the stop waits for the photo callback.
    private var photoPending = false
    private var stopAfterPhoto = false
    private var synchronizer: AVCaptureDataOutputSynchronizer?
    // Shared by every FaceCheck, so one unlock screen's session stop always
    // finishes before the next screen's session starts. Two capture
    // sessions contending for the TrueDepth camera can wedge it.
    private static let captureQueue = DispatchQueue(label: "com.riverray.plusone.facecheck")
    private let processingQueue = FaceCheck.captureQueue
    private var isProcessing = false
    // processingQueue's copy of `passed`. The published property is written on
    // the main queue for the UI; frame callbacks read this one so no value
    // crosses threads unsynchronized.
    private var hasPassed = false
    // Pass rules and their state. Owned by processingQueue.
    private var decision = FaceDecision()
    // Last synchronized frame that carried depth, or the first video frame
    // while none has. Owned by processingQueue, as is depthStalledReported.
    private var lastDepthFrame: Date?
    private var depthStalledReported = false
    // Face readings are logged at most once a second. Owned by
    // processingQueue.
    private var lastFaceLog = Date.distantPast

    // Video arriving without depth. Every such frame is skipped, so without
    // this the count would sit frozen at its last value.
    private func reportDepthStallIfNeeded(now: Date) {
        guard let last = lastDepthFrame else {
            lastDepthFrame = now
            return
        }
        guard !depthStalledReported, now.timeIntervalSince(last) > Self.depthStallTimeout else { return }
        depthStalledReported = true
        DiagLog.log("camera: depth stalled, no depth for \(Int(now.timeIntervalSince(last))) s")
        decision.reset()
        DispatchQueue.main.async {
            self.depthStalled = true
            self.validFaceCount = 0
            self.progress = 0
        }
    }
    // Clockwise rotation (degrees) that makes a native buffer upright, used
    // for the 2D path's Vision orientation and the still's connection. Owned
    // by processingQueue; the depth path works in buffer space and never
    // reads it.
    private var captureAngle: CGFloat = 90
    // iOS 16 Vision orientation per interface orientation, used while no
    // rotation coordinator runs. Owned by processingQueue.
    private var legacyExif: CGImagePropertyOrientation?

    // Main-queue state for the iOS 17+ rotation coordinator, which needs both
    // the configured device and the preview layer.
    private var device: AVCaptureDevice?
    private weak var previewLayer: AVCaptureVideoPreviewLayer?
    private var rotationCoordinator: AnyObject?
    private var rotationObservations: [NSKeyValueObservation] = []

    // Called on the main queue once the preview view exists.
    func attachPreview(_ layer: AVCaptureVideoPreviewLayer) {
        previewLayer = layer
        startRotationCoordinatorIfReady()
    }

    // iOS 16 fallback: derive the angles from the interface orientation,
    // assuming a landscape-native front sensor. Called on the main queue.
    func updateInterfaceOrientation(_ orientation: UIInterfaceOrientation) {
        guard rotationCoordinator == nil else { return }
        // Interface landscape names are the reverse of device landscape
        // names, which is why interface landscapeLeft pairs with upMirrored.
        let angle: CGFloat
        let exif: CGImagePropertyOrientation
        switch orientation {
        case .portraitUpsideDown: angle = 270; exif = .rightMirrored
        case .landscapeLeft: angle = 180; exif = .upMirrored
        case .landscapeRight: angle = 0; exif = .downMirrored
        default: angle = 90; exif = .leftMirrored
        }
        applyPreviewAngle(angle)
        processingQueue.async {
            self.captureAngle = angle
            self.legacyExif = exif
        }
    }

    // Reapplies the current preview angle; the preview connection only
    // exists once the session is configured.
    func reapplyPreviewAngle() {
        if #available(iOS 17.0, *),
           let coordinator = rotationCoordinator as? AVCaptureDevice.RotationCoordinator {
            applyPreviewAngle(coordinator.videoRotationAngleForHorizonLevelPreview)
        }
    }

    private func applyPreviewAngle(_ angle: CGFloat) {
        previewLayer?.connection?.apply(rotationAngle: angle)
    }

    private func startRotationCoordinatorIfReady() {
        guard #available(iOS 17.0, *),
              rotationCoordinator == nil,
              let device, let previewLayer
        else { return }
        let coordinator = AVCaptureDevice.RotationCoordinator(device: device, previewLayer: previewLayer)
        rotationCoordinator = coordinator
        rotationObservations = [
            coordinator.observe(\.videoRotationAngleForHorizonLevelPreview, options: [.initial, .new]) { [weak self] coordinator, _ in
                self?.applyPreviewAngle(coordinator.videoRotationAngleForHorizonLevelPreview)
            },
            coordinator.observe(\.videoRotationAngleForHorizonLevelCapture, options: [.initial, .new]) { [weak self] coordinator, _ in
                let angle = coordinator.videoRotationAngleForHorizonLevelCapture
                self?.processingQueue.async {
                    self?.captureAngle = angle
                    self?.legacyExif = nil
                }
            },
        ]
    }

    func start() {
        DiagLog.log("camera: start requested")
        processingQueue.async { [self] in
            configureIfNeeded()
            if !session.isRunning { session.startRunning() }
            DiagLog.log("camera: running=\(session.isRunning) depth=\(synchronizer != nil)")
        }
    }

    func stop() {
        DiagLog.log("camera: stop requested")
        processingQueue.async { [self] in
            if photoPending {
                stopAfterPhoto = true
            } else if session.isRunning {
                session.stopRunning()
            }
            DiagLog.log("camera: stopped=\(!session.isRunning)")
        }
    }

    // MARK: Configuration

    private var configured = false
    private func configureIfNeeded() {
        guard !configured else { return }
        configured = true

        // Prefer TrueDepth for the liveness check; fall back to any camera.
        let trueDepth = AVCaptureDevice.default(.builtInTrueDepthCamera, for: .video, position: .front)
        let device = trueDepth
            ?? AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .front)
            ?? AVCaptureDevice.default(for: .video)
        guard let device,
              let input = try? AVCaptureDeviceInput(device: device),
              session.canAddInput(input)
        else {
            DispatchQueue.main.async { self.cameraUnavailable = true }
            return
        }

        session.beginConfiguration()
        session.sessionPreset = .vga640x480
        session.addInput(input)
        videoOutput.alwaysDiscardsLateVideoFrames = true
        if session.canAddOutput(videoOutput) { session.addOutput(videoOutput) }

        var useDepth = false
        if trueDepth != nil,
           session.canAddOutput(depthOutput),
           session.canAddOutput(metadataOutput) {
            session.addOutput(depthOutput)
            depthOutput.isFilteringEnabled = true
            session.addOutput(metadataOutput)
            if depthOutput.connection(with: .depthData) != nil,
               metadataOutput.availableMetadataObjectTypes.contains(.face) {
                metadataOutput.metadataObjectTypes = [.face]
                useDepth = true
            } else {
                session.removeOutput(depthOutput)
                session.removeOutput(metadataOutput)
            }
        }

        // Data outputs physically rotate their buffers, and the default angle
        // varies by camera module. Pinning both to 0 keeps the depth map
        // aligned with the video buffer and makes captureAngle the full
        // rotation to upright.
        if #available(iOS 17.0, *) {
            videoOutput.connection(with: .video)?.apply(rotationAngle: 0)
            if useDepth { depthOutput.connection(with: .depthData)?.apply(rotationAngle: 0) }
        }

        if useDepth {
            let sync = AVCaptureDataOutputSynchronizer(dataOutputs: [videoOutput, depthOutput, metadataOutput])
            sync.setDelegate(self, queue: processingQueue)
            synchronizer = sync
        } else {
            videoOutput.setSampleBufferDelegate(self, queue: processingQueue)
        }
        let photoAdded = savesPhoto && session.canAddOutput(photoOutput)
        if photoAdded { session.addOutput(photoOutput) }
        session.commitConfiguration()

        // The still size is a property of the active format, independent of
        // the 640x480 video preset. Read after commit, when the preset has
        // settled the format.
        if photoAdded,
           let largest = device.activeFormat.supportedMaxPhotoDimensions
            .max(by: { $0.width * $0.height < $1.width * $1.height }) {
            photoOutput.maxPhotoDimensions = largest
        }

        DispatchQueue.main.async {
            self.depthActive = useDepth
            self.device = device
            self.startRotationCoordinatorIfReady()
        }
    }

    // MARK: Result publishing

    private func publish(_ result: FaceDecision.Result) {
        if result.passed && !hasPassed {
            hasPassed = true
            DiagLog.log("camera: face check passed")
            capturePhotoIfEnabled()
        }
        DispatchQueue.main.async {
            self.validFaceCount = result.counted
            self.progress = result.progress
            if result.passed && !self.passed { self.passed = true }
        }
    }

    // MARK: Still capture

    private func capturePhotoIfEnabled() {
        guard photoOutput.connection(with: .video) != nil else { return }
        let settings = AVCapturePhotoSettings()
        settings.maxPhotoDimensions = photoOutput.maxPhotoDimensions
        photoOutput.connection(with: .video)?.apply(rotationAngle: captureAngle)
        photoPending = true
        photoOutput.capturePhoto(with: settings, delegate: self)
    }

    #if DEBUG
    // Refreshed at most twice a second so the values can be read and
    // screenshotted during threshold tuning.
    private var lastDebugUpdate = Date.distantPast
    private func updateDebug(_ lines: [String]) {
        let now = Date()
        guard now.timeIntervalSince(lastDebugUpdate) > 0.5 else { return }
        lastDebugUpdate = now
        let text = lines.enumerated()
            .map { "face\($0.offset + 1): \($0.element)" }
            .joined(separator: "\n")
        DispatchQueue.main.async { self.debugDepthInfo = text }
    }
    #endif

    // MARK: Depth path evaluation

    private func evaluateDepthPath(faces: [AVMetadataFaceObject], videoBuffer: CVPixelBuffer, depth: CVPixelBuffer) {
        let videoW = CGFloat(CVPixelBufferGetWidth(videoBuffer))
        let videoH = CGFloat(CVPixelBufferGetHeight(videoBuffer))
        guard videoW > 0, videoH > 0 else { return }

        let now = Date()
        let readings = Self.faceRects(faces: faces, videoBuffer: videoBuffer, videoOutput: videoOutput).map { rect in
            FaceReading(rect: rect, depth: DepthMetrics.measure(in: rect, depth: depth))
        }
        let result = decision.evaluate(readings, at: now)
        let lines = zip(readings, result.verdicts).map { reading, verdict in
            let metrics = reading.depth ?? .unmeasured
            return String(format: "%@ ext %.2f res %.1fmm bump %.1fmm %@",
                          verdict.rawValue, max(reading.rect.width, reading.rect.height),
                          metrics.residual * 1000, metrics.bump * 1000,
                          metrics.distance.map { String(format: "%.2fm", $0) } ?? "no depth")
        }
        if now.timeIntervalSince(lastFaceLog) >= 1 {
            lastFaceLog = now
            DiagLog.log("faces: counted=\(result.counted) [\(lines.joined(separator: "; "))]")
        }
        publish(result)
        #if DEBUG
        updateDebug(lines)
        #endif
    }


    // Face rects in normalized top-left-origin video-buffer coordinates,
    // shared by the aligned depth map. Landscape buffers use the metadata
    // faces through Apple's rect conversion. Portrait buffers (front cameras
    // whose sensor is not landscape-native) get faces from Vision on the
    // buffer itself, because outputRectConverted maps metadata rects as if
    // the buffer were landscape and lands them transposed.
    private static func faceRects(faces: [AVMetadataFaceObject], videoBuffer: CVPixelBuffer, videoOutput: AVCaptureVideoDataOutput) -> [CGRect] {
        let videoW = CGFloat(CVPixelBufferGetWidth(videoBuffer))
        let videoH = CGFloat(CVPixelBufferGetHeight(videoBuffer))
        guard videoW < videoH else {
            return faces.map { face in
                let pixelRect = videoOutput.outputRectConverted(fromMetadataOutputRect: face.bounds)
                return CGRect(
                    x: pixelRect.minX / videoW,
                    y: pixelRect.minY / videoH,
                    width: pixelRect.width / videoW,
                    height: pixelRect.height / videoH
                )
            }
        }
        let request = VNDetectFaceRectanglesRequest()
        try? VNImageRequestHandler(cvPixelBuffer: videoBuffer, orientation: .up).perform([request])
        // Vision's origin is bottom-left; buffer rows run top-down.
        return (request.results ?? []).map { face in
            let box = face.boundingBox
            return CGRect(x: box.minX, y: 1 - box.maxY, width: box.width, height: box.height)
        }
    }

    // MARK: 2D path evaluation

    private func detect2D(in pixelBuffer: CVPixelBuffer, orientation: CGImagePropertyOrientation) {
        guard !hasPassed, !isProcessing else { return }
        isProcessing = true

        let request = VNDetectFaceRectanglesRequest { [weak self] request, _ in
            guard let self else { return }
            let faces = (request.results as? [VNFaceObservation]) ?? []
            let valid = faces.filter { $0.boundingBox.height >= FaceDecision.minFaceExtent }
            self.publish(self.decision.evaluate(count: valid.count, at: Date()))
            self.isProcessing = false
        }
        let handler = VNImageRequestHandler(cvPixelBuffer: pixelBuffer, orientation: orientation)
        do {
            try handler.perform([request])
        } catch {
            isProcessing = false
        }
    }

}

extension FaceCheck: AVCapturePhotoCaptureDelegate {
    func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto, error: Error?) {
        let data = error == nil ? photo.fileDataRepresentation() : nil
        processingQueue.async { [self] in
            photoPending = false
            if stopAfterPhoto, session.isRunning { session.stopRunning() }
        }
        if let data {
            DispatchQueue.main.async { self.capturedPhoto = data }
        }
    }
}

extension AVCaptureConnection {
    // Rotates the connection's output clockwise by `angle` degrees (0, 90,
    // 180 or 270).
    func apply(rotationAngle angle: CGFloat) {
        if #available(iOS 17.0, *) {
            if isVideoRotationAngleSupported(angle) {
                videoRotationAngle = angle
            }
        } else if isVideoOrientationSupported {
            switch angle {
            case 0: videoOrientation = .landscapeRight
            case 180: videoOrientation = .landscapeLeft
            case 270: videoOrientation = .portraitUpsideDown
            default: videoOrientation = .portrait
            }
        }
    }
}

extension CGImagePropertyOrientation {
    // The orientation of a buffer that needs `angle` degrees of clockwise
    // rotation to display upright. Front-camera mirroring is ignored: a
    // mirrored face is still a face to the detector.
    init(clockwiseRotation angle: CGFloat) {
        switch angle {
        case 90: self = .right
        case 180: self = .down
        case 270: self = .left
        default: self = .up
        }
    }
}

// Depth path: synchronized video + depth + face metadata.
extension FaceCheck: AVCaptureDataOutputSynchronizerDelegate {
    func dataOutputSynchronizer(_ synchronizer: AVCaptureDataOutputSynchronizer, didOutput synchronizedDataCollection: AVCaptureSynchronizedDataCollection) {
        guard !hasPassed,
              let videoData = synchronizedDataCollection.synchronizedData(for: videoOutput) as? AVCaptureSynchronizedSampleBufferData,
              !videoData.sampleBufferWasDropped,
              let videoBuffer = CMSampleBufferGetImageBuffer(videoData.sampleBuffer)
        else { return }
        let now = Date()
        guard let depthData = synchronizedDataCollection.synchronizedData(for: depthOutput) as? AVCaptureSynchronizedDepthData,
              !depthData.depthDataWasDropped
        else {
            reportDepthStallIfNeeded(now: now)
            return
        }
        if lastDepthFrame == nil || depthStalledReported {
            if depthStalledReported { DiagLog.log("camera: depth resumed") }
            depthStalledReported = false
            DispatchQueue.main.async { self.depthStalled = false }
        }
        lastDepthFrame = now

        let faces = (synchronizedDataCollection.synchronizedData(for: metadataOutput) as? AVCaptureSynchronizedMetadataObjectData)?
            .metadataObjects.compactMap { $0 as? AVMetadataFaceObject } ?? []

        evaluateDepthPath(faces: faces, videoBuffer: videoBuffer, depth: depthData.depthData.depthDataMap)
    }
}

// 2D-only path: hardware without TrueDepth (older devices, Macs).
extension FaceCheck: AVCaptureVideoDataOutputSampleBufferDelegate {
    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        // A Mac's camera delivers upright landscape frames regardless of
        // window arrangement; on iPhone and iPad the rotation follows the
        // device.
        let orientation: CGImagePropertyOrientation =
            ProcessInfo.processInfo.isiOSAppOnMac
            ? .upMirrored
            : legacyExif ?? CGImagePropertyOrientation(clockwiseRotation: captureAngle)
        detect2D(in: pixelBuffer, orientation: orientation)
    }
}
