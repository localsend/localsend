import Flutter
import UIKit

#if canImport(WiFiAware) && canImport(DeviceDiscoveryUI)
import DeviceDiscoveryUI
import Network
import SwiftUI
import WiFiAware
#endif

@MainActor
final class WifiAwareController {
  private let channel: FlutterMethodChannel
#if canImport(WiFiAware) && canImport(DeviceDiscoveryUI)
  private var transport: Any?
#endif

  init(messenger: FlutterBinaryMessenger) {
    channel = FlutterMethodChannel(name: "org.localsend/wifi_aware", binaryMessenger: messenger)
    channel.setMethodCallHandler { [weak self] call, result in
      guard let self else {
        result(false)
        return
      }
      switch call.method {
      case "supported", "requestAccess":
        result(self.isSupported)
      case "start":
        let port = (call.arguments as? [String: Any])?["port"] as? Int
        result(port.flatMap { UInt16(exactly: $0) }.map { self.start(port: $0) } ?? false)
      case "stop":
        self.stop()
        result(nil)
      case "pair":
        result(self.pair(labels: call.arguments as? [String: String] ?? [:]))
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }

  private var isSupported: Bool {
#if canImport(WiFiAware) && canImport(DeviceDiscoveryUI)
    if #available(iOS 26.0, *) {
      return WACapabilities.supportedFeatures.contains(.wifiAware)
        && WAPublishableService.allServices[WifiAwareTransport.serviceName] != nil
        && WASubscribableService.allServices[WifiAwareTransport.serviceName] != nil
    }
#endif
    return false
  }

  private func start(port: UInt16) -> Bool {
#if canImport(WiFiAware) && canImport(DeviceDiscoveryUI)
    if #available(iOS 26.0, *), isSupported, port != 0 {
      if let current = transport as? WifiAwareTransport, current.port == port { return true }
      stop()
      let current = WifiAwareTransport(
        port: port,
        onPortsChanged: { [weak self] ports in self?.channel.invokeMethod("endpoints", arguments: ports) },
        onStatusChanged: { [weak self] status in self?.channel.invokeMethod("status", arguments: status) }
      )
      transport = current
      current.start()
      return true
    }
#endif
    return false
  }

  func stop() {
#if canImport(WiFiAware) && canImport(DeviceDiscoveryUI)
    if #available(iOS 26.0, *) {
      (transport as? WifiAwareTransport)?.stop()
      transport = nil
    }
#endif
  }

  private func pair(labels: [String: String]) -> Bool {
#if canImport(WiFiAware) && canImport(DeviceDiscoveryUI)
    if #available(iOS 26.0, *), isSupported,
       let publish = WAPublishableService.allServices[WifiAwareTransport.serviceName],
       let subscribe = WASubscribableService.allServices[WifiAwareTransport.serviceName],
       let root = UIApplication.shared.connectedScenes
        .compactMap({ $0 as? UIWindowScene })
        .filter({ $0.activationState == .foregroundActive })
        .flatMap({ $0.windows })
        .first(where: { $0.isKeyWindow })?.rootViewController {
      var presenter = root
      while let presented = presenter.presentedViewController {
        presenter = presented
      }
      presenter.present(UIHostingController(rootView: WifiAwarePairingView(
        publish: publish, subscribe: subscribe, labels: labels
      )), animated: true)
      return true
    }
#endif
    return false
  }
}

#if canImport(WiFiAware) && canImport(DeviceDiscoveryUI)
@available(iOS 26.0, *)
private struct WifiAwarePairingView: View {
  @Environment(\.dismiss) private var dismiss
  let publish: WAPublishableService
  let subscribe: WASubscribableService
  let labels: [String: String]

  var body: some View {
    NavigationStack {
      ScrollView {
        VStack(spacing: 24) {
          Text(labels["instructions"] ?? "")
            .multilineTextAlignment(.center)

          DevicePairingView(.wifiAware(.connecting(to: publish, from: .userSpecifiedDevices))) {
            Label(labels["publish"] ?? "", systemImage: "dot.radiowaves.left.and.right")
          } fallback: {
            Text(labels["unavailable"] ?? "")
          }

          DevicePicker(.wifiAware(.connecting(to: .userSpecifiedDevices, from: subscribe)), onSelect: { _ in dismiss() }) {
            Label(labels["subscribe"] ?? "", systemImage: "iphone.radiowaves.left.and.right")
          } fallback: {
            Text(labels["unavailable"] ?? "")
          }
        }
        .padding()
      }
      .navigationTitle(labels["title"] ?? "")
      .toolbar {
        ToolbarItem(placement: .confirmationAction) {
          Button(labels["done"] ?? "") { dismiss() }
        }
      }
    }
  }
}

@available(iOS 26.0, *)
@MainActor
private final class WifiAwareTransport {
  static let serviceName = "_localsend._tcp"

  private struct Proxy {
    let listener: NWListener
    var port: UInt16?
  }

  private enum IncomingPeer: Hashable {
    case host(NWEndpoint.Host)
    case unknown
  }

  private enum SessionState {
    case waiting, ready, unavailable
  }

  private static let maxConnections = 40
  // The Rust server sees incoming Aware connections as loopback and applies
  // its total limit there. Enforce the same per-peer limit as on LAN here.
  private static let maxIncomingConnectionsPerPeer = 8

  let port: UInt16
  private let onPortsChanged: ([UInt16]) -> Void
  private let onStatusChanged: (String) -> Void
  private var lastStatus: String?
  private var publishState = SessionState.waiting { didSet { publishStatus() } }
  private var browseState = SessionState.waiting { didSet { publishStatus() } }
  private let queue = DispatchQueue(label: "org.localsend.wifi-aware")
  private var publisher: Task<Void, Never>?
  private var browser: Task<Void, Never>?
  private var visibleEndpoints = Set<WAEndpoint>()
  private var proxies = [WAEndpoint: Proxy]()
  private var bridges = [UUID: Task<Void, Never>]()
  private var incomingConnections = [IncomingPeer: Int]()

  init(port: UInt16, onPortsChanged: @escaping ([UInt16]) -> Void, onStatusChanged: @escaping (String) -> Void) {
    self.port = port
    self.onPortsChanged = onPortsChanged
    self.onStatusChanged = onStatusChanged
  }

  private func publishStatus() {
    guard publisher != nil, browser != nil else { return }
    let status: String
    switch (publishState, browseState) {
    case (.ready, .ready): status = "ready"
    case (.unavailable, _), (_, .unavailable): status = "unavailable"
    default: status = "waiting"
    }
    guard status != lastStatus else { return }
    lastStatus = status
    onStatusChanged(status)
  }

  func start() {
    guard let service = WAPublishableService.allServices[Self.serviceName],
          let subscription = WASubscribableService.allServices[Self.serviceName] else { return }
    publisher = Task {
      while !Task.isCancelled {
        do {
          let listener = try NetworkListener(for: .wifiAware(.connecting(to: service, from: .allPairedDevices))) {
            TCP().keepalive(idleTimeInSeconds: 30, count: 3, intervalInSeconds: 10)
          }
          listener.onStateUpdate { @MainActor [weak self] _, state in
            switch state {
            case .ready: self?.publishState = .ready
            case .failed, .cancelled: self?.publishState = .unavailable
            case .setup, .waiting: self?.publishState = .waiting
            @unknown default: self?.publishState = .unavailable
            }
          }
          try await listener.run { @MainActor connection in
            await self.accept(connection)
          }
        } catch {
          if !Task.isCancelled {
            self.publishState = .unavailable
            NSLog("LocalSend Wi-Fi Aware publisher: %@", String(describing: error))
          }
        }
        try? await Task.sleep(for: .seconds(5))
      }
    }
    browser = Task {
      while !Task.isCancelled {
        do {
          let browser = NetworkBrowser(for: .wifiAware(.connecting(to: .allPairedDevices, from: subscription)))
          browser.onStateUpdate { @MainActor [weak self] _, state in
            switch state {
            case .ready: self?.browseState = .ready
            case .failed, .cancelled: self?.browseState = .unavailable
            case .setup, .waiting: self?.browseState = .waiting
            @unknown default: self?.browseState = .unavailable
            }
          }
          try await browser.run { @MainActor endpoints in
            if !Task.isCancelled { self.updateProxies(endpoints) }
          }
        } catch {
          if !Task.isCancelled {
            self.browseState = .unavailable
            NSLog("LocalSend Wi-Fi Aware browser: %@", String(describing: error))
          }
        }
        updateProxies([])
        try? await Task.sleep(for: .seconds(5))
      }
    }
    publishStatus()
  }

  func stop() {
    publisher?.cancel()
    publisher = nil
    browser?.cancel()
    browser = nil
    updateProxies([])
    for bridge in bridges.values { bridge.cancel() }
  }

  private func accept(_ connection: NetworkConnection<TCP>) async {
    guard !Task.isCancelled, publisher != nil, bridges.count < Self.maxConnections,
          let localPort = NWEndpoint.Port(rawValue: port) else { return }

    let peer: IncomingPeer
    if case let .hostPort(host, _)? = connection.remoteEndpoint {
      peer = .host(host)
    } else {
      peer = .unknown
    }
    let count = incomingConnections[peer, default: 0]
    guard count < Self.maxIncomingConnectionsPerPeer else { return }
    incomingConnections[peer] = count + 1
    defer {
      if let remaining = incomingConnections[peer], remaining > 1 {
        incomingConnections[peer] = remaining - 1
      } else {
        incomingConnections.removeValue(forKey: peer)
      }
    }
    let local = NWConnection(host: "127.0.0.1", port: localPort, using: .tcp)
    await bridge(local, to: connection)
  }

  private func updateProxies(_ endpoints: [WAEndpoint]) {
    visibleEndpoints = Set(endpoints.prefix(16))
    for endpoint in Array(proxies.keys) where !visibleEndpoints.contains(endpoint) {
      removeProxy(endpoint)
    }
    for endpoint in visibleEndpoints where proxies[endpoint] == nil {
      addProxy(endpoint)
    }
    publishPorts()
  }

  private func addProxy(_ endpoint: WAEndpoint) {
    do {
      let parameters = NWParameters.tcp
      parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
      let listener = try NWListener(using: parameters)
      listener.newConnectionHandler = { [weak self, weak listener] local in
        Task { @MainActor in
          guard let self, let listener, self.proxies[endpoint]?.listener === listener,
                self.bridges.count < Self.maxConnections else {
            local.cancel()
            return
          }
          let remote = NetworkConnection(to: endpoint) {
            TCP().connectionTimeout(8).keepalive(idleTimeInSeconds: 30, count: 3, intervalInSeconds: 10)
          }
          await self.bridge(local, to: remote)
        }
      }
      listener.stateUpdateHandler = { [weak self, weak listener] state in
        Task { @MainActor in
          guard let self, let listener, self.proxies[endpoint]?.listener === listener else { return }
          switch state {
          case .ready:
            self.proxies[endpoint]?.port = listener.port?.rawValue
          case .failed, .cancelled:
            self.removeProxy(endpoint)
            self.retryProxy(endpoint)
          default:
            return
          }
          self.publishPorts()
        }
      }
      proxies[endpoint] = Proxy(listener: listener, port: nil)
      listener.start(queue: queue)
    } catch {
      NSLog("LocalSend Wi-Fi Aware loopback listener: %@", String(describing: error))
      retryProxy(endpoint)
    }
  }

  private func retryProxy(_ endpoint: WAEndpoint) {
    Task { [weak self] in
      try? await Task.sleep(for: .seconds(5))
      guard let self, self.visibleEndpoints.contains(endpoint), self.proxies[endpoint] == nil else { return }
      self.addProxy(endpoint)
    }
  }

  private func removeProxy(_ endpoint: WAEndpoint) {
    // A connection can outlast discovery. Let existing streams drain even
    // when the browser can no longer offer this endpoint.
    proxies.removeValue(forKey: endpoint)?.listener.cancel()
  }

  private func publishPorts() {
    guard browser != nil else { return }
    onPortsChanged(proxies.values.compactMap(\.port).sorted())
  }

  private func bridge(_ local: NWConnection, to remote: NetworkConnection<TCP>) async {
    guard bridges.count < Self.maxConnections, !Task.isCancelled else {
      local.cancel()
      return
    }
    let id = UUID()
    remote.onStateUpdate { @MainActor [weak self] _, state in
      switch state {
      case .failed, .cancelled: self?.bridges[id]?.cancel()
      default: break
      }
    }
    local.stateUpdateHandler = { [weak self] state in
      if case .failed = state {
        Task { @MainActor in self?.bridges[id]?.cancel() }
      }
    }

    let task = Task {
      defer {
        local.cancel()
        self.bridges.removeValue(forKey: id)
      }
      guard !Task.isCancelled else { return }
      local.start(queue: self.queue)
      await Self.copyStreams(local: local, remote: remote)
    }
    bridges[id] = task
    await withTaskCancellationHandler {
      await task.value
    } onCancel: {
      task.cancel()
    }
  }

  private nonisolated static func copyStreams(local: NWConnection, remote: NetworkConnection<TCP>) async {
    await withTaskCancellationHandler {
      await withThrowingTaskGroup(of: Void.self) { group in
        group.addTask {
          while true {
            try Task.checkCancellation()
            let (data, metadata) = try await remote.receive(atLeast: 1, atMost: 64 * 1024)
            try await send(data, final: metadata.endOfStream, on: local)
            if metadata.endOfStream { return }
          }
        }
        group.addTask {
          while true {
            try Task.checkCancellation()
            let (data, ended) = try await receive(on: local)
            try await remote.send(data, endOfStream: ended)
            if ended { return }
          }
        }
        do {
          // Drain the other direction after a graceful half-close.
          while let _ = try await group.next() {}
        } catch {
          local.cancel()
          group.cancelAll()
        }
      }
    } onCancel: {
      local.cancel()
    }
  }

  private nonisolated static func receive(on connection: NWConnection) async throws -> (Data, Bool) {
    try await withCheckedThrowingContinuation { continuation in
      connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { data, _, ended, error in
        if let error {
          continuation.resume(throwing: error)
        } else {
          continuation.resume(returning: (data ?? Data(), ended))
        }
      }
    }
  }

  private nonisolated static func send(_ data: Data, final: Bool, on connection: NWConnection) async throws {
    try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
      connection.send(
        content: data.isEmpty ? nil : data,
        contentContext: final ? .finalMessage : .defaultMessage,
        isComplete: true,
        completion: .contentProcessed { error in
          if let error {
            continuation.resume(throwing: error)
          } else {
            continuation.resume()
          }
        }
      )
    }
  }
}
#endif
