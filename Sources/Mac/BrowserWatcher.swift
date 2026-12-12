import AppKit
import Foundation

// Reads the address of the front tab of the front browser twice a second
// through Apple Events, so use is counted without any browser extension.
// macOS asks once per browser for permission to control it.
@MainActor
final class BrowserWatcher {
    // Front-tab address script per browser. Chromium browsers share one dictionary.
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

    // Script naming the front tab. Safari tabs have no id, so its tab is the
    // window id and the tab's position, which holds while tabs stay put.
    private static func tabScript(_ bundleId: String) -> String {
        bundleId.hasPrefix("com.apple.Safari")
            ? "((id of front window) as text) & \":\" & ((index of current tab of front window) as text)"
            : "(id of active tab of front window) as text"
    }

    struct Front: Equatable {
        var bundleId: String
        // Empty for a page without a host, such as Safari's Start Page.
        var host: String
        // Identifies the tab within its browser.
        var tab: String = ""
        // The browser window's page area in screen coordinates (origin at
        // the bottom left, as AppKit uses), below its toolbar and tabs.
        var contentFrame: CGRect?
        var pid: pid_t = 0
        var toolbarHeight: CGFloat = 0
    }

    // Height of the browser's toolbar, tab bar and bookmarks bar, which the
    // gate leaves uncovered so tabs stay usable.
    static func toolbarHeight(_ bundleId: String) -> CGFloat {
        bundleId.hasPrefix("com.apple.Safari") ? 116 : 88
    }

    private var timer: Timer?
    private var activation: NSObjectProtocol?
    // Increments per poll; a reply from an older poll is dropped.
    private var generation = 0
    private let queue = DispatchQueue(label: "com.riverray.plusone.mac.browser")
    // Front browser tab, nil when the front app is not a known browser.
    var onFront: ((Front?) -> Void)?

    func start() {
        timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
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
        // Front tab address, then the front window's bounds as left, top,
        // right, bottom with the origin at the top left of the main screen.
        let source = """
        tell application id "\(id)"
            set b to bounds of front window
            return (get \(script)) & linefeed & (item 1 of b) & "," & (item 2 of b) & "," & (item 3 of b) & "," & (item 4 of b) & linefeed & \(Self.tabScript(id))
        end tell
        """
        let toolbar = Self.toolbarHeight(id)
        let pid = app.processIdentifier
        queue.async {
            var error: NSDictionary?
            let lines = (NSAppleScript(source: source)?.executeAndReturnError(&error).stringValue ?? "")
                .components(separatedBy: "\n")
            let host = lines.first.flatMap { URL(string: $0)?.host?.lowercased() } ?? ""
            let frame = lines.count > 1 ? Self.contentFrame(bounds: lines[1], toolbar: toolbar) : nil
            let tab = lines.count > 2 ? lines[2] : ""
            Task { @MainActor in
                // Drop a reply that a newer poll or an app switch overtook.
                guard current == self.generation,
                      NSWorkspace.shared.frontmostApplication?.bundleIdentifier == id else { return }
                self.onFront?(Front(bundleId: id, host: host, tab: tab, contentFrame: frame, pid: pid, toolbarHeight: toolbar))
            }
        }
    }

    // AppleScript bounds have their origin at the top left of the main
    // screen; AppKit frames have theirs at the bottom left.
    static func contentFrame(bounds: String, toolbar: CGFloat) -> CGRect? {
        let n = bounds.split(separator: ",").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
        guard n.count == 4, let mainHeight = NSScreen.screens.first?.frame.height else { return nil }
        let (left, top, right, bottom) = (n[0], n[1], n[2], n[3])
        let height = bottom - top - toolbar
        guard right > left, height > 0 else { return nil }
        return CGRect(x: left, y: mainHeight - bottom, width: right - left, height: height)
    }

    static func isBrowser(_ bundleId: String?) -> Bool {
        bundleId.map { scripts[$0] != nil } ?? false
    }

    // Sends the front tab of a browser to an address.
    func open(_ url: String, in bundleId: String) {
        guard let script = Self.scripts[bundleId] else { return }
        let source = "tell application id \"\(bundleId)\" to set \(script) to \"\(url)\""
        queue.async {
            var error: NSDictionary?
            NSAppleScript(source: source)?.executeAndReturnError(&error)
        }
    }

    // Reloads the front tab of a browser when it shows the browser's error
    // page, which a load refused by the filter leaves behind. A page that
    // loaded stays as it is, so a video keeps its place.
    func reloadFrontTabIfFailed(of bundleId: String) {
        guard let script = Self.scripts[bundleId] else { return }
        let title = bundleId.hasPrefix("com.apple.Safari") ? "name of current tab of front window" : "title of active tab of front window"
        let source = """
        tell application id "\(bundleId)"
            set u to (get \(script))
            return u & linefeed & (get \(title))
        end tell
        """
        queue.async {
            var error: NSDictionary?
            let lines = (NSAppleScript(source: source)?.executeAndReturnError(&error).stringValue ?? "")
                .components(separatedBy: "\n")
            guard lines.count > 1, let host = URL(string: lines[0])?.host else { return }
            // Safari titles its error page this way; Chromium titles it with the host.
            let title = lines[1]
            guard title == "Failed to open page" || title == host || title.isEmpty else { return }
            let reload = "tell application id \"\(bundleId)\" to set \(script) to \"\(lines[0])\""
            NSAppleScript(source: reload)?.executeAndReturnError(&error)
        }
    }

    // Pauses video and audio in every tab on these domains, in each running
    // browser. Needs the browser's "Allow JavaScript from Apple Events"
    // setting; without it the browser refuses and nothing happens.
    func pauseMedia(on domains: [String]) {
        let js = "document.querySelectorAll('video,audio').forEach(function(m){m.pause()})"
        let match = domains.map { "URL of t contains \"\($0)\"" }.joined(separator: " or ")
        guard !match.isEmpty else { return }
        let running = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
        for id in Self.scripts.keys where running.contains(id) {
            let run = id.hasPrefix("com.apple.Safari") ? "do JavaScript \"\(js)\" in t" : "execute t javascript \"\(js)\""
            let source = """
            tell application id "\(id)"
                repeat with w in windows
                    repeat with t in tabs of w
                        if \(match) then \(run)
                    end repeat
                end repeat
            end tell
            """
            queue.async {
                var error: NSDictionary?
                NSAppleScript(source: source)?.executeAndReturnError(&error)
                if let error { DiagLogMac.log("pause media in \(id) failed: \(error[NSAppleScript.errorMessage] ?? error)") }
            }
        }
    }
}
