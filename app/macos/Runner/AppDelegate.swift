import Cocoa
import FlutterMacOS
import Defaults
import DockProgress
import LaunchAtLogin

extension Defaults.Keys {
    static let destinationFolderBookmark = Key<FileBookmarkData?>("destinationFolderBookmark", default: nil, suite: .standard)
    static let tlsCertificateBookmark = Key<FileBookmarkData?>("tlsCertificateBookmark", default: nil, suite: .standard)
    static let tlsPrivateKeyBookmark = Key<FileBookmarkData?>("tlsPrivateKeyBookmark", default: nil, suite: .standard)
}

enum DockIcon: CaseIterable {
    case regular
    case error
    case success
}

@main
class AppDelegate: FlutterAppDelegate {
    private var statusItem: NSStatusItem?
    private var channel: FlutterMethodChannel?
    /// Files and strings that wait to be sent to Flutter, see `addPendingItems`.
    private var pendingFiles: [FileBookmarkData] = []
    private var pendingStrings: [String] = []
    private var isMethodChannelInitialized = false
    private var isLaunchedAsLoginItem: Bool?
    private var pendingLoginItemResults: [FlutterResult] = []
    
    override func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool {
        return true
    }
    
    override func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        // LocalSend handles the close event manually
        return false
    }
    
    func registerMethodChannel(binaryMessenger: FlutterBinaryMessenger) {
        channel = FlutterMethodChannel(name: "main-delegate-channel", binaryMessenger: binaryMessenger)
        channel?.setMethodCallHandler(handleFlutterCall)
    }

    override func applicationDidFinishLaunching(_ notification: Notification) {
        NSApplication.shared.servicesProvider = self
        
        let localsendBrandColor = NSColor(red: 0, green: 0.392, blue: 0.353, alpha: 0.8) // #00645a
        DockProgress.style = .squircle(color: localsendBrandColor)
        
        isLaunchedAsLoginItem = LaunchAtLogin.wasLaunchedAtLogin
        for result in pendingLoginItemResults {
            result(isLaunchedAsLoginItem)
        }
        pendingLoginItemResults.removeAll()
        
        restoreDestinationFolderAccess()
        restoreCustomTlsCertificateAccess()
    }
    
    override func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showLocalSendFromMenuBar()
        return false
    }
    
    /// Queues files and strings for Flutter. They are sent right away if Flutter is ready to receive them.
    func addPendingItems(files: [FileBookmarkData] = [], strings: [String] = []) {
        pendingFiles.append(contentsOf: files)
        pendingStrings.append(contentsOf: strings)
        sendPendingItemsToFlutter()
    }
    
    private func setDockIcon(icon: DockIcon) {
        switch icon {
        case .regular:
            NSApplication.shared.applicationIconImage = NSImage(named: NSImage.applicationIconName)
        case .error:
            NSApplication.shared.applicationIconImage = NSImage(named: "AppIconWithErrorMark")!
        case .success:
            NSApplication.shared.applicationIconImage = NSImage(named: "AppIconWithSuccessMark")!
        }
    }
    
    private func setupStatusBarItem(i18n: [String: String]) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = statusItem?.button {
            let image = NSImage(named: "StatusBarItemIcon")
            image!.size = NSSize(width: 18, height: 18)
            image!.isTemplate = true
            button.image = image
            
            let menu = NSMenu()
            
            let openString = i18n["open"]!
            let openItem = NSMenuItem(title: openString, action: #selector(showLocalSendFromMenuBar), keyEquivalent: "o")
            menu.addItem(openItem)
            
            let quitString = i18n["quit"]!
            let quitItem = NSMenuItem(title: quitString, action: #selector(quitApp), keyEquivalent: "q")
            menu.addItem(quitItem)
            
            statusItem?.menu = menu
            
            let dragView = ContentDropView(frame: button.bounds)
            button.addSubview(dragView)
            
            dragView.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                dragView.topAnchor.constraint(equalTo: button.topAnchor),
                dragView.leadingAnchor.constraint(equalTo: button.leadingAnchor),
                dragView.trailingAnchor.constraint(equalTo: button.trailingAnchor),
                dragView.bottomAnchor.constraint(equalTo: button.bottomAnchor)
            ])
        }
    }
    
    @objc func showLocalSendFromMenuBar() {
        channel?.invokeMethod("showLocalSendFromMenuBar", arguments: nil)
    }
    
    @objc private func quitApp() {
        NSApp.terminate(nil)
    }
    
    private func sendPendingItemsToFlutter() {
        guard isMethodChannelInitialized, !(pendingFiles.isEmpty && pendingStrings.isEmpty) else { return }
        
        let fileBookmarks = pendingFiles
        let strings = pendingStrings
        pendingFiles = []
        pendingStrings = []
        
        var filePaths: [String] = []
        for bookmark in fileBookmarks {
            if let url = SecurityScopedResourceManager.shared.startAccessing(bookmark: bookmark) {
                filePaths.append(url.path)
            }
        }
        
        if !filePaths.isEmpty {
            channel?.invokeMethod("onPendingFiles", arguments: filePaths)
        }
        if !strings.isEmpty {
            channel?.invokeMethod("onPendingStrings", arguments: strings)
        }
        
        self.showLocalSendFromMenuBar()
    }
    
    // START: handle opened files
    @MainActor private func handleFlutterCall(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
        switch call.method {
        case "methodChannelInitialized":
            /// Any call to the channel is dropped until methodChannelInitialized is called from Flutter
            isMethodChannelInitialized = true
            sendPendingItemsToFlutter()
            result(nil)
        case "setupStatusBar":
            let i18n = call.arguments as! [String: String]
            setupStatusBarItem(i18n: i18n)
            result(nil)
        case "restoreWindowFrame":
            guard let window = mainFlutterWindow else {
                result(FlutterError(code: "WINDOW_UNAVAILABLE", message: "Main window is unavailable", details: nil))
                return
            }
            result(window.setFrameUsingName("LocalSendMainWindow"))
        case "configureWindowFrameAutosave":
            let windowFrameStorageName = "LocalSendMainWindow"
            guard let arguments = call.arguments as? [String: Any],
                  let enabled = arguments["enabled"] as? Bool else {
                result(FlutterError(code: "INVALID_ARGUMENT", message: "Expected window frame autosave options", details: nil))
                return
            }
            guard let window = mainFlutterWindow else {
                result(FlutterError(code: "WINDOW_UNAVAILABLE", message: "Main window is unavailable", details: nil))
                return
            }
            if enabled {
                // AppKit reloads the saved frame when enabling autosave. Keep the current placement.
                window.saveFrame(usingName: windowFrameStorageName)
                guard window.setFrameAutosaveName(windowFrameStorageName) else {
                    result(FlutterError(code: "AUTOSAVE_UNAVAILABLE", message: "Window frame autosave name is unavailable", details: nil))
                    return
                }
            } else {
                guard window.setFrameAutosaveName("") else {
                    result(FlutterError(code: "AUTOSAVE_UNAVAILABLE", message: "Could not disable window frame autosave", details: nil))
                    return
                }
                NSWindow.removeFrame(usingName: windowFrameStorageName)
            }
            result(nil)
        case "removeDestinationFolderAccess":
            removeExistingDestinationAccess()
            result(nil)
        case "persistDestinationFolderAccess":
            let folderPath = call.arguments as! String
            do {
                try saveDestinationFolderAccess(folderPath)
                result(nil)
            } catch {
                result(FlutterError(code: "REQUEST_FOLDER_ACCESS_FAILED", message: "An error occurred while requesting folder access", details: nil))
            }
        case "persistCustomTlsCertificateAccess":
            guard let arguments = call.arguments as? [String: Any],
                  let certificatePath = arguments["certificatePath"] as? String,
                  let privateKeyPath = arguments["privateKeyPath"] as? String else {
                result(FlutterError(code: "INVALID_ARGUMENT", message: "Expected certificatePath and privateKeyPath", details: nil))
                return
            }
            do {
                try saveCustomTlsCertificateAccess(certificatePath: certificatePath, privateKeyPath: privateKeyPath)
                result(nil)
            } catch {
                result(FlutterError(code: "REQUEST_CERTIFICATE_ACCESS_FAILED", message: "An error occurred while requesting access to the certificate files", details: nil))
            }
        case "removeCustomTlsCertificateAccess":
            removeCustomTlsCertificateAccess()
            result(nil)
        case "updateDockProgress":
            let progress = call.arguments as! Double
            DockProgress.progress = progress
            result(nil)
        case "setDockIcon":
            let newIconIndex = call.arguments as! Int
            let newIcon = DockIcon.allCases[newIconIndex]
            setDockIcon(icon: newIcon)
            result(nil)
        case "getLaunchAtLogin":
            result(LaunchAtLogin.isEnabled)
        case "setLaunchAtLogin":
            if let launchAtLogin = call.arguments as? Bool {
                LaunchAtLogin.isEnabled = launchAtLogin
                result(nil)
            } else {
                result(FlutterError(code: "INVALID_ARGUMENT", message: "Expected a boolean value", details: nil))
            }
        case "getLaunchAtLoginMinimized":
            result(UserDefaults.standard.bool(forKey: "launchAtLoginMinimized"))
        case "setLaunchAtLoginMinimized":
            if let launchAtLoginMinimized = call.arguments as? Bool {
                UserDefaults.standard.set(launchAtLoginMinimized, forKey: "launchAtLoginMinimized")
                result(nil)
            } else {
                result(FlutterError(code: "INVALID_ARGUMENT", message: "Expected a boolean value", details: nil))
            }
        case "isLaunchedAsLoginItem":
            if let isLaunchedAsLoginItem = isLaunchedAsLoginItem {
                result(isLaunchedAsLoginItem)
            } else {
                // The launch Apple event is only available in `applicationDidFinishLaunching`.
                pendingLoginItemResults.append(result)
            }
        case "isReduceMotionEnabled":
            result(NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
        case "openFirewallSettings":
            openFirewallSettings()
            result(nil)
        default:
            result(FlutterMethodNotImplemented)
        }
    }
    
    private func saveDestinationFolderAccess(_ folderPath: String) throws {
        let folderURL = URL(fileURLWithPath: folderPath)
        let bookmarkData = try folderURL.bookmarkData(
            options: [.withSecurityScope],
            includingResourceValuesForKeys: nil,
            relativeTo: nil
        )
        Defaults[.destinationFolderBookmark] = bookmarkData
    }
    
    private func removeExistingDestinationAccess() {
        guard let existingBookmarkData = Defaults[.destinationFolderBookmark] else { return }
        if let url = SecurityScopedResourceManager.shared.startAccessing(bookmark: existingBookmarkData) {
            SecurityScopedResourceManager.shared.stopAccessing(url: url)
            Defaults[.destinationFolderBookmark] = nil
        }
    }
    
    private func restoreDestinationFolderAccess() {
        guard let bookmarkData = Defaults[.destinationFolderBookmark] else { return }
        do {
            var isStale = false
            let url = try URL(resolvingBookmarkData: bookmarkData, options: .withSecurityScope, bookmarkDataIsStale: &isStale)
            if !isStale {
                let _ = url.startAccessingSecurityScopedResource()
            }
        } catch {
            print("Failed to restore folder access: \(error)")
        }
    }

    private func saveCustomTlsCertificateAccess(certificatePath: String, privateKeyPath: String) throws {
        // Create both bookmarks before replacing the previous ones, so a failure
        // leaves the previously working access untouched.
        let certificateBookmark = try createSecurityScopedFileBookmark(certificatePath)
        let privateKeyBookmark = try createSecurityScopedFileBookmark(privateKeyPath)
        removeCustomTlsCertificateAccess()
        Defaults[.tlsCertificateBookmark] = certificateBookmark
        Defaults[.tlsPrivateKeyBookmark] = privateKeyBookmark
    }

    private func createSecurityScopedFileBookmark(_ filePath: String) throws -> FileBookmarkData {
        let fileURL = URL(fileURLWithPath: filePath)
        return try fileURL.bookmarkData(
            options: [.withSecurityScope],
            includingResourceValuesForKeys: nil,
            relativeTo: nil
        )
    }

    private func removeCustomTlsCertificateAccess() {
        stopAccessingSecurityScopedBookmark(Defaults[.tlsCertificateBookmark])
        stopAccessingSecurityScopedBookmark(Defaults[.tlsPrivateKeyBookmark])
        Defaults[.tlsCertificateBookmark] = nil
        Defaults[.tlsPrivateKeyBookmark] = nil
    }

    private func restoreCustomTlsCertificateAccess() {
        restoreSecurityScopedFileBookmark(Defaults[.tlsCertificateBookmark], name: "TLS certificate") { Defaults[.tlsCertificateBookmark] = $0 }
        restoreSecurityScopedFileBookmark(Defaults[.tlsPrivateKeyBookmark], name: "TLS private key") { Defaults[.tlsPrivateKeyBookmark] = $0 }
    }

    private func restoreSecurityScopedFileBookmark(
        _ bookmark: FileBookmarkData?,
        name: String,
        refresh: (FileBookmarkData) -> Void
    ) {
        guard let bookmark = bookmark else { return }
        do {
            var isStale = false
            let url = try URL(resolvingBookmarkData: bookmark, options: .withSecurityScope, bookmarkDataIsStale: &isStale)
            let didStartAccessing = url.startAccessingSecurityScopedResource()
            if !didStartAccessing {
                print("Failed to start accessing the \(name) security-scoped resource")
            }
            if isStale && didStartAccessing {
                if let refreshedBookmark = try? createSecurityScopedFileBookmark(url.path) {
                    refresh(refreshedBookmark)
                }
            }
        } catch {
            print("Failed to restore access to \(name): \(error)")
        }
    }

    private func stopAccessingSecurityScopedBookmark(_ bookmark: FileBookmarkData?) {
        guard let bookmark = bookmark else { return }
        var isStale = false
        if let url = try? URL(resolvingBookmarkData: bookmark, options: .withSecurityScope, bookmarkDataIsStale: &isStale) {
            url.stopAccessingSecurityScopedResource()
        }
    }
    
    override func application(_ sender: NSApplication, openFile filename: String) -> Bool {
        /**
         Although file URLs shared via the dock icon or the "open with" file menu item already contain access permission, we pass this through the bookmark mechanism for uniformity and readability of the code with URLs shared from the share extension.
         - SeeAlso: [Enabling App Sandbox#Enabling User-Selected File Access](https://developer.apple.com/library/archive/documentation/Miscellaneous/Reference/EntitlementKeyReference/Chapters/EnablingAppSandbox.html#//apple_ref/doc/uid/TP40011195-CH4-SW6)
         - SeeAlso: [``Shared/createBookmarkForFile(at:)``](x-source-tag://create-bookmark-func)
         */
        handleOpenedURLs([URL(fileURLWithPath: filename)])
        return true
    }
    
    override func application(_ sender: NSApplication, openFiles filenames: [String]) {
        handleOpenedURLs(filenames.map { URL(fileURLWithPath: $0) })
    }

    override func application(_ application: NSApplication, open urls: [URL]) {
        handleOpenedURLs(urls)
    }
    
    private func handleOpenedURLs(_ urls: [URL]) {
        var files: [FileBookmarkData] = []
        var strings: [String] = []
        
        for url in urls {
            if !url.isFileURL {
                strings.append(url.absoluteString)
            } else if let handoff = ShareHandoff.consume(at: url) {
                /// Items from the share extension
                /// - SeeAlso: [``Shared/ShareHandoff``](x-source-tag://share-handoff)
                files.append(contentsOf: handoff.files)
                strings.append(contentsOf: handoff.strings)
            } else if let fileBookmark = createBookmarkForFile(at: url) {
                files.append(fileBookmark)
            }
        }
        
        addPendingItems(files: files, strings: strings)
    }
    // END: handle opened files

    /// Also handles text dropped on the Dock icon
    @objc func handleSendTextService(_ pasteboard: NSPasteboard, userData: String, error: NSErrorPointer) {
        guard let string = pasteboard.string(forType: .string) else { return }
        addPendingItems(strings: [string])
    }
}
