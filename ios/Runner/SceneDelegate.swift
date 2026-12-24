import Flutter
import UIKit

struct ScenePrivacyState {
  private var active = true
  private var enteredBackground = false
  private var safeFrameWhileInactive = false

  var covered: Bool { !active || enteredBackground }

  mutating func deactivate() {
    if active { safeFrameWhileInactive = false }
    active = false
  }

  mutating func background() {
    deactivate()
    enteredBackground = true
  }

  mutating func activate() {
    active = true
    if safeFrameWhileInactive { enteredBackground = false }
    safeFrameWhileInactive = false
  }

  mutating func confirmSafeFrame() {
    if active {
      enteredBackground = false
    } else {
      safeFrameWhileInactive = true
    }
  }
}

class SceneDelegate: FlutterSceneDelegate {
  private var privacy = ScenePrivacyState()
  private var privacyCover: UIView?
  private var lifecycleChannel: FlutterMethodChannel?

  override init() {
    super.init()
    let events = NotificationCenter.default
    events.addObserver(self, selector: #selector(deactivate(_:)),
                       name: UIScene.willDeactivateNotification, object: nil)
    events.addObserver(self, selector: #selector(background(_:)),
                       name: UIScene.didEnterBackgroundNotification, object: nil)
    events.addObserver(self, selector: #selector(activate(_:)),
                       name: UIScene.didActivateNotification, object: nil)
  }

  override func scene(_ scene: UIScene, willConnectTo session: UISceneSession,
                      options connectionOptions: UIScene.ConnectionOptions) {
    super.scene(scene, willConnectTo: session, options: connectionOptions)
    for context in connectionOptions.urlContexts { ExpiryWidgetBridge.open(context.url) }
  }

  override func scene(_ scene: UIScene, openURLContexts contexts: Set<UIOpenURLContext>) {
    let remaining = contexts.filter { !ExpiryWidgetBridge.open($0.url) }
    if !remaining.isEmpty { super.scene(scene, openURLContexts: Set(remaining)) }
  }

  private func owns(_ notification: Notification) -> Bool {
    guard let scene = notification.object as? UIWindowScene else { return false }
    return scene === window?.windowScene
  }

  @objc private func deactivate(_ notification: Notification) {
    guard owns(notification) else { return }
    privacy.deactivate()
    updateCover()
  }

  @objc private func background(_ notification: Notification) {
    guard owns(notification) else { return }
    privacy.background()
    updateCover()
    lifecycleChannel?.invokeMethod("background", arguments: nil)
  }

  @objc private func activate(_ notification: Notification) {
    guard owns(notification) else { return }
    privacy.activate()
    updateCover()
    lifecycleChannel?.invokeMethod("foreground", arguments: nil)
  }

  func observeLifecycle(on channel: FlutterMethodChannel) -> Bool {
    lifecycleChannel = channel
    return window?.windowScene?.activationState == .background
  }

  func confirmSafeFrame() {
    privacy.confirmSafeFrame()
    updateCover()
  }

  private func updateCover() {
    guard privacy.covered else {
      privacyCover?.removeFromSuperview()
      privacyCover = nil
      return
    }
    guard let window else { return }
    if let cover = privacyCover, cover.superview === window {
      window.bringSubviewToFront(cover)
      return
    }
    privacyCover?.removeFromSuperview()
    // Cover only the app's own surface. System authentication sheets keep
    // their normal window, focus and interaction on top.
    let cover = UIView(frame: window.bounds)
    cover.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    cover.backgroundColor = .systemBackground
    cover.isOpaque = true
    cover.accessibilityViewIsModal = true
    cover.isAccessibilityElement = true
    cover.accessibilityLabel = "保险箱已遮挡"
    let shield = UIImageView(image: UIImage(systemName: "lock.shield"))
    shield.tintColor = .secondaryLabel
    shield.contentMode = .scaleAspectFit
    shield.translatesAutoresizingMaskIntoConstraints = false
    cover.addSubview(shield)
    NSLayoutConstraint.activate([
      shield.centerXAnchor.constraint(equalTo: cover.centerXAnchor),
      shield.centerYAnchor.constraint(equalTo: cover.centerYAnchor),
      shield.widthAnchor.constraint(equalToConstant: 46),
      shield.heightAnchor.constraint(equalToConstant: 46),
    ])
    window.addSubview(cover)
    privacyCover = cover
  }
}
