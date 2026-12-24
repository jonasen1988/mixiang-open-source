import Carbon
import Cocoa
import FlutterMacOS
import ObjectiveC.runtime
import QuartzCore

class MainFlutterWindow: NSWindow {
  private var passwordFocused = false
  private let passwordKeyboard = PasswordKeyboard()

  private var lifecycle: FlutterMethodChannel?
  private var visibility = VaultWindowVisibility()
  private var privacyCover: NSView?
  private var biometricPrompt = false

  override func awakeFromNib() {
    FlutterComposingTextGuard.install()
    let controller = FlutterViewController()
    let originalFrame = frame
    contentViewController = controller
    setFrame(originalFrame, display: true)
    minSize = NSSize(width: 560, height: 460)
    center()

    FlutterMethodChannel(name: "vault/password-input", binaryMessenger: controller.engine.binaryMessenger)
      .setMethodCallHandler { [weak self] call, reply in
        guard call.method == "setPasswordFocus", let focused = call.arguments as? Bool else {
          reply(FlutterMethodNotImplemented)
          return
        }
        self?.passwordFocused = focused
        self?.updatePasswordKeyboard()
        reply(nil)
      }
    let notifications = NotificationCenter.default
    notifications.addObserver(self, selector: #selector(appBecameActive(_:)),
                              name: NSApplication.didBecomeActiveNotification, object: nil)
    for event in [NSApplication.willResignActiveNotification, NSApplication.willTerminateNotification] {
      notifications.addObserver(self, selector: #selector(appWillDeactivate(_:)), name: event, object: nil)
    }
    visibility = VaultWindowVisibility(active: NSApp.isActive, minimized: isMiniaturized, hidden: NSApp.isHidden)
    lifecycle = FlutterMethodChannel(name: "vault/lifecycle", binaryMessenger: controller.engine.binaryMessenger)
    lifecycle?.setMethodCallHandler { [weak self] call, reply in
      guard let self = self else { reply(false); return }
      switch call.method {
      case "privacyReady":
        self.visibility.ready = true
        self.renderPrivacy()
        reply(nil)
      case "isBackground":
        reply(self.visibility.isBackground)
      default:
        reply(FlutterMethodNotImplemented)
      }
    }
    notifications.addObserver(self, selector: #selector(appDidResign(_:)), name: NSApplication.didResignActiveNotification, object: nil)
    notifications.addObserver(self, selector: #selector(appHidden(_:)), name: NSApplication.willHideNotification, object: nil)
    notifications.addObserver(self, selector: #selector(appUnhidden(_:)), name: NSApplication.didUnhideNotification, object: nil)
    notifications.addObserver(self, selector: #selector(minimizing(_:)), name: NSWindow.willMiniaturizeNotification, object: self)
    notifications.addObserver(self, selector: #selector(restored(_:)), name: NSWindow.didDeminiaturizeNotification, object: self)
    NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(frontApplicationChanged(_:)),
                                                       name: NSWorkspace.didActivateApplicationNotification, object: nil)
    renderPrivacy()
    RegisterGeneratedPlugins(registry: controller)
    AppleVaultServices.register(with: controller.engine.binaryMessenger) { [weak self] visible in
      self?.biometricPrompt = visible
    }
    VaultRemindersPlugin.register(with: controller.registrar(forPlugin: "VaultRemindersPlugin"))
    super.awakeFromNib()
  }

  override func becomeKey() {
    super.becomeKey()
    updatePasswordKeyboard()
  }

  override func resignKey() {
    passwordKeyboard.leave()
    super.resignKey()
  }

  @objc private func appBecameActive(_ notification: Notification) {
    updateVisibility { state in
      state.active = true
      state.authenticationPause = false
    }
    updatePasswordKeyboard()
  }

  @objc private func appWillDeactivate(_ notification: Notification) {
    passwordKeyboard.leave()
    let authenticationMayTakeFocus = biometricPrompt && notification.name != NSApplication.willTerminateNotification
    updateVisibility { state in
      state.authenticationPause = authenticationMayTakeFocus && !state.isBackground
      state.active = false
    }
  }

  @objc private func appDidResign(_ notification: Notification) {
    guard visibility.authenticationPause else { return }
    // The workspace may still report our own process during willResignActive.
    // Always cover immediately, then let the activated application's identity
    // distinguish the system authentication UI from a genuine app switch.
    confirmAuthenticationOwner(NSWorkspace.shared.frontmostApplication)
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
      guard let self = self, self.visibility.authenticationPause, !NSApp.isActive else { return }
      self.confirmAuthenticationOwner(NSWorkspace.shared.frontmostApplication, final: true)
    }
  }

  @objc private func frontApplicationChanged(_ notification: Notification) {
    guard visibility.authenticationPause else { return }
    let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
    confirmAuthenticationOwner(app)
  }

  private func confirmAuthenticationOwner(_ app: NSRunningApplication?, final: Bool = false) {
    if !final && (app == nil || app?.processIdentifier == ProcessInfo.processInfo.processIdentifier) { return }
    if VaultWindowVisibility.isSystemAuthentication(app?.bundleIdentifier, app?.bundleURL ?? app?.executableURL) { return }
    updateVisibility { $0.authenticationPause = false }
  }

  @objc private func minimizing(_ notification: Notification) {
    updateVisibility { $0.minimized = true; $0.authenticationPause = false }
  }
  @objc private func restored(_ notification: Notification) { updateVisibility { $0.minimized = false } }
  @objc private func appHidden(_ notification: Notification) {
    updateVisibility { $0.hidden = true; $0.authenticationPause = false }
  }
  @objc private func appUnhidden(_ notification: Notification) { updateVisibility { $0.hidden = false } }

  private func updateVisibility(_ change: (inout VaultWindowVisibility) -> Void) {
    let event = visibility.update(change)
    renderPrivacy()
    if let event = event { lifecycle?.invokeMethod(event, arguments: nil) }
  }

  private func renderPrivacy() {
    guard visibility.coverRequired else {
      privacyCover?.removeFromSuperview()
      privacyCover = nil
      return
    }
    guard privacyCover == nil, let content = contentView else { return }
    let cover = NSView(frame: content.bounds)
    cover.autoresizingMask = [.width, .height]
    cover.wantsLayer = true
    cover.layer?.backgroundColor = NSColor(srgbRed: 0.13, green: 0.19, blue: 0.17, alpha: 1).cgColor
    cover.setAccessibilityElement(true)
    cover.setAccessibilityLabel("秘箱")
    content.addSubview(cover, positioned: .above, relativeTo: nil)
    privacyCover = cover
    cover.displayIfNeeded()
    CATransaction.flush()
  }

  private func updatePasswordKeyboard() {
    if passwordFocused && isKeyWindow && NSApp.isActive {
      passwordKeyboard.enter()
    } else {
      passwordKeyboard.leave()
    }
  }
}

// The app and the window can change in either order during a Dock operation.
// Changes of key window inside this app (menus, sheets, IME) are not a lock event.
struct VaultWindowVisibility {
  var active = true
  var minimized = false
  var hidden = false
  var authenticationPause = false
  var ready = true

  var isBackground: Bool { minimized || hidden || (!active && !authenticationPause) }
  var coverRequired: Bool { !active || minimized || hidden || !ready }

  mutating func update(_ change: (inout Self) -> Void) -> String? {
    let old = isBackground
    change(&self)
    guard old != isBackground else { return nil }
    if isBackground { ready = false }
    return isBackground ? "background" : "foreground"
  }

  static func isSystemAuthentication(_ identifier: String?, _ url: URL?) -> Bool {
    guard let identifier = identifier,
          let path = url?.resolvingSymlinksInPath().standardizedFileURL.path,
          path.hasPrefix("/System/Library/") else { return false }
    return ["com.apple.LocalAuthentication.UIAgent", "com.apple.LocalAuthenticationRemoteService",
            "com.apple.SecurityAgent"].contains(identifier)
  }
}

// Flutter's macOS accessibility field can claim its editor on the very first
// composing keystroke. Backport flutter/flutter#194220 until the bundled
// engine's FlutterTextField.startEditing protects marked text itself.
enum FlutterComposingTextGuard {
  private static let installed: Void = {
    if let fieldType = NSClassFromString("FlutterTextField") as? NSTextField.Type {
      install(on: fieldType)
    }
  }()

  static func install() { _ = installed }

  static func install(on fieldType: NSTextField.Type) {
    let selector = NSSelectorFromString("startEditing")
    guard let method = class_getInstanceMethod(fieldType, selector),
          let parent = class_getSuperclass(fieldType),
          method != class_getInstanceMethod(parent, selector),
          method_getNumberOfArguments(method) == 2,
          let encoding = method_getTypeEncoding(method),
          String(cString: encoding).hasPrefix("v") else { return }

    typealias StartEditing = @convention(c) (NSTextField, Selector) -> Void
    let startEditing = unsafeBitCast(method_getImplementation(method), to: StartEditing.self)
    let guarded: @convention(block) (NSTextField) -> Void = { field in
      // FlutterTextFieldCell returns the same FlutterTextInputPlugin used by
      // startEditing, even before AppKit has made it the current field editor.
      if field.cell?.fieldEditor(for: field)?.hasMarkedText() == true { return }
      startEditing(field, selector)
    }
    class_replaceMethod(fieldType, selector, imp_implementationWithBlock(guarded), encoding)
  }
}

private final class PasswordKeyboard {
  private var previous: TISInputSource?
  private var selectedID: String?

  private func string(_ source: TISInputSource, _ key: CFString) -> String? {
    guard let value = TISGetInputSourceProperty(source, key) else { return nil }
    return Unmanaged<CFString>.fromOpaque(value).takeUnretainedValue() as String
  }

  func enter() {
    guard previous == nil,
          let current = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue(),
          let layout = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue(),
          let currentID = string(current, kTISPropertyInputSourceID),
          let layoutID = string(layout, kTISPropertyInputSourceID),
          currentID != layoutID else { return }
    // Use a keyboard layout rather than an input method that also supports
    // Latin letters but might compose them into candidates.
    if string(current, kTISPropertyInputSourceType) == (kTISTypeKeyboardLayout as String),
       let ascii = TISGetInputSourceProperty(current, kTISPropertyInputSourceIsASCIICapable),
       CFBooleanGetValue(Unmanaged<CFBoolean>.fromOpaque(ascii).takeUnretainedValue()) {
      return
    }
    if TISSelectInputSource(layout) == noErr {
      previous = current
      selectedID = layoutID
      return
    }
    // A layout supplied for an input method's key translation may not itself
    // be selectable. Use an already-enabled ASCII layout in that case.
    let criteria: [String: Any] = [
      kTISPropertyInputSourceType as String: kTISTypeKeyboardLayout as String,
      kTISPropertyInputSourceIsASCIICapable as String: true,
      kTISPropertyInputSourceIsSelectCapable as String: true,
    ]
    guard let enabled = TISCreateInputSourceList(criteria as CFDictionary, false)?
      .takeRetainedValue() as? [TISInputSource] else { return }
    for source in enabled {
      guard let id = string(source, kTISPropertyInputSourceID), id != layoutID,
            TISSelectInputSource(source) == noErr else { continue }
      previous = current
      selectedID = id
      return
    }
  }

  func leave() {
    defer {
      previous = nil
      selectedID = nil
    }
    guard let previous = previous, let selectedID = selectedID,
          let current = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue(),
          string(current, kTISPropertyInputSourceID) == selectedID else { return }
    TISSelectInputSource(previous)
  }
}
