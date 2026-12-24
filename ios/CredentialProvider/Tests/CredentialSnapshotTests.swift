import Foundation
import XCTest

final class CredentialSnapshotTests: XCTestCase {
    // Independent Dart cryptography fixture with a deterministic salt/key/nonce.
    // The four synthetic accounts exercise www/subdomain, userinfo and empty user handling.
    private let fixture = #"{"version":1,"id":"synthetic-vault","rounds":600000,"salt":"AAECAwQFBgcICQoLDA0ODw==","biometric":false,"pass":"BwgJCgsMDQ4PEBESdAZJQLD/xzdelj5fAW1PbxHoZVRXbHoYpHNSUQVmWuLVSaF20zY350Wq2rJ8T6zI","payload":"GBkaGxwdHh8gISIj96U5r1r+selDaSueum9niSBYSWSXrD9QnkNIDWfZLAP74sGLz3vIYTS58yhL7+6UmT/f0lAquOBgtcoVJi03EeZCVHOvKWl6+y311Rsh2CFRXeEo83lvqhpsEHx5P/CDZ4zd0JyjEtGhPhRD6Ij3kisAI010O9whEB1swHzUCXgSshIP4aFE7lxxKbFcBiZc2wCaxXO/D98BChTGQFMGWAPsQBketMrLEzj3aLGC18g1owfywQsC4ulR6vR04A7f56BIQG+kRFW6o4zdX3Gu0xSVKYeX8A7s/kpilzHF+Athniga53GvQZqq0T8pbGWTF9sgcuei7lKppClYfqUXerYOn+oARBgLEgqNifsrIUEGlb5GSIPmGgjPGCG0zQ3N/U0JCgInmndldi/E6zamU4gVvhXBFJZGOoo399+wglpI1YU+t1dcJh2LKaJUMtf6DaY5h/uRDC1QvLPMTFVhPoeJ3nvmbVHgFxRpQ9FWEVxeBb5eaaaC5dsa/Lk/1ebCLQdLVP2U1olDCvAgOFQADJtnd5jwtlcdmgQxpeQhrn9Be5HROVEsZiQuM1lnwQ=="}"#

    func testCanonicalHostsAndUntrustedURLs() {
        let accepted = [
            "https://EXAMPLE.test.:443/login?next=foo": "example.test",
            " Example.TEST/path ": "example.test",
            "sample.test:8443/route": "sample.test",
            "sample.test/login?next=https://other.test": "sample.test",
            "https://中国.cn": "xn--fiqs8s.cn",
            "http://localhost:8000": "localhost",
            "[2001:0db8::1]:443": "[2001:db8::1]"
        ]
        for (raw, host) in accepted { XCTAssertEqual(CredentialDomain.host(raw), host, raw) }
        let rejected = ["", "https://", "//foo.test", "https://a.test@evil.test", "https://u:p@evil.test",
                        "ftp://foo.test", "javascript:123", "mailto:x@site.test", "example.test:111111111111111111111",
                        "https://exa%6dple.test", "https://good.test\\@evil.test", "https://[not-an-ip]", "a..test", "*.test"]
        for raw in rejected { XCTAssertNil(CredentialDomain.host(raw), raw) }
    }

    func testDartEnvelopeRequiresMasterAndExactRequestedHost() throws {
        let snapshot = try CredentialSnapshot.decode(Data(fixture.utf8))
        let match = try snapshot.unlock(password: "SampleOnly-42", hosts: ["example.test"], identity: nil)
        XCTAssertEqual(match.map(\.id), ["work"])
        XCTAssertEqual(match.first?.password, "example-only")
        XCTAssertEqual(match.first?.label, "工作")
        XCTAssertThrowsError(try snapshot.unlock(password: "incorrect", hosts: ["example.test"], identity: nil))
        let none = try snapshot.unlock(password: "SampleOnly-42", hosts: ["evil.test", "example.test.attacker", "www.example.test"], identity: nil)
        XCTAssertTrue(none.isEmpty)
        let sub = try snapshot.unlock(password: "SampleOnly-42", hosts: ["app.example.test"], identity: nil)
        XCTAssertEqual(sub.map(\.id), ["sub"])
    }

    func testQuickTypeRequiresCurrentVaultAccountAndUsername() throws {
        let snapshot = try CredentialSnapshot.decode(Data(fixture.utf8))
        func matches(_ identifier: String?, _ user: String) throws -> [FillAccount] {
            try snapshot.unlock(password: "SampleOnly-42", hosts: ["example.test"],
                                identity: FillIdentity(id: identifier, user: user))
        }
        XCTAssertEqual(try matches("synthetic-vault/work", "demo-user").map(\.id), ["work"])
        XCTAssertTrue(try matches("another-vault/work", "demo-user").isEmpty)
        XCTAssertTrue(try matches("synthetic-vault/work", "former-user").isEmpty)
        XCTAssertTrue(try matches(nil, "demo-user").isEmpty)
    }

    func testDamagedProjectionCannotReleaseCredentials() throws {
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(fixture.utf8)) as? [String: Any])
        var payload = try XCTUnwrap(Data(base64Encoded: json["payload"] as? String ?? ""))
        payload[payload.count - 1] ^= 1
        json["payload"] = payload.base64EncodedString()
        let snapshot = try CredentialSnapshot.decode(JSONSerialization.data(withJSONObject: json))
        XCTAssertThrowsError(try snapshot.unlock(password: "SampleOnly-42", hosts: ["example.test"], identity: nil))
        json["rounds"] = 1
        XCTAssertThrowsError(try CredentialSnapshot.decode(JSONSerialization.data(withJSONObject: json)))
    }
}
