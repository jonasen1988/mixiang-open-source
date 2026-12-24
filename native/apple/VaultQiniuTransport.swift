import CryptoKit
import Foundation

/// All credentials belong to this single operation. The transport only handles encrypted snapshots.
struct VaultQiniuTransport {
    private static let prefix = "keyfolio/backups/v1/"
    private static let suffix = ".vbackup"
    private static let s3Host = "s3.cn-east-1.qiniucs.com"
    private let accessKey: String
    private let secretKey: String
    private let bucket: String
    private let downloadOrigin: URL?
    typealias Fetch = (URLRequest, Int) async throws -> Data
    private let fetch: Fetch
    private let clock: () -> Date

    // Only an explicit per-host ATS exception in the local build may opt into HTTP.
    static func allowsHTTP(_ host: String) -> Bool {
        let ats = Bundle.main.object(forInfoDictionaryKey: "NSAppTransportSecurity") as? [String: Any]
        let exceptions = ats?["NSExceptionDomains"] as? [String: [String: Any]]
        return exceptions?[host]?["NSExceptionAllowsInsecureHTTPLoads"] as? Bool == true
    }

    init(accessKey: String, secretKey: String, bucket: String, downloadDomain: String,
         allowsHTTP: (String) -> Bool = VaultQiniuTransport.allowsHTTP,
         clock: @escaping () -> Date = Date.init, fetch: @escaping Fetch = VaultQiniuTransport.request) throws {
        guard !accessKey.isEmpty, !secretKey.isEmpty,
              [accessKey, secretKey].allSatisfy({ $0.range(of: "^[A-Za-z0-9_-]+$", options: .regularExpression) != nil }),
              bucket.range(of: "^[A-Za-z0-9][A-Za-z0-9-]{0,61}[A-Za-z0-9]$", options: .regularExpression) != nil else {
            throw VaultServiceError("qiniu_config", "请检查七牛空间名称和访问密钥。")
        }
        self.accessKey = accessKey
        self.secretKey = secretKey
        self.bucket = bucket
        self.clock = clock
        self.fetch = fetch
        if downloadDomain.isEmpty {
            downloadOrigin = nil
        } else {
            let raw = downloadDomain.contains("://") ? downloadDomain : "https://" + downloadDomain
            guard let parts = URLComponents(string: raw), let scheme = parts.scheme?.lowercased(),
                  ["https", "http"].contains(scheme),
                  let host = parts.host?.lowercased(), host.contains("."), host.utf8.count <= 253,
                  host.split(separator: ".", omittingEmptySubsequences: false).allSatisfy({
                      $0.range(of: "^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$", options: .regularExpression) != nil
                  }), parts.user == nil, parts.password == nil, parts.port == nil || parts.port == (scheme == "https" ? 443 : 80),
                  ["", "/"].contains(parts.path), parts.query == nil, parts.fragment == nil else {
                throw VaultServiceError("qiniu_config", "请填写有效的七牛空间下载域名。")
            }
            let httpAllowed = scheme == "http" && allowsHTTP(host)
            downloadOrigin = URL(string: (httpAllowed ? "http://" : "https://") + host)
        }
    }

    init(config: [String: String]) throws {
        try self.init(accessKey: config["accessKey"] ?? "", secretKey: config["secretKey"] ?? "",
                      bucket: config["bucket"] ?? "", downloadDomain: config["downloadDomain"] ?? "")
    }

    static func request(_ request: URLRequest, limit: Int) async throws -> Data {
        let receiver = QiniuResponse(limit: limit)
        return try await receiver.send(request)
    }

    private static func base64URL(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
    }

    private func token(_ text: String) -> String {
        let mac = HMAC<Insecure.SHA1>.authenticationCode(for: Data(text.utf8), using: SymmetricKey(data: Data(secretKey.utf8)))
        return accessKey + ":" + Self.base64URL(Data(mac))
    }

    static func etag(_ data: Data) -> String {
        let block = 4 * 1024 * 1024
        if data.count <= block {
            return base64URL(Data([0x16]) + Data(Insecure.SHA1.hash(data: data)))
        }
        var digest = Insecure.SHA1()
        for start in stride(from: 0, to: data.count, by: block) {
            digest.update(data: Data(Insecure.SHA1.hash(data: data[start..<min(start + block, data.count)])))
        }
        return base64URL(Data([0x96]) + Data(digest.finalize()))
    }

    private static func info(_ id: String) -> [String: String]? {
        // ID is the entire untrusted input allowed into an object path.
        let parts = id.split(separator: "-", maxSplits: 1)
        guard parts.count == 2, parts[0].count <= 13, let ms = Int64(parts[0]), ms > 0,
              String(ms) == parts[0], let uuid = UUID(uuidString: String(parts[1])),
              uuid.uuidString.lowercased() == parts[1].lowercased() else { return nil }
        let date = ISO8601DateFormatter()
        date.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return ["id": id, "createdAt": date.string(from: Date(timeIntervalSince1970: Double(ms) / 1000))]
    }

    private var changedBackup: VaultServiceError {
        VaultServiceError("qiniu_conflict", "七牛云备份已变化，未清理旧版本。请同步各设备后重试。")
    }

    func writeBackup(_ payload: String, replacing: [String: String]) async throws {
        let data = Data(payload.utf8)
        // The Kodo form-upload API supports an object up to 1 GiB.
        guard !data.isEmpty, data.count <= 1024 * 1024 * 1024 else {
            throw VaultServiceError("qiniu_size", "单份七牛备份大小须大于零且不超过 1 GB。")
        }
        guard let owner = Self.snapshotOwner(payload) else {
            throw VaultServiceError("qiniu_snapshot", "无法识别加密备份的保险箱。")
        }
        // Avoid uploading over an unseen version even if a second phone
        // finished between the Dart-side comparison and this request.
        let current = try await listBackups(vaultId: owner)
        guard Set(current.compactMap { $0["id"] }) == Set(replacing.keys) else { throw changedBackup }
        let now = clock()
        let id = "\(Int64(now.timeIntervalSince1970 * 1000))-\(UUID().uuidString.lowercased())"
        let key = Self.prefix + id + Self.suffix
        let policy: [String: Any] = ["scope": bucket + ":" + key, "insertOnly": 1, "endUser": Self.ownerPrefix + owner,
                                     "deadline": Int(now.timeIntervalSince1970) + 3600, "fsizeLimit": data.count]
        let encoded = Self.base64URL(try JSONSerialization.data(withJSONObject: policy))
        let boundary = "kodo-" + UUID().uuidString
        var body = Data()
        for (name, value) in [("token", token(encoded) + ":" + encoded), ("key", key)] {
            body.append(contentsOf: "--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n".utf8)
        }
        body.append(contentsOf: "--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"snapshot.vbackup\"\r\nContent-Type: application/octet-stream\r\n\r\n".utf8)
        body.append(data)
        body.append(contentsOf: "\r\n--\(boundary)--\r\n".utf8)
        var request = URLRequest(url: URL(string: "https://up-z0.qiniup.com/")!)
        request.httpMethod = "POST"
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        request.httpBody = body
        let reply = try await fetch(request, 64 * 1024)
        guard let object = try? JSONSerialization.jsonObject(with: reply) as? [String: Any],
              object["key"] as? String == key, object["hash"] as? String == Self.etag(data) else {
            throw VaultServiceError("qiniu_integrity", "七牛返回的备份名称或校验值不符，请刷新备份列表后重试。")
        }
        try await pruneBackups(id: id, verifiedPayload: payload, replacing: replacing)
    }

    private struct ObjectInfo: Decodable {
        let key: String
        let hash: String
        let fsize: Int
        let putTime: Int64
        let endUser: String?

        var id: String {
            String(key.dropFirst(VaultQiniuTransport.prefix.count).dropLast(VaultQiniuTransport.suffix.count))
        }
        var timestamp: String {
            let date = ISO8601DateFormatter()
            date.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            return date.string(from: Date(timeIntervalSince1970: Double(putTime) / 10_000_000))
        }
        func older(than other: Self) -> Bool {
            (putTime, key) < (other.putTime, other.key)
        }
    }
    private static let ownerPrefix = "keyfolio-v1:"
    private static func snapshotOwner(_ payload: String) -> String? {
        guard let envelope = try? JSONSerialization.jsonObject(with: Data(payload.utf8)) as? [String: Any],
              envelope["format"] as? Int == 1, let body = envelope["body"] as? String, body.utf8.count >= 40,
              let raw = envelope["header"] as? String, let header = try? JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any],
              header["format"] as? Int == 1, let id = header["id"] as? String,
              let uuid = UUID(uuidString: id), uuid.uuidString.lowercased() == id.lowercased(),
              ["auth","pass","recovery","salt"].allSatisfy({ header[$0] is String }) else { return nil }
        return uuid.uuidString.lowercased()
    }

    private struct Page: Decodable {
        let marker: String?
        let items: [ObjectInfo]?
    }

    private func dateStamp() -> String {
        let iso = ISO8601DateFormatter().string(from: clock())
        return iso.replacingOccurrences(of: "-", with: "").replacingOccurrences(of: ":", with: "")
    }

    private static func encode(_ value: String) -> String {
        value.addingPercentEncoding(withAllowedCharacters:
            CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~"))!
    }

    private func page(prefix: String, marker: String?, limit: Int) async throws -> Page {
        var query = "bucket=\(Self.encode(bucket))&prefix=\(Self.encode(prefix))&limit=\(limit)"
        if let marker { query += "&marker=" + Self.encode(marker) }
        let host = "rsf-z0.qiniuapi.com"
        let path = "/list?" + query
        let contentType = "application/x-www-form-urlencoded"
        let date = dateStamp()
        let signing = "GET \(path)\nHost: \(host)\nContent-Type: \(contentType)\nX-Qiniu-Date: \(date)\n\n"
        var request = URLRequest(url: URL(string: "https://" + host + path)!)
        request.setValue(contentType, forHTTPHeaderField: "Content-Type")
        request.setValue(date, forHTTPHeaderField: "X-Qiniu-Date")
        request.setValue("Qiniu " + token(signing), forHTTPHeaderField: "Authorization")
        let data = try await fetch(request, 2 * 1024 * 1024)
        guard let page = try? JSONDecoder().decode(Page.self, from: data) else {
            throw VaultServiceError("qiniu_list", "无法解析七牛返回的备份列表。")
        }
        return page
    }

    private func objects() async throws -> [ObjectInfo] {
        var rows = [String: ObjectInfo]()
        var seen = Set<String>()
        var marker: String?
        repeat {
            let page = try await page(prefix: Self.prefix, marker: marker, limit: 500)
            for item in page.items ?? [] where item.key.hasPrefix(Self.prefix) && item.key.hasSuffix(Self.suffix) {
                if item.putTime > 0 && Self.info(item.id) != nil { rows[item.key] = item }
            }
            marker = page.marker
            if let marker, !marker.isEmpty, !seen.insert(marker).inserted {
                throw VaultServiceError("qiniu_list", "七牛返回了重复的列表分页，请重新加载。")
            }
        } while !(marker ?? "").isEmpty
        return rows.values.sorted { $1.older(than: $0) }
    }

    private func owner(of item: ObjectInfo) async throws -> String? {
        if let tag = item.endUser, tag.hasPrefix(Self.ownerPrefix) {
            let raw = String(tag.dropFirst(Self.ownerPrefix.count))
            if let uuid = UUID(uuidString: raw), uuid.uuidString.lowercased() == raw { return raw }
        }
        // A signed tag avoids unrelated downloads. An irreversible deletion
        // additionally requires owner confirmation from the actual envelope.
        do { return Self.snapshotOwner(try await download(item)) }
        catch let error as VaultServiceError where error.code == "qiniu_missing" { return nil }
    }

    func listBackups(vaultId: String? = nil) async throws -> [[String: String]] {
        let requestedOwner = vaultId?.lowercased()
        var backups = [[String: String]]()
        for item in try await objects() {
            guard let owner = try await owner(of: item), requestedOwner == nil || owner == requestedOwner else { continue }
            backups.append(["id": item.id, "createdAt": item.timestamp, "etag": item.hash])
        }
        return backups
    }

    /// The witness is the exact payload the caller created or already verified
    /// with its vault key. No other device's unverified snapshot can authorize deletion.
    func pruneBackups(id: String, verifiedPayload: String, replacing: [String: String]) async throws {
        guard Self.info(id) != nil, let vault = Self.snapshotOwner(verifiedPayload) else {
            throw VaultServiceError("qiniu_snapshot", "清理旧备份前必须先验证最新快照。")
        }
        let rows = try await objects()
        guard let witness = rows.first(where: { $0.id == id }) else {
            throw VaultServiceError("qiniu_pending", "尚未找到刚验证的七牛备份，请刷新后重试。")
        }
        guard try await download(witness) == verifiedPayload else {
            throw VaultServiceError("qiniu_integrity", "七牛备份与已验证的快照不一致。")
        }
        // Only delete specific prior objects approved by the caller. Server
        // timestamps alone cannot distinguish simultaneous divergent writes.
        var removable = [ObjectInfo]()
        for item in rows where item.id != id {
            guard let approved = replacing[item.id] else {
                if try await owner(of: item) == vault { throw changedBackup }
                continue
            }
            guard item.older(than: witness) else { throw changedBackup }
            let raw = try await download(item)
            let actual = SHA256.hash(data: Data(raw.utf8)).map { String(format: "%02x", $0) }.joined()
            guard Self.snapshotOwner(raw) == vault, actual == approved else { throw changedBackup }
            removable.append(item)
        }
        for item in removable { try await deleteObject(item) }
    }

    private func deleteObject(_ item: ObjectInfo) async throws {
        guard Self.info(item.id) != nil, item.key == Self.prefix + item.id + Self.suffix else {
            throw VaultServiceError("qiniu_id", "旧备份名称无效。")
        }
        let host = "rs-z0.qiniuapi.com"
        let path = "/delete/" + Self.base64URL(Data((bucket + ":" + item.key).utf8))
        let type = "application/x-www-form-urlencoded"
        let date = dateStamp()
        let signing = "POST \(path)\nHost: \(host)\nContent-Type: \(type)\nX-Qiniu-Date: \(date)\n\n"
        var request = URLRequest(url: URL(string: "https://" + host + path)!)
        request.httpMethod = "POST"
        request.httpBody = Data()
        request.setValue(type, forHTTPHeaderField: "Content-Type")
        request.setValue(date, forHTTPHeaderField: "X-Qiniu-Date")
        request.setValue("Qiniu " + token(signing), forHTTPHeaderField: "Authorization")
        do { _ = try await fetch(request, 64 * 1024) }
        catch let error as VaultServiceError where error.code == "qiniu_missing" && error.details as? Int == 612 { return }
    }

    /// GetObject is signed for the regional host only. Users can supply their bucket-specific S3
    /// endpoint if the S3 alias differs from the Kodo bucket name.
    private func s3Request(key: String, alias: String) -> URLRequest {
        let path = "/" + alias + "/" + key
        let host = Self.s3Host
        let date = dateStamp()
        let day = String(date.prefix(8))
        let hex: (Data) -> String = { data in data.map { String(format: "%02x", $0) }.joined() }
        let hash: (Data) -> String = { data in hex(Data(SHA256.hash(data: data))) }
        let mac: (Data, String) -> Data = { key, text in
            Data(HMAC<SHA256>.authenticationCode(for: Data(text.utf8), using: SymmetricKey(data: key)))
        }
        let empty = hash(Data())
        let headers = "host;x-amz-content-sha256;x-amz-date"
        let canonical = "GET\n\(path)\n\nhost:\(host)\nx-amz-content-sha256:\(empty)\nx-amz-date:\(date)\n\n\(headers)\n\(empty)"
        let scope = day + "/cn-east-1/s3/aws4_request"
        let signing = "AWS4-HMAC-SHA256\n\(date)\n\(scope)\n" + hash(Data(canonical.utf8))
        var signingKey = Data(("AWS4" + secretKey).utf8)
        for value in [day, "cn-east-1", "s3", "aws4_request"] { signingKey = mac(signingKey, value) }
        var request = URLRequest(url: URL(string: "https://" + host + path)!)
        request.setValue(empty, forHTTPHeaderField: "x-amz-content-sha256")
        request.setValue(date, forHTTPHeaderField: "x-amz-date")
        request.setValue("AWS4-HMAC-SHA256 Credential=\(accessKey)/\(scope), SignedHeaders=\(headers), Signature=\(hex(mac(signingKey, signing)))",
                         forHTTPHeaderField: "Authorization")
        return request
    }

    private func downloadRequest(origin: URL, key: String) -> URLRequest {
        let lifetime = origin.scheme == "http" ? 120 : 600
        let url = "\(origin.absoluteString)/\(key)?e=\(Int(clock().timeIntervalSince1970) + lifetime)"
        return URLRequest(url: URL(string: url + "&token=" + Self.encode(token(url)))!)
    }

    func readBackup(_ id: String) async throws -> String {
        guard Self.info(id) != nil else { throw VaultServiceError("qiniu_id", "七牛备份编号无效。") }
        let key = Self.prefix + id + Self.suffix
        let matches = try await page(prefix: key, marker: nil, limit: 1)
        guard let info = matches.items?.first(where: { $0.key == key }) else {
            throw VaultServiceError("qiniu_missing", "未找到这份七牛备份，请刷新列表。")
        }
        return try await download(info)
    }

    private func download(_ info: ObjectInfo) async throws -> String {
        let key = info.key
        guard info.fsize > 0, info.fsize <= 1024 * 1024 * 1024 else {
            throw VaultServiceError("qiniu_size", "七牛备份文件大小无效。")
        }
        func download(_ request: URLRequest) async throws -> String {
            let content = try await fetch(request, info.fsize)
            guard content.count == info.fsize, Self.etag(content) == info.hash,
                  let payload = String(data: content, encoding: .utf8) else {
                throw VaultServiceError("qiniu_integrity", "七牛备份的内容校验未通过。")
            }
            return payload
        }
        var alias = bucket
        if let origin = downloadOrigin, let host = origin.host {
            if host.hasSuffix("." + Self.s3Host) {
                alias = String(host.dropLast(Self.s3Host.count + 1))
            } else if host != Self.s3Host {
                do { return try await download(downloadRequest(origin: origin, key: key)) }
                catch let error as VaultServiceError where ["qiniu_network", "qiniu_http", "qiniu_auth", "qiniu_missing", "qiniu_integrity", "qiniu_size"].contains(error.code) {
                    // Custom/CDN test domains can expire. The fixed regional endpoint uses its own signature.
                }
            }
        }
        return try await download(s3Request(key: key, alias: alias))
    }
}

/// A serial delegate bounds each response before allocating its body and refuses every redirect.
/// A Qiniu URL or header may carry temporary authorization, so underlying NSError URLs never reach Flutter.
private final class QiniuResponse: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let limit: Int
    private var data = Data()
    private var failure: VaultServiceError?
    private var completion: CheckedContinuation<Data, Error>?

    init(limit: Int) { self.limit = limit }

    func send(_ request: URLRequest) async throws -> Data {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 600
        let session = URLSession(configuration: config, delegate: self, delegateQueue: nil)
        return try await withCheckedThrowingContinuation { continuation in
            completion = continuation
            let task = session.dataTask(with: request)
            task.resume()
            session.finishTasksAndInvalidate()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            switch status {
            case 401, 403:
                failure = VaultServiceError("qiniu_auth", "七牛拒绝访问（HTTP \(status)），请检查密钥权限和设备时间。")
            case 404, 612:
                failure = VaultServiceError("qiniu_missing", "七牛找不到空间或备份（HTTP \(status)），请核对下载域名或 S3 空间域名。", details: status)
            case 614:
                failure = VaultServiceError("qiniu_exists", "七牛已存在同名备份。")
            default:
                failure = VaultServiceError("qiniu_http", "七牛服务返回 HTTP \(status)，请稍后重试。")
            }
            completionHandler(.cancel)
            return
        }
        guard response.expectedContentLength <= Int64(limit) else {
            failure = VaultServiceError("qiniu_size", "七牛响应超出预期大小。")
            completionHandler(.cancel)
            return
        }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive chunk: Data) {
        guard chunk.count <= limit - data.count else {
            failure = VaultServiceError("qiniu_size", "七牛响应超出预期大小。")
            dataTask.cancel()
            return
        }
        data.append(chunk)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let completion else { return }
        self.completion = nil
        if let failure { completion.resume(throwing: failure) }
        else if error != nil { completion.resume(throwing: VaultServiceError("qiniu_network", "无法连接七牛，请检查网络和下载域名。")) }
        else { completion.resume(returning: data) }
    }
}
