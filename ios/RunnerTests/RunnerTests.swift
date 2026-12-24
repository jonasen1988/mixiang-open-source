import Flutter
import LocalAuthentication
import Security
import UserNotifications
import XCTest
@testable import Runner

final class RunnerTests: XCTestCase {
    #if !MIXIANG_WITHOUT_FAMILY_CONTROLS
    func testAppPrivacyNeedsFirstSetupAndCannotReplaceAnExistingPassword() throws {
        var fresh = AppPrivacyMenuSettings()
        fresh.rememberedVault = "first"
        XCTAssertFalse(fresh.remembers("first"))
        XCTAssertFalse(try fresh.accepts("/privacy"))
        XCTAssertNil(try fresh.updatingPassword("Example-A", current: "unused"))
        let configured = try XCTUnwrap(fresh.updatingPassword("Example-A", current: nil))
        XCTAssertNil(configured.rememberedVault)
        XCTAssertTrue(try configured.accepts("Example-A"))
        XCTAssertNil(try configured.updatingPassword("Example-B", current: nil))
        XCTAssertNil(try configured.updatingPassword("Example-B", current: "incorrect"))
        let rotated = try XCTUnwrap(configured.updatingPassword("Example-B", current: "Example-A"))
        XCTAssertTrue(try rotated.accepts("Example-B"))
        XCTAssertFalse(try rotated.accepts("Example-A"))
    }

    func testAppPrivacyMenuPasswordAndRememberedVaultSurviveReload() throws {
        var settings = AppPrivacyMenuSettings()
        XCTAssertFalse(settings.remembers(nil))
        XCTAssertFalse(settings.remembers("first"))
        let text = "Demo-372!"
        settings.password = try AppPrivacyMenuSettings.Password(text)
        settings.rememberedVault = "first"
        let data = try PropertyListEncoder().encode(settings)
        XCTAssertNil(data.range(of: Data(text.utf8)))
        let stored = try PropertyListDecoder().decode(AppPrivacyMenuSettings.self, from: data)
        XCTAssertTrue(stored.remembers("first"))
        XCTAssertFalse(stored.remembers("second"))
        XCTAssertEqual(stored.password?.length, text.utf16.count)
        XCTAssertTrue(try stored.accepts(text))
        XCTAssertFalse(try stored.accepts(text.lowercased()))
        XCTAssertFalse(try stored.accepts(String(text.dropLast())))
        let rotated = try AppPrivacyMenuSettings.Password(text)
        XCTAssertNotEqual(stored.password?.salt, rotated.salt)
        XCTAssertNotEqual(stored.password?.verifier, rotated.verifier)
    }
    #endif

    func testBiometricRecoveryUsesTheReportedSystemError() {
        for (error, expected) in [(LAError.Code.biometryLockout, "biometric_lockout"),
                                  (.biometryNotEnrolled, "biometric_not_enrolled"),
                                  (.authenticationFailed, "biometric_failed"),
                                  (.userCancel, "cancelled"), (.systemCancel, "biometric_interrupted"),
                                  (.notInteractive, "biometric_interrupted")] {
            XCTAssertEqual(VaultBiometricFailure.describe(LAError(error)).code, expected)
        }
        let missing = NSError(domain: NSOSStatusErrorDomain, code: Int(errSecItemNotFound))
        XCTAssertEqual(VaultBiometricFailure.describe(missing).code, "biometric_key_missing")
    }

    func testBackgroundPrivacyRequiresActiveSceneAndFlutterSafeFrameInEitherOrder() {
        var state = ScenePrivacyState()
        state.confirmSafeFrame()
        state.deactivate()
        XCTAssertTrue(state.covered)
        state.background()
        state.activate()
        XCTAssertTrue(state.covered, "A confirmation predating this cycle cannot expose the old surface")
        state.confirmSafeFrame()
        XCTAssertFalse(state.covered)

        state.deactivate()
        state.background()
        state.confirmSafeFrame()
        XCTAssertTrue(state.covered, "The switcher keeps an opaque cover while inactive")
        state.activate()
        XCTAssertFalse(state.covered)
    }

    func testTransientSystemSheetReleasesWithoutFlutterAcknowledgement() {
        var state = ScenePrivacyState()
        state.deactivate()
        XCTAssertTrue(state.covered)
        state.activate()
        XCTAssertFalse(state.covered)
        state.deactivate()
        state.confirmSafeFrame()
        state.background()
        state.activate()
        XCTAssertFalse(state.covered)
        state.background()
        state.activate()
        XCTAssertTrue(state.covered)
    }

    private func widgetSummaryURL() throws -> URL {
        let files = FileManager.default
        let directory = files.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try files.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: directory) }
        return directory.appendingPathComponent("expiry-summary-v1.json")
    }

    private func protection(of url: URL) throws -> String? {
        let value = try FileManager.default.attributesOfItem(atPath: url.path)[.protectionKey]
        return (value as? FileProtectionType)?.rawValue ?? value as? String
    }

    func testWidgetSummaryUpgradeForBothFoundationAttributeRepresentations() {
        let expected = FileProtectionType.completeUntilFirstUserAuthentication
        XCTAssertEqual(ExpirySummaryFile.protectionUpgrade(from: FileProtectionType.complete), expected)
        XCTAssertEqual(ExpirySummaryFile.protectionUpgrade(from: FileProtectionType.complete.rawValue), expected)
        XCTAssertNil(ExpirySummaryFile.protectionUpgrade(from: expected))
        XCTAssertNil(ExpirySummaryFile.protectionUpgrade(from: expected.rawValue))
    }

    func testWidgetSummarySaveRepairAndDeduplication() throws {
        let url = try widgetSummaryURL()
        let empty = Data(#"{"version":1,"items":[]}"#.utf8)
        let updated = Data(#"{"version":1,"items":[{"kind":"asset","title":"Test","day":"2030-01-02"}]}"#.utf8)
        XCTAssertFalse(try ExpirySummaryFile.repair(at: url))
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        XCTAssertTrue(try ExpirySummaryFile.save(empty, to: url))
        XCTAssertFalse(try ExpirySummaryFile.save(empty, to: url))
        XCTAssertTrue(try ExpirySummaryFile.save(updated, to: url))
        XCTAssertEqual(try Data(contentsOf: url), updated)
        XCTAssertEqual(try url.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup, true)

        var legacy = URL(fileURLWithPath: url.path)
        var values = URLResourceValues()
        values.isExcludedFromBackup = false
        try legacy.setResourceValues(values)
        XCTAssertTrue(try ExpirySummaryFile.repair(at: legacy))
        XCTAssertFalse(try ExpirySummaryFile.repair(at: legacy))
        let refreshed = URL(fileURLWithPath: url.path)
        XCTAssertEqual(try refreshed.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup, true)
        XCTAssertEqual(try Data(contentsOf: refreshed), updated)
    }

    func testWidgetSummaryMigratesOnlyTheLegacyFileEvenWhenContentMatches() throws {
        let url = try widgetSummaryURL()
        let sibling = url.deletingLastPathComponent().appendingPathComponent("credentials.bin")
        let data = Data(#"{"version":1,"items":[]}"#.utf8)
        let other = Data("unrelated test data".utf8)
        try other.write(to: sibling, options: .completeFileProtection)
        let original = try protection(of: sibling)
        #if targetEnvironment(simulator)
        guard original == FileProtectionType.complete.rawValue else {
            throw XCTSkip("Simulator does not report the complete protection class")
        }
        #endif
        XCTAssertEqual(original, FileProtectionType.complete.rawValue)
        for save in [false, true] {
            var legacy = URL(fileURLWithPath: url.path)
            try data.write(to: legacy, options: [.atomic, .completeFileProtection])
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try legacy.setResourceValues(values)
            XCTAssertEqual(try protection(of: legacy), FileProtectionType.complete.rawValue)
            let changed = try save ? ExpirySummaryFile.save(data, to: legacy) : ExpirySummaryFile.repair(at: legacy)
            XCTAssertTrue(changed)
            XCTAssertEqual(try protection(of: legacy), FileProtectionType.completeUntilFirstUserAuthentication.rawValue)
            XCTAssertEqual(try Data(contentsOf: legacy), data)
            XCTAssertFalse(try ExpirySummaryFile.save(data, to: legacy))
            XCTAssertEqual(try protection(of: sibling), original)
            XCTAssertEqual(try Data(contentsOf: sibling), other)
        }
    }

    @MainActor
    func testExpirySchedulingAndDeliveryInAnIsolatedSimulator() async throws {
        #if targetEnvironment(simulator)
        guard Bundle.main.bundleIdentifier?.hasPrefix("org.example.mixiang.notification-tests.") == true else {
            throw XCTSkip("Use a dedicated simulator host bundle ID under org.example.mixiang.notification-tests.")
        }
        let center = UNUserNotificationCenter.current()
        let previousStatus = await center.notificationSettings().authorizationStatus
        if previousStatus == .notDetermined {
            do { _ = try await center.requestAuthorization(options: [.provisional]) }
            catch { throw XCTSkip("This simulator does not support silent provisional authorization: \(error.localizedDescription)") }
        }
        guard await center.notificationSettings().authorizationStatus == .provisional else {
            throw XCTSkip("The isolated simulator has no silent provisional authorization.")
        }

        let id = UUID().uuidString
        let identifier = "vault.expiry." + id
        let advanceIdentifier = identifier + ".advance"
        let plugin = VaultRemindersPlugin()
        let previousDelegate = center.delegate
        let observer = NotificationReceipt(identifier: identifier)
        center.delegate = observer
        defer {
            center.removePendingNotificationRequests(withIdentifiers: [identifier, advanceIdentifier])
            center.removeDeliveredNotifications(withIdentifiers: [identifier, advanceIdentifier])
            center.delegate = previousDelegate
        }

        func reconcile(_ date: Date?, advance: Date? = nil) async throws {
            var entries: [[String: Any]] = date.map {
                [["id": id, "time": NSNumber(value: Int64($0.timeIntervalSince1970) * 1000)]]
            } ?? []
            if let advance = advance {
                entries.append(["id": id + ".advance", "advance": true,
                                "time": NSNumber(value: Int64(advance.timeIntervalSince1970) * 1000)])
            }
            let call = FlutterMethodCall(methodName: "reconcile", arguments: [
                "entries": entries, "requestPermission": false
            ])
            let status: String? = await withCheckedContinuation { continuation in
                plugin.handle(call) { continuation.resume(returning: $0 as? String) }
            }
            XCTAssertEqual(status, "provisional")
        }

        func pending(at date: Date?, advance: Bool = false) async throws -> UNNotificationRequest? {
            let expectedID = advance ? advanceIdentifier : identifier
            for _ in 0..<40 {
                let requests = await center.pendingNotificationRequests().filter { $0.identifier == expectedID }
                if let date = date, requests.count == 1,
                   let next = (requests[0].trigger as? UNCalendarNotificationTrigger)?.nextTriggerDate(),
                   abs(next.timeIntervalSince(date)) < 1 { return requests[0] }
                if date == nil, requests.isEmpty { return nil }
                try await Task.sleep(nanoseconds: 100_000_000)
            }
            XCTFail("The system queue did not reflect the requested deadline or cancellation.")
            return nil
        }

        // The first two alarms are ten years away and never fire.
        let future = Date(timeIntervalSince1970: floor(Date().timeIntervalSince1970) + 10 * 365 * 86_400)
        let early = future.addingTimeInterval(-7 * 86_400)
        try await reconcile(future, advance: early)
        let first = try await pending(at: future)
        assertPrivateContent(try XCTUnwrap(first).content)
        let earlyContent = try await pending(at: early, advance: true)
        let earlyRequest = try XCTUnwrap(earlyContent)
        XCTAssertEqual(earlyRequest.content.body, "有资产即将到期，解锁保险箱后查看。")
        XCTAssertTrue(earlyRequest.content.userInfo.isEmpty && earlyRequest.content.subtitle.isEmpty)
        let changed = future.addingTimeInterval(86_400)
        try await reconcile(changed)
        let replacement = try await pending(at: changed)
        assertPrivateContent(try XCTUnwrap(replacement).content)
        _ = try await pending(at: nil, advance: true)
        try await reconcile(nil)
        _ = try await pending(at: nil)

        // Exercise actual system delivery once. Suppress foreground presentation
        // and clear any quiet Notification Center entry before ending the test.
        let soon = Date(timeIntervalSince1970: floor(Date().timeIntervalSince1970) + 4)
        try await reconcile(soon)
        var received: UNNotificationRequest?
        for _ in 0..<100 {
            if let result = observer.received() { received = result; break }
            if let result = await center.deliveredNotifications().first(where: { $0.request.identifier == identifier }) {
                received = result.request
                break
            }
            try await Task.sleep(nanoseconds: 200_000_000)
        }
        assertPrivateContent(try XCTUnwrap(received, "iOS did not deliver the scheduled notification.").content)
        try await reconcile(nil)
        _ = try await pending(at: nil)
        #else
        throw XCTSkip("This test only uses an isolated simulator.")
        #endif
    }

    private func assertPrivateContent(_ content: UNNotificationContent, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(content.title, "到期提醒", file: file, line: line)
        XCTAssertEqual(content.body, "有项目已到期，解锁保险箱后查看。", file: file, line: line)
        XCTAssertTrue(content.subtitle.isEmpty && content.userInfo.isEmpty && content.attachments.isEmpty, file: file, line: line)
    }
}

#if targetEnvironment(simulator)
private final class NotificationReceipt: NSObject, UNUserNotificationCenterDelegate {
    private let identifier: String
    private let lock = NSLock()
    private var request: UNNotificationRequest?

    init(identifier: String) { self.identifier = identifier }

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler completion: @escaping (UNNotificationPresentationOptions) -> Void) {
        if notification.request.identifier == identifier {
            lock.lock()
            request = notification.request
            lock.unlock()
        }
        completion([])
    }

    func received() -> UNNotificationRequest? {
        lock.lock()
        defer { lock.unlock() }
        return request
    }
}
#endif
