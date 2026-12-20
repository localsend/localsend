import Cocoa
import FlutterMacOS
import window_manager

class MainFlutterWindow: NSWindow {
  override func awakeFromNib() {
    let flutterViewController = FlutterViewController.init()

    // Register before installing the view controller: Dart can start before `applicationDidFinishLaunching`
    // and call this channel, causing MissingPluginException if registration waits until then.
    let appDelegate = NSApplication.shared.delegate as! AppDelegate
    appDelegate.registerMethodChannel(binaryMessenger: flutterViewController.engine.binaryMessenger)

    let windowFrame = self.frame
    self.contentViewController = flutterViewController
    self.setFrame(windowFrame, display: true)

    RegisterGeneratedPlugins(registry: flutterViewController)
    let settingsRegistrar = flutterViewController.registrar(forPlugin: "LocalSendSettingsTextField")
    settingsRegistrar.register(SettingsTextFieldFactory(messenger: settingsRegistrar.messenger), withId: "localsend/settings-text-field")

    super.awakeFromNib()
  }

  // window_manager: start hidden
  override public func order(_ place: NSWindow.OrderingMode, relativeTo otherWin: Int) {
    super.order(place, relativeTo: otherWin)
    hiddenWindowAtLaunch()
  }
}


/// Only explicitly requested settings fields are created through this factory.
private final class SettingsTextFieldFactory: NSObject, FlutterPlatformViewFactory {
  private let messenger: FlutterBinaryMessenger
  init(messenger: FlutterBinaryMessenger) { self.messenger = messenger }
  func createArgsCodec() -> FlutterMessageCodec & NSObjectProtocol { FlutterStandardMessageCodec.sharedInstance() }
  func create(withViewIdentifier viewId: Int64, arguments args: Any?) -> NSView {
    SettingsNativeTextField(viewId: viewId, arguments: args as? [String: Any] ?? [:], messenger: messenger)
  }
}

private final class SettingsNativeTextField: NSTextField, NSTextFieldDelegate {
  private let channel: FlutterMethodChannel
  init(viewId: Int64, arguments: [String: Any], messenger: FlutterBinaryMessenger) {
    channel = FlutterMethodChannel(name: "localsend/settings-text-field/\(viewId)", binaryMessenger: messenger)
    super.init(frame: .zero)
    stringValue = arguments["value"] as? String ?? ""
    setAccessibilityLabel(arguments["name"] as? String ?? "")
    cell?.setAccessibilityLabel(arguments["name"] as? String ?? "")
    setAccessibilityIdentifier("localsend.settings.\(arguments["id"] as? String ?? "")")
    cell?.setAccessibilityIdentifier("localsend.settings.\(arguments["id"] as? String ?? "").cell")
    isEditable = true
    isSelectable = true
    alignment = .center
    bezelStyle = .roundedBezel
    delegate = self
    channel.setMethodCallHandler { [weak self] call, result in
      guard let self = self else { result(nil); return }
      if call.method == "focus" { self.window?.makeFirstResponder(self); result(nil); return }
      if call.method == "blur" {
        if self.currentEditor() != nil { self.window?.makeFirstResponder(nil) }
        result(nil); return
      }
      guard call.method == "update", let args = call.arguments as? [String: Any] else {
        result(FlutterMethodNotImplemented); return
      }
      self.setAccessibilityLabel(args["name"] as? String ?? "")
      self.cell?.setAccessibilityLabel(args["name"] as? String ?? "")
      if let value = args["value"] as? String, value != self.stringValue {
        let editor = self.currentEditor()
        let selection = editor?.selectedRange
        self.stringValue = value
        if let editor = editor, let selection = selection {
          let length = (value as NSString).length
          editor.selectedRange = NSRange(location: min(selection.location, length), length: min(selection.length, max(0, length - selection.location)))
        }
      }
      result(nil)
    }
  }
  required init?(coder: NSCoder) { fatalError("Not used") }
  func controlTextDidBeginEditing(_ notification: Notification) { channel.invokeMethod("focused", arguments: nil) }
  func controlTextDidEndEditing(_ notification: Notification) { channel.invokeMethod("blurred", arguments: nil) }
  func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
    if commandSelector == #selector(NSResponder.insertTab(_:)) || commandSelector == #selector(NSResponder.insertBacktab(_:)) {
      channel.invokeMethod("traverse", arguments: commandSelector == #selector(NSResponder.insertBacktab(_:)))
      return true
    }
    return false
  }
  func controlTextDidChange(_ notification: Notification) {
    channel.invokeMethod("changed", arguments: stringValue)
  }
  deinit { channel.setMethodCallHandler(nil) }
}
