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
    // When each tab was last reloaded off an error page, so a site that is
    // down is retried every few seconds rather than on every poll.
    private var reloadedAt: [String: Date] = [:]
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
    // Each rule's domains as of the last policy push, so pages on a domain
    // that leaves a rule, or on a deleted rule's domains, lose their cover.
    private var coveredDomains: [UUID: [String]] = [:]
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
        // Use reports from the front tab do not see media playing elsewhere;
        // this keeps such a site from closing for idleness and counts it
        // toward its limits.
        Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.countPlayingMedia() }
        }
    }

    private func countPlayingMedia() {
        watcher.playingHosts(on: store.rules.flatMap(\.domains)) { [weak self] hosts in
            guard let self else { return }
            let playing = Set(hosts.compactMap { self.rule(for: $0)?.id })
            for rule in self.store.rules where playing.contains(rule.id) && self.store.status(of: rule).allowsUse {
                self.store.recordUse(siteId: rule.id)
            }
        }
    }

    private func pushPolicy() {
        let now = Date()
        ticks += 1
        clearDroppedCovers()
        filter.push(FilterPolicy(sites: store.rules.map { rule in
            let status = store.status(of: rule, at: now)
            updateCover(rule, status, now: now)
            return FilterPolicy.Site(id: rule.id.uuidString, name: rule.name, domains: rule.domains,
                                     open: status.allowsUse)
        }))
    }

    // Removes the cover from domains no rule gates any more, and resends a
    // changed rule's cover to its current domains.
    private func clearDroppedCovers() {
        let domains = Dictionary(store.rules.map { ($0.id, $0.domains) }, uniquingKeysWith: { first, _ in first })
        for (id, old) in coveredDomains where domains[id] != old {
            let dropped = old.filter { !(domains[id] ?? []).contains($0) }
            if !dropped.isEmpty { watcher.setCover(nil, on: dropped) }
            covers[id] = nil
        }
        coveredDomains = domains
        if let pending, domains[pending.rule.id] == nil {
            self.pending = nil
            panel.hide()
        }
    }

    // Sends the in-page cover when it changes, and every few seconds while a
    // site is closed so tabs that load since then are covered too.
    private func updateCover(_ rule: SiteRule, _ status: SiteStatus, now: Date) {
        let until: Date?
        switch status {
        case .open: until = nil
        // A closed site has no clock running; 0 tells the cover to show none.
        case .closed: until = Date(timeIntervalSince1970: 0)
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
        store.rules.first { $0.enabled && $0.matches(host: host) }
    }

    private func blocked(siteId: String) {
        guard let rule = store.rules.first(where: { $0.id.uuidString == siteId }), rule.enabled else { return }
        let front = NSWorkspace.shared.frontmostApplication
        // Only a visit starts a countdown: the site in the front tab of the
        // front browser, or an empty front tab it was typed into. Background
        // tabs, other apps and a sleeping Mac keep requesting sites, and
        // counting those down would open a site nobody asked for.
        let visiting = lastFront.map { tab in
            tab.bundleId == front?.bundleIdentifier && (tab.host.isEmpty || rule.matches(host: tab.host))
        } ?? false
        guard visiting, CGDisplayIsAsleep(CGMainDisplayID()) == 0 else { return }
        if store.status(of: rule) == .closed {
            DiagLogMac.log("filter blocked \(rule.name); countdown starts")
            store.startCountdown(siteId: rule.id)
        }
        guard let id = front?.bundleIdentifier, BrowserWatcher.isBrowser(id), let pid = front?.processIdentifier,
              let tab = lastFront, tab.bundleId == id, tab.host.isEmpty,
              pending?.tab.tab != tab.tab || pending?.rule.id != rule.id else { return }
        // A tab of this site elsewhere in the browser may have sent the
        // refused request (pages keep fetching in the background), so the
        // empty tab is held only when no other tab shows the site.
        watcher.tabHosts(in: id) { [weak self] hosts in
            guard let self, !hosts.contains(where: rule.matches(host:)),
                  self.lastFront?.bundleId == id, self.lastFront?.tab == tab.tab, self.lastFront?.host.isEmpty == true
            else { return }
            DiagLogMac.log("holding an empty tab for \(rule.name)")
            self.pending = (rule, tab)
            self.panel.show(name: rule.name, status: self.store.status(of: rule), over: tab.contentFrame,
                            pid: pid, toolbar: tab.toolbarHeight)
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
        if let held = pending, let front, front.bundleId == held.tab.bundleId, front.tab == held.tab.tab {
            self.pending = nil
            if front.host == held.tab.host {
                // The rule as it is now, in case its domains were edited.
                let rule = store.rules.first { $0.id == held.rule.id } ?? held.rule
                let pending = (rule: rule, tab: held.tab)
                // A hold left in the background past its site's idle close
                // counts down again rather than waiting on a closed site.
                if store.status(of: rule) == .closed { store.startCountdown(siteId: rule.id) }
                let status = store.status(of: pending.rule)
                if status.allowsUse, filter.filterAllows(siteId: pending.rule.id) {
                    panel.hide()
                    if let domain = pending.rule.domains.first {
                        watcher.open("https://\(domain)", in: front.bundleId)
                    }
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
            return
        }
        if store.status(of: rule) == .closed { store.startCountdown(siteId: rule.id) }
        let status = store.status(of: rule)
        if status.allowsUse {
            store.recordUse(siteId: rule.id)
            panel.hide()
            // A load refused while the site was closed (or while PlusOne was
            // not running) leaves the browser's error page; it loads once
            // the filter lets the site through.
            let key = front.bundleId + "|" + front.tab
            if front.failed, filter.filterAllows(siteId: rule.id),
               Date().timeIntervalSince(reloadedAt[key] ?? .distantPast) > 5 {
                reloadedAt[key] = Date()
                watcher.reloadFrontTabIfFailed(of: front.bundleId)
            }
        } else {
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
