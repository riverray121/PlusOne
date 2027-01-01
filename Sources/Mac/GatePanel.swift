import AppKit
import SwiftUI

// The opening countdown, a break, or a spent allowance, on an opaque cover
// over the page area of the browser window, so the page is not readable
// while the toolbar and tabs stay usable. Shown only while the front tab is
// on a gated site that is not open; hidden the moment another app comes
// forward.
@MainActor
final class GatePanel {
    private var window: NSPanel?
    private let model = GateModel()

    private var follow: Timer?
    private var followed: (pid: pid_t, toolbar: CGFloat)?
    // When the shown panel was first found on a space other than the
    // active one, as after the browser window goes full screen.
    private var offSpaceSince: Date?
    // Window server number of the browser window the panel covers: the one
    // the browser reports as its front window, which need not be its
    // frontmost window (Safari's Settings window is not a browser window).
    private var tracked: CGWindowID?

    func show(name: String, status: SiteStatus, over contentFrame: CGRect?, pid: pid_t, toolbar: CGFloat) {
        model.name = name
        model.status = status
        followed = (pid, toolbar)
        let screen = NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) } ?? NSScreen.main
        let target = target(pid: pid, toolbar: toolbar, matching: contentFrame)
        guard let frame = target?.content ?? contentFrame ?? screen?.visibleFrame else { return }
        if window == nil {
            let window = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                                 backing: .buffered, defer: false)
            window.level = .floating
            window.isOpaque = true
            window.backgroundColor = .windowBackgroundColor
            window.hasShadow = false
            // Stays on the desktop it was shown on, so it slides away with
            // the browser when switching desktops instead of floating over
            // the transition; each time it is shown it joins the active
            // desktop or full-screen space.
            window.collectionBehavior = [.managed, .moveToActiveSpace, .fullScreenAuxiliary]
            window.isMovable = false
            window.contentView = NSHostingView(rootView: GateView(model: model))
            self.window = window
        }
        guard let window else { return }
        if window.frame != frame { window.setFrame(frame, display: true) }
        // Another window of the browser, such as its Settings, is in front
        // of the covered one; the panel stays out of its way.
        if target?.obstructed == true {
            window.orderOut(nil)
        } else if !window.isVisible, !Self.missionControlOpen() {
            window.orderFrontRegardless()
        }
        // A panel left on another space moves to this one once the browser's
        // window has been on screen here for a moment. The wait keeps a
        // desktop switch in progress from pulling the panel along.
        if window.isVisible, !window.isOnActiveSpace, target != nil {
            let since = offSpaceSince ?? Date()
            offSpaceSince = since
            if Date().timeIntervalSince(since) > 0.6 {
                offSpaceSince = nil
                window.orderOut(nil)
                window.orderFrontRegardless()
            }
        } else {
            offSpaceSince = nil
        }
        // Track the browser window while it moves or resizes.
        if follow == nil {
            follow = Timer.scheduledTimer(withTimeInterval: 1.0 / 30, repeats: true) { [weak self] _ in
                Task { @MainActor in self?.track() }
            }
        }
    }

    func hide() {
        offSpaceSince = nil
        tracked = nil
        window?.orderOut(nil)
        follow?.invalidate()
        follow = nil
        followed = nil
    }

    private func track() {
        guard let followed, let window else { return }
        // Mission Control shows windows as thumbnails; the gate would sit
        // apart from the browser's, so it steps aside until it closes.
        if Self.missionControlOpen() {
            if window.isVisible { window.orderOut(nil) }
            return
        }
        guard let target = target(pid: followed.pid, toolbar: followed.toolbar, matching: nil) else { return }
        if target.obstructed {
            if window.isVisible { window.orderOut(nil) }
            return
        }
        if !window.isVisible { window.orderFrontRegardless() }
        if window.frame != target.content { window.setFrame(target.content, display: true) }
    }

    // Mission Control covers a whole screen with a window above normal
    // windows: from macOS 27 a WindowManager window at layer 19, before it a
    // Dock window at layer 20. From macOS 27 the Dock keeps a screen-sized
    // window at layer 20 at all times, so only WindowManager's counts there.
    private static let missionControlOwner = ProcessInfo.processInfo.isOperatingSystemAtLeast(
        OperatingSystemVersion(majorVersion: 27, minorVersion: 0, patchVersion: 0)) ? "WindowManager" : "Dock"

    private static func missionControlOpen() -> Bool {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]]
        else { return false }
        let screens = NSScreen.screens.map(\.frame.size)
        return list.contains { info in
            guard (info[kCGWindowOwnerName as String] as? String) == missionControlOwner,
                  ((info[kCGWindowLayer as String] as? Int) ?? 0) >= 19,
                  let bounds = info[kCGWindowBounds as String] as? [String: CGFloat],
                  let w = bounds["Width"], let h = bounds["Height"] else { return false }
            return screens.contains { $0.width == w && $0.height == h }
        }
    }

    // The page area of the window to cover, and whether another window of
    // the browser overlaps it from in front. The window is the one matching
    // the browser's reported page area when given, else the one last
    // matched, else the browser's frontmost window.
    private func target(pid: pid_t, toolbar: CGFloat, matching contentFrame: CGRect?) -> (content: CGRect, obstructed: Bool)? {
        let list = Self.windows(pid: pid, toolbar: toolbar)
        if let contentFrame, let match = list.first(where: { $0.content.isClose(to: contentFrame) }) {
            tracked = match.id
        }
        guard let index = list.firstIndex(where: { $0.id == tracked }) ?? (list.isEmpty ? nil : 0) else { return nil }
        let window = list[index]
        return (window.content, list[..<index].contains { $0.frame.intersects(window.frame) })
    }

    // The process's normal windows on screen, front to back, from the window
    // server's list, which reports bounds without any permission. Frames are
    // in AppKit coordinates; the page area leaves out the toolbar.
    private static func windows(pid: pid_t, toolbar: CGFloat) -> [(id: CGWindowID, frame: CGRect, content: CGRect)] {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                as? [[String: Any]],
              let mainHeight = NSScreen.screens.first?.frame.height else { return [] }
        return list.compactMap { info in
            guard (info[kCGWindowOwnerPID as String] as? pid_t) == pid,
                  (info[kCGWindowLayer as String] as? Int) == 0,
                  let id = info[kCGWindowNumber as String] as? CGWindowID,
                  let bounds = info[kCGWindowBounds as String] as? [String: CGFloat],
                  let x = bounds["X"], let y = bounds["Y"], let w = bounds["Width"], let h = bounds["Height"],
                  w > 200, h > toolbar + 100 else { return nil }
            let frame = CGRect(x: x, y: mainHeight - (y + h), width: w, height: h)
            return (id, frame, CGRect(x: x, y: frame.minY, width: w, height: h - toolbar))
        }
    }
}

final class GateModel: ObservableObject {
    @Published var name = ""
    @Published var status: SiteStatus = .closed
}

struct GateView: View {
    @ObservedObject var model: GateModel

    var body: some View {
        VStack(spacing: 10) {
            Text("PlusOne")
                .font(.callout)
                .foregroundStyle(.secondary)
            Text(title)
                .font(.title2.bold())
            if let remaining, remaining >= 0.5 {
                Text(clock(remaining))
                    .font(.system(size: 54, weight: .semibold).monospacedDigit())
            }
            Text(detail)
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .padding(28)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var title: String { GateText.title(name: model.name, status: model.status) }
    private var detail: String { GateText.detail(model.status) }

    private var remaining: TimeInterval? {
        switch model.status {
        case .countingDown(let remaining), .onBreak(let remaining): return remaining
        case .allowanceSpent(let until): return until.timeIntervalSinceNow
        case .closed, .open: return nil
        }
    }
}

// Wording of the gate, shared by the panel and the in-page cover.
enum GateText {
    static func title(name: String, status: SiteStatus) -> String {
        switch status {
        case .closed, .countingDown, .open: return "Opening \(name)"
        case .onBreak: return "\(name) is on a break"
        case .allowanceSpent: return "\(name) is done for this hour"
        }
    }

    static func detail(_ status: SiteStatus) -> String {
        switch status {
        case .closed: return "The countdown starts when you come back to this tab."
        case .countingDown(let remaining) where remaining < 0.5: return "Opening now."
        case .countingDown, .open: return "The page loads when the timer ends."
        case .onBreak: return "You've used it for a while. It opens again when the break ends."
        case .allowanceSpent: return "You've used this hour's allowance. It resets at the top of the hour."
        }
    }
}

private extension CGRect {
    // Equal within a couple of points, as frames read from different sources
    // round differently.
    func isClose(to other: CGRect) -> Bool {
        abs(minX - other.minX) <= 2 && abs(minY - other.minY) <= 2
            && abs(width - other.width) <= 2 && abs(height - other.height) <= 2
    }
}
