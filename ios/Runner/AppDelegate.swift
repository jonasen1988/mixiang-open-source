import Flutter
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    #if !MIXIANG_WITHOUT_FAMILY_CONTROLS
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "AppPrivacyBridge") {
      AppPrivacyBridge.register(with: registrar.messenger(), presenter: { [weak registrar] in
        registrar?.viewController
      })
    }
    #endif
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "AutoFillBridge") {
      AutoFillBridge.register(with: registrar.messenger())
    }
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "ExpiryWidgetBridge") {
      ExpiryWidgetBridge.register(with: registrar.messenger())
    }
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "VaultPrivacy") {
      let channel = FlutterMethodChannel(name: "vault/lifecycle", binaryMessenger: registrar.messenger())
      channel.setMethodCallHandler { [weak registrar] call, result in
        let scene = registrar?.viewController?.viewIfLoaded?.window?.windowScene
          ?? UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        let delegate = scene?.delegate as? SceneDelegate
        switch call.method {
        case "privacyReady":
          delegate?.confirmSafeFrame()
          result(nil)
        case "isSceneBackground":
          result(delegate?.observeLifecycle(on: channel))
        default:
          result(FlutterMethodNotImplemented)
        }
      }
    }
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "AppleVaultServices") {
      AppleVaultServices.register(with: registrar.messenger())
    }
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "VaultRemindersPlugin") {
      VaultRemindersPlugin.register(with: registrar)
    }
  }
}
