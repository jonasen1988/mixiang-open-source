import CloudKit
import CommonCrypto
import Foundation
import LocalAuthentication
import Security

struct VaultServiceError: Error {
    let code: String
    let message: String
    let details: Any?

    init(_ code: String, _ message: String, details: Any? = nil) {
        self.code = code
        self.message = message
        self.details = details
    }
}

// This type receives opaque encrypted records. Record names contain only a vault
// header identifier or an independently generated UUID.
enum AppleVaultStore {
    private static let zoneID = CKRecordZone.ID(zoneName: "AccountVault", ownerName: CKCurrentUserDefaultName)
    private static let recordType = "VaultEntry"
    private static let files = FileManager.default

    static func localDirectory() throws -> String {
        let base = try files.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                 appropriateFor: nil, create: true)
        let directory = base.appendingPathComponent(Bundle.main.bundleIdentifier ?? "AccountVault",
                                                     isDirectory: true)
        var attributes: [FileAttributeKey: Any] = [.posixPermissions: 0o700]
        #if os(iOS)
        attributes[.protectionKey] = FileProtectionType.complete
        #endif
        try files.createDirectory(at: directory, withIntermediateDirectories: true, attributes: attributes)
        return directory.path
    }

    static func navigationDirectory() throws -> String {
        var directory = URL(fileURLWithPath: try localDirectory(), isDirectory: true)
            .appendingPathComponent("DeviceNavigation", isDirectory: true)
        var attributes: [FileAttributeKey: Any] = [.posixPermissions: 0o700]
        #if os(iOS)
        attributes[.protectionKey] = FileProtectionType.complete
        #endif
        try files.createDirectory(at: directory, withIntermediateDirectories: true, attributes: attributes)
        var resources = URLResourceValues()
        resources.isExcludedFromBackup = true
        try directory.setResourceValues(resources)
        return directory.path
    }

    static func derivePasswordKey(_ password: String, salt: String, iterations: Int) throws -> String {
        guard !password.isEmpty, let salt = Data(base64Encoded: salt), !salt.isEmpty,
              (1...1_000_000).contains(iterations) else {
            throw VaultServiceError("invalid_arguments", "主密码派生参数无效。")
        }
        let passwordBytes = Array(password.utf8)
        let saltBytes = Array(salt)
        var key = [UInt8](repeating: 0, count: 32)
        let status = passwordBytes.withUnsafeBytes { passwordBuffer in
            saltBytes.withUnsafeBufferPointer { saltBuffer in
                CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2),
                    passwordBuffer.bindMemory(to: Int8.self).baseAddress, passwordBuffer.count,
                    saltBuffer.baseAddress, saltBuffer.count, CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256),
                    UInt32(iterations), &key, 32)
            }
        }
        guard status == kCCSuccess else { throw VaultServiceError("key_derivation", "无法派生保险库密钥。") }
        return Data(key).base64EncodedString()
    }

    private static func requireCloudEntitlement(_ service: String) throws {
        let key = service == "CloudKit" ? "cloudKit" : "documents"
        guard VaultCloudEntitlements.capabilities[key] == true else {
            throw VaultServiceError("icloud_unconfigured", "当前签名没有此应用的 iCloud 容器权限。可选择 iCloud 云盘中的共享文件夹，或使用启用容器的开发签名版本。")
        }
    }

    private static func container() throws -> CKContainer {
        try requireCloudEntitlement("CloudKit")
        #if os(iOS)
        guard let cloud = VaultDefaultCloudContainer() else {
            throw VaultServiceError("icloud_unconfigured", "当前版本未配置可用的 CloudKit 容器，请检查应用签名及 iCloud 配置。")
        }
        return cloud
        #else
        return CKContainer(identifier: VaultCloudEntitlements.containerID)
        #endif
    }

    private static func checkAccount(_ expected: String?, container: CKContainer) async throws -> String {
        guard try await container.accountStatus() == .available else {
            throw VaultServiceError("icloud_unavailable", "iCloud 账户暂不可用。")
        }
        let actual = try await container.userRecordID().recordName
        if let expected = expected, expected != actual {
            throw VaultServiceError("account_changed", "iCloud 账户已更换，请重新选择保险库。")
        }
        return actual
    }

    static func account() async throws -> String {
        try await checkAccount(nil, container: container())
    }

    // Login may probe the remote vault before it has authenticated the person.
    // Fetch the single record directly, without creating the zone or any data.
    static func header(account: String?) async throws -> [String: String]? {
        let cloud = try container()
        let current = try await checkAccount(account, container: cloud)
        let id = CKRecord.ID(recordName: "header", zoneID: zoneID)
        let record: CKRecord?
        do {
            record = try await cloud.privateCloudDatabase.record(for: id)
        } catch let error as CKError where [.unknownItem, .zoneNotFound, .userDeletedZone].contains(error.code) {
            record = nil
        }
        _ = try await checkAccount(current, container: cloud)
        return try record.map(recordMap)
    }

    private static func openZone(_ container: CKContainer) async throws -> CKDatabase {
        let database = container.privateCloudDatabase
        do {
            _ = try await database.recordZone(for: zoneID)
        } catch let error as CKError where [.zoneNotFound, .unknownItem, .userDeletedZone].contains(error.code) {
            do {
                _ = try await database.save(CKRecordZone(zoneID: zoneID))
            } catch let creationError as CKError where creationError.code == .serverRejectedRequest {
                // A second device can finish creating the zone between the fetch and the save.
                if (try? await database.recordZone(for: zoneID)) == nil {
                    let http = (creationError as NSError).userInfo["CKHTTPStatus"] as? NSNumber
                    let status = http.map { "，HTTP \($0.intValue)" } ?? ""
                    throw VaultServiceError("icloud_server_rejected", "CloudKit 未能创建保险箱记录区（15\(status)）。本机数据已保留。")
                }
            }
        }
        return database
    }

    private static func recordMap(_ record: CKRecord) throws -> [String: String] {
        guard let payload = record["payload"] as? String, let version = record.recordChangeTag else {
            throw VaultServiceError("invalid_record", "云端记录格式无效。")
        }
        return ["id": record.recordID.recordName, "payload": payload, "version": version]
    }

    static func list(account: String?) async throws -> [[String: String]] {
        let cloud = try container()
        let current = try await checkAccount(account, container: cloud)
        let database = try await openZone(cloud)
        var token: CKServerChangeToken?
        var rows = [CKRecord.ID: [String: String]]()
        while true {
            let page = try await database.recordZoneChanges(inZoneWith: zoneID, since: token,
                                                             desiredKeys: ["payload"])
            for (id, result) in page.modificationResultsByID {
                let record = try result.get().record
                if record.recordType == recordType { rows[id] = try recordMap(record) }
            }
            for deletion in page.deletions { rows.removeValue(forKey: deletion.recordID) }
            token = page.changeToken
            if !page.moreComing { break }
        }
        _ = try await checkAccount(current, container: cloud)
        return Array(rows.values)
    }

    private static func fetch(_ id: CKRecord.ID, in database: CKDatabase) async throws -> CKRecord? {
        do {
            return try await database.record(for: id)
        } catch let error as CKError where error.code == .unknownItem {
            return nil
        }
    }

    private static func conflict(_ record: CKRecord?) throws -> VaultServiceError {
        VaultServiceError("conflict", "另一台设备已经修改了这条记录。", details: try record.map(recordMap))
    }

    static func put(account: String?, id: String, payload: String, version: String?) async throws -> [String: String] {
        guard id == "header" || (id.hasPrefix("record-") && UUID(uuidString: String(id.dropFirst(7))) != nil),
              !payload.isEmpty else { throw VaultServiceError("invalid_arguments", "云端记录标识或内容无效。") }
        let cloud = try container()
        let current = try await checkAccount(account, container: cloud)
        let database = try await openZone(cloud)
        let recordID = CKRecord.ID(recordName: id, zoneID: zoneID)
        let existing = try await fetch(recordID, in: database)
        guard existing?.recordChangeTag == version else { throw try conflict(existing) }
        let record = existing ?? CKRecord(recordType: recordType, recordID: recordID)
        record["payload"] = payload as CKRecordValue
        do {
            let update = try await database.modifyRecords(saving: [record], deleting: [],
                                                            savePolicy: .ifServerRecordUnchanged, atomically: true)
            guard let item = update.saveResults[recordID] else {
                throw VaultServiceError("sync_failed", "iCloud 未确认保存，请重试。")
            }
            let saved = try item.get()
            _ = try await checkAccount(current, container: cloud)
            return try recordMap(saved)
        } catch let error as CKError {
            let detail = (error.partialErrorsByItemID?[recordID] as? CKError) ?? error
            if [.serverRecordChanged, .unknownItem].contains(detail.code) {
                if let server = detail.serverRecord { throw try conflict(server) }
                let server = try await fetch(recordID, in: database)
                throw try conflict(server)
            }
            throw detail
        }
    }

    private static func backupDirectory(in root: URL) throws -> URL {
        let directory = root.appendingPathComponent("Documents", isDirectory: true)
            .appendingPathComponent("Backups", isDirectory: true)
        try files.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    // The creation time is part of the immutable filename so listing works
    // before iCloud downloads the actual contents on a second device.
    private static func backupInfo(_ id: String) -> [String: String]? {
        let pieces = id.split(separator: "-", maxSplits: 1)
        guard pieces.count == 2, let milliseconds = Int64(pieces[0]), milliseconds > 0,
              String(milliseconds) == String(pieces[0]), UUID(uuidString: String(pieces[1])) != nil else {
            return nil
        }
        let date = Date(timeIntervalSince1970: Double(milliseconds) / 1000)
        return ["id": id, "createdAt": ISO8601DateFormatter().string(from: date)]
    }

    static func writeBackup(_ payload: String, identity: String?) async throws -> [String: String] {
        try await VaultSyncFolder.withAppContainer(expectedIdentity: identity) { root, _ in
            guard !payload.isEmpty else { throw VaultServiceError("invalid_arguments", "备份内容为空。") }
            let directory = try backupDirectory(in: root)
            let id = "\(Int64(Date().timeIntervalSince1970 * 1000))-\(UUID().uuidString)"
            let url = directory.appendingPathComponent(id).appendingPathExtension("vbackup")
            var coordinationError: NSError?
            var writeError: Error?
            NSFileCoordinator().coordinate(writingItemAt: url, options: [], error: &coordinationError) { target in
                do { try Data(payload.utf8).write(to: target, options: .atomic) } catch { writeError = error }
            }
            if let error = coordinationError ?? writeError as NSError? { throw error }
            guard let info = backupInfo(id) else { throw VaultServiceError("backup_failed", "备份标识无效。") }
            return info
        }
    }

    static func listBackups(identity: String?) async throws -> [[String: String]] {
        try await VaultSyncFolder.withAppContainer(expectedIdentity: identity) { root, _ in
            let directory = try backupDirectory(in: root)
            let local = try files.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            let remote = await BackupDiscovery().find(in: directory)
            let ids = Set((local + remote).compactMap { file -> String? in
                // Ubiquitous documents may initially be hidden .<name>.icloud placeholders.
                var name = file.lastPathComponent
                if name.hasPrefix(".") && name.hasSuffix(".icloud") {
                    name = String(name.dropFirst().dropLast(".icloud".count))
                }
                guard name.hasSuffix(".vbackup") else { return nil }
                return String(name.dropLast(".vbackup".count))
            })
            return ids.sorted(by: >).compactMap(backupInfo)
        }
    }

    static func readBackup(_ id: String, identity: String?) async throws -> String {
        try await VaultSyncFolder.withAppContainer(expectedIdentity: identity) { root, _ in
            guard backupInfo(id) != nil else { throw VaultServiceError("invalid_arguments", "备份标识无效。") }
            let url = try backupDirectory(in: root).appendingPathComponent(id).appendingPathExtension("vbackup")
            try files.startDownloadingUbiquitousItem(at: url)
            for attempt in 0..<60 {
                let state = try url.resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey])
                if state.ubiquitousItemDownloadingStatus != .notDownloaded { break }
                if attempt == 59 { throw VaultServiceError("backup_downloading", "iCloud 正在下载备份，请稍后重试。") }
                try await Task.sleep(nanoseconds: 250_000_000)
            }
            var coordinationError: NSError?
            var answer: Result<String, Error>?
            NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &coordinationError) { source in
                answer = Result { try String(contentsOf: source, encoding: .utf8) }
            }
            if let error = coordinationError { throw error }
            guard let answer = answer else { throw VaultServiceError("backup_failed", "无法读取备份。") }
            return try answer.get()
        }
    }

    private static var keychainQuery: [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: (Bundle.main.bundleIdentifier ?? "AccountVault") + ".device-unlock",
            kSecAttrAccount as String: "vault",
            kSecAttrSynchronizable as String: false
        ]
        #if os(macOS)
        query[kSecUseDataProtectionKeychain as String] = true
        #endif
        return query
    }

    static func biometricAvailable() throws -> Bool {
        let context = LAContext()
        defer { context.invalidate() }
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &error) else {
            let failure = VaultBiometricFailure.describe(error)
            throw VaultServiceError(failure.code, failure.message)
        }
        return true
    }

    static func saveBiometricSecret(_ secret: String) async throws {
        guard !secret.isEmpty else { throw VaultServiceError("invalid_arguments", "解锁密钥为空。") }
        let context = LAContext()
        context.touchIDAuthenticationAllowableReuseDuration = 0
        defer { context.invalidate() }
        guard try await context.evaluatePolicy(.deviceOwnerAuthenticationWithBiometrics,
                                                localizedReason: "为此设备启用生物识别解锁") else {
            throw LAError(.authenticationFailed)
        }
        var aclError: Unmanaged<CFError>?
        guard let acl = SecAccessControlCreateWithFlags(nil, kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
                                                        .biometryCurrentSet, &aclError) else {
            let failure = VaultBiometricFailure.describe(aclError?.takeRetainedValue() as Error?)
            throw VaultServiceError(failure.code, failure.message)
        }
        var query = keychainQuery
        query[kSecUseAuthenticationContext as String] = context
        let value = [kSecValueData as String: Data(secret.utf8)]
        let updated = SecItemUpdate(query as CFDictionary, value as CFDictionary)
        if updated == errSecSuccess { return }
        guard updated == errSecItemNotFound else { throw keychainError(updated) }
        query[kSecAttrAccessControl as String] = acl
        query[kSecValueData as String] = Data(secret.utf8)
        let added = SecItemAdd(query as CFDictionary, nil)
        guard added == errSecSuccess else { throw keychainError(added) }
    }

    static func readBiometricSecret() async throws -> String {
        let context = LAContext()
        context.touchIDAuthenticationAllowableReuseDuration = 0
        defer { context.invalidate() }
        guard try await context.evaluatePolicy(.deviceOwnerAuthenticationWithBiometrics,
                                                localizedReason: "解锁本机秘箱") else {
            throw LAError(.authenticationFailed)
        }
        // The ACL check uses only this request's freshly authenticated context.
        var query = keychainQuery
        query[kSecUseAuthenticationContext as String] = context
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess else { throw keychainError(status) }
        guard let data = result as? Data, let value = String(data: data, encoding: .utf8), !value.isEmpty else {
            throw VaultServiceError("biometric_key_invalid", "本机生物解锁凭据无效，请用主密码解锁后重新启用生物识别。")
        }
        return value
    }

    static func clearBiometricSecret() throws {
        let status = SecItemDelete(keychainQuery as CFDictionary)
        if status != errSecSuccess && status != errSecItemNotFound { throw keychainError(status) }
    }

    // The default iOS group also serves AutoFill. Only Runner is entitled to
    // the separate group holding the local, random key for passwordless unlock.
    private static func passwordlessQuery() throws -> [String: Any] {
        guard let bundle = Bundle.main.bundleIdentifier else {
            throw VaultServiceError("passwordless_unavailable", "无法确认本机免密解锁权限。")
        }
        var query = keychainQuery
        query[kSecAttrService as String] = bundle + ".passwordless.v1"
        #if os(iOS)
        guard let group = Bundle.main.object(forInfoDictionaryKey: "PasswordlessKeychainGroup") as? String,
              group.hasSuffix(".\(bundle).passwordless"), !group.hasPrefix("."), !group.contains("$") else {
            throw VaultServiceError("passwordless_unavailable", "当前签名未配置本机免密解锁权限。")
        }
        query[kSecAttrAccessGroup as String] = group
        #endif
        return query
    }

    static func savePasswordlessKey(_ value: String) throws {
        guard var key = Data(base64Encoded: value), key.count == 32 else {
            throw VaultServiceError("invalid_arguments", "免密解锁密钥格式无效。")
        }
        defer { key.resetBytes(in: key.indices) }
        var query = try passwordlessQuery()
        let values: [String: Any] = [
            kSecValueData as String: key,
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        ]
        let updated = SecItemUpdate(query as CFDictionary, values as CFDictionary)
        if updated == errSecSuccess { return }
        guard updated == errSecItemNotFound else { throw passwordlessError(updated) }
        query.merge(values) { _, new in new }
        let added = SecItemAdd(query as CFDictionary, nil)
        guard added == errSecSuccess else { throw passwordlessError(added) }
    }

    static func readPasswordlessKey() throws -> String? {
        var query = try passwordlessQuery()
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw passwordlessError(status) }
        guard var key = result as? Data, key.count == 32 else {
            throw VaultServiceError("passwordless_invalid", "本机免密解锁凭据无效，请使用主密码。")
        }
        defer { key.resetBytes(in: key.indices) }
        return key.base64EncodedString()
    }

    static func clearPasswordlessKey() throws {
        let status = SecItemDelete(try passwordlessQuery() as CFDictionary)
        if status != errSecSuccess && status != errSecItemNotFound { throw passwordlessError(status) }
    }

    private static func passwordlessError(_ status: OSStatus) -> VaultServiceError {
        if status == errSecMissingEntitlement {
            return VaultServiceError("passwordless_unavailable", "当前签名未配置本机免密解锁权限。")
        }
        return VaultServiceError("passwordless_keychain", "暂时无法访问本机免密解锁凭据，请确认设备已解锁。")
    }

    private static func keychainError(_ status: OSStatus) -> VaultServiceError {
        let failure = VaultBiometricFailure.describe(NSError(domain: NSOSStatusErrorDomain, code: Int(status)))
        return VaultServiceError(failure.code, failure.message)
    }
}

// A newly configured device may have no local directory entries yet. Enumerate
// iCloud's metadata index as well, without downloading every encrypted backup.
@MainActor
private final class BackupDiscovery {
    private let query = NSMetadataQuery()
    private var observer: NSObjectProtocol?
    private var continuation: CheckedContinuation<[URL], Never>?
    private var timeout: Task<Void, Never>?

    func find(in directory: URL) async -> [URL] {
        await withCheckedContinuation { continuation in
            self.continuation = continuation
            query.searchScopes = [NSMetadataQueryUbiquitousDocumentsScope]
            query.predicate = NSPredicate(format: "%K ENDSWITH %@", NSMetadataItemFSNameKey, ".vbackup")
            query.operationQueue = .main
            observer = NotificationCenter.default.addObserver(forName: .NSMetadataQueryDidFinishGathering,
                                                               object: query, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.finish(in: directory) }
            }
            guard query.start() else { finish(in: directory); return }
            timeout = Task {
                do { try await Task.sleep(nanoseconds: 4_000_000_000) } catch { return }
                finish(in: directory)
            }
        }
    }

    private func finish(in directory: URL) {
        guard let pending = continuation else { return }
        continuation = nil
        timeout?.cancel()
        timeout = nil
        if let observer = observer { NotificationCenter.default.removeObserver(observer) }
        query.disableUpdates()
        let urls = (query.results as? [NSMetadataItem] ?? []).compactMap { item -> URL? in
            guard let url = item.value(forAttribute: NSMetadataItemURLKey) as? URL,
                  url.deletingLastPathComponent().standardizedFileURL.path == directory.standardizedFileURL.path
            else { return nil }
            return url
        }
        query.stop()
        pending.resume(returning: urls)
    }
}
