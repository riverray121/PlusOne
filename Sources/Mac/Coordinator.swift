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
    // A site the filter refused while a browser was in front. A refused page
    // never commits, so the front tab still shows the previous address; the
    // gate shows for this site whenever that tab is in front, and the tab is
    // sent to the site once it opens.
    private var pending: (rule: SiteRule, tab: BrowserWatcher.Front)?
    // The last front browser tab the watcher reported.
    private var lastFront: BrowserWatcher.Front?
    // Whether each site allowed use at the last policy push, to pause its
    // media the moment it closes.
    private var wasOpen: [UUID: Bool] = [:]

    func start() {
        filter.onBlocked = { [weak self] id in self?.blocked(siteId: id) }
        filter.activate()
        watcher.onFront = { [weak self] front in self?.frontChanged(front) }
        watcher.start()
        tick = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.pushPolicy() }
        }
        Timer.scheduledTimer(withTimeInterval: 10, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.filter.refreshEnabled() }
        }
    }

    private func pushPolicy() {
        let now = Date()
        filter.push(FilterPolicy(sites: store.rules.map { rule in
            let open = store.status(of: rule, at: now).allowsUse
            if wasOpen[rule.id] == true, !open { watcher.pauseMedia(on: rule.domains) }
            wasOpen[rule.id] = open
            return FilterPolicy.Site(id: rule.id.uuidString, name: rule.name, domains: rule.domains, open: open)
        }))
    }

    private func rule(for host: String) -> SiteRule? {
        store.rules.first { $0.matches(host: host) }
    }

    private func blocked(siteId: String) {
        guard let rule = store.rules.first(where: { $0.id.uuidString == siteId }) else { return }
        if store.status(of: rule) == .closed { store.startCountdown(siteId: rule.id) }
        let front = NSWorkspace.shared.frontmostApplication
        if let id = front?.bundleIdentifier, BrowserWatcher.isBrowser(id), let pid = front?.processIdentifier,
           let tab = lastFront, tab.bundleId == id, self.rule(for: tab.host) == nil {
            pending = (rule, tab)
            panel.show(name: rule.name, status: store.status(of: rule), over: nil,
                       pid: pid, toolbar: BrowserWatcher.toolbarHeight(id))
        }
    }

    private func frontChanged(_ front: BrowserWatcher.Front?) {
        lastFront = front
        // The held tab is in front: gate it until its site opens, or drop the
        // hold once the tab has gone somewhere else.
        if let pending, let front, front.bundleId == pending.tab.bundleId, front.tab == pending.tab.tab {
            self.pending = nil
            if front.host == pending.tab.host {
                let status = store.status(of: pending.rule)
                if status.allowsUse {
                    panel.hide()
                    watcher.open("https://\(pending.rule.domains.first ?? "")", in: front.bundleId)
                } else {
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
            if heldBrowser == front.bundleId {
                heldBrowser = nil
                watcher.reloadFrontTabIfFailed(of: front.bundleId)
            }
        } else {
            heldBrowser = front.bundleId
            panel.show(name: rule.name, status: status, over: front.contentFrame,
                       pid: front.pid, toolbar: front.toolbarHeight)
        }
        pushPolicy()
    }
}
