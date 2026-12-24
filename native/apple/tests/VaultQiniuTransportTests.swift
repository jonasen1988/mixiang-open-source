import CryptoKit
import Foundation
import XCTest
@testable import Runner

final class VaultQiniuTransportTests: XCTestCase {
    private let id = "1704067200000-00000000-0000-4000-8000-000000000001"
    private let prefix = "keyfolio/backups/v1/"
    private let payload = Data("opaque fixture".utf8)
    private let tag = "Fl3R1SotQeuslgk8Y_FTGNwMF_Qf"

    private func transport(host: String = "", httpHost: String? = nil,
                           fetch: @escaping VaultQiniuTransport.Fetch) throws -> VaultQiniuTransport {
        try VaultQiniuTransport(accessKey: "fixtureAccess", secretKey: "fixtureSecret", bucket: "fixture-bucket",
                                downloadDomain: host, allowsHTTP: { $0 == httpHost },
                                clock: { Date(timeIntervalSince1970: 1_704_067_200) }, fetch: fetch)
    }

    private let vaultA = "00000000-0000-4000-8000-00000000000a"
    private let vaultB = "00000000-0000-4000-8000-00000000000b"
    private func envelope(_ vault: String, _ fill: UInt8 = 97) throws -> String {
        let header: [String: Any] = ["format": 1, "id": vault, "auth": "fixture", "pass": "fixture", "recovery": "fixture", "salt": "fixture"]
        let raw = String(decoding: try JSONSerialization.data(withJSONObject: header, options: [.sortedKeys]), as: UTF8.self)
        let body = Data(repeating: fill, count: 32).base64EncodedString()
        return String(decoding: try JSONSerialization.data(withJSONObject: ["format": 1, "header": raw, "body": body], options: [.sortedKeys]), as: UTF8.self)
    }

    private func item(_ key: String) -> [String: Any] {
        ["key": key, "hash": tag, "fsize": payload.count, "putTime": Int64(17_040_672_000_000_000), "endUser": "keyfolio-v1:" + vaultA]
    }

    func testScopedInsertOnlyUploadAndEtagAcknowledgement() async throws {
        var keys = Set<String>()
        var live = [String: [String: Any]]()
        let snapshot = try envelope(vaultA)
        let bytes = Data(snapshot.utf8)
        let hash = VaultQiniuTransport.etag(bytes)
        let service = try transport { request, _ in
            if request.url?.host == "rsf-z0.qiniuapi.com" {
                return try JSONSerialization.data(withJSONObject: ["items": Array(live.values)])
            }
            if request.url?.host == "s3.cn-east-1.qiniucs.com" { return bytes }
            if request.url?.host == "rs-z0.qiniuapi.com" {
                let encoded = request.url!.lastPathComponent.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
                let target = try XCTUnwrap(String(data: try XCTUnwrap(Data(base64Encoded: encoded)), encoding: .utf8))
                let key = String(target.dropFirst("fixture-bucket:".count))
                XCTAssertNotNil(live.removeValue(forKey: key))
                return Data()
            }
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(request.url?.absoluteString, "https://up-z0.qiniup.com/")
            let body = try XCTUnwrap(String(data: try XCTUnwrap(request.httpBody), encoding: .utf8))
            let tokenLine = try XCTUnwrap(body.components(separatedBy: "\r\n").first { $0.hasPrefix("fixtureAccess:") })
            let token = tokenLine.components(separatedBy: ":")
            XCTAssertEqual(token.count, 3)
            XCTAssertFalse(body.contains("fixtureSecret"))
            let mac = HMAC<Insecure.SHA1>.authenticationCode(for: Data(token[2].utf8), using: SymmetricKey(data: Data("fixtureSecret".utf8)))
            XCTAssertEqual(Data(mac).base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_"), token[1])
            let b64 = token[2].replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
            let policy = try XCTUnwrap(JSONSerialization.jsonObject(with: try XCTUnwrap(Data(base64Encoded: b64))) as? [String: Any])
            let key = try XCTUnwrap(body.components(separatedBy: "\r\n").first { $0.hasPrefix(self.prefix) })
            XCTAssertEqual(policy["scope"] as? String, "fixture-bucket:" + key)
            XCTAssertEqual(policy["insertOnly"] as? Int, 1)
            XCTAssertEqual(policy["deadline"] as? Int, 1_704_070_800)
            XCTAssertEqual(policy["fsizeLimit"] as? Int, bytes.count)
            XCTAssertEqual(policy["endUser"] as? String, "keyfolio-v1:" + self.vaultA)
            XCTAssertTrue(body.contains("\r\n\r\n" + snapshot + "\r\n"))
            XCTAssertTrue(keys.insert(key).inserted)
            live[key] = ["key":key, "hash":hash, "fsize":bytes.count, "endUser":"keyfolio-v1:" + self.vaultA, "putTime":Int64(17_040_672_000_000_000) + Int64(keys.count)]
            return try JSONSerialization.data(withJSONObject: ["key": key, "hash": hash])
        }
        try await service.writeBackup(snapshot, replacing: [:])
        let previous = try XCTUnwrap(live.keys.first)
        let previousID = String(previous.dropFirst(prefix.count).dropLast(8))
        let digest = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        do { try await service.writeBackup(snapshot, replacing: [:]); XCTFail("ignored unseen version") }
        catch let error as VaultServiceError { XCTAssertEqual(error.code, "qiniu_conflict") }
        XCTAssertEqual(keys.count, 1)
        try await service.writeBackup(snapshot, replacing: [previousID: digest])
        XCTAssertEqual(keys.count, 2)
        XCTAssertEqual(live.count, 1)
        let corruptReply = try transport { request, _ in
            if request.url?.host == "rsf-z0.qiniuapi.com" { return Data(#"{"items":[]}"#.utf8) }
            return Data(#"{"key":"wrong","hash":"wrong"}"#.utf8)
        }
        do { try await corruptReply.writeBackup(snapshot, replacing: [:]); XCTFail("accepted wrong acknowledgement") }
        catch let error as VaultServiceError { XCTAssertEqual(error.code, "qiniu_integrity") }
        let data = Data(repeating: 97, count: 4 * 1024 * 1024 + 1)
        XCTAssertEqual(VaultQiniuTransport.etag(data), "lieGn00gWdbfwEIHaUpzu4drHeun")
    }

    func testMultipleSignedListPagesExcludeForeignKeysAndRepeatedMarkers() async throws {
        var pages = 0
        let key = prefix + id + ".vbackup"
        let newer = "1704067201000-00000000-0000-4000-8000-000000000002"
        let service = try transport { request, _ in
            pages += 1
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertEqual(request.url?.host, "rsf-z0.qiniuapi.com")
            XCTAssertEqual(request.value(forHTTPHeaderField: "X-Qiniu-Date"), "20240101T000000Z")
            let independent = pages == 1 ? "smGkq6lJ02XvGI024K80fxkiuK0=" : "nBLCWbpxxnO5UxJBpiEqc9i0ikM="
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Qiniu fixtureAccess:" + independent)
            let items = pages == 1 ? [self.item(key), self.item("outside/thing"), self.item(self.prefix + "../x.vbackup")] :
                [self.item(key), self.item(self.prefix + newer + ".vbackup")]
            return try JSONSerialization.data(withJSONObject: ["items": items, "marker": pages == 1 ? "a+/=" : ""])
        }
        let rows = try await service.listBackups()
        XCTAssertEqual(pages, 2)
        XCTAssertEqual(rows.compactMap { $0["id"] }, [newer, id])
        XCTAssertEqual(rows.last?["createdAt"], "2024-01-01T00:00:00.000Z")
        let repeatMarker = try transport { _, _ in Data(#"{"marker":"same","items":[]}"#.utf8) }
        do { _ = try await repeatMarker.listBackups(); XCTFail("accepted repeated marker") }
        catch let error as VaultServiceError { XCTAssertEqual(error.code, "qiniu_list") }
    }

    func testPruneUsesServerOrderAndPreservesOtherVaultAndForeignObjects() async throws {
        let snapshot = try envelope(vaultA, 2)
        let other = try envelope(vaultB, 3)
        let older = try envelope(vaultA, 1)
        let witness = prefix + id + ".vbackup"
        func key(_ ms: Int, _ suffix: String) -> String {
            prefix + "\(ms)-00000000-0000-4000-8000-00000000000" + suffix + ".vbackup"
        }
        let old = key(1_704_067_290_000, "2") // client time appears later
        let foreign = key(1_704_067_200_001, "3")
        let concurrent = key(1_704_067_100_001, "4") // server accepted after witness
        let malformed = prefix + "wrong-name.vbackup"
        let legacyOwnerMissing = key(1_704_067_200_001, "5")
        let bodies = [old:older, witness:snapshot, foreign:other, concurrent:older, malformed:older, legacyOwnerMissing:"not a vault backup"]
        let times = [old:12, witness:13, foreign:1, concurrent:15, malformed:9, legacyOwnerMissing:2]
        var deleted = [String]()
        var concurrentVisible = true
        var failReadback = true
        var refuseDelete = true
        let service = try transport { request, _ in
            switch request.url!.host {
            case "rsf-z0.qiniuapi.com":
                let rows = bodies.map { k,v -> [String: Any] in
                    let data = Data(v.utf8)
                    var row: [String: Any] = ["key":k, "fsize":data.count, "hash":VaultQiniuTransport.etag(data), "putTime":times[k]!]
                    // Even a misleading metadata tag must not authorize deletion of another vault.
                    if k == foreign && concurrentVisible && !deleted.contains(old) { row["endUser"] = "keyfolio-v1:" + self.vaultA }
                    return row
                }.filter { !deleted.contains($0["key"] as! String) && (concurrentVisible || $0["key"] as! String != concurrent) }
                return try JSONSerialization.data(withJSONObject:["items":rows])
            case "s3.cn-east-1.qiniucs.com":
                let key = String(request.url!.path.dropFirst("/fixture-bucket/".count))
                if failReadback && key == witness { return Data(older.utf8) }
                return Data(try XCTUnwrap(bodies[key]).utf8)
            case "rs-z0.qiniuapi.com":
                let encoded = request.url!.lastPathComponent.replacingOccurrences(of:"-",with:"+").replacingOccurrences(of:"_",with:"/")
                let entry = String(decoding: try XCTUnwrap(Data(base64Encoded:encoded)), as: UTF8.self)
                XCTAssertTrue(entry.hasPrefix("fixture-bucket:"))
                let key = String(entry.dropFirst("fixture-bucket:".count))
                XCTAssertEqual(key, old)
                XCTAssertEqual(request.httpMethod, "POST")
                XCTAssertTrue(request.value(forHTTPHeaderField:"Authorization")?.hasPrefix("Qiniu fixtureAccess:") == true)
                if refuseDelete { throw VaultServiceError("qiniu_auth", "synthetic failure") }
                deleted.append(key)
                return Data()
            default: throw URLError(.badURL)
            }
        }
        let oldID = String(old.dropFirst(prefix.count).dropLast(8))
        let digest = SHA256.hash(data: Data(older.utf8)).map { String(format: "%02x", $0) }.joined()
        let approved = [oldID: digest]
        do { try await service.pruneBackups(id:id, verifiedPayload:snapshot, replacing: approved); XCTFail("invalid witness permitted") }
        catch let e as VaultServiceError { XCTAssertEqual(e.code, "qiniu_integrity") }
        XCTAssertEqual(deleted, [])
        failReadback = false
        do { try await service.pruneBackups(id:id, verifiedPayload:snapshot, replacing: approved); XCTFail("ignored concurrent version") }
        catch let e as VaultServiceError { XCTAssertEqual(e.code, "qiniu_conflict") }
        XCTAssertEqual(deleted, [])
        concurrentVisible = false
        do { try await service.pruneBackups(id:id, verifiedPayload:snapshot, replacing: [oldID: "wrong"]); XCTFail("ignored changed content") }
        catch let e as VaultServiceError { XCTAssertEqual(e.code, "qiniu_conflict") }
        XCTAssertEqual(deleted, [])
        do { try await service.pruneBackups(id:id, verifiedPayload:snapshot, replacing: approved); XCTFail("delete failure was hidden") }
        catch let e as VaultServiceError { XCTAssertEqual(e.code, "qiniu_auth") }
        XCTAssertEqual(deleted, [])
        refuseDelete = false
        try await service.pruneBackups(id:id, verifiedPayload:snapshot, replacing: approved)
        try await service.pruneBackups(id:id, verifiedPayload:snapshot, replacing: approved)
        XCTAssertEqual(deleted, [old])
        let otherVault = try await service.listBackups(vaultId:vaultB)
        XCTAssertEqual(otherVault.count, 1)
        XCTAssertNil(otherVault.first?["needsPrune"])
        XCTAssertEqual(otherVault.first?["id"], String(foreign.dropFirst(prefix.count).dropLast(8)))
        concurrentVisible = true
        let unbound = try await service.listBackups()
        XCTAssertEqual(unbound.count, 3)
        let mine = try await service.listBackups(vaultId:vaultA)
        XCTAssertEqual(mine.count, 2)
        XCTAssertEqual(mine.first?["id"], String(concurrent.dropFirst(prefix.count).dropLast(8)))
    }

    func testPrivateReadAndS3AliasMatchIndependentSignatureVectors() async throws {
        let key = prefix + id + ".vbackup"
        for host in ["download.example.test", "fixture-alias.s3.cn-east-1.qiniucs.com"] {
            let service = try transport(host: host) { request, limit in
                guard request.url?.host != "rsf-z0.qiniuapi.com" else {
                    return try JSONSerialization.data(withJSONObject: ["items": [self.item(key)]])
                }
                XCTAssertEqual(limit, self.payload.count)
                if host == "download.example.test" {
                    XCTAssertEqual(request.url?.host, host)
                    let query = URLComponents(url: try XCTUnwrap(request.url), resolvingAgainstBaseURL: false)?.queryItems
                    XCTAssertEqual(query?.first { $0.name == "e" }?.value, "1704067800")
                    XCTAssertEqual(query?.first { $0.name == "token" }?.value, "fixtureAccess:_S561iSrnud7NAL0UpBX6kss0Dg=")
                    XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
                } else {
                    XCTAssertEqual(request.url?.host, "s3.cn-east-1.qiniucs.com")
                    XCTAssertEqual(request.url?.path, "/fixture-alias/" + key)
                    let auth = try XCTUnwrap(request.value(forHTTPHeaderField: "Authorization"))
                    XCTAssertTrue(auth.hasSuffix("Signature=d6713c5358f0306447961b749d07dfa283495ffe5f11e7a0b91bfeef72acc231"))
                }
                return self.payload
            }
            let result = try await service.readBackup(id)
            XCTAssertEqual(result, "opaque fixture")
        }
    }

    func testOnlyExplicitCustomHTTPOriginGetsTwoMinuteSingleObjectToken() async throws {
        let key = prefix + id + ".vbackup"
        var visits = [String]()
        let http = try transport(host: "http://backup.example.test", httpHost: "backup.example.test") { request, _ in
            let url = try XCTUnwrap(request.url)
            visits.append(try XCTUnwrap(url.host))
            if url.host == "rsf-z0.qiniuapi.com" {
                XCTAssertEqual(url.scheme, "https")
                return try JSONSerialization.data(withJSONObject: ["items": [self.item(key)]])
            }
            if url.host == "backup.example.test" {
                XCTAssertEqual(url.scheme, "http")
                XCTAssertEqual(url.path, "/" + key)
                let params = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
                XCTAssertEqual(params.map(\.name), ["e", "token"])
                XCTAssertEqual(params[0].value, "1704067320")
                XCTAssertEqual(params[1].value, "fixtureAccess:7p_mHd1eT6-Pufz9scnS7Px75Zg=")
                XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
                XCTAssertFalse(url.absoluteString.contains("fixtureSecret"))
                // Same length as the real object. Only the independently authenticated hash detects this.
                return Data("broken fixture".utf8)
            }
            XCTAssertEqual(url.scheme, "https")
            return self.payload
        }
        let value = try await http.readBackup(id)
        XCTAssertEqual(value, "opaque fixture")
        XCTAssertEqual(visits, ["rsf-z0.qiniuapi.com", "backup.example.test", "s3.cn-east-1.qiniucs.com"])

        for domain in ["http://sub.backup.example.test", "http://backup.example.test.example.test", "https://backup.example.test", "backup.example.test"] {
            let service = try transport(host: domain, httpHost: "backup.example.test") { request, _ in
                XCTAssertEqual(request.url?.scheme, "https")
                if request.url?.host == "rsf-z0.qiniuapi.com" {
                    return try JSONSerialization.data(withJSONObject: ["items": [self.item(key)]])
                }
                return self.payload
            }
            let recovered = try await service.readBackup(id)
            XCTAssertEqual(recovered, "opaque fixture")
        }
    }

    func testFailedCustomEndpointUsesFreshS3AuthorizationAndVerifiesContent() async throws {
        let key = prefix + id + ".vbackup"
        var visited = [String]()
        let service = try transport(host: "http://download.example.test") { request, _ in
            XCTAssertEqual(request.url?.scheme, "https")
            let host = try XCTUnwrap(request.url?.host)
            visited.append(host)
            if host == "rsf-z0.qiniuapi.com" {
                return try JSONSerialization.data(withJSONObject: ["items": [self.item(key)]])
            }
            if host == "download.example.test" { throw VaultServiceError("qiniu_network", "fixture") }
            XCTAssertNil(request.url?.query)
            XCTAssertTrue(request.value(forHTTPHeaderField: "Authorization")?.hasPrefix("AWS4-HMAC-SHA256 ") == true)
            return Data("broken fixture".utf8)
        }
        do { _ = try await service.readBackup(id); XCTFail("accepted corrupted data") }
        catch let error as VaultServiceError { XCTAssertEqual(error.code, "qiniu_integrity") }
        XCTAssertEqual(visited, ["rsf-z0.qiniuapi.com", "download.example.test", "s3.cn-east-1.qiniucs.com"])
    }

    func testInvalidIDsAndMalformedConfigurationCannotMakeRequests() async throws {
        let never: VaultQiniuTransport.Fetch = { _, _ in XCTFail("unexpected HTTP"); throw URLError(.badURL) }
        for host in ["ftp://example.test", "http://example.test:9000", "https://usr:pwd@example.test", "example.test/path", "example.test?x=1"] {
            XCTAssertThrowsError(try transport(host: host, fetch: never))
        }
        let service = try transport(fetch: never)
        for candidate in ["../" + id, id + ".vbackup", id + "?e=0", id + "/a"] {
            do { _ = try await service.readBackup(candidate); XCTFail("accepted malformed ID") }
            catch let error as VaultServiceError { XCTAssertEqual(error.code, "qiniu_id") }
        }
    }
}
