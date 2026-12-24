import CryptoKit
import Foundation
import XCTest
@testable import Runner

final class RunnerTests: XCTestCase {
    func testWindowPrivacyRemainsCoveredUntilRestoredAndSafeInEitherOrder() {
        var state = VaultWindowVisibility()
        XCTAssertEqual(state.update { $0.minimized = true }, "background")
        XCTAssertTrue(state.isBackground)
        XCTAssertTrue(state.coverRequired)
        XCTAssertNil(state.update { $0.active = false })
        XCTAssertNil(state.update { $0.minimized = false })
        XCTAssertEqual(state.update { $0.active = true }, "foreground")
        XCTAssertTrue(state.coverRequired)
        state.ready = true
        XCTAssertFalse(state.coverRequired)

        XCTAssertEqual(state.update { $0.hidden = true }, "background")
        state.ready = true
        XCTAssertTrue(state.coverRequired)
        XCTAssertEqual(state.update { $0.hidden = false }, "foreground")
        XCTAssertFalse(state.coverRequired)
    }

    func testWindowPrivacyCoversTransientBiometryAndDetectsARealDeparture() {
        var state = VaultWindowVisibility()
        XCTAssertNil(state.update { $0.authenticationPause = true; $0.active = false })
        XCTAssertFalse(state.isBackground)
        XCTAssertTrue(state.coverRequired)
        XCTAssertNil(state.update { $0.authenticationPause = false; $0.active = true })
        XCTAssertFalse(state.coverRequired)

        XCTAssertNil(state.update { $0.authenticationPause = true; $0.active = false })
        XCTAssertEqual(state.update { $0.authenticationPause = false }, "background")
        XCTAssertTrue(state.coverRequired)
        XCTAssertEqual(state.update { $0.active = true }, "foreground")
        XCTAssertTrue(state.coverRequired)

        let systemAgent = "com.apple.LocalAuthentication.UIAgent"
        let systemURL = URL(fileURLWithPath: "/System/Library/Frameworks/LocalAuthentication.framework/Support/coreautha.bundle")
        XCTAssertTrue(VaultWindowVisibility.isSystemAuthentication(systemAgent, systemURL))
        XCTAssertFalse(VaultWindowVisibility.isSystemAuthentication("com.apple.finder", systemURL))
        XCTAssertFalse(VaultWindowVisibility.isSystemAuthentication(systemAgent, URL(fileURLWithPath: "/Applications/Fake.app")))
        XCTAssertFalse(VaultWindowVisibility.isSystemAuthentication(nil, nil))
    }

    func testNewCloudVersionPublishesFromLocalStagingAndVerifiesConcurrentWrites() async throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try files.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: root) }
        let payload = Data("synthetic sealed node".utf8)
        let key = SHA256.hash(data: payload).map { String(format: "%02x", $0) }.joined()
        let versions = [key: String(decoding: payload, as: UTF8.self)]
        let target = root.appendingPathComponent(VaultSyncFolder.directoryName).appendingPathComponent(key + ".vnode")
        var staged: URL?
        func racedPublisher(_ local: URL, _ destination: URL) throws {
            staged = local
            XCTAssertFalse(local.path.hasPrefix(root.path + "/"))
            XCTAssertEqual(destination.standardizedFileURL, target.standardizedFileURL)
            XCTAssertEqual(try Data(contentsOf: local), payload)
            try payload.write(to: destination, options: .withoutOverwriting)
            throw CocoaError(.fileWriteFileExists)
        }
        try await VaultSyncFolder.write(versions, in: root, publishNewFile: racedPublisher)
        XCTAssertFalse(files.fileExists(atPath: try XCTUnwrap(staged).deletingLastPathComponent().path))
        try await VaultSyncFolder.write(versions, in: root, publishNewFile: { _, _ in XCTFail("Republished an existing node") })
        try Data("invalid".utf8).write(to: target)
        do {
            try await VaultSyncFolder.write(versions, in: root, publishNewFile: { _, _ in XCTFail("Replaced an existing node") })
            XCTFail("Accepted a corrupt existing version")
        } catch let error as VaultServiceError { XCTAssertEqual(error.code, "folder_integrity") }
        XCTAssertEqual(try Data(contentsOf: target), Data("invalid".utf8))
        try files.removeItem(at: target)
        do {
            try await VaultSyncFolder.write(versions, in: root, publishNewFile: { local, _ in
                staged = local
                throw CocoaError(.fileWriteOutOfSpace)
            })
            XCTFail("Lost the provider error for a failed publication")
        } catch let error as CocoaError { XCTAssertEqual(error.code, .fileWriteOutOfSpace) }
        XCTAssertFalse(files.fileExists(atPath: try XCTUnwrap(staged).deletingLastPathComponent().path))
        XCTAssertFalse(files.fileExists(atPath: target.path))
    }

    func testRecoveryCountsAndStartsAllKnownVersionsBeforeReadingContents() async throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let folder = root.appendingPathComponent(VaultSyncFolder.directoryName, isDirectory: true)
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: root) }
        let local = String(repeating: "a", count: 64)
        let placeholder = String(repeating: "b", count: 64)
        let remote = String(repeating: "c", count: 64)
        try Data("metadata only".utf8).write(to: folder.appendingPathComponent(local + ".vnode"))
        try Data().write(to: folder.appendingPathComponent("." + placeholder + ".vnode.icloud"))
        try Data().write(to: folder.appendingPathComponent("unrelated.vnode"))
        let active = VaultSyncFolder.IndexedVersion(downloading: true,
                                                    status: URLUbiquitousItemDownloadingStatus.notDownloaded.rawValue)
        var requested = Set<URL>()
        let first = try VaultSyncFolder.downloadInventory(
            in: folder, indexed: [placeholder: active, remote: active, "../invalid": active], discovering: true
        ) { requested.insert($0) }
        XCTAssertEqual(first.status["total"] as? Int, 3)
        XCTAssertEqual(first.status["ready"] as? Int, 1)
        XCTAssertEqual(first.status["downloading"] as? Int, 2)
        XCTAssertEqual(first.status["discovering"] as? Bool, true)
        XCTAssertEqual(requested, Set([placeholder, remote].map { folder.appendingPathComponent($0 + ".vnode") }))

        for key in [placeholder, remote] { try Data().write(to: folder.appendingPathComponent(key + ".vnode")) }
        let second = try VaultSyncFolder.downloadInventory(in: folder) { _ in XCTFail("Local versions were requested again") }
        XCTAssertEqual(second.status["ready"] as? Int, 3)
        XCTAssertEqual(second.status["total"] as? Int, 3)
        XCTAssertEqual(second.status["discovering"] as? Bool, false)
        do {
            _ = try await VaultSyncFolder.read(in: root)
            XCTFail("An available file must still pass content authentication")
        } catch let error as VaultServiceError {
            XCTAssertEqual(error.code, "folder_integrity")
        }
    }

    func testFolderSyncUsesImmutableVersionsAcrossBothFolderSelections() async throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try files.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: root) }
        let other = root.appendingPathComponent("other.txt")
        try Data("unrelated".utf8).write(to: other)
        let payload = #"{"format":1,"payload":"encrypted-fixture"}"#
        let key = SHA256.hash(data: Data(payload.utf8)).map { String(format: "%02x", $0) }.joined()
        let versions = [key: payload]
        try await VaultSyncFolder.write(versions, in: root)
        let dataFolder = root.appendingPathComponent(VaultSyncFolder.directoryName)
        try await VaultSyncFolder.write(versions, in: dataFolder)
        let read = try await VaultSyncFolder.read(in: root)
        XCTAssertEqual(read, versions)
        XCTAssertEqual(try files.contentsOfDirectory(atPath: dataFolder.path), [key + ".vnode"])
        XCTAssertEqual(try String(contentsOf: other, encoding: .utf8), "unrelated")

        let entry = dataFolder.appendingPathComponent(key + ".vnode")
        try Data("different".utf8).write(to: entry)
        do {
            try await VaultSyncFolder.write(versions, in: root)
            XCTFail("A version with changed contents must not be overwritten.")
        } catch let error as VaultServiceError {
            XCTAssertEqual(error.code, "folder_integrity")
        }
        XCTAssertEqual(try String(contentsOf: entry, encoding: .utf8), "different")
    }
}
