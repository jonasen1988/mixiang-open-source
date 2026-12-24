#if !MIXIANG_WITHOUT_FAMILY_CONTROLS
import CryptoKit
import FamilyControls
import Flutter
import ManagedSettings
import SwiftUI
import UIKit

enum AppPrivacyBridge {
  @MainActor
  static func register(with messenger: FlutterBinaryMessenger, presenter: @escaping () -> UIViewController?) {
    let channel = FlutterMethodChannel(name: "vault/app-privacy", binaryMessenger: messenger)
    if #available(iOS 16, *) {
      let plugin = AppPrivacyController(presenter: presenter)
      channel.setMethodCallHandler { call, reply in
        plugin.handle(call.method, arguments: call.arguments, reply: reply)
      }
    } else {
      channel.setMethodCallHandler { call, reply in
        switch call.method {
        case "status":
          reply(["supported": false, "enabled": false, "authorized": false, "hidden": false, "count": 0])
        case "menuState": reply(["visible": false])
        case "revealMenu": reply(false)
        case "dismiss", "concealMenu": reply(nil)
        default: reply(FlutterError(code: "unsupported", message: "应用隐藏需要 iOS 16 或更高版本。", details: nil))
        }
      }
    }
  }
}

struct AppPrivacyMenuSettings: Codable, Equatable {
  struct Password: Codable, Equatable {
    let salt: String
    let verifier: String
    let length: Int

    init(_ password: String) throws {
      salt = SymmetricKey(size: .bits128).withUnsafeBytes { Data($0).base64EncodedString() }
      verifier = try AppleVaultStore.derivePasswordKey(password, salt: salt, iterations: 600_000)
      length = password.utf16.count
    }
  }

  var password: Password?
  var rememberedVault: String?

  func accepts(_ input: String) throws -> Bool {
    guard let password, input.utf16.count == password.length else { return false }
    return try AppleVaultStore.derivePasswordKey(input, salt: password.salt,
      iterations: 600_000) == password.verifier
  }

  // Initial setup is only available until this device has a personal password.
  func updatingPassword(_ next: String, current: String?) throws -> Self? {
    if let current {
      guard try accepts(current) else { return nil }
    } else if password != nil {
      return nil
    }
    return try Self(password: Password(next), rememberedVault: password == nil ? nil : rememberedVault)
  }

  func remembers(_ id: String?) -> Bool {
    guard password != nil, let id, !id.isEmpty else { return false }
    return id == rememberedVault
  }
}

@available(iOS 16, *)
@MainActor
private final class AppPrivacyController: NSObject {
  private let presenter: () -> UIViewController?
  private lazy var store = ManagedSettingsStore(named: .init("MixiangAppPrivacy"))
  private weak var menuScene: UIWindowScene?
  private var vaultID: String?
  private var menuGeneration = 0
  private var picker: UIViewController?
  private var pending: (id: UUID, reply: FlutterResult)?
  private var authorized: Bool { AuthorizationCenter.shared.authorizationStatus == .approved }

  init(presenter: @escaping () -> UIViewController?) {
    self.presenter = presenter
    super.init()
    NotificationCenter.default.addObserver(self, selector: #selector(backgrounded),
      name: UIApplication.didEnterBackgroundNotification, object: nil)
    NotificationCenter.default.addObserver(self, selector: #selector(sceneBackgrounded(_:)),
      name: UIScene.didEnterBackgroundNotification, object: nil)
  }

  @objc private func sceneBackgrounded(_ note: Notification) {
    if let scene = note.object as? UIWindowScene, scene === menuScene {
      backgrounded()
    }
  }

  @objc private func backgrounded() {
    menuGeneration += 1
    menuScene = nil
    cancelPending()
  }

  private func cancelPending() {
    guard let action = pending else { return }
    pending = nil
    picker?.dismiss(animated: false)
    picker = nil
    action.reply(FlutterError(code: "cancelled", message: "本次操作已取消。", details: nil))
  }

  // Presence of a selection file (including an empty selection) means enabled.
  // Family Controls tokens belong to this phone. Keep them outside the vault's sync and backups.
  private func fileURL(_ name: String = "selection.plist", createDirectory: Bool = false) throws -> URL {
    let fm = FileManager.default
    var directory = try fm.url(for: .applicationSupportDirectory, in: .userDomainMask,
                               appropriateFor: nil, create: createDirectory)
      .appendingPathComponent("AppPrivacy", isDirectory: true)
    if createDirectory {
      try fm.createDirectory(at: directory, withIntermediateDirectories: true,
                             attributes: [.protectionKey: FileProtectionType.complete])
      var values = URLResourceValues()
      values.isExcludedFromBackup = true
      try directory.setResourceValues(values)
    }
    return directory.appendingPathComponent(name)
  }

  private func menuSettings() throws -> AppPrivacyMenuSettings {
    do {
      let data = try Data(contentsOf: fileURL("menu.plist"))
      return try PropertyListDecoder().decode(AppPrivacyMenuSettings.self, from: data)
    } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
      return AppPrivacyMenuSettings()
    }
  }

  private func saveMenuSettings(_ settings: AppPrivacyMenuSettings) throws {
    try PropertyListEncoder().encode(settings).write(
      to: fileURL("menu.plist", createDirectory: true), options: [.atomic, .completeFileProtection])
  }

  private func restoreMenu(_ id: String?) throws -> [String: Any] {
    if vaultID != id { backgrounded() }
    vaultID = id
    let settings = try menuSettings()
    if settings.remembers(id), let scene = presenter()?.viewIfLoaded?.window?.windowScene,
       scene.activationState == .foregroundActive {
      menuScene = scene
    }
    var result: [String: Any] = ["visible": foreground,
      "needsSetup": settings.password == nil && id?.isEmpty == false]
    result["customLength"] = settings.password?.length
    return result
  }

  private func revealMenu(_ input: String, reply: @escaping FlutterResult) {
    guard let scene = presenter()?.viewIfLoaded?.window?.windowScene,
          scene.activationState == .foregroundActive else { reply(false); return }
    let generation = menuGeneration
    Task {
      do {
        let settings = try menuSettings()
        let accepted = try await Task.detached(priority: .userInitiated) {
          try settings.accepts(input)
        }.value
        guard generation == menuGeneration, accepted, scene.activationState == .foregroundActive,
              scene === presenter()?.viewIfLoaded?.window?.windowScene else { reply(false); return }
        menuScene = scene
        reply(true)
      } catch { reply(Self.error(error)) }
    }
  }

  private func saveMenuPassword(_ arguments: Any?, initial: Bool, reply: @escaping FlutterResult) {
    guard let vaultID, !vaultID.isEmpty, let scene = presenter()?.viewIfLoaded?.window?.windowScene,
          scene.activationState == .foregroundActive else {
      reply(Self.error(Failure("请先在前台解锁保险箱。")))
      return
    }
    guard let args = arguments as? [String: String], initial || args["current"] != nil,
          let next = args["next"], !next.trimmingCharacters(in: .whitespaces).isEmpty,
          next.utf8.allSatisfy({ (32...126).contains($0) }) else {
      reply(Self.error(Failure("请输入有效的开启密码。")))
      return
    }
    let generation = menuGeneration
    let current = initial ? nil : args["current"]
    Task {
      do {
        let settings = try menuSettings()
        let updated = try await Task.detached(priority: .userInitiated) {
          try settings.updatingPassword(next, current: current)
        }.value
        guard let updated else {
          throw Failure(initial ? "这台设备已设置开启密码。" : "当前开启密码不正确。")
        }
        guard generation == menuGeneration, vaultID == self.vaultID,
              scene === presenter()?.viewIfLoaded?.window?.windowScene,
              scene.activationState == .foregroundActive, try menuSettings() == settings else {
          throw Failure("菜单状态已变化，请重新打开后再试。")
        }
        try saveMenuSettings(updated)
        menuScene = scene
        menuGeneration += 1
        reply(true)
      } catch { reply(Self.error(error)) }
    }
  }

  private func save(_ selection: FamilyActivitySelection) throws {
    try PropertyListEncoder().encode(selection).write(to: fileURL(createDirectory: true),
      options: [.atomic, .completeFileProtection])
  }

  private func removeSelection() throws {
    do { try FileManager.default.removeItem(at: fileURL()) }
    catch let error as CocoaError where error.code == .fileNoSuchFile { }
  }

  private func load() throws -> FamilyActivitySelection? {
    do {
      let data = try Data(contentsOf: fileURL())
      return try PropertyListDecoder().decode(FamilyActivitySelection.self, from: data)
    } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
      return nil
    } catch is DecodingError {
      // Only discard an unreadable format. A locked device's protected file is temporary.
      store.clearAllSettings()
      try removeSelection()
      return nil
    }
  }

  private func status() throws -> [String: Any] {
    var result = try selectionStatus()
    result["autoHide"] = try !menuSettings().remembers(vaultID)
    return result
  }

  private func selectionStatus() throws -> [String: Any] {
    if AuthorizationCenter.shared.authorizationStatus == .denied {
      store.clearAllSettings()
      try removeSelection()
      return ["supported": true, "enabled": false, "authorized": false, "hidden": false, "count": 0]
    }
    let selection = try load()
    var hidden = !(store.application.blockedApplications ?? []).isEmpty
    if hidden && selection?.applicationTokens.isEmpty != false {
      store.clearAllSettings()
      hidden = false
    }
    // On cold start Screen Time can report notDetermined even for an enabled installation.
    return ["supported": true, "enabled": selection != nil, "authorized": authorized,
            "hidden": hidden, "count": selection?.applicationTokens.count ?? 0]
  }

  func handle(_ method: String, arguments: Any?, reply: @escaping FlutterResult) {
    switch method {
    case "menuState":
      do { reply(try restoreMenu(arguments as? String)) }
      catch { reply(Self.error(error)) }
      return
    case "revealMenu":
      guard let input = arguments as? String else { reply(false); return }
      revealMenu(input, reply: reply)
      return
    case "concealMenu": backgrounded(); reply(nil); return
    case "dismiss": cancelPending(); reply(nil); return
    case "setupMenuPassword": break
    case "status", "enable", "disable", "show", "hide", "pick", "setMenuAutoHide", "changeMenuPassword":
      guard foreground else {
        reply(FlutterError(code: "menu_locked", message: "请先从搜索打开插件菜单。", details: nil))
        return
      }
    default: reply(FlutterMethodNotImplemented); return
    }
    if method != "status", pending != nil {
      reply(FlutterError(code: "busy", message: "请先完成当前操作。", details: nil))
      return
    }
    do {
      switch method {
      case "status": break
      case "setupMenuPassword", "changeMenuPassword":
        saveMenuPassword(arguments, initial: method == "setupMenuPassword", reply: reply)
        return
      case "setMenuAutoHide":
        guard let autoHide = arguments as? Bool, let vaultID, !vaultID.isEmpty else {
          throw Failure("请先解锁保险箱。")
        }
        var settings = try menuSettings()
        settings.rememberedVault = autoHide ? nil : vaultID
        try saveMenuSettings(settings)
      case "enable":
        let id = UUID()
        pending = (id, reply)
        Task { await enable(id) }
        return
      case "disable":
        store.clearAllSettings()
        try removeSelection()
      case "show":
        store.clearAllSettings()
      case "hide", "pick":
        guard authorized, let selection = try load() else {
          throw Failure("请先启用插件并授权使用屏幕使用时间。")
        }
        if method == "pick" {
          try presentPicker(selection, reply: reply)
          return
        }
        guard !selection.applicationTokens.isEmpty else { throw Failure("请先选择要隐藏的应用。") }
        if let warning = Self.validation(selection) { throw Failure(warning) }
        store.application.blockedApplications = selection.applications
      default: reply(FlutterMethodNotImplemented); return
      }
      reply(try status())
    } catch { reply(Self.error(error)) }
  }

  private var foreground: Bool {
    guard let menuScene, menuScene === presenter()?.viewIfLoaded?.window?.windowScene else { return false }
    return menuScene.activationState == .foregroundActive
  }

  private func enable(_ id: UUID) async {
    do {
      guard pending?.id == id else { return }
      guard foreground else { throw Failure("请回到秘箱后重试。") }
      if !authorized {
        do { try await AuthorizationCenter.shared.requestAuthorization(for: .individual) }
        catch { throw Failure("未获得屏幕使用时间授权。你可以重试，或前往系统设置检查权限。") }
      }
      guard pending?.id == id else { return }
      // The authorization sheet can finish before the scene becomes active again.
      guard let menuScene, menuScene === presenter()?.viewIfLoaded?.window?.windowScene,
            [.foregroundActive, .foregroundInactive].contains(menuScene.activationState) else {
        throw Failure("请回到秘箱后重试。")
      }
      guard authorized else { throw Failure("请先允许秘箱使用屏幕使用时间。") }
      if try load() == nil { try save(FamilyActivitySelection()) }
      finish(id, value: try status())
    } catch { finish(id, value: Self.error(error)) }
  }

  private func finish(_ id: UUID, value: Any) {
    guard let action = pending, action.id == id else { return }
    pending = nil
    action.reply(value)
  }

  static func validation(_ selection: FamilyActivitySelection) -> String? {
    if !selection.categoryTokens.isEmpty || !selection.webDomainTokens.isEmpty {
      return "请展开分类并逐个选择 App，取消选中的整类或网站。"
    }
    if selection.applicationTokens.count > 50 { return "一次最多可隐藏 50 个 App。" }
    if let ownID = Bundle.main.bundleIdentifier,
       selection.applications.contains(where: { $0.bundleIdentifier == ownID }) ||
       Application(bundleIdentifier: ownID).token.map(selection.applicationTokens.contains) == true {
      return "请取消选择秘箱，以便之后能恢复显示。"
    }
    return nil
  }

  private func presentPicker(_ selection: FamilyActivitySelection, reply: @escaping FlutterResult) throws {
    guard let host = presenter(), host.viewIfLoaded?.window != nil, host.presentedViewController == nil
    else { throw Failure("当前无法打开应用列表，请稍后重试。") }
    let id = UUID()
    let view = AppPrivacyPicker(selection: selection) { [weak self] choice in
      guard let self, self.pending?.id == id else { return }
      self.picker?.dismiss(animated: true)
      self.picker = nil
      do {
        if let choice {
          guard self.foreground, self.authorized else { throw Failure("屏幕使用时间授权已中断，请重试。") }
          if let warning = Self.validation(choice) { throw Failure(warning) }
          let wasHidden = !(self.store.application.blockedApplications ?? []).isEmpty
          // Release the previous set first. An interruption leaves all apps accessible.
          if wasHidden { self.store.clearAllSettings() }
          try self.save(choice)
          if wasHidden && !choice.applicationTokens.isEmpty {
            self.store.application.blockedApplications = choice.applications
          }
        }
        self.finish(id, value: try self.status())
      } catch { self.finish(id, value: Self.error(error)) }
    }
    let controller = UIHostingController(rootView: view)
    controller.isModalInPresentation = true
    pending = (id, reply)
    picker = controller
    host.present(controller, animated: true)
  }

  private struct Failure: LocalizedError {
    let text: String
    init(_ text: String) { self.text = text }
    var errorDescription: String? { text }
  }

  private static func error(_ error: Error) -> FlutterError {
    FlutterError(code: "app_privacy", message: error.localizedDescription, details: nil)
  }
}

@available(iOS 16, *)
private struct AppPrivacyPicker: View {
  @State var selection: FamilyActivitySelection
  let complete: (FamilyActivitySelection?) -> Void

  var body: some View {
    NavigationView {
      VStack(spacing: 4) {
        FamilyActivityPicker(headerText: "展开分类以选择具体 App。", selection: $selection)
        if let warning = AppPrivacyController.validation(selection) {
          Text(warning).foregroundColor(.red).font(.footnote).padding(.horizontal)
        }
      }
      .navigationTitle("选择应用")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) { Button("取消") { complete(nil) } }
        ToolbarItem(placement: .confirmationAction) {
          Button("保存") { complete(selection) }.disabled(AppPrivacyController.validation(selection) != nil)
        }
      }
    }
    .navigationViewStyle(.stack)
  }
}
#endif
