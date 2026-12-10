import Foundation

// Safari requires a native handler for a web extension. PlusOne's extension
// talks to the Mac app over 127.0.0.1 instead, so native messages get an
// empty reply.
final class SafariWebExtensionHandler: NSObject, NSExtensionRequestHandling {
    func beginRequest(with context: NSExtensionContext) {
        context.completeRequest(returningItems: [], completionHandler: nil)
    }
}
