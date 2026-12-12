import AppKit
import Foundation

// Reads the address of the front tab of the front browser every couple of
// seconds through Apple Events, so use is counted without any browser
// extension. macOS asks once per browser for permission to control it.
@MainActor
final class BrowserWatcher {
    // Front-tab script per browser. Chromium browsers share one dictionary.
    private static let scripts: [String: String] = {
        let chromium = "URL of active tab of front window"
        var scripts = ["com.apple.Safari": "URL of current tab of front window",
                       "com.apple.SafariTechnologyPreview": "URL of current tab of front window"]
        for id in ["com.google.Chrome", "com.google.Chrome.canary", "com.brave.Browser",
                   "com.microsoft.edgemac", "company.thebrowser.Browser", "com.vivaldi.Vivaldi",
                   "com.operasoftware.Opera"] {
            scripts[id] = chromium
        }
        return scripts
    }()

    struct Front: Equatable {
        var bundleId: String
        var host: String
    }

    private var timer: Timer?
    private var activation: NSObjectProtocol?
    // Increments per poll; a reply from an older poll is dropped.
    private var generation = 0
    private let queue = DispatchQueue(label: "com.riverray.plusone.mac.browser")
    // Front browser tab, nil when the front app is not a known browser.
    var onFront: ((Front?) -> Void)?

    func start() {
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.poll() }
        }
        // Re-read as soon as another app comes forward, so the gate hides
        // the moment the browser is left.
        activation = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.poll() }
        }
        poll()
    }

    private func poll() {
        generation += 1
        let current = generation
        guard let app = NSWorkspace.shared.frontmostApplication,
              let id = app.bundleIdentifier,
              let script = Self.scripts[id] else {
            onFront?(nil)
            return
        }
        let source = "tell application id \"\(id)\" to get \(script)"
        queue.async {
            var error: NSDictionary?
            let url = NSAppleScript(source: source)?.executeAndReturnError(&error).stringValue
            let host = url.flatMap { URL(string: $0)?.host?.lowercased() }
            Task { @MainActor in
                // Drop a reply that a newer poll or an app switch overtook.
                guard current == self.generation,
                      NSWorkspace.shared.frontmostApplication?.bundleIdentifier == id else { return }
                self.onFront?(host.map { Front(bundleId: id, host: $0) })
            }
        }
    }

    // Reloads the front tab of a browser, so a page the filter cut off loads
    // once its site opens.
    func reloadFrontTab(of bundleId: String) {
        guard let script = Self.scripts[bundleId] else { return }
        let source = """
        tell application id "\(bundleId)"
            set u to (get \(script))
            set \(script) to u
        end tell
        """
        queue.async {
            var error: NSDictionary?
            NSAppleScript(source: source)?.executeAndReturnError(&error)
        }
    }
}
