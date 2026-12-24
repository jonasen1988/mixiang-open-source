import Foundation
import ImageIO
import UniformTypeIdentifiers
import UserNotifications
import Vision
#if os(iOS)
import AVFoundation
import Flutter
import UIKit
#else
import Cocoa
import FlutterMacOS
#endif

final class VaultRemindersPlugin: NSObject, FlutterPlugin, UNUserNotificationCenterDelegate {
    private let center = UNUserNotificationCenter.current()
    private let prefix = "vault.expiry."
    private let ledgerKey = "vault.expiry.scheduled"
    private var reminderTask: Task<Void, Never>?
    private var qrResult: FlutterResult?
    #if os(macOS)
    private var clipboardChange: Int?
    #endif

    static func register(with registrar: FlutterPluginRegistrar) {
        #if os(iOS)
        let messenger = registrar.messenger()
        #else
        let messenger = registrar.messenger
        #endif
        let channel = FlutterMethodChannel(name: "vault/accounts", binaryMessenger: messenger)
        let plugin = VaultRemindersPlugin()
        registrar.addMethodCallDelegate(plugin, channel: channel)
        plugin.center.delegate = plugin
        #if os(macOS)
        NotificationCenter.default.addObserver(plugin, selector: #selector(willQuit(_:)),
                                               name: NSApplication.willTerminateNotification, object: nil)
        #endif
    }

    func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
        switch call.method {
        case "reconcile":
            guard let args = call.arguments as? [String: Any],
                  let entries = args["entries"] as? [[String: Any]] else {
                return result(FlutterError(code: "bad_arguments", message: "提醒参数无效", details: nil))
            }
            var dates: [String: Int64] = [:]
            var advanceIDs = Set<String>()
            for item in entries {
                guard let id = item["id"] as? String, !id.isEmpty, let time = item["time"] as? NSNumber else {
                    return result(FlutterError(code: "bad_arguments", message: "到期时间无效", details: nil))
                }
                dates[id] = time.int64Value
                if item["advance"] as? Bool == true { advanceIDs.insert(id) }
            }
            let requestPermission = args["requestPermission"] as? Bool ?? false
            let previousTask = reminderTask
            reminderTask = Task { @MainActor in
                await previousTask?.value
                do {
                    result(try await self.reconcile(dates, advanceIDs: advanceIDs,
                                                    requestPermission: requestPermission))
                } catch {
                    result(FlutterError(code: "reminder_error", message: "系统未能安排到期提醒。", details: nil))
                }
            }
        case "permission":
            Task { @MainActor in
                let settings = await center.notificationSettings()
                result(Self.statusName(settings.authorizationStatus))
            }
        case "copy":
            guard let value = call.arguments as? String else {
                return result(FlutterError(code: "bad_arguments", message: "复制内容无效", details: nil))
            }
            copyPrivately(value)
            result(nil)
        case "readQr":
            guard qrResult == nil else {
                return result(FlutterError(code: "busy", message: "请先完成当前图片选择。", details: nil))
            }
            qrResult = result
            pickImage(fromCamera: (call.arguments as? String) == "camera")
        default: result(FlutterMethodNotImplemented)
        }
    }

    private static func statusName(_ status: UNAuthorizationStatus) -> String {
        switch status {
        case .authorized: return "authorized"
        case .provisional: return "provisional"
        case .denied: return "denied"
        case .notDetermined: return "notDetermined"
        #if os(iOS)
        case .ephemeral: return "authorized"
        #endif
        @unknown default: return "unavailable"
        }
    }

    @MainActor
    private func reconcile(_ dates: [String: Int64], advanceIDs: Set<String>, requestPermission: Bool) async throws -> String {
        var status = await center.notificationSettings().authorizationStatus
        if status == .notDetermined, requestPermission, !dates.isEmpty {
            _ = try await center.requestAuthorization(options: [.alert, .sound])
            status = await center.notificationSettings().authorizationStatus
        }
        let old = (UserDefaults.standard.dictionary(forKey: ledgerKey) as? [String: NSNumber] ?? [:])
            .mapValues(\.int64Value)
        let now = Int64(Date().timeIntervalSince1970 * 1000)
        let pending = await center.pendingNotificationRequests()
        let pendingIDs = Set(pending.map(\.identifier).filter { $0.hasPrefix(prefix) })
        let future = dates.filter { $0.value > now }.sorted {
            $0.value == $1.value ? $0.key < $1.key : $0.value < $1.value
        }
        // Reserve space below the OS limit. Subsequent reconciliations refill the queue.
        let next = future.prefix(60)
        let wantedIDs = Set(next.map { prefix + $0.key })
        let justDue = Set(dates.filter { $0.value <= now && old[$0.key] == $0.value }.map { prefix + $0.key })
        center.removePendingNotificationRequests(withIdentifiers: Array(pendingIDs.subtracting(wantedIDs.union(justDue))))
        let delivered = await center.deliveredNotifications()
        let obsolete = delivered.map { $0.request.identifier }.filter {
            guard $0.hasPrefix(prefix) else { return false }
            let id = String($0.dropFirst(prefix.count))
            if id == "overdue" { return !dates.contains { $0.value <= now && !advanceIDs.contains($0.key) } }
            return dates[id] == nil || dates[id] != old[id]
        }
        center.removeDeliveredNotifications(withIdentifiers: obsolete)

        var ledger = old.filter { dates[$0.key] == $0.value && $0.value <= now }
        guard status == .authorized || status == .provisional else {
            center.removePendingNotificationRequests(withIdentifiers: Array(pendingIDs))
            UserDefaults.standard.set(ledger, forKey: ledgerKey)
            return Self.statusName(status)
        }
        defer { UserDefaults.standard.set(ledger, forKey: ledgerKey) }
        // Never send an "already expired" catch-up for a missed advance notice.
        let missed = dates.filter { $0.value <= now && ledger[$0.key] == nil && !advanceIDs.contains($0.key) }
        if !missed.isEmpty {
            try await center.add(UNNotificationRequest(identifier: prefix + "overdue", content: content(), trigger: nil))
            for (id, time) in missed { ledger[id] = time }
        }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        for (id, time) in next {
            let identifier = prefix + id
            if old[id] != time || !pendingIDs.contains(identifier) {
                let date = Date(timeIntervalSince1970: Double(time) / 1000)
                var components = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
                components.timeZone = calendar.timeZone
                let trigger = UNCalendarNotificationTrigger(dateMatching: components, repeats: false)
                try await center.add(UNNotificationRequest(identifier: identifier,
                    content: content(advance: advanceIDs.contains(id)), trigger: trigger))
            }
            ledger[id] = time
        }
        return Self.statusName(status)
    }

    private func content(advance: Bool = false) -> UNMutableNotificationContent {
        let content = UNMutableNotificationContent()
        content.title = "到期提醒"
        content.body = advance ? "有资产即将到期，解锁保险箱后查看。" : "有项目已到期，解锁保险箱后查看。"
        content.sound = .default
        return content
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler handler: @escaping (UNNotificationPresentationOptions) -> Void) {
        handler([.banner, .sound])
    }

    private func copyPrivately(_ value: String) {
        #if os(iOS)
        UIPasteboard.general.setItems([[UTType.utf8PlainText.identifier: value]],
            options: [.localOnly: true, .expirationDate: Date(timeIntervalSinceNow: 30)])
        #else
        let pasteboard = NSPasteboard.general
        pasteboard.prepareForNewContents(with: .currentHostOnly)
        let item = NSPasteboardItem()
        item.setString(value, forType: .string)
        item.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"))
        item.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.TransientType"))
        pasteboard.writeObjects([item])
        let change = pasteboard.changeCount
        clipboardChange = change
        DispatchQueue.main.asyncAfter(deadline: .now() + 30) {
            if self.clipboardChange == change { self.clearPrivateClipboard() }
        }
        #endif
    }

    #if os(macOS)
    @objc private func willQuit(_ notification: Notification) { clearPrivateClipboard() }

    private func clearPrivateClipboard() {
        if NSPasteboard.general.changeCount == clipboardChange { NSPasteboard.general.clearContents() }
        clipboardChange = nil
    }
    #endif

    private func finishQr(_ value: Any?) {
        let response = qrResult
        qrResult = nil
        response?(value)
    }

    private func failQr(_ message: String) {
        finishQr(FlutterError(code: "qr_error", message: message, details: nil))
    }

    private func readFile(_ url: URL) {
        DispatchQueue.global(qos: .userInitiated).async {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 2600,
            ]
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                  let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
                DispatchQueue.main.async { self.failQr("无法读取所选图片。") }
                return
            }
            self.decodeQr(image)
        }
    }

    // Called off the UI thread. Never upload images or return unrelated QR content.
    private func decodeQr(_ image: CGImage) {
        let request = VNDetectBarcodesRequest()
        request.symbologies = [.qr]
        do {
            try VNImageRequestHandler(cgImage: image).perform([request])
            let match = request.results?.compactMap(\.payloadStringValue).first {
                $0.lowercased().hasPrefix("otpauth://totp/")
            }
            DispatchQueue.main.async {
                if let match = match { self.finishQr(match) }
                else { self.failQr("未找到 TOTP 绑定二维码。请重新选择图片或输入设置密钥。") }
            }
        } catch {
            DispatchQueue.main.async { self.failQr("二维码识别失败。") }
        }
    }

    private func pickImage(fromCamera: Bool) {
        #if os(iOS)
        guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
                .first(where: { $0.activationState == .foregroundActive }),
              var controller = scene.windows.first(where: { $0.isKeyWindow })?.rootViewController else {
            return failQr("当前无法打开图片选择器。")
        }
        while let presented = controller.presentedViewController { controller = presented }
        if fromCamera {
            guard UIImagePickerController.isSourceTypeAvailable(.camera) else {
                return failQr("此设备没有可用的相机，请从图片导入。")
            }
            AVCaptureDevice.requestAccess(for: .video) { allowed in
                DispatchQueue.main.async {
                    guard allowed else { return self.failQr("相机权限未开启，请从图片导入或前往设置允许相机访问。") }
                    guard controller.viewIfLoaded?.window != nil else { return self.finishQr(nil) }
                    let picker = UIImagePickerController()
                    picker.isModalInPresentation = true
                    picker.sourceType = .camera
                    picker.cameraCaptureMode = .photo
                    picker.delegate = self
                    controller.present(picker, animated: true)
                }
            }
        } else {
            let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.image], asCopy: false)
            picker.isModalInPresentation = true
            picker.delegate = self
            controller.present(picker, animated: true)
        }
        #else
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.image]
        panel.prompt = "读取二维码"
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return self.finishQr(nil) }
            self.readFile(url)
        }
        #endif
    }
}

#if os(iOS)
extension VaultRemindersPlugin: UIDocumentPickerDelegate, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) { finishQr(nil) }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        guard let first = urls.first else { return finishQr(nil) }
        readFile(first)
    }

    func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
        picker.dismiss(animated: true) { self.finishQr(nil) }
    }

    func imagePickerController(_ picker: UIImagePickerController,
                               didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
        let image = (info[.originalImage] as? UIImage)?.cgImage
        picker.dismiss(animated: true) {
            guard let image = image else { return self.failQr("未能读取照片。") }
            DispatchQueue.global(qos: .userInitiated).async { self.decodeQr(image) }
        }
    }
}
#endif
