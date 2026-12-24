import CommonCrypto
import CryptoKit
import Foundation
import LocalAuthentication
import Security

struct FillAccount: Decodable {
    let id: String
    let host: String
    let username: String
    let password: String
    let label: String
}

struct FillIdentity {
    let id: String?
    let user: String
}

enum FillError: Error {
    case missingSnapshot, invalidSnapshot, incorrectPassword, unavailableBiometrics
}

struct CredentialSnapshot: Decodable, Equatable {
    let version: Int
    let id: String
    let rounds: Int
    let salt: Data
    let pass: Data
    let payload: Data
    let biometric: Bool

    static func read() throws -> Self {
        guard let host = Bundle.main.object(forInfoDictionaryKey: "HostBundleIdentifier") as? String,
              let url = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: "group." + host)?
            .appendingPathComponent("autofill-v1.json"),
              let data = try? Data(contentsOf: url) else { throw FillError.missingSnapshot }
        return try decode(data)
    }

    static func decode(_ data: Data) throws -> Self {
        guard let snapshot = try? JSONDecoder().decode(Self.self, from: data),
              snapshot.version == 1, !snapshot.id.isEmpty, !snapshot.id.contains("/"),
              snapshot.rounds == 600_000, snapshot.salt.count == 16,
              snapshot.pass.count == 60, snapshot.payload.count >= 28 else { throw FillError.invalidSnapshot }
        return snapshot
    }

    func unlock(password: String, hosts: Set<String>, identity: FillIdentity?) throws -> [FillAccount] {
        var input = Data(password.utf8)
        defer { input.resetBytes(in: input.indices) }
        var wrapping = [UInt8](repeating: 0, count: 32)
        defer { _ = wrapping.withUnsafeMutableBytes { $0.initializeMemory(as: UInt8.self, repeating: 0) } }
        let status = input.withUnsafeBytes { buffer in
            salt.withUnsafeBytes { saltBuffer in
                CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2), buffer.bindMemory(to: Int8.self).baseAddress, buffer.count,
                                     saltBuffer.bindMemory(to: UInt8.self).baseAddress, saltBuffer.count,
                                     CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), UInt32(rounds), &wrapping, 32)
            }
        }
        guard status == kCCSuccess else { throw FillError.invalidSnapshot }
        let box = try AES.GCM.SealedBox(combined: pass)
        guard var key = try? AES.GCM.open(box, using: SymmetricKey(data: wrapping),
                                          authenticating: Data("\(id)/master".utf8)) else { throw FillError.incorrectPassword }
        defer { key.resetBytes(in: key.indices) }
        return try matches(using: key, hosts: hosts, identity: identity)
    }

    func unlock(context: LAContext, hosts: Set<String>, identity: FillIdentity?) throws -> [FillAccount] {
        guard biometric, let hostBundle = Bundle.main.object(forInfoDictionaryKey: "HostBundleIdentifier") as? String,
              !hostBundle.isEmpty else { throw FillError.unavailableBiometrics }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: hostBundle + ".device-unlock",
            kSecAttrAccount as String: "vault",
            kSecAttrSynchronizable as String: false,
            kSecUseAuthenticationContext as String: context,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status))
        }
        guard let encoded = result as? Data, var key = Data(base64Encoded: encoded), key.count == 32 else {
            throw FillError.unavailableBiometrics
        }
        defer { key.resetBytes(in: key.indices) }
        return try matches(using: key, hosts: hosts, identity: identity)
    }

    private func matches(using key: Data, hosts: Set<String>, identity: FillIdentity?) throws -> [FillAccount] {
        guard key.count == 32, let box = try? AES.GCM.SealedBox(combined: payload),
              var body = try? AES.GCM.open(box, using: SymmetricKey(data: key),
                                            authenticating: Data("\(id)/autofill-v1".utf8)) else {
            throw FillError.invalidSnapshot
        }
        defer { body.resetBytes(in: body.indices) }
        let accounts = try JSONDecoder().decode([FillAccount].self, from: body)
        return accounts.filter { account in
            guard !account.id.isEmpty, !account.id.contains("/"), !account.password.isEmpty,
                  !account.username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  let host = CredentialDomain.host(account.host), hosts.contains(host) else { return false }
            guard let identity = identity else { return true }
            return identity.id == "\(id)/\(account.id)" && identity.user == account.username
        }.sorted {
            ($0.username, $0.label, $0.id) < ($1.username, $1.label, $1.id)
        }
    }
}
