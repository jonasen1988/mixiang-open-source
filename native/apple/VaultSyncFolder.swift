import CryptoKit
import Darwin
import Foundation

/// Content-addressed, immutable version files in a user-selected directory.
enum VaultSyncFolder {
    private static let bookmarkKey = "vault.folder-sync.bookmark.v1"
    static let directoryName = "KeyfolioSync-v1"
    private static let suffix = ".vnode"
    private static let files = FileManager.default
    private static let maximumVersionBytes = 32 * 1024 * 1024
    private static let identityLock = NSLock()
    private static let requestLock = NSLock()
    private static var recentDownloads: [URL: TimeInterval] = [:]
    private static var prunedRequestsAt: TimeInterval = 0

    static func select() async throws -> Bool {
        guard let url = try await VaultBackupPicker.pickFolder() else { return false }
        #if os(macOS)
        // AppKit has already started access on an Open Panel selection.
        defer { url.stopAccessingSecurityScopedResource() }
        #else
        guard url.startAccessingSecurityScopedResource() else { throw accessError() }
        defer { url.stopAccessingSecurityScopedResource() }
        #endif
        do {
            guard try url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true else { throw accessError() }
            UserDefaults.standard.set(try makeBookmark(url), forKey: bookmarkKey)
        } catch { throw accessError() }
        return true
    }

    private static func makeBookmark(_ url: URL) throws -> Data {
        #if os(macOS)
        let options: URL.BookmarkCreationOptions = [.withSecurityScope]
        #else
        let options: URL.BookmarkCreationOptions = [.minimalBookmark]
        #endif
        return try url.bookmarkData(options: options, includingResourceValuesForKeys: nil, relativeTo: nil)
    }

    private static func accessError() -> VaultServiceError {
        VaultServiceError("folder_access", "无法访问同步文件夹，请重新选择两台设备共用的同一个文件夹。")
    }

    private static func withFolder<T>(_ operation: (URL) async throws -> T) async throws -> T {
        guard let bookmark = UserDefaults.standard.data(forKey: bookmarkKey) else { throw accessError() }
        #if os(macOS)
        let options: URL.BookmarkResolutionOptions = [.withSecurityScope, .withoutUI]
        #else
        let options: URL.BookmarkResolutionOptions = [.withoutUI, .withoutImplicitStartAccessing]
        #endif
        var stale = false
        let url: URL
        do {
            url = try URL(resolvingBookmarkData: bookmark, options: options, relativeTo: nil, bookmarkDataIsStale: &stale)
        } catch { throw accessError() }
        guard url.startAccessingSecurityScopedResource() else { throw accessError() }
        defer { url.stopAccessingSecurityScopedResource() }
        if stale {
            do { UserDefaults.standard.set(try makeBookmark(url), forKey: bookmarkKey) }
            catch { throw accessError() }
        }
        do { return try await operation(url) }
        catch let error as VaultServiceError { throw error }
        catch {
            let nsError = error as NSError
            if nsError.domain == NSCocoaErrorDomain,
               [NSFileReadNoPermissionError, NSFileWriteNoPermissionError, NSFileNoSuchFileError,
                NSFileReadNoSuchFileError].contains(nsError.code) { throw accessError() }
            throw VaultServiceError("folder_io", "同步文件夹暂时无法读写，请检查文件提供商、网络和可用空间，然后重新同步。")
        }
    }

    static func read() async throws -> [String: String] {
        try await withFolder { try await read(in: $0) }
    }

    static func status() async throws -> [String: Any] {
        try await withFolder { try status(in: $0) }
    }

    // Check only provider metadata for this app's immutable version files.
    // A completed coordinated write does not mean iCloud has uploaded a file.
    static func status(in root: URL) throws -> [String: Any] {
        let folder = root.lastPathComponent == directoryName ? root :
            root.appendingPathComponent(directoryName, isDirectory: true)
        let metadata: Set<URLResourceKey> = [.isUbiquitousItemKey, .ubiquitousItemIsUploadedKey,
                                             .ubiquitousItemIsUploadingKey, .ubiquitousItemUploadingErrorKey]
        var cloud = files.isUbiquitousItem(at: root) || files.isUbiquitousItem(at: folder)
        var count = 0
        var confirmed = 0
        var pending = false
        if let dir = try localStat(folder), dir.st_flags & UInt32(SF_DATALESS) == 0 {
            try verifyType(folder, directory: true)
            // The identity handshake also requests upload status. A coordinated
            // read here could wait for hydration before recovery can start.
            let urls = try files.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            for url in urls {
                var name = url.lastPathComponent
                if name.hasPrefix(".") && name.hasSuffix(".icloud") {
                    name = String(name.dropFirst().dropLast(".icloud".count))
                }
                guard name.hasSuffix(suffix), validKey(String(name.dropLast(suffix.count))) else { continue }
                count += 1
                var item = folder.appendingPathComponent(name)
                item.removeAllCachedResourceValues()
                guard let info = try? item.resourceValues(forKeys: metadata), info.isUbiquitousItem == true else { continue }
                cloud = true
                if info.ubiquitousItemIsUploading == true || info.ubiquitousItemIsUploaded == false ||
                    info.ubiquitousItemUploadingError != nil {
                    pending = true
                } else if info.ubiquitousItemIsUploaded == true {
                    confirmed += 1
                }
            }
        }
        var result: [String: Any] = ["isCloud": cloud, "uploaded": NSNull()]
        if cloud && pending { result["uploaded"] = false }
        if cloud && count > 0 && confirmed == count { result["uploaded"] = true }
        return result
    }

    static func write(_ entries: [String: String]) async throws {
        try await withFolder { try await write(entries, in: $0) }
    }

    // The private sync directory is a sibling of Documents, so there is no
    // folder picker and the user's documents aren't enumerated or modified.
    static func withAppContainer<T>(expectedIdentity: String? = nil,
                                    _ operation: (URL, NSObject) async throws -> T) async throws -> T {
        guard VaultCloudEntitlements.capabilities["documents"] == true else {
            throw VaultServiceError("icloud_unconfigured", "此版本的签名没有秘箱 iCloud 云盘容器权限。请使用已启用秘箱 iCloud 权限的版本。")
        }
        guard let identity = files.ubiquityIdentityToken as? NSObject,
              let root = files.url(forUbiquityContainerIdentifier: VaultCloudEntitlements.containerID) else {
            throw VaultServiceError("icloud_unavailable", "无法打开秘箱的 iCloud 云盘空间。请检查 Apple 账户登录状态以及 iCloud 云盘是否已开启。")
        }
        if let expected = expectedIdentity, try localIdentity(for: identity) != expected {
            throw VaultServiceError("account_changed", "本机 iCloud 账户已变更，请切换回与此保险箱关联的账户。")
        }
        try checkIdentity(identity)
        let value: T
        do { value = try await operation(root, identity) }
        catch let error as VaultServiceError where error.code == "folder_downloading" {
            throw VaultServiceError("folder_downloading", "iCloud 正在下载秘箱的同步版本，请保持联网后重试。")
        } catch let error as VaultServiceError where error.code == "folder_access" {
            throw VaultServiceError("icloud_unavailable", "暂时无法访问秘箱的 iCloud 云盘空间，请检查 iCloud 云盘状态后重试。")
        } catch let error as VaultServiceError { throw error }
        catch {
            throw VaultServiceError("icloud_documents_io", "秘箱的 iCloud 云盘读写失败，请检查网络、可用空间和 iCloud 云盘状态后重试。")
        }
        try checkIdentity(identity)
        return value
    }

    static func checkIdentity(_ original: NSObject) throws {
        guard original.isEqual(files.ubiquityIdentityToken) else {
            throw VaultServiceError("account_changed", "操作期间 iCloud 账户已更换，请确认当前 Apple 账户后重试。")
        }
    }

    // Aliases are device-local. Preserve earlier identities so that signing
    // back in to a previous account restores its original local association.
    static func localIdentity(for token: NSObject) throws -> String {
        let key = "vault.documents.local-identities.v1"
        identityLock.lock()
        defer { identityLock.unlock() }
        let archived = try NSKeyedArchiver.archivedData(withRootObject: token, requiringSecureCoding: false)
        var known = UserDefaults.standard.dictionary(forKey: key) as? [String: Data] ?? [:]
        for (alias, original) in known {
            if original == archived { return alias }
            if let coding = type(of: token) as? NSSecureCoding.Type, coding.supportsSecureCoding,
               let stored = try? NSKeyedUnarchiver.unarchivedObject(
                ofClasses: [type(of: token), NSString.self, NSData.self, NSNumber.self, NSUUID.self,
                            NSDictionary.self, NSArray.self], from: original),
               token.isEqual(stored) { return alias }
        }
        let alias = UUID().uuidString
        known[alias] = archived
        UserDefaults.standard.set(known, forKey: key)
        return alias
    }

    static func appContainerRead(expectedIdentity: String? = nil) async throws -> [String: String] {
        try await withAppContainer(expectedIdentity: expectedIdentity) { root, token in
            var inventory = try await appInventory(in: root, token: token)
            // Let an already populated local library finish its first metadata
            // gather. Never wait for network hydration or read a partial graph.
            for _ in 0..<4 where inventory.discovering && inventory.ready.count == inventory.keys.count {
                try await Task.sleep(nanoseconds: 200_000_000)
                inventory = try await appInventory(in: root, token: token)
            }
            guard !inventory.discovering, inventory.ready.count == inventory.keys.count else { throw downloadingError() }
            return try readVersions(in: inventory)
        }
    }

    static func appContainerDownloadStatus() async throws -> [String: Any] {
        try await withAppContainer { root, token in
            try await appInventory(in: root, token: token).status
        }
    }

    static func appInventory(in root: URL, token: NSObject) async throws -> DownloadInventory {
        let folder = root.appendingPathComponent(directoryName, isDirectory: true)
        let index = try await CloudIndex.shared.snapshot(folder: folder, account: token)
        return try downloadInventory(in: folder, indexed: index.items, discovering: index.gathering)
    }

    // Poll a metadata generation and the directory mtime. Enumerate names only
    // when one changes; never open or hydrate a vault file for this check.
    static func appContainerChanges(previous: String?, expectedIdentity: String?) async throws -> [String: Any] {
        try await withAppContainer(expectedIdentity: expectedIdentity) { root, account in
            let folder = root.appendingPathComponent(directoryName, isDirectory: true)
            let revision = try await CloudIndex.shared.currentRevision(folder: folder, account: account)
            let dir = try localStat(folder)
            if let dir = dir, dir.st_mode & S_IFMT != S_IFDIR { throw accessError() }
            let time = dir.map { "\($0.st_ino):\($0.st_mtimespec.tv_sec):\($0.st_mtimespec.tv_nsec)" } ?? "missing"
            let stamp = "\(revision)/\(time)"
            if stamp == previous { return ["stamp": stamp] }
            let index = try await CloudIndex.shared.snapshot(folder: folder, account: account)
            var keys = Set(index.items.keys)
            if let dir = dir, dir.st_flags & UInt32(SF_DATALESS) == 0 {
                let local = try files.contentsOfDirectory(atPath: folder.path)
                keys.formUnion(local.compactMap(versionKey))
            }
            return ["stamp": stamp, "keys": Array(keys)]
        }
    }

    static func appContainerWrite(_ entries: [String: String], expectedIdentity: String? = nil) async throws {
        try await withAppContainer(expectedIdentity: expectedIdentity) { root, token in
            try await writeAppVersions(entries, in: root) { try checkIdentity(token) }
        }
    }

    static func writeAppVersions(_ entries: [String: String], in root: URL,
                                 validateAccess: () throws -> Void = {}) async throws {
        try await write(entries, in: root, publishNewFile: { source, destination in
            try files.setUbiquitous(true, itemAt: source, destinationURL: destination)
        }, validateAccess: validateAccess)
    }

    static func appContainerStatus() async throws -> [String: Any] {
        try await withAppContainer { root, token in
            var result = try status(in: root)
            // The entitled container is iCloud-backed even before its first
            // file acquires upload metadata. Keep uploaded unknown in that case.
            result["isCloud"] = true
            result["identity"] = try localIdentity(for: token)
            return result
        }
    }

    static func validKey(_ key: String) -> Bool {
        let bytes = key.utf8
        return bytes.count == 64 && bytes.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    private static func verify(_ data: Data, key: String) throws {
        guard SHA256.hash(data: data).map({ String(format: "%02x", $0) }).joined() == key else {
            throw VaultServiceError("folder_integrity", "同步版本的内容校验失败，已保留原文件。请检查文件提供商的同步状态或恢复备份。")
        }
    }

    private static func sizeError() -> VaultServiceError {
        VaultServiceError("folder_size", "单个同步版本超过 32 MB，无法同步。请检查同步目录或缩减过大的账户内容后重试。")
    }

    private static func preflightSize(_ url: URL) throws {
        // A provider may already know the remote length before downloading.
        let metadata = try? url.resourceValues(forKeys: [.fileSizeKey])
        if let size = metadata?.fileSize, size > maximumVersionBytes { throw sizeError() }
    }

    private static func readVersion(_ url: URL, key: String) throws -> Data {
        try verifyType(url, directory: false)
        try preflightSize(url)
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var data = Data()
        while let chunk = try handle.read(upToCount: 512 * 1024), !chunk.isEmpty {
            guard data.count <= maximumVersionBytes - chunk.count else { throw sizeError() }
            data.append(chunk)
        }
        try verify(data, key: key)
        return data
    }

    static func coordinate<T>(_ url: URL, writing: Bool = false, _ block: (URL) throws -> T) throws -> T {
        var coordinatorError: NSError?
        var result: Result<T, Error>?
        let accessor: (URL) -> Void = { location in result = Result { try block(location) } }
        let coordinator = NSFileCoordinator()
        if writing {
            coordinator.coordinate(writingItemAt: url, options: [], error: &coordinatorError, byAccessor: accessor)
        } else {
            coordinator.coordinate(readingItemAt: url, options: .withoutChanges, error: &coordinatorError, byAccessor: accessor)
        }
        if let error = coordinatorError { throw error }
        guard let result = result else { throw accessError() }
        return try result.get()
    }

    static func verifyType(_ url: URL, directory: Bool) throws {
        let info = try url.resourceValues(forKeys: [.isSymbolicLinkKey, .isAliasFileKey, .isDirectoryKey, .isRegularFileKey])
        guard info.isSymbolicLink != true, info.isAliasFile != true,
              (directory ? info.isDirectory : info.isRegularFile) == true else {
            throw VaultServiceError("folder_type", "同步数据的位置包含无效文件或链接，请检查所选文件夹。")
        }
    }

    static func downloadingError() -> VaultServiceError {
        VaultServiceError("folder_downloading", "同步文件正在下载，请保持联网后重试。")
    }

    private static func versionKey(_ name: String) -> String? {
        let logicalName = name.hasPrefix(".") && name.hasSuffix(".icloud")
            ? String(name.dropFirst().dropLast(".icloud".count)) : name
        guard logicalName.hasSuffix(suffix) else { return nil }
        let key = String(logicalName.dropLast(suffix.count))
        return validKey(key) ? key : nil
    }

    // An iOS File Provider placeholder can have a normal filename and size.
    // lstat reads vnode metadata without implicitly materializing its data.
    static func localStat(_ url: URL) throws -> stat? {
        var info = stat()
        if lstat(url.path, &info) == 0 { return info }
        if errno == ENOENT { return nil }
        throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
    }

    static func requestDownload(_ url: URL) {
        let now = ProcessInfo.processInfo.systemUptime
        requestLock.lock()
        if now - prunedRequestsAt >= 5 {
            recentDownloads = recentDownloads.filter { now - $0.value < 5 }
            prunedRequestsAt = now
        }
        let recentlyRequested = recentDownloads[url].map { now - $0 < 5 } ?? false
        if !recentlyRequested { recentDownloads[url] = now }
        requestLock.unlock()
        if !recentlyRequested {
            // A transient failure (including offline) must be eligible for a
            // fresh request on the next poll after the brief throttle.
            try? files.startDownloadingUbiquitousItem(at: url)
        }
    }

    struct DownloadInventory {
        let folder: URL
        var keys = Set<String>()
        var ready = Set<String>()
        var downloading = 0
        var discovering: Bool
        var status: [String: Any] {
            ["total": keys.count, "ready": ready.count, "downloading": downloading, "discovering": discovering]
        }
    }

    struct IndexedVersion {
        let downloading: Bool
        let status: String?
    }

    // NSMetadataQuery needs a live run loop. Keep one query on the main run
    // loop while recovery polls, with a short idle lifetime. File I/O and
    // download requests remain on the calling background task.
    @MainActor
    private final class CloudIndex: NSObject {
        static let shared = CloudIndex()
        private var query: NSMetadataQuery?
        private var account: NSObject?
        private var directory: URL?
        private var revision: UInt64 = 0
        private var gathered = false
        private var idleStop: DispatchWorkItem?

        private func comparablePath(_ url: URL) -> String {
            let path = url.standardizedFileURL.path
            // The File Provider may use either spelling of the same Darwin
            // /var mount when reporting an item's logical URL.
            return path.hasPrefix("/private/var/") ? String(path.dropFirst("/private".count)) : path
        }

        private func stop() {
            if let query = query {
                NotificationCenter.default.removeObserver(self, name: .NSMetadataQueryDidFinishGathering, object: query)
                NotificationCenter.default.removeObserver(self, name: .NSMetadataQueryDidUpdate, object: query)
                query.stop()
            }
            query = nil
            account = nil
            directory = nil
            gathered = false
        }

        @objc private func finished(_ note: Notification) {
            if note.object as? NSMetadataQuery === query {
                gathered = true
                revision &+= 1
            }
        }

        @objc private func updated(_ note: Notification) {
            if note.object as? NSMetadataQuery === query { revision &+= 1 }
        }

        func currentRevision(folder: URL, account: NSObject) throws -> UInt64 {
            let normalized = folder.standardizedFileURL
            if self.account?.isEqual(account) != true || directory != normalized {
                stop()
                let search = NSMetadataQuery()
                search.searchScopes = [NSMetadataQueryUbiquitousDataScope]
                search.operationQueue = .main
                search.notificationBatchingInterval = 0.3
                search.predicate = NSPredicate(format: "%K LIKE %@", NSMetadataItemFSNameKey, "*.vnode")
                NotificationCenter.default.addObserver(self, selector: #selector(finished(_:)),
                                                        name: .NSMetadataQueryDidFinishGathering, object: search)
                NotificationCenter.default.addObserver(self, selector: #selector(updated(_:)),
                                                        name: .NSMetadataQueryDidUpdate, object: search)
                revision &+= 1
                query = search
                directory = normalized
                self.account = account
                guard search.start() else {
                    stop()
                    throw VaultServiceError("icloud_documents_io", "无法查找 iCloud 云盘中的秘箱文件，请检查 iCloud 云盘状态后重试。")
                }
            }
            idleStop?.cancel()
            let work = DispatchWorkItem { [weak self] in self?.stop() }
            idleStop = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 60, execute: work)

            return revision
        }

        func snapshot(folder: URL, account: NSObject) throws -> (items: [String: IndexedVersion], gathering: Bool) {
            _ = try currentRevision(folder: folder, account: account)
            let normalized = folder.standardizedFileURL
            guard let query = query else { throw downloadingError() }
            query.disableUpdates()
            defer { query.enableUpdates() }
            var items = [String: IndexedVersion]()
            let expectedPath = comparablePath(normalized)
            let actualPath = comparablePath(normalized.resolvingSymlinksInPath())
            for case let item as NSMetadataItem in query.results {
                guard let url = item.value(forAttribute: NSMetadataItemURLKey) as? URL else { continue }
                let parent = comparablePath(url.deletingLastPathComponent())
                guard parent == expectedPath || parent == actualPath,
                      let key = versionKey(url.lastPathComponent) else { continue }
                items[key] = IndexedVersion(
                    downloading: item.value(forAttribute: NSMetadataUbiquitousItemIsDownloadingKey) as? Bool ?? false,
                    status: item.value(forAttribute: NSMetadataUbiquitousItemDownloadingStatusKey) as? String)
            }
            return (items, !gathered)
        }
    }

    // Directory enumeration complements the iCloud metadata index. The index
    // may discover names before the OS creates even a local placeholder.
    static func downloadInventory(in folder: URL, indexed: [String: IndexedVersion] = [:],
                                  discovering: Bool = false,
                                  startDownload: (URL) -> Void = requestDownload) throws -> DownloadInventory {
        var result = DownloadInventory(folder: folder, discovering: discovering)
        result.keys = Set(indexed.keys.filter(validKey))
        if let dir = try localStat(folder) {
            guard dir.st_mode & S_IFMT == S_IFDIR else { throw accessError() }
            if dir.st_flags & UInt32(SF_DATALESS) != 0 {
                result.discovering = discovering || indexed.isEmpty
                startDownload(folder)
            } else {
                try verifyType(folder, directory: true)
                for name in try files.contentsOfDirectory(atPath: folder.path) {
                    if let key = versionKey(name) { result.keys.insert(key) }
                }
            }
        } else {
            let placeholder = folder.deletingLastPathComponent().appendingPathComponent("." + folder.lastPathComponent + ".icloud")
            if !result.keys.isEmpty || (try? localStat(placeholder)) != nil {
                result.discovering = discovering || indexed.isEmpty
                startDownload(folder)
            }
        }
        for key in result.keys {
            var url = folder.appendingPathComponent(key + suffix)
            url.removeAllCachedResourceValues()
            let stat = try localStat(url)
            if let stat = stat, stat.st_mode & S_IFMT != S_IFREG { throw accessError() }
            let info = try? url.resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey,
                                                         .ubiquitousItemIsDownloadingKey, .ubiquitousItemDownloadingErrorKey])
            let state = info?.ubiquitousItemDownloadingStatus?.rawValue ?? indexed[key]?.status
            let missing = state == URLUbiquitousItemDownloadingStatus.notDownloaded.rawValue
            if let stat = stat, stat.st_flags & UInt32(SF_DATALESS) == 0, !missing {
                result.ready.insert(key)
            } else {
                let active = info?.ubiquitousItemIsDownloading ?? indexed[key]?.downloading ?? false
                if active && info?.ubiquitousItemDownloadingError == nil { result.downloading += 1 }
                startDownload(url)
            }
        }
        return result
    }

    private static func download(_ url: URL, placeholder: Bool) async throws {
        func pending() throws -> Bool {
            var fresh = url
            fresh.removeAllCachedResourceValues()
            let state = try? fresh.resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey])
            let stat = try localStat(fresh)
            return (placeholder && stat == nil) || ((stat?.st_flags ?? 0) & UInt32(SF_DATALESS) != 0) ||
                state?.ubiquitousItemDownloadingStatus == .notDownloaded
        }
        guard try pending() else { return }
        // A visible .name.icloud represents name, even when resourceValues on
        // name cannot be read yet. Never omit it from an otherwise complete graph.
        requestDownload(url)
        for _ in 0..<12 {
            if try !pending() { return }
            try await Task.sleep(nanoseconds: 250_000_000)
        }
        throw downloadingError()
    }

    private static func directory(in root: URL, create: Bool) async throws -> URL? {
        // Either device may explicitly pick the app's existing data directory.
        if root.lastPathComponent == directoryName {
            try await download(root, placeholder: false)
            try verifyType(root, directory: true)
            return root
        }
        let target = root.appendingPathComponent(directoryName, isDirectory: true)
        let (exists, placeholder) = try coordinate(root) { location in
            try verifyType(location, directory: true)
            let candidate = location.appendingPathComponent(directoryName)
            let deferred = location.appendingPathComponent("." + directoryName + ".icloud")
            return (try itemExists(candidate), try itemExists(deferred))
        }
        if exists || placeholder {
            try await download(target, placeholder: placeholder)
            try verifyType(target, directory: true)
        } else if create {
            try coordinate(target, writing: true) { coordinated in
                do { try files.createDirectory(at: coordinated, withIntermediateDirectories: false) }
                catch let error as NSError where error.domain == NSCocoaErrorDomain && error.code == NSFileWriteFileExistsError {}
                try verifyType(coordinated, directory: true)
            }
        } else {
            return nil
        }
        return target
    }

    private static func itemExists(_ url: URL) throws -> Bool {
        do { _ = try files.attributesOfItem(atPath: url.path); return true }
        catch let error as NSError where error.domain == NSCocoaErrorDomain &&
            [NSFileReadNoSuchFileError, NSFileNoSuchFileError].contains(error.code) {
            return false
        }
    }

    static func read(in root: URL) async throws -> [String: String] {
        guard let folder = try await directory(in: root, create: false) else { return [:] }
        let inventory = try downloadInventory(in: folder)
        guard !inventory.discovering, inventory.ready.count == inventory.keys.count else { throw downloadingError() }
        return try readVersions(in: inventory)
    }

    private static func readVersions(in inventory: DownloadInventory) throws -> [String: String] {
        var entries: [String: String] = [:]
        for key in inventory.keys {
            let url = inventory.folder.appendingPathComponent(key + suffix)
            entries[key] = try coordinate(url) { item in
                let data = try readVersion(item, key: key)
                guard let text = String(data: data, encoding: .utf8) else {
                    throw VaultServiceError("folder_encoding", "无法读取同步版本。")
                }
                return text
            }
        }
        return entries
    }

    static func write(_ entries: [String: String], in root: URL,
                      publishNewFile: ((URL, URL) throws -> Void)? = nil,
                      validateAccess: () throws -> Void = {}) async throws {
        for (key, payload) in entries {
            guard validKey(key) else { throw VaultServiceError("folder_key", "同步版本标识无效。") }
            guard payload.utf8.count <= maximumVersionBytes else { throw sizeError() }
            try verify(Data(payload.utf8), key: key)
        }
        if entries.isEmpty { return }
        try validateAccess()
        guard let folder = try await directory(in: root, create: true) else { throw accessError() }
        for (key, payload) in entries {
            let url = folder.appendingPathComponent(key + suffix)
            let placeholder = folder.appendingPathComponent("." + key + suffix + ".icloud")
            try preflightSize(url)
            try await download(url, placeholder: files.fileExists(atPath: placeholder.path))
            let exists = try itemExists(url)
            if exists { try verifyType(url, directory: false) }
            if let publishNewFile = publishNewFile {
                try validateAccess()
                if !exists {
                    let stage = files.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
                    try files.createDirectory(at: stage, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
                    defer { try? files.removeItem(at: stage) }
                    let local = stage.appendingPathComponent(key + suffix)
                    try Data(payload.utf8).write(to: local, options: .withoutOverwriting)
                    try validateAccess()
                    // setUbiquitous coordinates the transfer itself. Never call
                    // it inside an NSFileCoordinator accessor for the destination.
                    do { try publishNewFile(local, url); continue }
                    catch {
                        // Another writer might have published the same version.
                        // Only a verified destination can satisfy a failed move.
                        guard try itemExists(url) else { throw error }
                        try verifyType(url, directory: false)
                    }
                }
                try coordinate(url) { _ = try readVersion($0, key: key) }
                continue
            }
            try coordinate(url, writing: true) { item in
                try validateAccess()
                // Never replace a version. Rename a complete, unique staging file
                // into place; a competing writer of the same hash is idempotent.
                let stage = item.deletingLastPathComponent().appendingPathComponent(".pending-" + UUID().uuidString)
                let exists = (try? files.attributesOfItem(atPath: item.path)) != nil
                if !exists {
                    try Data(payload.utf8).write(to: stage, options: .withoutOverwriting)
                    defer { try? files.removeItem(at: stage) }
                    do { try files.moveItem(at: stage, to: item); return }
                    catch let error as NSError where error.domain == NSCocoaErrorDomain && error.code == NSFileWriteFileExistsError {}
                }
                _ = try readVersion(item, key: key)
            }
        }
    }
}
