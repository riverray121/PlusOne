import SwiftUI
import AVFoundation

// The unlock flow for one request: gate check, live two-face check, grant.
struct CaptureView: View {
    let target: UnlockTarget

    @EnvironmentObject private var appState: AppState
    @Environment(\.dismiss) private var dismiss
    @StateObject private var faceCheck = FaceCheck()

    private enum Phase: Equatable {
        case refused(SessionManager.GateResult)
        case camera
        case granted
    }
    @State private var phase: Phase = .camera
    @State private var grantError = false

    var body: some View {
        NavigationStack {
            Group {
                switch phase {
                case .camera:
                    cameraView
                case .granted:
                    grantedView
                case .refused(let gate):
                    refusalView(for: gate)
                }
            }
            .navigationTitle(phase == .granted ? "" : "Unlock")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if phase != .granted {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") { dismiss() }
                    }
                }
            }
        }
        .onAppear {
            let gate = SessionManager.shared.gateCheck(for: target)
            DiagLog.log("capture: opened for \(target.displayNoun), gate=\(gate)")
            guard gate == .allowed else {
                phase = .refused(gate)
                return
            }
            faceCheck.savesPhoto = SharedStore.shared.saveSelfiesEnabled
            faceCheck.start()
        }
        .onDisappear {
            DiagLog.log("capture: closed")
            faceCheck.stop()
        }
        .onChange(of: faceCheck.passed) { passed in
            if passed { grant() }
        }
        .onChange(of: faceCheck.capturedPhoto) { photo in
            if let photo { SelfieSaver.save(photo) }
        }
    }

    // MARK: Camera

    private var cameraView: some View {
        VStack(spacing: 16) {
            ZStack {
                CameraPreview(faceCheck: faceCheck)
                .clipShape(RoundedRectangle(cornerRadius: 20))
                if faceCheck.cameraUnavailable {
                    VStack(spacing: 8) {
                        Image(systemName: "video.slash")
                            .font(.largeTitle)
                        Text("Camera unavailable")
                    }
                    .foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            VStack(spacing: 8) {
                Label(
                    "\(faceCheck.validFaceCount) of \(FaceDecision.requiredFaces) people in frame",
                    systemImage: faceCheck.validFaceCount >= FaceDecision.requiredFaces ? "person.2.fill" : "person.2"
                )
                .font(.headline)
                .foregroundStyle(faceCheck.validFaceCount >= FaceDecision.requiredFaces ? .green : .primary)

                ProgressView(value: faceCheck.progress)
                    .tint(.green)

                Text("Hold the phone still with both of you in view.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)

                if faceCheck.depthStalled {
                    Label("The depth camera stopped responding. Restart your phone, then try again.", systemImage: "exclamationmark.triangle.fill")
                        .font(.footnote)
                        .foregroundStyle(.orange)
                        .multilineTextAlignment(.center)
                } else if faceCheck.depthActive {
                    Label("Depth check on: faces on photos or screens don't count.", systemImage: "cube.transparent")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                #if DEBUG
                if !faceCheck.debugDepthInfo.isEmpty {
                    Text(faceCheck.debugDepthInfo)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                #endif
            }
            .padding(.horizontal)

            #if targetEnvironment(simulator)
            // Simulator has no camera; this stub exists only for flow testing
            // and cannot be compiled into a device build.
            Button("Simulate two-face pass") { grant() }
                .buttonStyle(.borderedProminent)
            #endif
        }
        .padding()
        .alert("Couldn't start the session", isPresented: $grantError) {
            Button("OK") { dismiss() }
        } message: {
            Text("Screen Time monitoring refused the request. Try again.")
        }
    }

    // MARK: Granted

    private var grantedView: some View {
        VStack(spacing: 20) {
            Spacer()
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 72))
                .foregroundStyle(.green)
            Text("You're in")
                .font(.largeTitle.bold())
            Text("Return to your app. It's unlocked for \(durationLabel(SessionManager.shared.rule(containing: target)?.durationMinutes ?? 5)) of use, then locks itself.")
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
            Spacer()
            Button {
                dismiss()
            } label: {
                Text("Done")
                    .font(.headline)
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
        }
        .padding(24)
    }

    // MARK: Refusals

    @ViewBuilder
    private func refusalView(for gate: SessionManager.GateResult) -> some View {
        switch gate {
        case .allowed:
            EmptyView()
        case .coolingDown(let remaining):
            refusalView(
                icon: "hourglass",
                title: "Cooling down",
                message: "Next unlock available in \(durationLabel(Self.minutesUp(remaining)))."
            )
        case .capReached(let cap):
            refusalView(
                icon: "calendar.badge.exclamationmark",
                title: "Daily cap reached",
                message: "You've used all \(cap) unlock sessions today."
            )
        case .sessionActive:
            refusalView(
                icon: "lock.open",
                title: "Already unlocked",
                message: "This item has an active session. Open it directly."
            )
        }
    }

    private func refusalView(icon: String, title: String, message: String) -> some View {
        VStack(spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 48))
                .foregroundStyle(.secondary)
            Text(title).font(.title3.bold())
            Text(message)
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
        }
        .padding()
    }

    // MARK: Grant

    private func grant() {
        faceCheck.stop()
        // Screen Time calls are cross-process and can block for seconds;
        // keep them off the main thread so the UI stays responsive.
        Task.detached(priority: .userInitiated) {
            do {
                try SessionManager.shared.startSession(for: target)
                DiagLog.log("capture: unlock granted")
                await MainActor.run {
                    appState.refresh()
                    phase = .granted
                }
            } catch {
                DiagLog.log("capture: unlock grant failed: \(error)")
                await MainActor.run { grantError = true }
            }
        }
    }

    private static func minutesUp(_ seconds: TimeInterval) -> Int {
        max(1, Int((seconds / 60).rounded(.up)))
    }
}

// Thin wrapper exposing the capture session's preview layer to SwiftUI.
// FaceCheck owns the preview rotation; this view hands it the layer and, for
// the iOS 16 fallback, the interface orientation as the scene rotates.
struct CameraPreview: UIViewRepresentable {
    let faceCheck: FaceCheck

    final class PreviewView: UIView {
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
        var previewLayer: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
        weak var faceCheck: FaceCheck?
        private var startObserver: NSObjectProtocol?

        // The preview connection only exists once the session is configured,
        // which happens off-main after the first layout; reapply then.
        func observeSessionStart(_ session: AVCaptureSession) {
            startObserver = NotificationCenter.default.addObserver(
                forName: .AVCaptureSessionDidStartRunning, object: session, queue: .main
            ) { [weak self] _ in self?.applyOrientation() }
        }

        deinit {
            if let startObserver { NotificationCenter.default.removeObserver(startObserver) }
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            applyOrientation()
        }

        private func applyOrientation() {
            guard let faceCheck else { return }
            if let orientation = window?.windowScene?.interfaceOrientation {
                faceCheck.updateInterfaceOrientation(orientation)
            }
            faceCheck.reapplyPreviewAngle()
        }
    }

    func makeUIView(context: Context) -> PreviewView {
        let view = PreviewView()
        view.previewLayer.session = faceCheck.session
        view.previewLayer.videoGravity = .resizeAspectFill
        view.faceCheck = faceCheck
        view.observeSessionStart(faceCheck.session)
        faceCheck.attachPreview(view.previewLayer)
        return view
    }

    func updateUIView(_ uiView: PreviewView, context: Context) {}
}
