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

    func show(name: String, status: SiteStatus, over contentFrame: CGRect?) {
        model.name = name
        model.status = status
        let screen = NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) } ?? NSScreen.main
        guard let frame = contentFrame ?? screen?.visibleFrame else { return }
        if window == nil {
            let window = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                                 backing: .buffered, defer: false)
            window.level = .floating
            window.isOpaque = true
            window.backgroundColor = .windowBackgroundColor
            window.hasShadow = false
            window.collectionBehavior = [.fullScreenAuxiliary, .moveToActiveSpace]
            window.isMovable = false
            window.contentView = NSHostingView(rootView: GateView(model: model))
            self.window = window
        }
        guard let window else { return }
        if window.frame != frame { window.setFrame(frame, display: true) }
        if !window.isVisible { window.orderFrontRegardless() }
    }

    func hide() {
        window?.orderOut(nil)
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
            if let remaining {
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

    private var title: String {
        switch model.status {
        case .closed, .countingDown, .open: return "Opening \(model.name)"
        case .onBreak: return "\(model.name) is on a break"
        case .allowanceSpent: return "\(model.name) is done for this hour"
        }
    }

    private var remaining: TimeInterval? {
        switch model.status {
        case .countingDown(let remaining), .onBreak(let remaining): return remaining
        case .allowanceSpent(let until): return until.timeIntervalSinceNow
        case .closed, .open: return nil
        }
    }

    private var detail: String {
        switch model.status {
        case .closed, .countingDown, .open: return "The page loads when the timer ends."
        case .onBreak: return "You've used it for a while. It opens again when the break ends."
        case .allowanceSpent: return "You've used this hour's allowance. It resets at the top of the hour."
        }
    }
}
