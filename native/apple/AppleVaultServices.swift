import CloudKit
import CoreImage
import CoreImage.CIFilterBuiltins
import CryptoKit
import Foundation
import LocalAuthentication
#if os(iOS)
@preconcurrency import AVFoundation
import Flutter
import UIKit
#elseif os(macOS)
import FlutterMacOS
#endif

enum AppleVaultServices {
    static func register(with messenger: FlutterBinaryMessenger, biometricActivity: ((Bool) -> Void)? = nil) {
        PersonalAIKey.captureLaunch()
        VaultVoiceServices.register(with: messenger)
        let channel = FlutterMethodChannel(name: "vault/apple", binaryMessenger: messenger)
        channel.setMethodCallHandler { call, result in
            let method = call.method
            let args = call.arguments as? [String: Any] ?? [:]
            let authenticating = method == "biometricRead" || method == "biometricSave"
            if authenticating { biometricActivity?(true) }
            Task.detached(priority: .userInitiated) {
                let outcome: Any?
                do {
                    outcome = try await perform(method: method, args: args)
                } catch {
                    outcome = flutterError(error, method: method)
                }
                await MainActor.run {
                    if authenticating { biometricActivity?(false) }
                    result(outcome)
                }
            }
        }
    }

    private static func perform(method: String, args: [String: Any]) async throws -> Any? {
        func string(_ key: String) throws -> String {
            guard let value = args[key] as? String else {
                throw VaultServiceError("invalid_arguments", "缺少必要参数。")
            }
            return value
        }
        let account = args["account"] as? String
        switch method {
        case "deviceQrImage":
            return try DeviceQR.image(string("text"))
        #if os(iOS)
        case "deviceQrScan":
            return try await DeviceQR.scan()
        #endif
        case "deviceList":
            return try await DeviceRegistry.read(scope: string("scope"))
        case "deviceWrite":
            try await DeviceRegistry.write(scope: string("scope"), previous: string("previous"), value: string("value"))
            return nil
        case "dataDirectory":
            let path = try AppleVaultStore.localDirectory()
            // Older personal installations could stage credentials before the first unlock.
            let pending = URL(fileURLWithPath: path, isDirectory: true).appendingPathComponent(".pending-service-setup")
            try? FileManager.default.removeItem(at: pending)
            return path
        case "readAiPersonalKey":
            return try PersonalAIKey.read()
        case "finishAiPersonalKey":
            try PersonalAIKey.finish()
            return nil
        case "navigationDirectory":
            return try AppleVaultStore.navigationDirectory()
        case "derivePasswordKey":
            guard let rounds = args["iterations"] as? Int else {
                throw VaultServiceError("invalid_arguments", "密码派生参数无效。")
            }
            return try AppleVaultStore.derivePasswordKey(string("password"), salt: string("salt"), iterations: rounds)
        case "cloudCapabilities":
            return VaultCloudEntitlements.capabilities
        case "folderStatus":
            return try await VaultSyncFolder.status()
        case "cloudAccount":
            return try await AppleVaultStore.account()
        case "cloudHeader":
            return try await AppleVaultStore.header(account: account)
        case "cloudList":
            return try await AppleVaultStore.list(account: account)
        case "cloudPut":
            return try await AppleVaultStore.put(account: account, id: string("id"), payload: string("payload"),
                                                 version: args["version"] as? String)
        case "qiniuBackupWrite", "qiniuBackupList", "qiniuBackupRead", "qiniuBackupPrune":
            guard let config = args["config"] as? [String: String] else {
                throw VaultServiceError("qiniu_config", "请先配置七牛备份。")
            }
            let transport = try VaultQiniuTransport(config: config)
            let replacing = args["replacing"] as? [String: String] ?? [:]
            if method == "qiniuBackupWrite" {
                try await transport.writeBackup(string("payload"), replacing: replacing)
                return nil
            }
            if method == "qiniuBackupList" { return try await transport.listBackups(vaultId: args["vaultId"] as? String) }
            if method == "qiniuBackupPrune" {
                try await transport.pruneBackups(id: string("id"), verifiedPayload: string("payload"), replacing: replacing)
                return nil
            }
            return try await transport.readBackup(string("id"))
        case "backupList":
            return try await AppleVaultStore.listBackups(identity: args["identity"] as? String)
        case "backupWrite":
            return try await AppleVaultStore.writeBackup(string("payload"), identity: args["identity"] as? String)
        case "backupRead":
            return try await AppleVaultStore.readBackup(string("id"), identity: args["identity"] as? String)
        case "backupExport":
            return try await VaultBackupPicker.export(string("payload"))
        case "backupPick":
            return try await VaultBackupPicker.pick()
        case "folderSelect":
            return try await VaultSyncFolder.select()
        case "documentFolderRead":
            return try await VaultSyncFolder.appContainerRead(expectedIdentity: args["identity"] as? String)
        case "documentDownloadStatus":
            return try await VaultSyncFolder.appContainerDownloadStatus()
        case "documentChanges":
            return try await VaultSyncFolder.appContainerChanges(previous: args["previous"] as? String,
                                                                 expectedIdentity: args["identity"] as? String)
        case "documentFolderStatus":
            return try await VaultSyncFolder.appContainerStatus()
        case "documentFolderWrite":
            guard let entries = args["entries"] as? [String: String] else {
                throw VaultServiceError("invalid_arguments", "同步数据格式不正确。")
            }
            try await VaultSyncFolder.appContainerWrite(entries, expectedIdentity: args["identity"] as? String)
            return nil
        case "folderRead":
            return try await VaultSyncFolder.read()
        case "folderWrite":
            guard let entries = args["entries"] as? [String: String] else {
                throw VaultServiceError("invalid_arguments", "同步数据格式不正确。")
            }
            try await VaultSyncFolder.write(entries)
            return nil
        case "biometricAvailable":
            return try AppleVaultStore.biometricAvailable()
        case "biometricSave":
            try await AppleVaultStore.saveBiometricSecret(string("secret"))
            return nil
        case "biometricRead":
            return try await AppleVaultStore.readBiometricSecret()
        case "biometricClear":
            try AppleVaultStore.clearBiometricSecret()
            return nil
        case "passwordlessSave":
            try AppleVaultStore.savePasswordlessKey(string("key"))
            return nil
        case "passwordlessRead":
            return try AppleVaultStore.readPasswordlessKey()
        case "passwordlessClear":
            try AppleVaultStore.clearPasswordlessKey()
            return nil
        default:
            return FlutterMethodNotImplemented
        }
    }

    private static func flutterError(_ error: Error, method: String) -> FlutterError {
        if let local = error as? VaultServiceError {
            return FlutterError(code: local.code, message: local.message, details: local.details)
        }
        if let cloud = error as? CKError {
            let code: String
            let message: String
            switch cloud.code {
            case .notAuthenticated, .accountTemporarilyUnavailable:
                code = "icloud_unavailable"
                message = "iCloud 账户暂不可用，请检查设备的登录状态。"
            case .networkUnavailable, .networkFailure, .serviceUnavailable, .requestRateLimited, .zoneBusy:
                code = "icloud_busy"
                message = "iCloud 暂时无法连接，请在网络恢复后重试。"
            case .serverRejectedRequest:
                code = "icloud_server_rejected"
                let action = ["cloudAccount": "识别账户", "cloudHeader": "读取解锁信息", "cloudList": "读取记录区", "cloudPut": "保存记录"][method] ?? "访问数据库"
                let http = (cloud as NSError).userInfo["CKHTTPStatus"] as? NSNumber
                let status = http.map { "，HTTP \($0.intValue)" } ?? ""
                message = "CloudKit 在\(action)时拒绝了请求（15\(status)）。本机数据已保留。"
            case .quotaExceeded:
                code = "icloud_full"
                message = "iCloud 空间已满，请释放空间后重试。"
            case .badContainer, .missingEntitlement, .permissionFailure, .badDatabase:
                code = "icloud_unconfigured"
                message = "当前版本没有访问此 iCloud 容器的权限，请检查应用签名及 iCloud 配置。"
            default:
                code = "icloud_error"
                message = "iCloud 操作失败（\(cloud.errorCode)），请稍后重试。"
            }
            return FlutterError(code: code, message: message, details: nil)
        }
        if method == "biometricAvailable" || method == "biometricRead" || method == "biometricSave" {
            let failure = VaultBiometricFailure.describe(error)
            return FlutterError(code: failure.code, message: failure.message, details: nil)
        }
        return FlutterError(code: "storage_error", message: "无法读写存储，请检查可用空间和访问权限。", details: nil)
    }
}

// A personal installation may deliver one DeepSeek key in the launch environment.
// Keep it in memory until the first vault unlock, or in a device-bound envelope
// if the process quits before then. Ordinary installations have no launch value.
private enum PersonalAIKey {
    private static let lock = NSLock()
    private static var inMemory: Data?
    private static let salt = Data("keyfolio.ai.personal-key.v1".utf8)
    private struct Envelope: Codable {
        let receiver: Data
        let sender: Data
        let ciphertext: Data
    }

    private static func fileURL() throws -> URL {
        URL(fileURLWithPath: try AppleVaultStore.localDirectory(), isDirectory: true)
            .appendingPathComponent(".pending-ai-provider-key")
    }

    static func captureLaunch() {
        let name = "MIXIANG_AI_SETUP_V1"
        guard let input = getenv(name) else { return }
        let length = strnlen(input, 513)
        let bytes = Data(bytes: input, count: length)
        // Remove the credential from the process environment before opening any
        // services or starting child processes. Diagnostic messages omit its value.
        unsetenv(name)
        guard length > 0, length <= 512, bytes.allSatisfy({ (33...126).contains($0) }) else { return }
        lock.lock()
        defer { lock.unlock() }
        inMemory = bytes
        guard SecureEnclave.isAvailable else { return }
        do {
            let receiver = try SecureEnclave.P256.KeyAgreement.PrivateKey()
            let sender = P256.KeyAgreement.PrivateKey()
            let shared = try sender.sharedSecretFromKeyAgreement(with: receiver.publicKey)
            guard let ciphertext = try AES.GCM.seal(bytes, using: key(shared)).combined else { return }
            let envelope = Envelope(receiver: receiver.dataRepresentation,
                                    sender: sender.publicKey.x963Representation,
                                    ciphertext: ciphertext)
            var destination = try fileURL()
            let data = try PropertyListEncoder().encode(envelope)
            try data.write(to: destination, options: [.atomic, .completeFileProtection])
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: destination.path)
            var attributes = URLResourceValues()
            attributes.isExcludedFromBackup = true
            try destination.setResourceValues(attributes)
            inMemory = nil
        } catch {
            // If secure staging is unavailable, this launch can still finish setup.
        }
    }

    private static func key(_ secret: SharedSecret) -> SymmetricKey {
        secret.hkdfDerivedSymmetricKey(using: SHA256.self, salt: salt, sharedInfo: Data(), outputByteCount: 32)
    }

    static func read() throws -> String? {
        lock.lock()
        defer { lock.unlock() }
        if let bytes = inMemory { return String(decoding: bytes, as: UTF8.self) }
        let target = try fileURL()
        guard FileManager.default.fileExists(atPath: target.path) else { return nil }
        let envelope = try PropertyListDecoder().decode(Envelope.self, from: Data(contentsOf: target))
        let receiver = try SecureEnclave.P256.KeyAgreement.PrivateKey(dataRepresentation: envelope.receiver)
        let sender = try P256.KeyAgreement.PublicKey(x963Representation: envelope.sender)
        let shared = try receiver.sharedSecretFromKeyAgreement(with: sender)
        let plaintext = try AES.GCM.open(AES.GCM.SealedBox(combined: envelope.ciphertext), using: key(shared))
        return String(decoding: plaintext, as: UTF8.self)
    }

    static func finish() throws {
        lock.lock()
        defer { lock.unlock() }
        let target = try fileURL()
        if FileManager.default.fileExists(atPath: target.path) {
            try FileManager.default.removeItem(at: target)
        }
        inMemory = nil
    }
}

private enum DeviceQR {
    static func label(_ chinese: String, _ english: String) -> String {
        Locale.preferredLanguages.first?.hasPrefix("zh") == true ? chinese : english
    }

    static func image(_ text: String) throws -> FlutterStandardTypedData {
        let invalid = VaultServiceError("device_qr_image",
            label("无法生成设备二维码。", "Could not generate the device QR code."))
        guard !text.isEmpty, text.utf8.count <= 2331 else { throw invalid }
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let code = filter.outputImage else { throw invalid }
        // Keep edges on whole pixels, including a four-module white quiet zone.
        let scale: CGFloat = 8
        let pixels = code.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let bounds = pixels.extent.insetBy(dx: -4 * scale, dy: -4 * scale)
        let image = pixels.composited(over: CIImage(color: .white).cropped(to: bounds))
        let context = CIContext(options: [.cacheIntermediates: false])
        guard let data = context.pngRepresentation(of: image, format: .RGBA8,
                                                   colorSpace: CGColorSpaceCreateDeviceRGB()) else {
            throw invalid
        }
        return FlutterStandardTypedData(bytes: data)
    }

    #if os(iOS)
    @MainActor private static var scanning = false

    @MainActor static func scan() async throws -> String? {
        guard !scanning,
              let window = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
                .filter({ $0.activationState == .foregroundActive })
                .flatMap({ $0.windows }).first(where: \.isKeyWindow),
              let scene = window.windowScene, let host = window.rootViewController,
              host.viewIfLoaded?.window != nil, host.presentedViewController == nil,
              !host.isBeingDismissed, !host.isBeingPresented else {
            throw VaultServiceError("busy", label("请回到秘箱后重新扫码。", "Return to the vault and scan again."))
        }
        scanning = true
        defer { scanning = false }
        return try await withCheckedThrowingContinuation { continuation in
            let scanner = DeviceQRScanner()
            scanner.modalPresentationStyle = .overFullScreen
            scanner.isModalInPresentation = true
            scanner.reply = continuation
            scanner.watch(scene)
            host.present(scanner, animated: false)
        }
    }
    #endif
}

#if os(iOS)
/// QR metadata only. There is no photo, video, microphone or library output.
private final class DeviceQRScanner: UIViewController, AVCaptureMetadataOutputObjectsDelegate {
    var reply: CheckedContinuation<String?, Error>?
    private let session = AVCaptureSession()
    private let worker = DispatchQueue(label: "vault.device.qr.capture")
    private let metadata = AVCaptureMetadataOutput()
    private lazy var preview = AVCaptureVideoPreviewLayer(session: session)
    private static var cameraError: VaultServiceError {
        VaultServiceError("camera_unavailable", DeviceQR.label("相机不可用，请稍后重试。",
                                                               "Camera unavailable. Try again later."))
    }

    func watch(_ scene: UIWindowScene) {
        let center = NotificationCenter.default
        for event in [UIScene.didEnterBackgroundNotification, UIScene.didDisconnectNotification] {
            center.addObserver(self, selector: #selector(cancel), name: event, object: scene)
        }
        center.addObserver(self, selector: #selector(cancel),
                           name: UIApplication.didEnterBackgroundNotification, object: nil)
        center.addObserver(self, selector: #selector(captureFailed),
                           name: AVCaptureSession.runtimeErrorNotification, object: session)
        center.addObserver(self, selector: #selector(captureFailed),
                           name: AVCaptureSession.wasInterruptedNotification, object: session)
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        preview.videoGravity = .resizeAspectFill
        view.layer.addSublayer(preview)
        let title = UILabel()
        title.text = DeviceQR.label("对准另一台设备上的二维码", "Scan the QR code on your other device")
        title.textColor = .white
        title.font = .preferredFont(forTextStyle: .headline)
        title.textAlignment = .center
        title.numberOfLines = 0
        title.translatesAutoresizingMaskIntoConstraints = false
        let cancel = UIButton(type: .system)
        cancel.setTitle(DeviceQR.label("取消", "Cancel"), for: .normal)
        cancel.tintColor = .white
        cancel.titleLabel?.font = .preferredFont(forTextStyle: .headline)
        cancel.addTarget(self, action: #selector(self.cancel), for: .touchUpInside)
        cancel.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(title)
        view.addSubview(cancel)
        let guide = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            title.topAnchor.constraint(equalTo: guide.topAnchor, constant: 12),
            title.leadingAnchor.constraint(equalTo: guide.leadingAnchor, constant: 16),
            title.trailingAnchor.constraint(equalTo: guide.trailingAnchor, constant: -16),
            cancel.centerXAnchor.constraint(equalTo: guide.centerXAnchor),
            cancel.bottomAnchor.constraint(equalTo: guide.bottomAnchor, constant: -4),
            cancel.widthAnchor.constraint(greaterThanOrEqualToConstant: 100),
            cancel.heightAnchor.constraint(greaterThanOrEqualToConstant: 48),
        ])
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        preview.frame = view.bounds.inset(by: UIEdgeInsets(top: view.safeAreaInsets.top + 72,
                                                           left: 0, bottom: view.safeAreaInsets.bottom + 58,
                                                           right: 0))
        if let orientation = view.window?.windowScene?.interfaceOrientation,
           let video = AVCaptureVideoOrientation(rawValue: orientation.rawValue),
           let connection = preview.connection, connection.isVideoOrientationSupported {
            connection.videoOrientation = video
        }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        Task { [weak self] in
            let status = AVCaptureDevice.authorizationStatus(for: .video)
            let allowed = status == .notDetermined
                ? await AVCaptureDevice.requestAccess(for: .video)
                : status == .authorized
            guard let self, self.reply != nil else { return }
            guard allowed else {
                self.finish(.failure(VaultServiceError("camera_permission",
                    DeviceQR.label("请在系统设置中允许秘箱使用相机。", "Allow camera access in Settings."))))
                return
            }
            self.startCamera()
        }
    }

    private func startCamera() {
        metadata.setMetadataObjectsDelegate(self, queue: .main)
        worker.async { [weak self, session, metadata] in
            guard let camera = AVCaptureDevice.default(for: .video),
                  let input = try? AVCaptureDeviceInput(device: camera),
                  session.canAddInput(input) else {
                self?.captureFailed()
                return
            }
            session.addInput(input)
            guard session.canAddOutput(metadata) else {
                self?.captureFailed()
                return
            }
            session.addOutput(metadata)
            guard metadata.availableMetadataObjectTypes.contains(.qr) else {
                self?.captureFailed()
                return
            }
            metadata.metadataObjectTypes = [.qr]
            session.startRunning()
        }
    }

    nonisolated func metadataOutput(_ output: AVCaptureMetadataOutput,
                                    didOutput objects: [AVMetadataObject],
                                    from connection: AVCaptureConnection) {
        guard let code = objects.first as? AVMetadataMachineReadableCodeObject,
              let text = code.stringValue, !text.isEmpty else { return }
        DispatchQueue.main.async { [weak self] in self?.finish(.success(text)) }
    }

    @objc nonisolated private func captureFailed() {
        DispatchQueue.main.async { [weak self] in self?.finish(.failure(Self.cameraError)) }
    }

    @objc private func cancel() { finish(.success(nil)) }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        cancel()
    }

    private func finish(_ result: Result<String?, Error>) {
        guard let pending = reply else { return }
        reply = nil
        NotificationCenter.default.removeObserver(self)
        metadata.setMetadataObjectsDelegate(nil, queue: nil)
        worker.async { [session] in
            if session.isRunning { session.stopRunning() }
            for output in session.outputs { session.removeOutput(output) }
            for input in session.inputs { session.removeInput(input) }
        }
        if presentingViewController != nil && !isBeingDismissed {
            dismiss(animated: false) { pending.resume(with: result) }
        } else {
            pending.resume(with: result)
        }
    }
}
#endif
