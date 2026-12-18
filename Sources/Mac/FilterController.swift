import Foundation
import NetworkExtension
import SystemExtensions

// Installs the network filter system extension, turns the content filter
// on, and keeps the filter's policy in step with the store. macOS asks the
// user once, in System Settings, to allow the system extension.
@MainActor
final class FilterController: NSObject, ObservableObject {
    static let shared = FilterController()
    static let extensionId = "com.riverray.PlusOneMac.Filter"

    enum Status: Equatable {
        case unknown
        case needsApproval
        case on
        case off
        case failed(String)
    }

    @Published private(set) var status: Status = .unknown

    private var connection: NSXPCConnection?
    private var lastPushed: FilterPolicy?
    private var lastPushedAt = Date.distantPast
    // The oldest push still waiting for the filter's answer.
    private var awaitingSince: Date?
    private var loggedOpen: [String]?
    private var loggedSkip = false
    // Called when the filter dropped a connection to a closed site.
    var onBlocked: ((String) -> Void)?

    func activate() {
        let request = OSSystemExtensionRequest.activationRequest(forExtensionWithIdentifier: Self.extensionId, queue: .main)
        request.delegate = self
        OSSystemExtensionManager.shared.submitRequest(request)
    }

    private func enableFilter() {
        let manager = NEFilterManager.shared()
        manager.loadFromPreferences { error in
            Task { @MainActor in
                if let error { return self.fail("load: \(error.localizedDescription)") }
                if manager.providerConfiguration == nil {
                    let configuration = NEFilterProviderConfiguration()
                    configuration.filterSockets = true
                    configuration.filterPackets = false
                    manager.providerConfiguration = configuration
                    manager.localizedDescription = "PlusOne"
                }
                manager.isEnabled = true
                manager.saveToPreferences { error in
                    Task { @MainActor in
                        if let error { return self.fail("save: \(error.localizedDescription)") }
                        self.status = .on
                        DiagLogMac.log("filter on")
                        self.connect()
                    }
                }
            }
        }
    }

    // Reads whether the content filter is still on; the user can turn it off
    // in System Settings.
    func refreshEnabled() {
        NEFilterManager.shared().loadFromPreferences { _ in
            Task { @MainActor in
                let on = NEFilterManager.shared().isEnabled
                if on != (self.status == .on), self.status != .needsApproval {
                    self.status = on ? .on : .off
                    DiagLogMac.log("filter enabled=\(on)")
                }
            }
        }
    }

    private func fail(_ message: String) {
        status = .failed(message)
        DiagLogMac.log("filter failed: \(message)")
    }

    // MARK: Policy

    private func connect() {
        connection?.invalidate()
        let connection = NSXPCConnection(machServiceName: FilterIPC.machService, options: .privileged)
        connection.remoteObjectInterface = NSXPCInterface(with: FilterControl.self)
        connection.exportedInterface = NSXPCInterface(with: FilterEvents.self)
        connection.exportedObject = FilterEventsReceiver { [weak self] id in
            Task { @MainActor in self?.onBlocked?(id) }
        }
        connection.invalidationHandler = { [weak self, weak connection] in
            Task { @MainActor in
                // A replaced connection reports in after its successor is up.
                guard let self, self.connection === connection else { return }
                self.connection = nil
                self.lastPushed = nil
            }
        }
        // The filter restarted or dropped the link; the next push reaches it
        // over a fresh connection.
        connection.interruptionHandler = { [weak self] in
            Task { @MainActor in
                DiagLogMac.log("filter connection interrupted")
                self?.lastPushed = nil
            }
        }
        connection.resume()
        self.connection = connection
        lastPushed = nil
    }

    // Whether the filter has accepted a policy that lets this site through,
    // so a page sent to it now loads instead of being dropped.
    func filterAllows(siteId: UUID) -> Bool {
        lastPushed?.sites.first { $0.id == siteId.uuidString }?.open ?? false
    }

    // Sends the policy when it differs from the last one the filter accepted,
    // and every few seconds regardless, which also tells the filter where to
    // send its reports.
    func push(_ policy: FilterPolicy) {
        guard status == .on else {
            if !loggedSkip { DiagLogMac.log("filter push skipped, status=\(status)") }
            loggedSkip = true
            return
        }
        loggedSkip = false
        // A link can go quiet without an error, as across sleep: messages
        // stop arriving and no answer comes. A fresh connection recovers it.
        if let since = awaitingSince, Date().timeIntervalSince(since) > 10 {
            DiagLogMac.log("filter stopped answering; reconnecting")
            awaitingSince = nil
            connection?.invalidate()
            connect()
        }
        if connection == nil { connect() }
        guard policy != lastPushed || Date().timeIntervalSince(lastPushedAt) > 5, let connection,
              let data = try? JSONEncoder().encode(policy) else { return }
        let proxy = connection.remoteObjectProxyWithErrorHandler { error in
            Task { @MainActor in
                DiagLogMac.log("filter push failed: \(error.localizedDescription)")
                self.connection?.invalidate()
            }
        } as? FilterControl
        if awaitingSince == nil { awaitingSince = Date() }
        proxy?.update(policy: data) { accepted in
            Task { @MainActor in
                self.awaitingSince = nil
                if accepted {
                    if self.lastPushed == nil { DiagLogMac.log("filter accepted the policy") }
                    let open = policy.sites.filter(\.open).map(\.name)
                    if open != self.loggedOpen {
                        DiagLogMac.log("filter has open: \(open.isEmpty ? "none" : open.joined(separator: ", "))")
                        self.loggedOpen = open
                    }
                    self.lastPushed = policy
                    self.lastPushedAt = Date()
                }
            }
        }
    }
}

extension FilterController: OSSystemExtensionRequestDelegate {
    nonisolated func request(_ request: OSSystemExtensionRequest,
                             actionForReplacingExtension existing: OSSystemExtensionProperties,
                             withExtension ext: OSSystemExtensionProperties) -> OSSystemExtensionRequest.ReplacementAction {
        .replace
    }

    nonisolated func requestNeedsUserApproval(_ request: OSSystemExtensionRequest) {
        Task { @MainActor in
            self.status = .needsApproval
            DiagLogMac.log("filter needs approval")
        }
    }

    nonisolated func request(_ request: OSSystemExtensionRequest, didFinishWithResult result: OSSystemExtensionRequest.Result) {
        Task { @MainActor in
            DiagLogMac.log("filter extension activated, result=\(result.rawValue)")
            self.enableFilter()
        }
    }

    nonisolated func request(_ request: OSSystemExtensionRequest, didFailWithError error: Error) {
        Task { @MainActor in self.fail("activate: \(error.localizedDescription)") }
    }
}

private final class FilterEventsReceiver: NSObject, FilterEvents {
    private let handler: (String) -> Void
    init(_ handler: @escaping (String) -> Void) { self.handler = handler }
    func blocked(siteId: String) { handler(siteId) }
}
