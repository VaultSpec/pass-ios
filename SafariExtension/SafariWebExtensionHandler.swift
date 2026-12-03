import Foundation
import SafariServices
import os

/// The Safari Web Extension's native side. The extension (SafariExtensionResources, built from the pass-FE repo's
/// `extension` folder) does all its work in Safari and doesn't message the app, so this only answers a ping.
final class SafariWebExtensionHandler: NSObject, NSExtensionRequestHandling {
    func beginRequest(with context: NSExtensionContext) {
        let response = NSExtensionItem()
        response.userInfo = [SFExtensionMessageKey: ["ok": true]]
        context.completeRequest(returningItems: [response], completionHandler: nil)
    }
}
