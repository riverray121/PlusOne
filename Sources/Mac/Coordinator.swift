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
    // Browser whose front tab was held at the gate, reloaded when it opens.
    private var heldBrowser: String?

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
            FilterPolicy.Site(id: rule.id.uuidString, name: rule.name, domains: rule.domains,
                              open: store.status(of: rule, at: now).allowsUse)
        }))
    }

    private func rule(for host: String) -> SiteRule? {
        store.rules.first { $0.matches(host: host) }
    }

    private func blocked(siteId: String) {
        guard let rule = store.rules.first(where: { $0.id.uuidString == siteId }) else { return }
        if store.status(of: rule) == .closed { store.startCountdown(siteId: rule.id) }
    }

    private func frontChanged(_ front: BrowserWatcher.Front?) {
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
                watcher.reloadFrontTab(of: front.bundleId)
            }
        } else {
            heldBrowser = front.bundleId
            panel.show(name: rule.name, status: status, over: front.contentFrame,
                       pid: front.pid, toolbar: front.toolbarHeight)
        }
        pushPolicy()
    }
}
