import AppKit
import SwiftUI

// A floating window over the browser while the front tab is on a gated site
// that is not open: the opening countdown, a break, or a spent allowance.
@MainActor
final class GatePanel {
    private var panel: NSPanel?
    private let model = GateModel()

    func show(name: String, status: SiteStatus) {
        model.name = name
        model.status = status
        if panel == nil {
            let panel = NSPanel(
                contentRect: NSRect(x: 0, y: 0, width: 420, height: 260),
                styleMask: [.nonactivatingPanel, .titled, .fullSizeContentView],
                backing: .buffered, defer: false
            )
            panel.titleVisibility = .hidden
            panel.titlebarAppearsTransparent = true
            panel.isMovable = false
            panel.level = .floating
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            panel.contentView = NSHostingView(rootView: GateView(model: model))
            self.panel = panel
        }
        if let panel, !panel.isVisible {
            panel.center()
            panel.orderFrontRegardless()
        }
    }

    func hide() {
        panel?.orderOut(nil)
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
        .frame(width: 420, height: 260)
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
