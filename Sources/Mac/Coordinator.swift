import AppKit
import Foundation

// Ties the store to enforcement: pushes each second's open/closed policy to
// the network filter, counts use from the front browser tab, starts a
// countdown when a closed site is visited, shows the gate panel over a
// gated tab that is not open, and reloads the tab once its site opens.
@MainActor
final class Coordinator {
    private let store = SiteStore.shared
    private let filter = FilterController.shared
    private let watcher = BrowserWatcher()
    private let panel = GatePanel()
    private var tick: Timer?
    // Browser whose front tab was held at the gate, reloaded when it opens
    // if the tab shows an error page.
    private var heldBrowser: String?
    // A site the filter refused while the front tab had no page, as when
    // the site is typed into a new tab. A refused page never commits, so the
    // tab stays empty; the gate shows for this site whenever that tab is in
    // front, and the tab is sent to the site once it opens. Refusals while a
    // page is up come from that page or from background tabs.
    private var pending: (rule: SiteRule, tab: BrowserWatcher.Front)?
    // The last front browser tab the watcher reported.
    private var lastFront: BrowserWatcher.Front?
    // The in-page cover last sent for each site, nil while it is open.
    private var covers: [UUID: BrowserWatcher.Cover] = [:]
    // When a cover was last sent for a front tab it did not cover yet.
    private var lastCoverRetry = Date.distantPast
    private var ticks = 0

    func start() {
        filter.onBlocked = { [weak self] id in self?.blocked(siteId: id) }
        filter.activate()
        watcher.onFront = { [weak self] front in self?.frontChanged(front) }
        watcher.start()
        // Clears covers a previous run left in pages; closed sites get theirs
        // back on the first policy push.
        for rule in store.rules { watcher.setCover(nil, on: rule.domains) }
        tick = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.pushPolicy() }
        }
        Timer.scheduledTimer(withTimeInterval: 10, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.filter.refreshEnabled() }
        }
    }

    private func pushPolicy() {
        let now = Date()
        ticks += 1
        filter.push(FilterPolicy(sites: store.rules.map { rule in
            let status = store.status(of: rule, at: now)
            updateCover(rule, status, now: now)
            return FilterPolicy.Site(id: rule.id.uuidString, name: rule.name, domains: rule.domains,
                                     open: status.allowsUse)
        }))
    }

    // Sends the in-page cover when it changes, and every few seconds while a
    // site is closed so tabs that load since then are covered too.
    private func updateCover(_ rule: SiteRule, _ status: SiteStatus, now: Date) {
        let until: Date?
        switch status {
        case .open: until = nil
        case .closed: until = now
        case .countingDown(let remaining), .onBreak(let remaining): until = now.addingTimeInterval(remaining)
        case .allowanceSpent(let date): until = date
        }
        let cover = until.map {
            BrowserWatcher.Cover(title: GateText.title(name: rule.name, status: status),
                                 detail: GateText.detail(status), until: Int($0.timeIntervalSince1970.rounded()))
        }
        let last = covers[rule.id]
        // The end time is recomputed each second, so a one second drift is
        // not a change.
        let changed = cover?.title != last?.title || abs((cover?.until ?? 0) - (last?.until ?? 0)) > 1
        guard changed || (cover != nil && ticks % 5 == 0) else { return }
        covers[rule.id] = changed ? cover : last
        watcher.setCover(changed ? cover : last, on: rule.domains)
    }

    private func rule(for host: String) -> SiteRule? {
        store.rules.first { $0.matches(host: host) }
    }

    private func blocked(siteId: String) {
        guard let rule = store.rules.first(where: { $0.id.uuidString == siteId }) else { return }
        if store.status(of: rule) == .closed {
            DiagLogMac.log("filter blocked \(rule.name); countdown starts")
            store.startCountdown(siteId: rule.id)
        }
        let front = NSWorkspace.shared.frontmostApplication
        if let id = front?.bundleIdentifier, BrowserWatcher.isBrowser(id), let pid = front?.processIdentifier,
           let tab = lastFront, tab.bundleId == id, tab.host.isEmpty {
            if pending?.tab.tab != tab.tab { DiagLogMac.log("holding an empty tab for \(rule.name)") }
            pending = (rule, tab)
            panel.show(name: rule.name, status: store.status(of: rule), over: nil,
                       pid: pid, toolbar: BrowserWatcher.toolbarHeight(id))
        }
    }

    private func frontChanged(_ front: BrowserWatcher.Front?) {
        lastFront = front
        // YouTube Shorts are never allowed; a Shorts page goes to YouTube's
        // home page instead.
        if let front, front.host == "youtube.com" || front.host.hasSuffix(".youtube.com"),
           front.path.hasPrefix("/shorts") {
            watcher.open("https://www.youtube.com/", in: front.bundleId)
        }
        // The held tab is in front: gate it until its site opens, or drop the
        // hold once the tab has gone somewhere else.
        if let pending, let front, front.bundleId == pending.tab.bundleId, front.tab == pending.tab.tab {
            self.pending = nil
            if front.host == pending.tab.host {
                let status = store.status(of: pending.rule)
                if status.allowsUse, filter.filterAllows(siteId: pending.rule.id) {
                    panel.hide()
                    watcher.open("https://\(pending.rule.domains.first ?? "")", in: front.bundleId)
                } else {
                    // Open but not yet confirmed by the filter: keep holding
                    // the tab and tell the filter now.
                    if status.allowsUse { pushPolicy() }
                    self.pending = pending
                    panel.show(name: pending.rule.name, status: status, over: front.contentFrame,
                               pid: front.pid, toolbar: front.toolbarHeight)
                }
                return
            }
        }
        guard let front, let rule = rule(for: front.host) else {
            panel.hide()
            heldBrowser = nil
            return
        }
        if store.status(of: rule) == .closed { store.startCountdown(siteId: rule.id) }
        let status = store.status(of: rule)
        if status.allowsUse {
            store.recordUse(siteId: rule.id)
            panel.hide()
            if heldBrowser == front.bundleId, filter.filterAllows(siteId: rule.id) {
                heldBrowser = nil
                watcher.reloadFrontTabIfFailed(of: front.bundleId)
            }
        } else {
            heldBrowser = front.bundleId
            if front.covered {
                panel.hide()
            } else {
                // The panel stands in until the cover lands, or for a page the
                // browser runs no scripts in.
                panel.show(name: rule.name, status: status, over: front.contentFrame,
                           pid: front.pid, toolbar: front.toolbarHeight)
                if let cover = covers[rule.id], Date().timeIntervalSince(lastCoverRetry) > 2 {
                    lastCoverRetry = Date()
                    watcher.setCover(cover, on: rule.domains)
                }
            }
        }
        pushPolicy()
    }
}
