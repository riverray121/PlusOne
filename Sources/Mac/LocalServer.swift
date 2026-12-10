import Foundation
import Network

// Minimal HTTP/1.1 JSON server on 127.0.0.1 for the browser extensions,
// which cannot reach the app any other way from every browser. Endpoints:
//   GET  /state
//   POST /use               {"siteId": "<uuid>"}
//   POST /countdown/start   {"siteId": "<uuid>"}
//   POST /countdown/finish  {"siteId": "<uuid>"}
// Every reply is the store's snapshot. One request per connection.
final class LocalServer {
    static let port: NWEndpoint.Port = 47321

    private var listener: NWListener?
    private let queue = DispatchQueue(label: "com.riverray.plusone.mac.server")

    func start() {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: Self.port)
        parameters.allowLocalEndpointReuse = true
        guard let listener = try? NWListener(using: parameters) else {
            NSLog("PlusOne: could not create listener")
            return
        }
        listener.newConnectionHandler = { [weak self] connection in
            self?.serve(connection)
        }
        listener.stateUpdateHandler = { state in
            if case .failed(let error) = state { NSLog("PlusOne: listener failed: \(error)") }
        }
        listener.start(queue: queue)
        self.listener = listener
    }

    private func serve(_ connection: NWConnection) {
        connection.start(queue: queue)
        receive(connection, buffer: Data())
    }

    // Reads until the headers and the declared body have arrived.
    private func receive(_ connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, complete, error in
            guard let self else { return }
            var buffer = buffer
            if let data { buffer.append(data) }
            if let request = Request(buffer) {
                Task { @MainActor in
                    let body = Self.handle(request)
                    self.reply(connection, status: body == nil ? 404 : 200, json: body ?? ["error": "not found"])
                }
            } else if complete || error != nil || buffer.count > 1_000_000 {
                connection.cancel()
            } else {
                self.receive(connection, buffer: buffer)
            }
        }
    }

    @MainActor
    private static func handle(_ request: Request) -> [String: Any]? {
        let store = SiteStore.shared
        let siteId = (request.json?["siteId"] as? String).flatMap(UUID.init(uuidString:))
        switch (request.method, request.path) {
        case ("OPTIONS", _):
            return [:]
        case ("GET", "/state"):
            break
        case ("POST", "/use"):
            if let siteId { store.recordUse(siteId: siteId) }
        case ("POST", "/countdown/start"):
            if let siteId { store.startCountdown(siteId: siteId) }
        case ("POST", "/countdown/finish"):
            if let siteId { store.finishCountdown(siteId: siteId) }
        default:
            return nil
        }
        return store.snapshot()
    }

    private func reply(_ connection: NWConnection, status: Int, json: [String: Any]) {
        let body = (try? JSONSerialization.data(withJSONObject: json)) ?? Data("{}".utf8)
        // Extensions call from their own origins; any origin may read.
        let head = [
            "HTTP/1.1 \(status) \(status == 200 ? "OK" : "Not Found")",
            "Content-Type: application/json",
            "Content-Length: \(body.count)",
            "Access-Control-Allow-Origin: *",
            "Access-Control-Allow-Methods: GET, POST, OPTIONS",
            "Access-Control-Allow-Headers: Content-Type",
            "Access-Control-Allow-Private-Network: true",
            "Connection: close",
            "", "",
        ].joined(separator: "\r\n")
        connection.send(content: Data(head.utf8) + body, completion: .contentProcessed { _ in
            connection.cancel()
        })
    }
}

private struct Request {
    let method: String
    let path: String
    let json: [String: Any]?

    // nil until the full request has arrived.
    init?(_ data: Data) {
        guard let headerEnd = data.range(of: Data("\r\n\r\n".utf8)),
              let head = String(data: data[..<headerEnd.lowerBound], encoding: .utf8)
        else { return nil }
        let lines = head.components(separatedBy: "\r\n")
        let parts = lines.first?.split(separator: " ") ?? []
        guard parts.count >= 2 else { return nil }
        let length = lines.dropFirst()
            .first { $0.lowercased().hasPrefix("content-length:") }
            .flatMap { Int($0.split(separator: ":")[1].trimmingCharacters(in: .whitespaces)) } ?? 0
        let body = data[headerEnd.upperBound...]
        guard body.count >= length else { return nil }
        method = String(parts[0])
        path = String(parts[1].split(separator: "?").first ?? "")
        json = length > 0
            ? (try? JSONSerialization.jsonObject(with: body.prefix(length))) as? [String: Any]
            : nil
    }
}
