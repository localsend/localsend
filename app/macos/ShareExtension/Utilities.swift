import SwiftUI
import UniformTypeIdentifiers


extension Sequence where Element: Sequence {
    func flatten() -> [Element.Element] {
        // TODO: Make this `flatMap(\.self)` when https://github.com/apple/swift/issues/55343 is fixed.
        flatMap { $0 }
    }
}

struct TextContent {
    var title: String?
    var body: String?
}

extension NSExtensionContext {
    var inputItemsTyped: [NSExtensionItem] { inputItems as! [NSExtensionItem] }
    
    var attachments: [NSItemProvider] {
        inputItemsTyped.compactMap(\.attachments).flatten()
    }
    
    var textContent: TextContent {
        TextContent(
            title: inputItemsTyped.first?.attributedTitle?.string,
            body: inputItemsTyped.first?.attributedContentText?.string
        )
    }
}


// Strongly-typed versions of some of the methods.
extension NSItemProvider {
    func hasItemConforming(to contentType: UTType) -> Bool {
        hasItemConformingToTypeIdentifier(contentType.identifier)
    }
}


extension NSError {
    static let userCancelled = NSError(domain: NSCocoaErrorDomain, code: NSUserCancelledError, userInfo: nil)
}


extension NSExtensionContext {
    func cancel() {
        cancelRequest(withError: NSError.userCancelled)
    }
}

@MainActor
extension NSItemProvider {
    func loadItem<T>(ofClass cls: T.Type) async throws -> T where T: NSItemProviderReading {
        try await withCheckedThrowingContinuation { continuation in
            _ = self.loadObject(ofClass: cls) { (item, error) in
                if let error = error {
                    continuation.resume(throwing: error)
                } else if let item = item as? T {
                    continuation.resume(returning: item)
                } else {
                    continuation.resume(throwing: NSError(domain: "ItemProviderError", code: 0, userInfo: [NSLocalizedDescriptionKey: "Failed to load item of expected type"]))
                }
            }
        }
    }
}


@MainActor
class ExtensionController: NSViewController {
    @MainActor
    init() {
        super.init(nibName: nil, bundle: nil)
    }
    
    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError()
    }
    
    override func loadView() {
        Task { @MainActor in // Not sure if this is needed, but added just in case.
            do {
                extensionContext!.completeRequest(
                    returningItems: try await run(extensionContext!),
                    completionHandler: nil
                )
            } catch {
                extensionContext!.cancelRequest(withError: error)
            }
        }
    }
    
    func run(_ context: NSExtensionContext) async throws -> [NSExtensionItem] { [] }
}

extension NSItemProvider: @unchecked Sendable {}

/// Opens a file with the given app without waiting for the result. The app is launched if it is not running.
func open(_ fileURL: URL, withAppAt appURL: URL) {
    // Keeps the extension alive until Launch Services has passed the file to the app
    let activity = ProcessInfo.processInfo.beginActivity(options: .userInitiated, reason: "Open \(fileURL.lastPathComponent)")
    NSWorkspace.shared.open([fileURL], withApplicationAt: appURL, configuration: NSWorkspace.OpenConfiguration()) { _, error in
        if let error {
            print("Error opening \(fileURL) with the application: \(error.localizedDescription)")
        }
        ProcessInfo.processInfo.endActivity(activity)
    }
}

/// Peel off 3 directory levels to get the containing app URL from the app extension
/// MY_APP.app/Contents/PlugIns/MY_APP_EXTENSION.appex
func getParentAppURL() -> URL {
    Bundle.main.bundleURL
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
}
