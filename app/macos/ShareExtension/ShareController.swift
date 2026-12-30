import SwiftUI

final class ShareController: ExtensionController {
    override func run(_ context: NSExtensionContext) async throws -> [NSExtensionItem] {
        var urls: [URL] = []
        var string: String?
        
        for attachment in context.attachments {
            if attachment.hasItemConforming(to: .url) {
                do {
                    let url = try await attachment.loadItem(ofClass: NSURL.self) as URL
                    if url.isFileURL {
                        urls.append(url)
                    } else {
                        string = url.absoluteString
                    }
                } catch {
                    print("Failed to load URL: \(error)")
                }
            } else {
                print("This attachment type are not supported yet")
            }
        }
        
        if let text = context.textContent.body {
            string = text
        }
        
        if urls.isEmpty && string == nil {
            context.cancel()
            return []
        }
        
        /// - SeeAlso: [``Shared/createBookmarkForFile(at:)``](x-source-tag://create-bookmark-func)
        let bookmarks: [Data] = urls.compactMap { createBookmarkForFile(at: $0) }
        
        // Hand the items over to the main app, which is launched if it is not running.
        /// - SeeAlso: [``Shared/ShareHandoff``](x-source-tag://share-handoff)
        let handoff = ShareHandoff(files: bookmarks, strings: string.map { [$0] } ?? [])
        let handoffURL = try handoff.write()
        
        // Wait until Launch Services has handed the file over. `ExtensionController` completes the request
        // when this method returns, and the extension may be ended right after that.
        await open(handoffURL, withAppAt: getParentAppURL())
        
        return []
    }
}
