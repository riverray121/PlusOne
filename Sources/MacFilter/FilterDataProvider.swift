import Foundation
import NetworkExtension
import os

// Network filter for PlusOne for Mac. Drops connections to gated sites while
// they are closed, in every browser and app, and cuts allowed connections to
// a site the moment it closes. Matches by the hostname the connecting app
// asked for, or by the TLS server name when the app connected to a bare IP.
final class FilterDataProvider: NEFilterDataProvider {
    private let log = Logger(subsystem: "com.riverray.PlusOneMac.Filter", category: "filter")
    private var listener: NSXPCListener?

    override func startFilter(completionHandler: @escaping (Error?) -> Void) {
        let listener = NSXPCListener(machServiceName: FilterIPC.machService)
        listener.delegate = PolicyStore.shared
        listener.resume()
        self.listener = listener
        let settings = NEFilterSettings(rules: [], defaultAction: .filterData)
        apply(settings) { error in
            self.log.log("filter started, error=\(String(describing: error), privacy: .public)")
            completionHandler(error)
        }
    }

    override func stopFilter(with reason: NEProviderStopReason, completionHandler: @escaping () -> Void) {
        listener?.invalidate()
        completionHandler()
    }

    // Peek at a TLS ClientHello for flows without a hostname.
    private static let helloPeek = 2048
    private static let inboundPeek = 64 * 1024

    override func handleNewFlow(_ flow: NEFilterFlow) -> NEFilterNewFlowVerdict {
        guard let socket = flow as? NEFilterSocketFlow else { return .allow() }
        // Only web traffic is gated. Name lookups carry the name being looked
        // up as their hostname, and a dropped lookup socket stays dropped, so
        // the system could never resolve the site again once it opens.
        let port = (socket.remoteEndpoint as? NWHostEndpoint)?.port
        guard port == "443" || port == "80" else { return .allow() }
        if let host = socket.remoteHostname ?? flow.url?.host {
            return verdict(for: host, flow: flow)
        }
        guard port == "443" else { return .allow() }
        // QUIC hides the server name; refusing it makes browsers fall back to
        // TLS over TCP, where the ClientHello names the site.
        if socket.socketProtocol == Int32(IPPROTO_UDP) { return .drop() }
        return .filterDataVerdict(withFilterInbound: false, peekInboundBytes: 0,
                                  filterOutbound: true, peekOutboundBytes: Self.helloPeek)
    }

    override func handleOutboundData(from flow: NEFilterFlow, readBytesStartOffset offset: Int, readBytes: Data) -> NEFilterDataVerdict {
        guard offset == 0, let host = TLSServerName.parse(readBytes) else { return .allow() }
        guard let site = PolicyStore.shared.policy.site(for: host) else { return .allow() }
        if site.open {
            PolicyStore.shared.remember(flow, siteId: site.id)
            return .allow()
        }
        PolicyStore.shared.reportBlocked(site)
        return .drop()
    }

    override func handleInboundData(from flow: NEFilterFlow, readBytesStartOffset offset: Int, readBytes: Data) -> NEFilterDataVerdict {
        guard let id = PolicyStore.shared.siteId(of: flow) else { return .allow() }
        guard let site = PolicyStore.shared.policy.sites.first(where: { $0.id == id }), site.open else {
            return .drop()
        }
        return NEFilterDataVerdict(passBytes: readBytes.count, peekBytes: Self.inboundPeek)
    }

    // A finished flow leaves the table, so it stays small enough that open
    // flows are never forgotten and left uncut when their site closes.
    override func handleInboundDataComplete(for flow: NEFilterFlow) -> NEFilterDataVerdict {
        PolicyStore.shared.forget(flow)
        return .allow()
    }

    private func verdict(for host: String, flow: NEFilterFlow) -> NEFilterNewFlowVerdict {
        guard let site = PolicyStore.shared.policy.site(for: host) else { return .allow() }
        // Gated sites never get QUIC, open or not. A browser keeps a QUIC
        // socket across connections, so one dropped while the site was closed
        // stays dead after it opens; over TCP each load is a fresh flow.
        if (flow as? NEFilterSocketFlow)?.socketProtocol == Int32(IPPROTO_UDP) { return .drop() }
        guard site.open else {
            PolicyStore.shared.reportBlocked(site)
            return .drop()
        }
        // Keep watching inbound data so the flow is cut when the site closes.
        PolicyStore.shared.remember(flow, siteId: site.id)
        return .filterDataVerdict(withFilterInbound: true, peekInboundBytes: Self.inboundPeek,
                                  filterOutbound: false, peekOutboundBytes: 0)
    }
}

// The policy the filter enforces, persisted so the filter keeps enforcing the
// last one across restarts, and the XPC endpoint the app pushes it through.
final class PolicyStore: NSObject, NSXPCListenerDelegate, FilterControl {
    static let shared = PolicyStore()

    private let lock = NSLock()
    private var current: FilterPolicy
    // When the app last pushed a policy; nil until it does after a start.
    private var pushedAt: Date?
    private var flows: [UUID: String] = [:]
    private var app: NSXPCConnection?
    private var lastReport: [String: Date] = [:]
    private static let key = "policy"
    private static let log = Logger(subsystem: "com.riverray.PlusOneMac.Filter", category: "policy")

    private override init() {
        current = UserDefaults.standard.data(forKey: Self.key)
            .flatMap { try? JSONDecoder().decode(FilterPolicy.self, from: $0) } ?? .fallback
    }

    var policy: FilterPolicy {
        lock.lock(); defer { lock.unlock() }
        return current.enforced(pushedAt: pushedAt, now: Date())
    }

    func remember(_ flow: NEFilterFlow, siteId: String) {
        lock.lock(); defer { lock.unlock() }
        flows[flow.identifier] = siteId
        if flows.count > 4096 { flows.removeAll() }
    }

    func forget(_ flow: NEFilterFlow) {
        lock.lock(); defer { lock.unlock() }
        flows[flow.identifier] = nil
    }

    func siteId(of flow: NEFilterFlow) -> String? {
        lock.lock(); defer { lock.unlock() }
        return flows[flow.identifier]
    }

    // At most one report per site per second: a page opens many connections.
    func reportBlocked(_ site: FilterPolicy.Site) {
        lock.lock()
        let now = Date()
        let due = lastReport[site.id].map { now.timeIntervalSince($0) >= 1 } ?? true
        if due { lastReport[site.id] = now }
        let app = self.app
        lock.unlock()
        guard due else { return }
        (app?.remoteObjectProxy as? FilterEvents)?.blocked(siteId: site.id)
    }

    func update(policy data: Data, reply: @escaping (Bool) -> Void) {
        guard let policy = try? JSONDecoder().decode(FilterPolicy.self, from: data) else { return reply(false) }
        let open = policy.sites.filter(\.open).map(\.name)
        lock.lock()
        if open != current.sites.filter(\.open).map(\.name) {
            Self.log.log("policy open: \(open.joined(separator: ", "), privacy: .public)")
        }
        current = policy
        pushedAt = Date()
        // The sender is the app; reports go back over its latest connection.
        if let sender = NSXPCConnection.current() { app = sender }
        lock.unlock()
        UserDefaults.standard.set(data, forKey: Self.key)
        reply(true)
    }

    // Only PlusOne for Mac, signed by the same team, may change the policy;
    // any other process could otherwise open every site.
    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        connection.setCodeSigningRequirement(
            #"identifier "com.riverray.PlusOneMac" and anchor apple generic and certificate leaf[subject.OU] = "76DJ96729W""#
        )
        connection.exportedInterface = NSXPCInterface(with: FilterControl.self)
        connection.exportedObject = self
        connection.remoteObjectInterface = NSXPCInterface(with: FilterEvents.self)
        connection.invalidationHandler = { [weak self, weak connection] in
            guard let self else { return }
            self.lock.lock()
            if self.app === connection { self.app = nil }
            self.lock.unlock()
        }
        connection.resume()
        lock.lock()
        app = connection
        lock.unlock()
        return true
    }
}
