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
        // The share service lays out the extension's view even though nothing is shown, and raises an
        // exception that ends the extension if there is none.
        view = NSView(frame: .zero)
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

/// Opens a file with the given app. The app is launched if it is not running.
///
/// Returns when Launch Services has handed the file to the app, or after `timeout` seconds. The extension can be
/// ended as soon as it completes its request, so it has to wait: an open that is still in flight is lost then.
func open(_ fileURL: URL, withAppAt appURL: URL, timeout: TimeInterval = 3) async {
    await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
        let once = ResumeOnce(continuation)
        NSWorkspace.shared.open([fileURL], withApplicationAt: appURL, configuration: NSWorkspace.OpenConfiguration()) { _, error in
            if let error {
                print("Error opening \(fileURL) with the application: \(error.localizedDescription)")
            }
            once.resume()
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + timeout) {
            once.resume()
        }
    }
}

/// Resumes a continuation exactly once, whichever caller comes first.
private final class ResumeOnce: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Void, Never>?

    init(_ continuation: CheckedContinuation<Void, Never>) {
        self.continuation = continuation
    }

    func resume() {
        lock.lock()
        let continuation = self.continuation
        self.continuation = nil
        lock.unlock()
        continuation?.resume()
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
