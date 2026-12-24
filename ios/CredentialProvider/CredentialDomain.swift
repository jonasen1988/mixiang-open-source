import Darwin
import Foundation

enum CredentialDomain {
    /// Canonicalizes a saved website or system service identifier. A credential
    /// for one host never matches a sibling, a parent, or a lookalike suffix.
    static func host(_ input: String) -> String? {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !text.hasPrefix("/"), !text.contains("\\"),
              text.rangeOfCharacter(from: .controlCharacters) == nil else { return nil }
        let lower = text.lowercased()
        let source = lower.hasPrefix("https://") || lower.hasPrefix("http://") ? text : "https://" + text
        guard let authorityStart = source.range(of: "://")?.upperBound else { return nil }
        let authority = source[authorityStart...].prefix { !"/?#".contains($0) }
        guard !authority.isEmpty, !authority.contains("%"), !authority.contains("@"),
              let parts = URLComponents(string: source),
              ["http", "https"].contains(parts.scheme?.lowercased() ?? ""),
              parts.user == nil, parts.password == nil,
              let urlHost = parts.url?.host?.lowercased(), !urlHost.isEmpty else { return nil }
        if authority.hasPrefix("[") {
            guard let closing = authority.firstIndex(of: "]"),
                  validPort(authority[authority.index(after: closing)...]) else { return nil }
            var address = in6_addr()
            var canonical = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
            let raw = urlHost.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
            guard inet_pton(AF_INET6, raw, &address) == 1,
                  inet_ntop(AF_INET6, &address, &canonical, socklen_t(canonical.count)) != nil else { return nil }
            return "[" + String(cString: canonical) + "]"
        }
        if let colon = authority.firstIndex(of: ":") {
            let hostname = authority[..<colon]
            guard validPort(authority[colon...]),
                  source == text || hostname.contains(".") || hostname.lowercased() == "localhost" else { return nil }
        }
        let host = urlHost.hasSuffix(".") ? String(urlHost.dropLast()) : urlHost
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        guard host.utf8.count <= 253, labels.allSatisfy({ label in
            (1...63).contains(label.utf8.count) && label.first != "-" && label.last != "-" &&
                label.utf8.allSatisfy { (97...122).contains($0) || (48...57).contains($0) || $0 == 45 }
        }) else { return nil }
        return host
    }

    private static func validPort(_ suffix: Substring) -> Bool {
        guard !suffix.isEmpty else { return true }
        let digits = suffix.dropFirst()
        return suffix.first == ":" && !digits.isEmpty && digits.utf8.allSatisfy { (48...57).contains($0) }
            && UInt16(digits).map { $0 > 0 } == true
    }
}
