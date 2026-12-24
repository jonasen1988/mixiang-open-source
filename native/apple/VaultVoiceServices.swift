import AVFoundation
import Foundation
import Speech
#if os(iOS)
import Flutter
import UIKit
#else
import FlutterMacOS
import AppKit
#endif

final class VaultVoiceServices: NSObject, AVAudioRecorderDelegate, AVAudioPlayerDelegate {
    private static let byteLimit = 4 * 1024 * 1024
    private let channel: FlutterMethodChannel
    private let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("vault-voice-v1", isDirectory: true)
    private var owner: String?
    private var reply: FlutterResult?
    private var recorder: AVAudioRecorder?
    private var player: AVAudioPlayer?
    private var speechRecognizer: SFSpeechRecognizer?
    private var recognition: SFSpeechRecognitionTask?
    private var recognitionTimeout: DispatchWorkItem?
    private var audioFile: URL?
    private var limit = byteLimit
    #if os(iOS)
    private var ownsAudioSession = false
    #endif

    static func register(with messenger: FlutterBinaryMessenger) {
        let channel = FlutterMethodChannel(name: "vault/voice", binaryMessenger: messenger)
        let plugin = VaultVoiceServices(channel)
        channel.setMethodCallHandler { call, result in plugin.handle(call, result: result) }
    }

    private init(_ channel: FlutterMethodChannel) {
        self.channel = channel
        super.init()
        // Our sandboxed temporary folder is disposable, including after a crash.
        try? FileManager.default.removeItem(at: scratch)
        #if os(iOS)
        let backgroundEvents = [UIApplication.didEnterBackgroundNotification]
        #else
        let backgroundEvents = [NSApplication.didHideNotification, NSWindow.willMiniaturizeNotification]
        #endif
        for name in backgroundEvents {
            NotificationCenter.default.addObserver(self, selector: #selector(backgrounded),
                                                   name: name, object: nil)
        }
    }

    @objc private func backgrounded() {
        guard owner != nil else { return }
        if let recorder = recorder {
            recorder.stop()
            deliverRecording(recorder)
        } else {
            finish(fail("语音操作已取消。", code: "voice_cancelled"))
        }
    }

    private func fail(_ message: String, code: String = "voice_unavailable") -> FlutterError {
        FlutterError(code: code, message: message, details: nil)
    }

    private func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
        guard let args = call.arguments as? [String: Any], let token = args["token"] as? String else {
            result(fail("语音请求无效。")); return
        }
        if call.method == "cancel" || call.method == "stopRecording" {
            if owner == token {
                if call.method == "stopRecording", let recorder = recorder {
                    recorder.stop()
                    deliverRecording(recorder)
                } else {
                    finish(fail("语音操作已取消。", code: "voice_cancelled"))
                }
            }
            result(nil)
            return
        }
        guard ["record", "play", "transcribe"].contains(call.method) else {
            result(FlutterMethodNotImplemented); return
        }
        guard owner == nil else { result(fail("请先结束当前语音操作。")); return }
        owner = token
        reply = result
        if call.method == "record" {
            limit = min(Self.byteLimit, args["maxBytes"] as? Int ?? Self.byteLimit)
            guard limit >= 64 * 1024 else { finish(fail("这篇备忘录的录音空间已满。")); return }
            withRecordPermission { [weak self] granted in
                guard let self = self, self.owner == token else { return }
                guard granted else {
                    self.finish(self.fail("麦克风权限已关闭，请在系统设置中允许访问麦克风。"))
                    return
                }
                self.startRecording(token)
            }
            return
        }
        guard let bytes = args["bytes"] as? FlutterStandardTypedData,
              !bytes.data.isEmpty, bytes.data.count <= Self.byteLimit else {
            finish(fail("录音数据缺失或超过大小限制。")); return
        }
        if call.method == "play" {
            do {
                #if os(iOS)
                let session = AVAudioSession.sharedInstance()
                try session.setCategory(.playback, mode: .spokenAudio)
                try session.setActive(true)
                ownsAudioSession = true
                #endif
                let audio = try AVAudioPlayer(data: bytes.data)
                player = audio
                audio.delegate = self
                if !audio.play() { finish(fail("无法播放这段录音。")) }
            } catch { finish(fail("无法播放这段录音。")) }
        } else {
            transcribe(bytes.data, token: token)
        }
    }

    private func withRecordPermission(_ completion: @escaping (Bool) -> Void) {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            completion(true)
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .audio) { granted in
                DispatchQueue.main.async { completion(granted) }
            }
        case .denied, .restricted:
            completion(false)
        @unknown default:
            completion(false)
        }
    }

    private func privateFile() throws -> URL {
        let fm = FileManager.default
        var directory = scratch
        var attrs: [FileAttributeKey: Any] = [.posixPermissions: 0o700]
        #if os(iOS)
        attrs[.protectionKey] = FileProtectionType.complete
        #endif
        try fm.createDirectory(at: directory, withIntermediateDirectories: true, attributes: attrs)
        var flags = URLResourceValues()
        flags.isExcludedFromBackup = true
        try directory.setResourceValues(flags)
        let url = directory.appendingPathComponent(UUID().uuidString).appendingPathExtension("m4a")
        audioFile = url
        return url
    }

    private func protect(_ url: URL) throws {
        var attrs: [FileAttributeKey: Any] = [.posixPermissions: 0o600]
        #if os(iOS)
        attrs[.protectionKey] = FileProtectionType.complete
        #endif
        try FileManager.default.setAttributes(attrs, ofItemAtPath: url.path)
    }

    private func startRecording(_ token: String) {
        do {
            #if os(iOS)
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.record, mode: .default)
            try session.setActive(true)
            ownsAudioSession = true
            #endif
            let url = try privateFile()
            let audio = try AVAudioRecorder(url: url, settings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 22050,
                AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 32000,
                AVEncoderBitRateStrategyKey: AVAudioBitRateStrategy_Constant
            ])
            recorder = audio
            audio.delegate = self
            guard audio.prepareToRecord() else { finish(fail("麦克风暂时不可用。")); return }
            try protect(url)
            let seconds = min(600.0, Double(limit - 48 * 1024) / 4800.0)
            guard audio.record(forDuration: seconds) else {
                finish(fail("无法开始录音，请检查系统麦克风设置。")); return
            }
            channel.invokeMethod("recordingStarted", arguments: ["token": token])
        } catch { finish(fail("无法开始录音，请检查麦克风和磁盘空间。")) }
    }

    struct Recording {
        let bytes: Data
        let durationMs: Int
    }

    static func readRecording(at url: URL, limit: Int) throws -> Recording {
        let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard size > 0, size <= min(limit, byteLimit) else { throw CocoaError(.fileReadTooLarge) }
        let bytes = try Data(contentsOf: url)
        let seconds = try AVAudioPlayer(data: bytes).duration
        guard seconds.isFinite, seconds > 0 else { throw CocoaError(.fileReadCorruptFile) }
        return Recording(bytes: bytes, durationMs: min(600000, max(1, Int(seconds * 1000))))
    }

    private func deliverRecording(_ audio: AVAudioRecorder) {
        guard audio === recorder, let url = audioFile else { return }
        do {
            let clip = try Self.readRecording(at: url, limit: limit)
            finish(["bytes": FlutterStandardTypedData(bytes: clip.bytes), "durationMs": clip.durationMs])
        } catch {
            finish(fail("未能保存这段录音，请检查可用空间或录制较短的内容。"))
        }
    }

    private func transcribe(_ data: Data, token: String) {
        // Never fall back to server recognition if the local language model is absent.
        guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "zh-CN")),
              recognizer.supportsOnDeviceRecognition else {
            finish(fail("此设备暂不支持中文本机转写，请检查系统听写的语言与下载状态。")); return
        }
        speechRecognizer = recognizer
        SFSpeechRecognizer.requestAuthorization { [weak self] status in
            DispatchQueue.main.async {
                guard let self = self, self.owner == token else { return }
                guard status == .authorized else {
                    self.finish(self.fail("请在系统设置里允许语音识别，再试一次。")); return
                }
                do {
                    let url = try self.privateFile()
                    try data.write(to: url)
                    try self.protect(url)
                    let request = SFSpeechURLRecognitionRequest(url: url)
                    request.requiresOnDeviceRecognition = true
                    request.shouldReportPartialResults = false
                    self.recognition = recognizer.recognitionTask(with: request) { [weak self] answer, error in
                        DispatchQueue.main.async {
                            guard let self = self, self.owner == token else { return }
                            if let answer = answer, answer.isFinal {
                                let text = answer.bestTranscription.formattedString.trimmingCharacters(in: .whitespacesAndNewlines)
                                if text.isEmpty { self.finish(self.fail("没有识别到清晰的语音。")) }
                                else { self.finish(text) }
                            } else if error != nil {
                                self.finish(self.fail("本机转写未完成，请检查中文听写资源或尝试较短录音。"))
                            }
                        }
                    }
                    let timeout = DispatchWorkItem { [weak self] in
                        guard let self = self, self.owner == token else { return }
                        self.finish(self.fail("本机转写超时，可以重试。"))
                    }
                    self.recognitionTimeout = timeout
                    let length = (try? AVAudioPlayer(data: data).duration) ?? 60
                    let seconds = min(930, max(90, length * 1.5 + 30))
                    DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: timeout)
                } catch { self.finish(self.fail("无法读取录音以进行本机转写。")) }
            }
        }
    }

    private func finish(_ result: Any?) {
        let callback = reply
        reply = nil
        owner = nil
        recognitionTimeout?.cancel()
        recognitionTimeout = nil
        recognition?.cancel()
        recognition = nil
        speechRecognizer = nil
        recorder?.delegate = nil
        recorder?.stop()
        recorder = nil
        player?.delegate = nil
        player?.stop()
        player = nil
        if let url = audioFile { try? FileManager.default.removeItem(at: url) }
        audioFile = nil
        #if os(iOS)
        if ownsAudioSession {
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
            ownsAudioSession = false
        }
        #endif
        callback?(result)
    }

    func audioRecorderDidFinishRecording(_ recorder: AVAudioRecorder, successfully flag: Bool) {
        guard recorder === self.recorder else { return }
        if flag { deliverRecording(recorder) } else { finish(fail("录音被系统中断。")) }
    }
    func audioRecorderEncodeErrorDidOccur(_ recorder: AVAudioRecorder, error: Error?) {
        if recorder === self.recorder { finish(fail("录音编码失败。")) }
    }
    func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        guard player === self.player else { return }
        if flag { finish(nil) } else { finish(fail("播放被系统中断。")) }
    }
    func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: Error?) {
        if player === self.player { finish(fail("录音格式无法播放。")) }
    }
}
