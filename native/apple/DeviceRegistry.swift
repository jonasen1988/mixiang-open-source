import Darwin
import Foundation

/// Only an opaque, vault-scoped policy travels through iCloud. Device IDs and
/// the last known account binding live in this installation's preferences.
enum DeviceRegistry {
    static let directoryName = "KeyfolioDevices-v1"
    private static let maximumBytes = 1024 * 1024
    private static let identifierLock = NSLock()

    static func read(scope: String) async throws -> [String: String] {
        try await access(scope: scope, change: nil)
    }

    static func write(scope: String, previous: String, value: String) async throws {
        _ = try await access(scope: scope, change: (previous, value))
    }

    private typealias Change = (previous: String, value: String)

    private static func access(scope: String, change: Change?) async throws -> [String: String] {
        guard VaultSyncFolder.validKey(scope) else { throw invalid() }
        return try await VaultSyncFolder.withAppContainer { root, token in
            try access(in: root, scope: scope, identity: VaultSyncFolder.localIdentity(for: token),
                       defaults: .standard, change: change) {
                try VaultSyncFolder.checkIdentity(token)
            }
        }
    }

    private static func identifier(in defaults: UserDefaults) -> String {
        let key = "vault.devices.installation.v1"
        identifierLock.lock()
        defer { identifierLock.unlock() }
        if let existing = defaults.string(forKey: key), UUID(uuidString: existing) != nil { return existing }
        let new = UUID().uuidString
        defaults.set(new, forKey: key)
        return new
    }

    private static func invalid() -> VaultServiceError {
        VaultServiceError("device_registry_invalid", NSLocalizedString("设备清单格式无效，未更改现有记录。", comment: ""))
    }

    private static func conflict() -> VaultServiceError {
        VaultServiceError("device_registry_conflict", NSLocalizedString("设备清单已变化或存在 iCloud 冲突，请刷新后重试。", comment: ""))
    }

    private static func validate(_ value: String) throws {
        guard value.utf8.count <= maximumBytes, let data = Data(base64Encoded: value),
              data.count >= 28, data.base64EncodedString() == value else { throw invalid() }
    }

    /// A .name.icloud placeholder or an evicted File Provider item is not an
    /// absent policy. Request hydration without blocking an unlock on network IO.
    private static func available(_ url: URL, directory: Bool) throws -> Bool {
        let placeholder = url.deletingLastPathComponent().appendingPathComponent("." + url.lastPathComponent + ".icloud")
        let item = try VaultSyncFolder.localStat(url)
        if try VaultSyncFolder.localStat(placeholder) != nil || ((item?.st_flags ?? 0) & UInt32(SF_DATALESS) != 0) {
            VaultSyncFolder.requestDownload(url)
            throw VaultSyncFolder.downloadingError()
        }
        guard item != nil else { return false }
        var fresh = url
        fresh.removeAllCachedResourceValues()
        try VaultSyncFolder.verifyType(fresh, directory: directory)
        let state = try fresh.resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey,
                                                       .ubiquitousItemHasUnresolvedConflictsKey, .fileSizeKey])
        if state.ubiquitousItemHasUnresolvedConflicts == true { throw conflict() }
        if !directory, let status = state.ubiquitousItemDownloadingStatus, status != .current {
            VaultSyncFolder.requestDownload(url)
            throw VaultSyncFolder.downloadingError()
        }
        if !directory, let size = state.fileSize, size > maximumBytes { throw invalid() }
        return true
    }

    private static func readCurrent(_ file: URL) throws -> String {
        guard try available(file, directory: false) else { return "" }
        if NSFileVersion.unresolvedConflictVersionsOfItem(at: file)?.isEmpty == false { throw conflict() }
        let data = try Data(contentsOf: file)
        guard let value = String(data: data, encoding: .utf8) else { throw invalid() }
        try validate(value)
        return value
    }

    /// Exposed to the native tests with an isolated local directory and defaults.
    static func access(in root: URL, scope: String, identity: String, defaults: UserDefaults,
                       change: (previous: String, value: String)? = nil,
                       validateAccess: () throws -> Void) throws -> [String: String] {
        guard VaultSyncFolder.validKey(scope), !identity.isEmpty else { throw invalid() }
        if let change {
            try validate(change.value)
            if !change.previous.isEmpty { try validate(change.previous) }
        }
        let binding = "vault.devices.binding.v1." + scope
        let observed = "vault.devices.observed.v1." + scope
        func checkAccount() throws {
            try validateAccess()
            if let known = defaults.string(forKey: binding) ?? (change == nil ? nil : defaults.string(forKey: observed)),
               known != identity {
                throw VaultServiceError("account_changed", NSLocalizedString("本机 iCloud 账户已变更，请切换回与此保险箱关联的账户。", comment: ""))
            }
        }
        func checkMissing() throws {
            if defaults.object(forKey: binding) != nil {
                throw VaultServiceError("device_registry_missing", NSLocalizedString("找不到此前使用的设备清单，请检查 iCloud 同步状态后重试。", comment: ""))
            }
            if change?.previous.isEmpty == false { throw conflict() }
        }
        try checkAccount()
        let directory = root.appendingPathComponent(directoryName, isDirectory: true)
        let file = directory.appendingPathComponent(scope + ".policy")
        var exists = try available(directory, directory: true)
        if !exists {
            try checkMissing()
            if change != nil {
                try VaultSyncFolder.coordinate(directory, writing: true) { folder in
                    try checkAccount()
                    if try !available(folder, directory: true) {
                        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
                    }
                }
                exists = true
            }
        }

        let value: String
        if exists, try available(file, directory: false) || change != nil {
            // Compare inside the same coordinated accessor as the atomic replace.
            value = try VaultSyncFolder.coordinate(file, writing: change != nil) { item in
                try checkAccount()
                let old = try readCurrent(item)
                if old.isEmpty { try checkMissing() }
                if let change {
                    guard old == change.previous else { throw conflict() }
                    try checkAccount()
                    try Data(change.value.utf8).write(to: item, options: .atomic)
                }
                let current = change?.value ?? old
                if !current.isEmpty { defaults.set(identity, forKey: binding) }
                return current
            }
        } else {
            try checkMissing()
            value = ""
        }
        try checkAccount()
        if change == nil { defaults.set(identity, forKey: observed) }
        let id = identifier(in: defaults)
        #if os(macOS)
        let device = "Mac"
        #else
        let device = "iPhone"
        #endif
        return ["id": id, "label": device + " " + id.prefix(4), "value": value]
    }
}
