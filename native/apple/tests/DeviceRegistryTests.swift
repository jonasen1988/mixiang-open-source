import Foundation
import XCTest
@testable import Runner

final class DeviceRegistryTests: XCTestCase {
    private let scope = String(repeating: "a", count: 64)
    private let first = Data(repeating: 5, count: 60).base64EncodedString()
    private let next = Data(repeating: 9, count: 60).base64EncodedString()
    private let suite = "device-registry-tests." + UUID().uuidString
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    private var defaults: UserDefaults!
    private var directory: URL { root.appendingPathComponent(DeviceRegistry.directoryName, isDirectory: true) }
    private var policy: URL { directory.appendingPathComponent(scope + ".policy") }

    override func setUpWithError() throws {
        defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    }

    override func tearDownWithError() throws {
        defaults.removePersistentDomain(forName: suite)
        try FileManager.default.removeItem(at: root)
    }

    @discardableResult
    private func access(_ new: String? = nil, previous: String = "", account: String = "local",
                        other: String? = nil) throws -> [String: String] {
        try DeviceRegistry.access(in: root, scope: other ?? scope, identity: account, defaults: defaults,
                                  change: new.map { (previous, $0) }, validateAccess: {})
    }

    private func rejects(_ code: String, _ work: @autoclosure () throws -> [String: String]) {
        XCTAssertThrowsError(try work()) { XCTAssertEqual(($0 as? VaultServiceError)?.code, code) }
    }

    func testReadIsNonCreatingAndDeviceIdentifierIsStableAcrossVaults() throws {
        let read = try access()
        let id = try XCTUnwrap(read["id"])
        XCTAssertNotNil(UUID(uuidString: id))
        XCTAssertEqual(try access(other: String(repeating: "b", count: 64))["id"], id)
        XCTAssertTrue(try XCTUnwrap(read["label"]).hasSuffix(id.prefix(4)))
        XCTAssertEqual(read["value"], "")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path), [])
    }

    func testStaleWritesAndChangesOfCloudAccountAreRejected() throws {
        try access()
        rejects("account_changed", try access(first, account: "unexpected"))
        try access(first)
        XCTAssertEqual(try access()["value"], first)
        rejects("device_registry_conflict", try access(next))
        rejects("account_changed", try access(account: "other"))
        rejects("account_changed", try access(next, previous: first, account: "other"))
        XCTAssertEqual(try String(contentsOf: policy, encoding: .utf8), first)
        try access(next, previous: first)
        rejects("device_registry_conflict", try access(first, previous: first))
        XCTAssertEqual(try access()["value"], next)
    }

    func testObservedRegistryCannotDisappearOrResetEvenAfterLocalReload() throws {
        try access(first)
        defaults.removePersistentDomain(forName: suite)
        XCTAssertEqual(try access()["value"], first)
        try FileManager.default.removeItem(at: policy)
        defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        rejects("device_registry_missing", try access())
        rejects("device_registry_missing", try access(next))
        try FileManager.default.removeItem(at: directory)
        rejects("device_registry_missing", try access())
        XCTAssertEqual(try access(other: String(repeating: "b", count: 64))["value"], "")
    }

    func testWritersWithIdenticalBaselineCannotBothReplaceIt() throws {
        try access(first)
        let lock = NSLock()
        var successful: [String] = []
        DispatchQueue.concurrentPerform(iterations: 4) { index in
            let value = Data(repeating: UInt8(index + 10), count: 60).base64EncodedString()
            do {
                try self.access(value, previous: self.first)
                lock.lock()
                successful.append(value)
                lock.unlock()
            } catch {
                XCTAssertEqual((error as? VaultServiceError)?.code, "device_registry_conflict")
            }
        }
        XCTAssertEqual(successful.count, 1)
        XCTAssertEqual(try access()["value"], successful.first)
    }

    func testValidationAndPlaceholdersDoNotOverwriteThePolicy() throws {
        rejects("device_registry_invalid", try access(first, other: scope.uppercased()))
        rejects("device_registry_invalid", try access(first, other: "../unsafe"))
        rejects("device_registry_invalid", try access("cleartext"))
        rejects("device_registry_invalid", try access(""))
        rejects("device_registry_invalid", try access(Data(repeating: 1, count: 27).base64EncodedString()))
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        let placeholder = directory.appendingPathComponent("." + policy.lastPathComponent + ".icloud")
        try Data().write(to: placeholder)
        rejects("folder_downloading", try access())
        rejects("folder_downloading", try access(first))
        try FileManager.default.removeItem(at: placeholder)
        try Data("invalid".utf8).write(to: policy)
        rejects("device_registry_invalid", try access())
        rejects("device_registry_invalid", try access(first))
        XCTAssertEqual(try String(contentsOf: policy, encoding: .utf8), "invalid")
    }

    func testLinksAndLostIdentityNeverWrite() throws {
        try access(first)
        var checks = 0
        rejects("account_changed", try DeviceRegistry.access(in: root, scope: scope, identity: "local",
                defaults: defaults, change: (first, next), validateAccess: {
            checks += 1
            if checks > 1 { throw VaultServiceError("account_changed", "simulated") }
        }))
        XCTAssertEqual(try access()["value"], first)
        let external = root.appendingPathComponent("external")
        try FileManager.default.moveItem(at: policy, to: external)
        try FileManager.default.createSymbolicLink(at: policy, withDestinationURL: external)
        rejects("folder_type", try access(next, previous: first))
        XCTAssertEqual(try String(contentsOf: external, encoding: .utf8), first)
    }
}
