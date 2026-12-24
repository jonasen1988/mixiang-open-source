import Foundation

/// Only the widget's display metadata uses this protection level. Passwords,
/// AutoFill data and the vault are not stored here.
enum ExpirySummaryFile {
    // This file is shared by the main app and its widget extension.
    static var hostIdentifier: String? {
        (Bundle.main.object(forInfoDictionaryKey: "HostBundleIdentifier") as? String)
            ?? Bundle.main.bundleIdentifier
    }

    static func url() throws -> URL {
        guard let host = hostIdentifier,
              let base = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: "group." + host) else {
            throw CocoaError(.fileReadNoPermission)
        }
        return base.appendingPathComponent("expiry-summary-v1.json")
    }

    static func save(_ summary: Data, to url: URL) throws -> Bool {
        if (try? Data(contentsOf: url)) == summary {
            return try repair(at: url)
        }
        try summary.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        _ = try repair(at: url)
        return true
    }

    static func repair(at url: URL) throws -> Bool {
        let files = FileManager.default
        let attributes: [FileAttributeKey: Any]
        do {
            attributes = try files.attributesOfItem(atPath: url.path)
        } catch CocoaError.fileNoSuchFile, CocoaError.fileReadNoSuchFile {
            return false
        }
        guard attributes[.type] as? FileAttributeType == .typeRegular else {
            throw CocoaError(.fileReadUnknown)
        }
        var changed = false
        var file = url
        file.removeAllCachedResourceValues()
        if try file.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup != true {
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try file.setResourceValues(values)
            changed = true
        }
        // Old installs used complete protection. A digest match must still
        // upgrade the existing file, including when no deadline has changed.
        if let target = protectionUpgrade(from: attributes[.protectionKey]) {
            try files.setAttributes([.protectionKey: target], ofItemAtPath: url.path)
            changed = true
        }
        return changed
    }

    static func protectionUpgrade(from value: Any?) -> FileProtectionType? {
        let raw = (value as? FileProtectionType)?.rawValue ?? value as? String
        let target = FileProtectionType.completeUntilFirstUserAuthentication
        guard let raw, raw != target.rawValue else { return nil }
        return target
    }
}
