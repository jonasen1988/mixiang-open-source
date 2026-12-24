import AuthenticationServices
import Flutter
import Foundation

enum AutoFillBridge {
    private static let queue = DispatchQueue(label: "keyfolio.autofill")
    private static let store = ASCredentialIdentityStore.shared

    static func register(with messenger: FlutterBinaryMessenger) {
        let channel = FlutterMethodChannel(name: "vault/autofill", binaryMessenger: messenger)
        channel.setMethodCallHandler { call, result in
            switch call.method {
            case "openSettings":
                if #available(iOS 17, *) {
                    ASSettingsHelper.openCredentialProviderAppSettings { error in
                        DispatchQueue.main.async { result(error == nil) }
                    }
                } else {
                    result(false)
                }
            case "publish", "clear":
                queue.async {
                    do {
                        let identities = try write(call)
                        updateSuggestions(identities, clearing: call.method == "clear", result: result)
                    } catch {
                        DispatchQueue.main.async {
                            result(FlutterError(code: "autofill_write", message: "无法更新自动填充共享文件。", details: nil))
                        }
                    }
                }
            default:
                result(FlutterMethodNotImplemented)
            }
        }
    }

    private static func write(_ call: FlutterMethodCall) throws -> [ASPasswordCredentialIdentity] {
        let files = FileManager.default
        guard let host = Bundle.main.bundleIdentifier,
              let directory = files.containerURL(forSecurityApplicationGroupIdentifier: "group." + host) else {
            throw CocoaError(.fileNoSuchFile)
        }
        var url = directory.appendingPathComponent("autofill-v1.json")
        if call.method == "clear" {
            do { try files.removeItem(at: url) }
            catch let error as CocoaError where error.code == .fileNoSuchFile { }
            return []
        }
        guard let arguments = call.arguments as? [String: Any],
              let snapshot = arguments["snapshot"] as? FlutterStandardTypedData,
              let records = arguments["identities"] as? [[String: String]] else {
            throw CocoaError(.fileWriteUnknown)
        }
        try snapshot.data.write(to: url, options: [.atomic, .completeFileProtection])
        var attributes = URLResourceValues()
        attributes.isExcludedFromBackup = true
        try url.setResourceValues(attributes)
        return records.compactMap { record in
            guard let id = record["id"], let username = record["username"],
                  let host = CredentialDomain.host(record["host"] ?? "") else { return nil }
            let service = ASCredentialServiceIdentifier(identifier: host, type: .domain)
            return ASPasswordCredentialIdentity(serviceIdentifier: service, user: username, recordIdentifier: id)
        }
    }

    private static func updateSuggestions(_ identities: [ASPasswordCredentialIdentity], clearing: Bool, result: @escaping FlutterResult) {
        store.getState { state in
            guard state.isEnabled else { DispatchQueue.main.async { result(nil) }; return }
            store.replaceCredentialIdentities(with: identities) { success, _ in
                DispatchQueue.main.async {
                    // The encrypted projection is already removed on clear.
                    // A stale suggestion cannot release credentials; the next
                    // publication also replaces the entire index.
                    if success || clearing { result(nil) } else {
                        result(FlutterError(code: "autofill_index", message: "系统自动填充建议尚未更新。", details: nil))
                    }
                }
            }
        }
    }
}
