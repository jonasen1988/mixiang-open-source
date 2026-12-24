part of 'vault.dart';

/// A device credential pinned to one origin. The token must not travel in a
/// URL, in diagnostics, in the synchronised graph or in a backup.
final class WorkerConfig {
  factory WorkerConfig({
    required String endpoint,
    required String token,
    bool allowLoopback = false,
  }) {
    final raw = endpoint.trim();
    final uri = raw.length <= 270 ? Uri.tryParse(raw) : null;
    // Parse the unnormalised input too, so a path such as "/keys/.." cannot
    // disappear during URI normalisation and be mistaken for a bare origin.
    if (uri == null ||
        !_origin.hasMatch(raw) ||
        uri.host.length > 253 ||
        (!uri.host.contains(':') &&
            !uri.host.split('.').every(_label.hasMatch)) ||
        uri.port < 1 ||
        uri.port > 65535 ||
        !(uri.scheme == 'https' ||
            (allowLoopback &&
                uri.scheme == 'http' &&
                uri.host == '127.0.0.1'))) {
      throw const VaultException(
        '请输入完整的 HTTPS 服务地址，请勿包含路径、账号或查询参数。',
        code: 'worker_endpoint',
      );
    }
    final clean = token.trim();
    if (!_hashPattern.hasMatch(clean)) {
      throw const VaultException('设备令牌应为 64 位小写十六进制字符。', code: 'worker_token');
    }
    return WorkerConfig._(uri.origin, clean, allowLoopback);
  }

  const WorkerConfig._(this.endpoint, this.token, this.allowLoopback);
  static final _origin = RegExp(
    r'^https?://(?:[a-z0-9.-]+|\[[a-f0-9:]+\])(?::[0-9]{1,5})?/?$',
    caseSensitive: false,
  );
  static final _label = RegExp(r'^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?$');

  final String endpoint;
  final String token;
  final bool allowLoopback;
}

/// The server only transports immutable revisions. VaultController verifies
/// their MACs, dependencies and decrypted contents before applying the graph.
class WorkerTransport {
  WorkerTransport(this._config) {
    if (_config.allowLoopback) _client.findProxy = (_) => 'DIRECT';
  }

  final WorkerConfig _config;
  final _client = HttpClient()
    ..connectionTimeout = const Duration(seconds: 15)
    ..autoUncompress = false;
  bool _closed = false;
  ({int head, int bytes})? _snapshot;
  static const _pageSize = 256;
  static const _maxHead = 100000;
  static const _maxNode = 32 * 1024 * 1024;
  static const _maxGraph = 64 * 1024 * 1024;
  static final _vaultId = RegExp(
    r'^[a-f0-9]{8}-(?:[a-f0-9]{4}-){3}[a-f0-9]{12}$',
  );
  static const _invalid = VaultException(
    'Cloudflare 同步服务返回的数据或版本无效。',
    code: 'worker_invalid',
  );
  static const _large = VaultException(
    '同步数据超过当前客户端支持的大小，请保留本机保险箱并检查服务端。',
    code: 'worker_size',
  );
  static const _foreign = VaultException(
    '同步服务已关联另一个保险箱。两份保险箱均已保留。',
    code: 'foreign_vault',
  );
  static const _rollback = VaultException(
    '同步服务的版本早于本机已确认的版本，已暂停同步。请核对服务地址与备份。',
    code: 'worker_rollback',
  );

  void close() {
    _closed = true;
    _client.close(force: true);
  }

  void _checkOpen() {
    if (_closed) {
      throw const VaultException('本次同步已取消。', code: 'worker_cancelled');
    }
  }

  Future<({String? vault, int head})> status() async {
    final data = await _json('GET', 'head');
    final vault = data['vault'];
    final head = data['head'];
    if (head is! int ||
        head < 0 ||
        !data.containsKey('vault') ||
        (head == 0
            ? vault != null
            : vault is! String || !_vaultId.hasMatch(vault))) {
      throw _invalid;
    }
    if (head > _maxHead) throw _large;
    return (vault: vault as String?, head: head);
  }

  Future<({String? vault, int head, Map<String, String> files})> read({
    required Map<String, String> local,
    String? expectedVault,
    int minimumHead = 0,
  }) async {
    final (:vault, :head) = await status();
    if (expectedVault != null && vault != null && vault != expectedVault) {
      throw _foreign;
    }
    if (head < minimumHead) throw _rollback;
    // The local graph also includes unsent revisions and possibly another
    // transport's history. Only hashes in this frozen snapshot count as remote.
    final files = <String, String>{};
    int total = 0;
    while (files.length < head) {
      final after = files.length;
      final page = await _json(
        'GET',
        'changes?after=$after&through=$head&limit=$_pageSize',
      );
      final hashes = page['hashes'];
      if (page['through'] is! int ||
          page['through'] != head ||
          hashes is! List ||
          hashes.isEmpty ||
          hashes.length > _pageSize ||
          after + hashes.length > head ||
          page['next'] is! int ||
          page['next'] != after + hashes.length) {
        throw _invalid;
      }
      for (final hash in hashes) {
        if (hash is! String ||
            !_hashPattern.hasMatch(hash) ||
            files.containsKey(hash)) {
          throw _invalid;
        }
        final raw =
            local[hash] ??
            await _request(
              'GET',
              'nodes/$hash',
              nodeLimit: min(_maxNode, _maxGraph - total),
            );
        total += _checkNode(hash, raw, vault!);
        if (total > _maxGraph) throw _large;
        files[hash] = raw;
      }
    }
    _snapshot = (head: head, bytes: total);
    return (vault: vault, head: head, files: files);
  }

  Future<int> write({
    required String vault,
    required int base,
    required Map<String, String> entries,
  }) async {
    _checkOpen();
    if (!_vaultId.hasMatch(vault) || base < 0) throw _invalid;
    if (entries.length > 4096 || base + entries.length > _maxHead) throw _large;
    if (entries.isEmpty) return base;
    // Check the entire batch before staging anything. A partial upload is
    // invisible until the single compare-and-swap commit below.
    final batch = Map.of(entries);
    // Do not publish an otherwise valid delta that would make the full
    // snapshot too large for the next device to open.
    final snapshot = _snapshot;
    int total = snapshot != null && snapshot.head == base ? snapshot.bytes : 0;
    for (final entry in batch.entries) {
      total += _checkNode(entry.key, entry.value, vault);
      if (total > _maxGraph) throw _large;
    }
    for (final entry in batch.entries) {
      final ack = await _json('PUT', 'nodes/${entry.key}', entry.value);
      if (ack['hash'] != entry.key) throw _invalid;
    }
    final ack = await _json(
      'POST',
      'commit',
      jsonEncode({'vault': vault, 'base': base, 'hashes': batch.keys.toList()}),
    );
    final next = ack['head'];
    if (next is! int || next != base + batch.length) throw _invalid;
    return next;
  }

  static int _checkNode(String hash, String raw, String vault) {
    if (raw.length > _maxNode) throw _large;
    final size = utf8.encode(raw).length;
    if (size > _maxNode) throw _large;
    try {
      final node = _Revision.parse(hash, raw, expectedVault: vault);
      if (node.parents.length > 1024) throw _large;
    } on FormatException {
      throw _invalid;
    }
    return size;
  }

  static Map<String, dynamic> _decode(String raw) {
    try {
      final data = jsonDecode(raw);
      if (data is Map<String, dynamic>) return data;
    } on FormatException {
      // Never include remote payloads in a UI error.
    }
    throw _invalid;
  }

  Future<Map<String, dynamic>> _json(
    String method,
    String path, [
    String? body,
  ]) async => _decode(await _request(method, path, body: body));

  Future<String> _request(
    String method,
    String path, {
    String? body,
    int? nodeLimit,
  }) async {
    _checkOpen();
    try {
      return await _send(
        method,
        path,
        body,
        nodeLimit,
      ).timeout(const Duration(seconds: 90));
    } on VaultException {
      rethrow;
    } on TimeoutException {
      close();
      throw const VaultException('同步请求超时，请检查网络后重试。', code: 'worker_timeout');
    } on FormatException {
      throw _invalid;
    } catch (_) {
      _checkOpen();
      // Socket and HTTP exceptions can include server-controlled text.
      throw const VaultException(
        '无法连接同步服务，请检查地址、网络和证书。',
        code: 'worker_network',
      );
    }
  }

  Future<String> _send(
    String method,
    String path,
    String? body,
    int? nodeLimit,
  ) async {
    final req = await _client.openUrl(
      method,
      Uri.parse('${_config.endpoint}/v1/$path'),
    );
    _checkOpen();
    req.followRedirects = false;
    req.headers.set(HttpHeaders.authorizationHeader, 'Bearer ${_config.token}');
    req.headers.set(HttpHeaders.acceptEncodingHeader, 'identity');
    if (body != null) {
      final bytes = utf8.encode(body);
      req.headers.contentType = method == 'PUT'
          ? ContentType.binary
          : ContentType.json;
      req.contentLength = bytes.length;
      req.add(bytes);
    }
    final res = await req.close();
    final status = res.statusCode;
    if (status != 200 && status != 409) {
      await res.listen(null).cancel();
      if (status == 401 || status == 403) {
        throw const VaultException('设备未获授权，请检查同步令牌。', code: 'worker_auth');
      }
      if (status >= 300 && status < 400) {
        throw const VaultException(
          '同步地址发生重定向，请填写最终的 HTTPS 地址。',
          code: 'worker_redirect',
        );
      }
      if (status == 413) throw _large;
      if (status == 429 || status >= 500) {
        throw const VaultException('同步服务暂时不可用，请稍后重试。', code: 'worker_busy');
      }
      throw const VaultException(
        '同步请求未被接受，请检查服务地址和版本。',
        code: 'worker_request',
      );
    }
    final binary = status == 200 && nodeLimit != null;
    final limit = binary ? nodeLimit : 32 * 1024;
    final expectedType = binary
        ? 'application/octet-stream'
        : 'application/json';
    if (res.headers.contentType?.mimeType != expectedType ||
        res.contentLength > limit) {
      await res.listen(null).cancel();
      throw res.contentLength > limit ? _large : _invalid;
    }
    final bytes = BytesBuilder(copy: false);
    await for (final chunk in res) {
      _checkOpen();
      if (bytes.length + chunk.length > limit) throw _large;
      bytes.add(chunk);
    }
    _checkOpen();
    final data = bytes.takeBytes();
    // A v1 node is a canonical JSON array. Reject any BOM before UTF-8 decoding
    // so the digest is always checked against the exact received bytes.
    if (binary && (data.isEmpty || data.first != 0x5b)) throw _invalid;
    final text = utf8.decode(data);
    if (status == 409) {
      switch (_decode(text)['error']) {
        case 'stale_base':
          throw const VaultException(
            '另一台设备刚刚完成同步，请重新合并。',
            code: 'worker_stale',
          );
        case 'foreign_vault':
          throw _foreign;
        case 'unknown_head':
          throw _rollback;
        default:
          throw const VaultException(
            '同步版本缺少依赖或存在冲突，请重新同步。',
            code: 'worker_conflict',
          );
      }
    }
    return text;
  }
}
