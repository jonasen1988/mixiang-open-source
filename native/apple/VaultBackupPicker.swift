import Foundation
import UniformTypeIdentifiers
#if os(iOS)
import UIKit
#else
import Cocoa
#endif

enum VaultBackupPicker {
    private static let maximumBytes = 32 * 1024 * 1024
    private static let backupType = Bundle.main.bundleIdentifier.map {
        UTType(exportedAs: $0 + ".backup", conformingTo: .data)
    } ?? .data
    @MainActor private static var presenting = false

    static func export(_ ciphertext: String) async throws -> Bool {
        guard !ciphertext.isEmpty, ciphertext.utf8.count <= maximumBytes else {
            throw VaultServiceError("backup_size", "备份文件为空或超过 32 MB。")
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let name = "秘箱-\(formatter.string(from: Date())).vbackup"
        #if os(iOS)
        let files = FileManager.default
        let staging = files.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try files.createDirectory(at: staging, withIntermediateDirectories: false,
                                  attributes: [.protectionKey: FileProtectionType.complete, .posixPermissions: 0o700])
        defer { try? files.removeItem(at: staging) }
        let source = staging.appendingPathComponent(name)
        try Data(ciphertext.utf8).write(to: source, options: [.atomic, .completeFileProtection])
        return try await presentIOS(exporting: source) != nil
        #else
        guard let destination = try await presentMac(filename: name) else { return false }
        try write(ciphertext, to: destination)
        return true
        #endif
    }

    static func pick() async throws -> String? {
        #if os(iOS)
        let selection = try await presentIOS(exporting: nil)
        #else
        let selection = try await presentMac(filename: nil)
        #endif
        guard let source = selection else { return nil }
        return try read(from: source)
    }

    static func pickFolder() async throws -> URL? {
        #if os(iOS)
        return try await presentIOS(exporting: nil, folder: true)
        #else
        return try await presentMac(filename: nil, folder: true)
        #endif
    }

    // Document providers can return security-scoped URLs. Coordinate the read
    // so that a provider can first materialize a remote item on this device.
    static func read(from url: URL) throws -> String {
        guard url.pathExtension.lowercased() == "vbackup" else {
            throw VaultServiceError("invalid_backup", "请选择 .vbackup 加密备份文件。")
        }
        let granted = url.startAccessingSecurityScopedResource()
        defer { if granted { url.stopAccessingSecurityScopedResource() } }
        var coordinationError: NSError?
        var received: Result<String, Error>?
        NSFileCoordinator().coordinate(readingItemAt: url, options: .withoutChanges, error: &coordinationError) { location in
            received = Result {
                let properties = try location.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
                guard properties.isRegularFile == true, (properties.fileSize ?? 0) <= maximumBytes else {
                    throw VaultServiceError("backup_size", "请选择不超过 32 MB 的备份文件。")
                }
                let handle = try FileHandle(forReadingFrom: location)
                defer { try? handle.close() }
                var data = Data()
                while let chunk = try handle.read(upToCount: 524_288), !chunk.isEmpty {
                    guard data.count <= maximumBytes - chunk.count else {
                        throw VaultServiceError("backup_size", "备份文件超过 32 MB。")
                    }
                    data.append(chunk)
                }
                guard !data.isEmpty, let text = String(data: data, encoding: .utf8) else {
                    throw VaultServiceError("invalid_backup", "无法识别备份文件。")
                }
                return text
            }
        }
        if let error = coordinationError { throw error }
        guard let received = received else { throw VaultServiceError("read_failed", "无法读取所选备份文件。") }
        return try received.get()
    }

    #if os(macOS)
    static func write(_ ciphertext: String, to url: URL) throws {
        let granted = url.startAccessingSecurityScopedResource()
        defer { if granted { url.stopAccessingSecurityScopedResource() } }
        var coordinationError: NSError?
        var writeError: Error?
        NSFileCoordinator().coordinate(writingItemAt: url, options: .forReplacing, error: &coordinationError) { location in
            do { try Data(ciphertext.utf8).write(to: location, options: .atomic) } catch { writeError = error }
        }
        if let error = coordinationError ?? writeError as NSError? { throw error }
    }

    @MainActor
    private static func presentMac(filename: String?, folder: Bool = false) async throws -> URL? {
        guard !presenting else { throw VaultServiceError("busy", "请先完成当前文件选择。") }
        presenting = true
        defer { presenting = false }
        let panel: NSSavePanel
        if let filename = filename {
            let save = NSSavePanel()
            save.nameFieldStringValue = filename
            save.canCreateDirectories = true
            save.prompt = "保存备份"
            panel = save
        } else {
            let open = NSOpenPanel()
            open.canChooseDirectories = folder
            open.canChooseFiles = !folder
            open.canCreateDirectories = folder
            open.allowsMultipleSelection = false
            open.prompt = folder ? "选择同步文件夹" : "选择备份"
            if folder { open.message = "请为秘箱选择一个文件夹。在设备间同步时，请在各设备选择同一个 iCloud 云盘文件夹。" }
            panel = open
        }
        panel.allowedContentTypes = folder ? [.folder] : [backupType]
        panel.allowsOtherFileTypes = false
        return await withCheckedContinuation { continuation in
            let completion: (NSApplication.ModalResponse) -> Void = { response in
                continuation.resume(returning: response == .OK ? panel.url : nil)
            }
            if let window = NSApp.keyWindow ?? NSApp.mainWindow {
                panel.beginSheetModal(for: window, completionHandler: completion)
            } else {
                panel.begin(completionHandler: completion)
            }
        }
    }
    #else
    @MainActor private static var activeDelegate: VaultFileSelectionDelegate?

    @MainActor
    private static func presentIOS(exporting source: URL?, folder: Bool = false) async throws -> URL? {
        guard !presenting else { throw VaultServiceError("busy", "请先完成当前文件选择。") }
        let window = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .filter { $0.activationState == .foregroundActive }
            .compactMap { $0.windows.first(where: \.isKeyWindow) }.first
        guard var host = window?.rootViewController else {
            throw VaultServiceError("no_window", "请在应用前台打开文件选择器。")
        }
        while let shown = host.presentedViewController { host = shown }
        guard !host.isBeingDismissed, !host.isBeingPresented else {
            throw VaultServiceError("busy", "请稍后再打开文件选择器。")
        }
        presenting = true
        defer { activeDelegate = nil; presenting = false }
        let picker: UIDocumentPickerViewController
        if let source = source {
            picker = UIDocumentPickerViewController(forExporting: [source], asCopy: true)
        } else {
            picker = UIDocumentPickerViewController(forOpeningContentTypes: folder ? [.folder] : [backupType], asCopy: false)
        }
        return await withCheckedContinuation { continuation in
            let delegate = VaultFileSelectionDelegate(continuation)
            activeDelegate = delegate
            picker.delegate = delegate
            picker.presentationController?.delegate = delegate
            host.present(picker, animated: true)
        }
    }
    #endif
}

#if os(iOS)
@MainActor
private final class VaultFileSelectionDelegate: NSObject, UIDocumentPickerDelegate, UIAdaptivePresentationControllerDelegate {
    private var pending: CheckedContinuation<URL?, Never>?

    init(_ continuation: CheckedContinuation<URL?, Never>) {
        pending = continuation
    }

    private func finish(_ url: URL?) {
        let continuation = pending
        pending = nil
        continuation?.resume(returning: url)
    }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        finish(urls.first)
    }

    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) { finish(nil) }
    func presentationControllerDidDismiss(_ presentationController: UIPresentationController) { finish(nil) }
}
#endif
