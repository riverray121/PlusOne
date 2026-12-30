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

    // Front tab title script per browser.
    private static func titleScript(_ bundleId: String) -> String {
        bundleId.hasPrefix("com.apple.Safari") ? "name of current tab of front window" : "title of active tab of front window"
    }

    // Safari titles its error page this way; Chromium titles it with the host.
    private static func isErrorPage(title: String, host: String) -> Bool {
        title == "Failed to open page" || title == host
    }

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
        var path: String = ""
        // Identifies the tab within its browser.
        var tab: String = ""
        // Whether the in-page gate covers the tab.
        var covered = false
        // Whether the tab shows the browser's error page, as a load the
        // filter refused leaves behind.
        var failed = false
        // The browser window's page area in screen coordinates (origin at
        // the bottom left, as AppKit uses), below its toolbar and tabs.
        var contentFrame: CGRect?
        var pid: pid_t = 0
        var toolbarHeight: CGFloat = 0
    }

    // Height of the browser's toolbar, tab bar and bookmarks bar, which the
    // gate leaves uncovered so tabs stay usable. This is the fallback for a
    // window none of whose pages has been measured yet; the real height
    // depends on which bars are showing.
    static func toolbarHeight(_ bundleId: String) -> CGFloat {
        bundleId.hasPrefix("com.apple.Safari") ? 116 : 88
    }

    // Measured toolbar heights per browser window, from a page in it.
    // Error pages and the Start Page run no scripts, so the gate panel over
    // them uses the last measurement of their window.
    private var measuredToolbars: [String: CGFloat] = [:]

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
            set c to "false"
            try
                set c to (\(Self.frontJS(id, Self.pageScript))) as text
            end try
            return (get \(script)) & linefeed & (item 1 of b) & "," & (item 2 of b) & "," & (item 3 of b) & "," & (item 4 of b) & linefeed & \(Self.tabScript(id)) & linefeed & c & linefeed & (get \(Self.titleScript(id)))
        end tell
        """
        let pid = app.processIdentifier
        queue.async {
            var error: NSDictionary?
            let lines = (NSAppleScript(source: source)?.executeAndReturnError(&error).stringValue ?? "")
                .components(separatedBy: "\n")
            let url = lines.first.flatMap { URL(string: $0) }
            let host = url?.host?.lowercased() ?? ""
            let path = url?.path ?? ""
            let bounds = lines.count > 1 ? lines[1] : ""
            let tab = lines.count > 2 ? lines[2] : ""
            let page = lines.count > 3 ? lines[3].split(separator: "|").map(String.init) : []
            let covered = page.first == "true"
            let measured = page.count > 1 ? Double(page[1]).map { CGFloat($0) } : nil
            let failed = !host.isEmpty && lines.count > 4
                && Self.isErrorPage(title: lines[4...].joined(separator: "\n"), host: host)
            Task { @MainActor in
                // Drop a reply that a newer poll or an app switch overtook.
                guard current == self.generation,
                      NSWorkspace.shared.frontmostApplication?.bundleIdentifier == id else { return }
                // Safari tabs name their window ("window:index"); Chromium
                // tab ids do not, so its windows share one measurement.
                let window = id + ":" + (tab.split(separator: ":").first.map(String.init) ?? "")
                if let measured, (40...300).contains(measured) { self.measuredToolbars[window] = measured }
                let toolbar = self.measuredToolbars[window] ?? Self.toolbarHeight(id)
                let frame = Self.contentFrame(bounds: bounds, toolbar: toolbar)
                self.onFront?(Front(bundleId: id, host: host, path: path, tab: tab, covered: covered, failed: failed, contentFrame: frame, pid: pid, toolbarHeight: toolbar))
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

    // Hosts of every tab in the browser's windows, lowercased; empty
    // hosts are left out.
    func tabHosts(in bundleId: String, reply: @escaping @MainActor ([String]) -> Void) {
        guard Self.scripts[bundleId] != nil else { return }
        let source = """
        tell application id "\(bundleId)"
            set out to ""
            repeat with w in windows
                repeat with t in tabs of w
                    try
                        set out to out & (URL of t) & linefeed
                    end try
                end repeat
            end repeat
            return out
        end tell
        """
        queue.async {
            var error: NSDictionary?
            let hosts = (NSAppleScript(source: source)?.executeAndReturnError(&error).stringValue ?? "")
                .components(separatedBy: "\n")
                .compactMap { URL(string: $0)?.host?.lowercased() }
            Task { @MainActor in reply(hosts) }
        }
    }

    // Runs a script in the front tab, inside a tell block for the browser.
    private static func frontJS(_ bundleId: String, _ js: String) -> String {
        bundleId.hasPrefix("com.apple.Safari")
            ? "do JavaScript \"\(escape(js))\" in current tab of front window"
            : "execute active tab of front window javascript \"\(escape(js))\""
    }

    // Reloads the front tab of a browser when it shows the browser's error
    // page, which a load refused by the filter leaves behind. A page that
    // loaded stays as it is, so a video keeps its place.
    func reloadFrontTabIfFailed(of bundleId: String) {
        guard let script = Self.scripts[bundleId] else { return }
        let source = """
        tell application id "\(bundleId)"
            set u to (get \(script))
            return u & linefeed & (get \(Self.titleScript(bundleId)))
        end tell
        """
        queue.async {
            var error: NSDictionary?
            let lines = (NSAppleScript(source: source)?.executeAndReturnError(&error).stringValue ?? "")
                .components(separatedBy: "\n")
            guard lines.count > 1, let host = URL(string: lines[0])?.host else { return }
            guard Self.isErrorPage(title: lines[1], host: host) else { return }
            let reload = "tell application id \"\(bundleId)\" to set \(script) to \"\(lines[0])\""
            NSAppleScript(source: reload)?.executeAndReturnError(&error)
        }
    }

    // The gate drawn inside a page, so it moves with the browser window
    // everywhere, including desktop switches and Mission Control.
    struct Cover: Equatable {
        var title: String
        var detail: String
        // When the clock reaches zero, in seconds since 1970; 0 shows no clock.
        var until: Int
    }

    // Covers every tab on these domains with the gate, pausing its video and
    // audio, in each running browser; nil removes the cover. Browsers run
    // scripts sent by Apple Events only with their "Allow JavaScript from
    // Apple Events" setting on, and never in their own pages, such as an
    // error page.
    func setCover(_ cover: Cover?, on domains: [String]) {
        let state = cover.map { c -> String in
            let fields: [String: Any] = ["title": c.title, "detail": c.detail, "until": c.until * 1000,
                                         "key": "\(c.title)|\(c.until)", "domains": domains,
                                         "never": Array(SiteRule.neverGated)]
            return (try? JSONSerialization.data(withJSONObject: fields)).flatMap { String(data: $0, encoding: .utf8) } ?? "null"
        } ?? "{\"domains\":\((try? JSONSerialization.data(withJSONObject: domains)).flatMap { String(data: $0, encoding: .utf8) } ?? "[]")}"
        let js = Self.escape("(\(Self.coverScript))(\(state))")
        let running = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
        for id in Self.scripts.keys where running.contains(id) {
            let run = id.hasPrefix("com.apple.Safari") ? "do JavaScript \"\(js)\" in t" : "execute t javascript \"\(js)\""
            let source = """
            tell application id "\(id)"
                repeat with w in windows
                    repeat with t in tabs of w
                        try
                            \(run)
                        end try
                    end repeat
                end repeat
            end tell
            """
            queue.async {
                var error: NSDictionary?
                NSAppleScript(source: source)?.executeAndReturnError(&error)
            }
        }
    }

    // Runs in the front tab on every poll. Hides YouTube Shorts wherever
    // YouTube lists them, and reports whether the in-page gate covers the tab
    // and the height of the browser's bars above the page.
    private static let pageScript = """
    (function(){
      if(/(^|\\.)youtube\\.com$/.test(location.hostname)&&!document.getElementById('plusone-noshorts')){
        var s=document.createElement('style');s.id='plusone-noshorts';
        s.textContent='\(shortsSelectors.joined(separator: ","))'+'{display:none!important}';
        document.documentElement.appendChild(s);
      }
      return (!!document.getElementById('plusone-gate'))+'|'+(outerHeight-innerHeight);
    })()
    """

    // Every place YouTube offers Shorts: shelves on home, search and
    // subscriptions, Shorts mixed into lists, the sidebar entry and the
    // channel tab.
    private static let shortsSelectors = [
        "ytd-reel-shelf-renderer",
        "ytd-rich-shelf-renderer[is-shorts]",
        "grid-shelf-view-model:has(.shortsLockupViewModelHost)",
        "ytd-rich-item-renderer:has(a[href^=\"/shorts/\"])",
        "ytd-video-renderer:has(a[href^=\"/shorts/\"])",
        "ytd-guide-entry-renderer:has(a[title=\"Shorts\"])",
        "ytd-mini-guide-entry-renderer:has(a[title=\"Shorts\"])",
        "yt-tab-shape[tab-title=\"Shorts\"]",
    ]

    // Hosts of tabs, in any window of a running browser, that are playing
    // video or audio and whose address contains one of these domains. A
    // video left playing in a background tab is still use of its site.
    func playingHosts(on domains: [String], completion: @escaping ([String]) -> Void) {
        let match = domains.map { "u contains \"\($0)\"" }.joined(separator: " or ")
        guard !match.isEmpty else { return completion([]) }
        let js = Self.escape("[].some.call(document.querySelectorAll('video,audio'),function(m){return !m.paused&&!m.ended&&m.readyState>2})?location.hostname:''")
        let running = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
        let browsers = Self.scripts.keys.filter { running.contains($0) }
        guard !browsers.isEmpty else { return completion([]) }
        queue.async {
            var hosts: [String] = []
            for id in browsers {
                let run = id.hasPrefix("com.apple.Safari") ? "do JavaScript \"\(js)\" in t" : "execute t javascript \"\(js)\""
                let source = """
                tell application id "\(id)"
                    set out to ""
                    repeat with w in windows
                        repeat with t in tabs of w
                            try
                                set u to URL of t
                                if \(match) then set out to out & (\(run)) & linefeed
                            end try
                        end repeat
                    end repeat
                    return out
                end tell
                """
                var error: NSDictionary?
                let out = NSAppleScript(source: source)?.executeAndReturnError(&error).stringValue ?? ""
                hosts += out.split(separator: "\n").map(String.init).filter { !$0.isEmpty }
            }
            Task { @MainActor in completion(hosts) }
        }
    }

    // Escapes text for an AppleScript string literal.
    private static func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
    }

    // Runs in a page with the cover state. Acts only on pages whose host is
    // on one of the domains. Keeps media paused while covered, since keys
    // still reach the page underneath.
    private static let coverScript = """
    function(s){
      var h=location.hostname;
      if((s.never||[]).indexOf(h)>=0)return;
      if(!s.domains.some(function(d){return h===d||h.endsWith('.'+d)}))return;
      var g=document.getElementById('plusone-gate');
      var hide=document.getElementById('plusone-gate-page');
      if(!s.title){
        if(g){clearInterval(g._t);g.remove()}
        if(hide)hide.remove();
        document.documentElement.classList.remove('plusone-gated');
        return;
      }
      // The page itself goes invisible and still under the gate: browsers
      // draw it under their translucent toolbar, and it would scroll there.
      if(!hide){
        hide=document.createElement('style');hide.id='plusone-gate-page';
        hide.textContent='html.plusone-gated{overflow:hidden!important;background:#fff!important}html.plusone-gated body{opacity:0!important;pointer-events:none!important}@media (prefers-color-scheme:dark){html.plusone-gated{background:#1e1e1e!important}}';
      }
      if(!hide.isConnected)document.documentElement.appendChild(hide);
      document.documentElement.classList.add('plusone-gated');
      if(!g){g=document.createElement('div');g.id='plusone-gate';g.attachShadow({mode:'open'})}
      if(!g.isConnected)document.documentElement.appendChild(g);
      if(g._k===s.key&&g.shadowRoot.childNodes.length)return;
      g._k=s.key;clearInterval(g._t);
      g.style.cssText='all:initial;position:fixed;inset:0;z-index:2147483647';
      var r=g.shadowRoot;while(r.firstChild)r.removeChild(r.firstChild);
      var st=document.createElement('style');
      st.textContent='.b{position:absolute;inset:0;background:#fff;color:#1d1d1f;display:flex;flex-direction:column;align-items:center;justify-content:center;gap:10px;padding:28px;text-align:center;font:15px -apple-system,system-ui,sans-serif}.s{opacity:.6}.t{font-size:22px;font-weight:700}.c{font-size:54px;font-weight:600;font-variant-numeric:tabular-nums}@media (prefers-color-scheme:dark){.b{background:#1e1e1e;color:#f5f5f7}}';
      r.appendChild(st);
      var b=document.createElement('div');b.className='b';r.appendChild(b);
      function el(k,text){var e=document.createElement('div');e.className=k;e.textContent=text;b.appendChild(e);return e}
      el('s','PlusOne');el('t',s.title);var c=s.until?el('c',''):null;el('s',s.detail);
      function tick(){
        document.querySelectorAll('video,audio').forEach(function(m){m.pause()});
        // Pages that rewrite the root element's classes would drop the hiding.
        document.documentElement.classList.add('plusone-gated');
        if(!c)return;
        var n=Math.max(0,Math.ceil((s.until-Date.now())/1000));
        c.textContent=n>=3600?Math.floor(n/3600)+':'+String(Math.floor(n%3600/60)).padStart(2,'0')+':'+String(n%60).padStart(2,'0'):Math.floor(n/60)+':'+String(n%60).padStart(2,'0');
      }
      tick();g._t=setInterval(tick,500);
    }
    """
}
