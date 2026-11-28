// AppClipRootView is the shared native "Send with LocalSend" media-transfer screen.
// The App Clip displays it directly; the installed Runner presents it for the same invocation URL.
// It is styled after LocalSend's own Flutter screens so the clip feels like the app:
//   - selection   -> Send tab (receiver card, "Media" big button, filled "Send" pill)
//   - connecting  -> SendPage (this device card, down arrow, receiver card, "Waiting for response…")
//   - sending     -> ProgressPage ("Sending files" list with thumbnails + bottom total-progress card)
// Colors are LocalSend's default Material 3 scheme (see AppClipTheme). Layout and colors are
// code-only: compiled by the iOS App Clip CI job, never rendered on a device yet (UNVERIFIED visually).
// Physical transfer remains device-unverified; AppClipProtocolTests cover the wire capability.
import PhotosUI
import SwiftUI

@available(iOS 16.0, *)
struct AppClipRootView: View {
    let invocation: AppClipInvocation
    let onDismiss: (() -> Void)?
    @StateObject private var coordinator: AppClipTransferCoordinator
    @State private var picks: [PhotosPickerItem] = []
    @State private var showAdvanced = false
    @Environment(\.scenePhase) private var scenePhase

    init(invocation: AppClipInvocation, onDismiss: (() -> Void)? = nil) {
        self.invocation = invocation
        self.onDismiss = onDismiss
        _coordinator = StateObject(wrappedValue: AppClipTransferCoordinator(invocation: invocation))
    }

    private var showsProgressPage: Bool {
        switch coordinator.phase {
        case .transferring, .completed: return true
        case .failed: return coordinator.didStartTransfer
        default: return false
        }
    }

    var body: some View {
        NavigationStack {
            ZStack {
                AppClipTheme.surface.ignoresSafeArea()
                if showsProgressPage {
                    progressPage
                } else if case .choosing = coordinator.phase {
                    selectionPage
                } else {
                    connectingPage
                }
                if let webView = coordinator.bootstrapWebView {
                    AppClipBootstrapWebView(webView: webView)
                        .frame(width: 1, height: 1)
                        .opacity(0.01)
                        .accessibilityHidden(true)
                }
            }
            .foregroundStyle(AppClipTheme.onSurface)
            .navigationTitle(showsProgressPage ? "Sending files" : "LocalSend")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if let onDismiss {
                    // navigationCloseButton — closes the installed-app sheet and cancels active transfer work.
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Close") {
                            coordinator.cancel()
                            onDismiss()
                        }
                    }
                }
            }
        }
        .tint(AppClipTheme.primary)
        .onChange(of: scenePhase) { phase in
            if phase == .background && coordinator.isActive { coordinator.cancel() }
        }
        .onDisappear {
            if coordinator.isActive { coordinator.cancel() }
        }
    }

    // MARK: - Selection (LocalSend Send tab)

    private var selectionPage: some View {
        VStack(alignment: .leading, spacing: 20) {
            // receiverDeviceCard — rounded teal-tinted card with phone icon, Android device name and "HTTP" badge.
            AppClipDeviceTile(name: invocation.receiverName, badges: ["HTTP"])
            Text("Selection").font(.title3)
            Text(picks.isEmpty ? "Choose photos or videos to send." : "Files: \(picks.count)")
                .foregroundStyle(picks.isEmpty ? AppClipTheme.grey : AppClipTheme.onSurface)
            // mediaBigButton — 90×65 rounded square, filled teal, photo icon over "Media" (LocalSend BigButton).
            PhotosPicker(selection: $picks, maxSelectionCount: 100, matching: .any(of: [.images, .videos])) {
                VStack {
                    Image(systemName: "photo")
                    Spacer(minLength: 0)
                    Text("Media").lineLimit(1).minimumScaleFactor(0.7)
                }
                .padding(.top, 10)
                .padding(.bottom, 8)
                .padding(.horizontal, 2)
                .frame(width: 90, height: 65)
                .foregroundStyle(AppClipTheme.onPrimary)
                .background(RoundedRectangle(cornerRadius: 10).fill(AppClipTheme.primary))
            }
            Spacer()
            // sendFilledPill — full-width teal capsule "Send" with paper-plane icon; starts the transfer.
            Button { coordinator.send(picks) } label: {
                Label("Send", systemImage: "paperplane.fill").frame(maxWidth: .infinity)
            }
            .buttonStyle(AppClipFilledButtonStyle())
            .disabled(picks.isEmpty)
        }
        .padding(15)
        .frame(maxWidth: 600)
    }

    // MARK: - Connecting (LocalSend SendPage)

    private var connectingPage: some View {
        VStack(spacing: 0) {
            VStack(spacing: 20) {
                // thisDeviceCard — top card: this iPhone's name with "HTTP" and "iPhone" badges.
                AppClipDeviceTile(name: Self.thisDeviceName, badges: ["HTTP", "iPhone"])
                // downArrowIcon — plain arrow between the two device cards.
                Image(systemName: "arrow.down").font(.system(size: 22))
                // receiverDeviceCard — bottom card: the Android receiver.
                AppClipDeviceTile(name: invocation.receiverName, badges: ["HTTP"])
            }
            Spacer()
            connectingStatus.padding(.bottom, 20)
            if coordinator.isActive {
                // cancelFilledPill — teal capsule "Cancel" with ✕ icon; tears down the hotspot/session.
                Button { coordinator.cancel() } label: { Label("Cancel", systemImage: "xmark") }
                    .buttonStyle(AppClipFilledButtonStyle())
            } else {
                // tryAgainFilledPill — teal capsule; returns to the selection screen keeping the picks.
                Button { coordinator.reset() } label: { Label("Try again", systemImage: "arrow.clockwise") }
                    .buttonStyle(AppClipFilledButtonStyle())
            }
        }
        .padding(.horizontal, 15)
        .padding(.vertical, 30)
        .frame(maxWidth: 600)
    }

    @ViewBuilder
    private var connectingStatus: some View {
        switch coordinator.phase {
        case .staging:
            statusWithSpinner("Preparing selected items…")
        case .joining:
            statusWithSpinner("Connecting privately…")
        case .waitingForReceiver:
            Text("Waiting for response…").multilineTextAlignment(.center)
        case .failed(let message):
            // warningMessageText — orange centered error text (LocalSend "warning" color).
            Text(message).foregroundStyle(AppClipTheme.warning).multilineTextAlignment(.center)
        default:
            EmptyView()
        }
    }

    private func statusWithSpinner(_ label: String) -> some View {
        VStack(spacing: 15) {
            Text(label).multilineTextAlignment(.center)
            // tealSpinner — small spinning ring under the status text while staging/joining.
            ProgressView()
        }
    }

    // MARK: - Sending (LocalSend ProgressPage)

    private var progressPage: some View {
        ZStack(alignment: .bottom) {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    if case .failed(let message) = coordinator.phase {
                        Text(message).foregroundStyle(AppClipTheme.warning).textSelection(.enabled)
                    }
                    ForEach(coordinator.files, id: \.id) { file in
                        fileRow(file)
                    }
                }
                .padding(.top, 20)
                .padding(.leading, 15)
                .padding(.trailing, 30)
                .padding(.bottom, showAdvanced ? 230 : 170)
            }
            totalProgressCard
                .padding(.horizontal, 10)
                .padding(.bottom, 10)
        }
        .frame(maxWidth: 600)
    }

    /// fileRow — 50 pt rounded thumbnail, "name (size)" and either a teal progress bar or a status word.
    private func fileRow(_ file: AppClipStagedFile) -> some View {
        HStack(spacing: 10) {
            thumbnail(file)
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 0) {
                    Text(file.name).lineLimit(1).truncationMode(.tail)
                    Text(" (\(Self.readableSize(file.size)))").fixedSize()
                }
                .font(.system(size: 16))
                fileStatus(file)
            }
        }
    }

    private func thumbnail(_ file: AppClipStagedFile) -> some View {
        ZStack {
            AppClipTheme.card
            if let image = coordinator.thumbnails[file.id] {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                Image(systemName: file.fileType == "video" ? "video" : "photo").font(.system(size: 24))
            }
        }
        .frame(width: 50, height: 50)
        .clipShape(RoundedRectangle(cornerRadius: 10))
    }

    @ViewBuilder
    private func fileStatus(_ file: AppClipStagedFile) -> some View {
        let sent = coordinator.fileBytes[file.id] ?? 0
        if coordinator.finishedFiles.contains(file.id) {
            Text("Done").foregroundStyle(AppClipTheme.primary)
        } else if case .transferring = coordinator.phase, sent > 0 {
            AppClipProgressBar(value: file.size == 0 ? 1 : Double(sent) / Double(file.size))
                .padding(.top, 5)
        } else if case .failed = coordinator.phase {
            Text("Error").foregroundStyle(AppClipTheme.warning)
        } else {
            Text("Queue").foregroundStyle(AppClipTheme.primary)
        }
    }

    /// totalProgressCard — bottom card: "Total progress (m:ss)" title, 10 pt teal bar, optional
    /// Files/Size/Speed lines, and "Advanced" + "Cancel"/"Done" text buttons on the right.
    private var totalProgressCard: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let fraction = coordinator.totalBytes == 0 ? 0 : Double(coordinator.sentBytes) / Double(coordinator.totalBytes)
            let speed = bytesPerSecond(now: context.date)
            VStack(alignment: .leading, spacing: 5) {
                Text(totalTitle(speed: speed)).font(.system(size: 20))
                AppClipProgressBar(value: fraction, cornerRadius: 5)
                    .animation(.easeOut(duration: 0.2), value: fraction)
                if showAdvanced {
                    VStack(alignment: .leading) {
                        Text("Files: \(coordinator.finishedFiles.count) / \(coordinator.files.count)")
                        Text("Size: \(Self.readableSize(coordinator.sentBytes)) / \(Self.readableSize(coordinator.totalBytes))")
                        if let speed { Text("Speed: \(Self.readableSize(speed))/s") }
                    }
                    .padding(.top, 10)
                    .padding(.bottom, 5)
                }
                HStack {
                    Spacer()
                    Button { showAdvanced.toggle() } label: {
                        Label(showAdvanced ? "Hide" : "Advanced", systemImage: "info.circle.fill")
                    }
                    .buttonStyle(AppClipTextButtonStyle())
                    if coordinator.isActive {
                        Button { coordinator.cancel() } label: { Label("Cancel", systemImage: "xmark") }
                            .buttonStyle(AppClipTextButtonStyle())
                    } else {
                        Button { finish() } label: { Label("Done", systemImage: "checkmark.circle.fill") }
                            .buttonStyle(AppClipTextButtonStyle())
                    }
                }
            }
            .padding(.horizontal, 15)
            .padding(.top, 10)
            .padding(.bottom, 5)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 12)
                    .fill(AppClipTheme.card)
                    .shadow(color: .black.opacity(0.15), radius: 1, y: 1)
            )
        }
    }

    private func finish() {
        if let onDismiss {
            onDismiss()
        } else {
            picks = []
            showAdvanced = false
            coordinator.reset()
        }
    }

    /// LocalSend shows speed and time only after 500 KB were sent (ProgressPage).
    private func bytesPerSecond(now: Date) -> UInt64? {
        guard let start = coordinator.transferStart, coordinator.sentBytes >= 500 * 1024 else { return nil }
        let elapsedMs = max((coordinator.transferEnd ?? now).timeIntervalSince(start) * 1000, 1)
        return UInt64(Double(coordinator.sentBytes) * 1000 / elapsedMs)
    }

    private func totalTitle(speed: UInt64?) -> String {
        switch coordinator.phase {
        case .completed: return "Finished"
        case .failed: return "Finished with error"
        default: return "Total progress (\(remainingTime(speed: speed)))"
        }
    }

    /// Same format as LocalSend's getRemainingTime: "m:ss" under an hour, "{h}h {m}m" above, "-" before 500 KB.
    private func remainingTime(speed: UInt64?) -> String {
        guard let speed else { return "-" }
        let remaining = coordinator.totalBytes - min(coordinator.sentBytes, coordinator.totalBytes)
        if speed == 0 { return remaining == 0 ? "0:00" : "∞" }
        let seconds = remaining / speed
        if seconds < 3600 { return String(format: "%ld:%02ld", Int(seconds / 60), Int(seconds % 60)) }
        return "\(seconds / 3600)h \((seconds % 3600) / 60)m"
    }

    /// Same decimal units as LocalSend's asReadableFileSize (1 KB = 1000 B).
    static func readableSize(_ bytes: UInt64) -> String {
        let value = Double(bytes)
        if bytes < 1000 { return "\(bytes) B" }
        if bytes < 1_000_000 { return String(format: "%.1f KB", value / 1000) }
        if bytes < 1_000_000_000 { return String(format: "%.1f MB", value / 1_000_000) }
        return String(format: "%.1f GB", value / 1_000_000_000)
    }

    private static var thisDeviceName: String {
        UIDevice.current.name.isEmpty ? "iPhone" : UIDevice.current.name
    }
}

@available(iOS 16.0, *)
struct AppClipFullAppSheet: View {
    let invocation: AppClipInvocation
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        AppClipRootView(invocation: invocation, onDismiss: { dismiss() })
    }
}

@available(iOS 16.0, *)
struct AppClipMessageView: View {
    let icon: String
    let title: String
    let message: String

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: icon).font(.system(size: 48)).foregroundStyle(AppClipTheme.warning)
            Text(title).font(.title3.bold())
            Text(message).multilineTextAlignment(.center).foregroundStyle(AppClipTheme.grey)
        }
        .padding(30)
        .foregroundStyle(AppClipTheme.onSurface)
    }
}

// MARK: - LocalSend theme

/// LocalSend's default theme is Material 3 `ColorScheme.fromSeed(seedColor: Colors.teal)`
/// (app/lib/config/theme.dart). These values were printed from that exact call with Flutter 3.41.9
/// on 2026-11-28, so the native clip uses the same teal as the Flutter app in light and dark mode.
@available(iOS 16.0, *)
enum AppClipTheme {
    static let primary = dynamic(light: 0x006A60, dark: 0x82D5C8)
    static let onPrimary = dynamic(light: 0xFFFFFF, dark: 0x003731)
    static let secondaryContainer = dynamic(light: 0xCCE8E2, dark: 0x334B47)
    static let onSecondaryContainer = dynamic(light: 0x334B47, dark: 0xCCE8E2)
    static let surface = dynamic(light: 0xF4FBF8, dark: 0x0E1513)
    static let onSurface = dynamic(light: 0x161D1C, dark: 0xDDE4E1)
    /// Material 3 Card default (surfaceContainerLow).
    static let card = dynamic(light: 0xEFF5F2, dark: 0x161D1C)
    /// DeviceListTile: default card in light mode, secondaryContainer in dark mode.
    static let deviceTile = dynamic(light: 0xEFF5F2, dark: 0x334B47)
    /// DeviceBadge background: Color.lerp(secondaryContainer, white, 0.3).
    static let badge = dynamic(light: 0xDBEFEB, dark: 0x70817E)
    /// ColorSchemeExt.warning = Colors.orange (0xFFFF9800).
    static let warning = dynamic(light: 0xFF9800, dark: 0xFF9800)
    /// Colors.grey (0xFF9E9E9E), used by LocalSend for secondary text.
    static let grey = dynamic(light: 0x9E9E9E, dark: 0x9E9E9E)

    private static func dynamic(light: UInt32, dark: UInt32) -> Color {
        Color(uiColor: UIColor { traits in
            UIColor(rgb: traits.userInterfaceStyle == .dark ? dark : light)
        })
    }
}

private extension UIColor {
    convenience init(rgb: UInt32) {
        self.init(
            red: CGFloat((rgb >> 16) & 0xFF) / 255,
            green: CGFloat((rgb >> 8) & 0xFF) / 255,
            blue: CGFloat(rgb & 0xFF) / 255,
            alpha: 1
        )
    }
}

/// Material 3 FilledButton: teal stadium, 40 pt tall, onPrimary label; greyed when disabled.
@available(iOS 16.0, *)
struct AppClipFilledButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.subheadline.weight(.medium))
            .padding(.horizontal, 24)
            .frame(minHeight: 40)
            .foregroundStyle(isEnabled ? AppClipTheme.onPrimary : AppClipTheme.onSurface.opacity(0.38))
            .background(Capsule().fill(isEnabled ? AppClipTheme.primary : AppClipTheme.onSurface.opacity(0.12)))
            .opacity(configuration.isPressed ? 0.85 : 1)
    }
}

/// LocalSend's progress-card TextButton: onSurface label, no background.
@available(iOS 16.0, *)
struct AppClipTextButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.subheadline.weight(.medium))
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .foregroundStyle(AppClipTheme.onSurface)
            .opacity(configuration.isPressed ? 0.6 : 1)
    }
}

/// CustomProgressBar: 10 pt tall teal bar on a secondaryContainer track, rounded ends.
@available(iOS 16.0, *)
struct AppClipProgressBar: View {
    let value: Double
    var cornerRadius: CGFloat = 10

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                AppClipTheme.secondaryContainer
                AppClipTheme.primary.frame(width: geometry.size.width * min(max(value, 0), 1))
            }
        }
        .frame(height: 10)
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius))
    }
}

/// DeviceListTile: rounded card, large phone icon, 20 pt name and small rounded badges.
@available(iOS 16.0, *)
struct AppClipDeviceTile: View {
    let name: String
    let badges: [String]

    var body: some View {
        HStack(spacing: 15) {
            Image(systemName: "iphone").font(.system(size: 40))
            VStack(alignment: .leading, spacing: 5) {
                Text(name).font(.system(size: 20)).lineLimit(1).minimumScaleFactor(0.5)
                HStack(spacing: 10) {
                    ForEach(Array(badges.enumerated()), id: \.offset) { _, badge in
                        Text(badge)
                            .padding(.horizontal, 8)
                            .foregroundStyle(AppClipTheme.onSecondaryContainer)
                            .background(RoundedRectangle(cornerRadius: 5).fill(AppClipTheme.badge))
                    }
                }
            }
            Spacer(minLength: 0)
        }
        .padding(15)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10).fill(AppClipTheme.deviceTile))
    }
}
