part of 'vault.dart';

// Keep the Apple Kodo object names, signed requests and deletion conditions.
// A transport and its credentials live only for a single bridge invocation.
final class _AndroidQiniu {
  _AndroidQiniu(this.bucket, this.access, this.secret, this.domain);

  final String bucket, access, secret, domain;
  static const _prefix = 'keyfolio/backups/v1/';
  static const _suffix = '.vbackup';
  static const _tag = 'keyfolio-v1:';
  static const _s3 = 's3.cn-east-1.qiniucs.com';
  // Snapshots are authenticated in memory. Match Android's document picker.
  static const _maxSnapshot = 32 * 1024 * 1024;
  static final _credential = RegExp(r'^[A-Za-z0-9_-]+$');
  static final _bucket = RegExp(r'^[A-Za-z0-9][A-Za-z0-9-]{0,61}[A-Za-z0-9]$');
  static final _origin = RegExp(
    r'^(?:(https?)://)?([a-z0-9.-]+)(?::(443|80))?/?$',
  );
  static final _label = RegExp(r'^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?$');
  static final _uuid = RegExp(r'^[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}$');
  static final _id = RegExp(
    r'^[1-9][0-9]{0,12}-[0-9a-fA-F]{8}-(?:[0-9a-fA-F]{4}-){3}[0-9a-fA-F]{12}$',
  );

  static PlatformException _error(String code, String message, [int? status]) =>
      PlatformException(code: 'qiniu_$code', message: message, details: status);
  static PlatformException get _conflict =>
      _error('conflict', '七牛云备份已变化，未清理旧版本。请同步各设备后重试。');
  static PlatformException get _invalidList => _error('list', '无法解析七牛返回的备份列表。');
  static PlatformException get _size =>
      _error('size', '七牛响应大小无效，Android 仅支持不超过 32 MiB 的备份。');
  static PlatformException get _integrity =>
      _error('integrity', '七牛备份的内容校验未通过。');
  static PlatformException get _snapshot => _error('snapshot', '无法识别加密备份的保险箱。');

  static Future<Object?> invoke(String method, dynamic arguments) async {
    final args = arguments is Map ? arguments : const {};
    final config = args['config'];
    String field(String key) =>
        config is Map && config[key] is String ? config[key] as String : '';
    final access = field('accessKey'),
        secret = field('secretKey'),
        bucket = field('bucket');
    if (!_bucket.hasMatch(bucket) ||
        !_credential.hasMatch(access) ||
        !_credential.hasMatch(secret)) {
      throw _error('config', '请检查七牛空间名称和访问密钥。');
    }
    final raw = field('downloadDomain').toLowerCase();
    String domain = '';
    if (raw.isNotEmpty) {
      final match = _origin.firstMatch(raw);
      final host = match?.group(2) ?? '';
      if (match == null ||
          !host.contains('.') ||
          host.length > 253 ||
          !host.split('.').every(_label.hasMatch) ||
          match[3] != null && match[3] != (match[1] == 'http' ? '80' : '443')) {
        throw _error('config', '请填写有效的七牛空间下载域名。');
      }
      domain = host; // Always upgrade legacy HTTP settings to HTTPS.
    }
    final service = _AndroidQiniu(bucket, access, secret, domain);
    final id = args['id'] is String ? args['id'] as String : '';
    if (method == 'qiniuBackupList') {
      final owner = args['vaultId'];
      if (owner != null && owner is! String) throw _snapshot;
      return service._list((owner as String?)?.toLowerCase());
    }
    if (method == 'qiniuBackupRead') return service._read(id);
    final replacing = args['replacing'] ?? const {};
    if (replacing is! Map ||
        replacing.entries.any((e) => e.key is! String || e.value is! String)) {
      throw _conflict;
    }
    final approved = Map<String, String>.from(replacing);
    final payload = args['payload'];
    if (payload is! String ||
        payload.isEmpty ||
        payload.length > _maxSnapshot) {
      throw _size;
    }
    final owner = _snapshotOwner(payload);
    if (owner == null) throw _snapshot;
    if (method == 'qiniuBackupWrite') {
      await service._write(payload, owner, approved);
    } else if (method == 'qiniuBackupPrune') {
      if (!_id.hasMatch(id)) throw _snapshot;
      await service._prune(id, payload, owner, approved);
    }
    return null;
  }

  static String? _snapshotOwner(String payload) {
    try {
      final outer = jsonDecode(payload);
      if (outer is! Map ||
          outer['format'] != 1 ||
          outer['body'] is! String ||
          (outer['body'] as String).length < 40 ||
          outer['header'] is! String) {
        return null;
      }
      final header = jsonDecode(outer['header'] as String);
      if (header is! Map ||
          header['format'] != 1 ||
          ![
            'id',
            'auth',
            'pass',
            'recovery',
            'salt',
          ].every((name) => header[name] is String)) {
        return null;
      }
      final id = (header['id'] as String).toLowerCase();
      return _uuid.hasMatch(id) ? id : null;
    } on FormatException {
      return null;
    }
  }

  // Kodo's ETag is a transport checksum. Snapshot authentication and approval
  // of the SHA-256 witness are performed separately by VaultController.
  static String _etag(Uint8List data) {
    const block = 4 * 1024 * 1024;
    if (data.length <= block) {
      return base64Url.encode([0x16, ...digest.sha1.convert(data).bytes]);
    }
    final chunks = BytesBuilder();
    for (var offset = 0; offset < data.length; offset += block) {
      final bytes = Uint8List.sublistView(
        data,
        offset,
        min(data.length, offset + block),
      );
      chunks.add(digest.sha1.convert(bytes).bytes);
    }
    return base64Url.encode([
      0x96,
      ...digest.sha1.convert(chunks.takeBytes()).bytes,
    ]);
  }

  static String _date() =>
      '${DateTime.now().toUtc().toIso8601String().split('.').first.replaceAll(RegExp('[:-]'), '')}Z';
  static String _encode(String value) =>
      Uri.encodeQueryComponent(value).replaceAll('+', '%20');
  String _token(String text) {
    final mac = digest.Hmac(digest.sha1, utf8.encode(secret));
    return '$access:${base64Url.encode(mac.convert(utf8.encode(text)).bytes)}';
  }

  // Never expose the upstream URL, header, body or network exception to UI.
  Future<Uint8List> _request(
    String method,
    String url,
    int limit, {
    Map<String, String> headers = const {},
    List<List<int>> body = const [],
  }) async {
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 30)
      ..autoUncompress = false;
    const idle = Duration(seconds: 30);
    Future<Uint8List> send() async {
      final request = await client.openUrl(method, Uri.parse(url));
      request.followRedirects = false;
      request.headers.set(HttpHeaders.acceptEncodingHeader, 'identity');
      headers.forEach(request.headers.set);
      if (method == 'POST') {
        request.contentLength = body.fold<int>(
          0,
          (length, part) => length + part.length,
        );
        for (final part in body) {
          request.add(part);
        }
      }
      final reply = await request.close().timeout(idle);
      final status = reply.statusCode;
      if (status != 200) {
        throw switch (status) {
          401 || 403 => _error('auth', '七牛拒绝访问（HTTP $status），请检查密钥权限和设备时间。'),
          404 ||
          612 => _error('missing', '未找到七牛空间或备份（HTTP $status），请核对下载域名。', status),
          614 => _error('exists', '七牛已存在同名备份。'),
          _ => _error('http', '七牛服务返回 HTTP $status，请稍后重试。'),
        };
      }
      if (reply.contentLength > limit) throw _size;
      final bytes = BytesBuilder(copy: false);
      await for (final chunk in reply.timeout(idle)) {
        if (chunk.length > limit - bytes.length) throw _size;
        bytes.add(chunk);
      }
      return bytes.takeBytes();
    }

    try {
      return await send().timeout(const Duration(minutes: 10));
    } on PlatformException {
      rethrow;
    } on Exception {
      throw _error('network', '无法连接七牛，请检查网络和下载域名。');
    } finally {
      client.close(force: true);
    }
  }

  Future<Uint8List> _manage(
    String method,
    String host,
    String path,
    int limit,
  ) {
    const type = 'application/x-www-form-urlencoded';
    final date = _date();
    final text =
        '$method $path\nHost: $host\nContent-Type: $type\nX-Qiniu-Date: $date\n\n';
    return _request(
      method,
      'https://$host$path',
      limit,
      headers: {
        'Content-Type': type,
        'X-Qiniu-Date': date,
        'Authorization': 'Qiniu ${_token(text)}',
      },
    );
  }

  Future<({String marker, List<_QiniuObject> items})> _page(
    String prefix,
    int limit, [
    String? marker,
  ]) async {
    var query = 'bucket=$bucket&prefix=${_encode(prefix)}&limit=$limit';
    if (marker != null) query += '&marker=${_encode(marker)}';
    final raw = await _manage(
      'GET',
      'rsf-z0.qiniuapi.com',
      '/list?$query',
      2 * 1024 * 1024,
    );
    try {
      final page = jsonDecode(utf8.decode(raw));
      if (page is! Map) throw _invalidList;
      final items = page['items'] ?? const [];
      final next = page['marker'] ?? '';
      if (items is! List ||
          items.length > limit ||
          next is! String ||
          next.length > 4096) {
        throw _invalidList;
      }
      final rows = <_QiniuObject>[];
      for (final item in items) {
        if (item is! Map ||
            item['key'] is! String ||
            item['hash'] is! String ||
            item['fsize'] is! int ||
            item['putTime'] is! int ||
            item['endUser'] != null && item['endUser'] is! String) {
          throw _invalidList;
        }
        final key = item['key'] as String;
        if (!key.startsWith(_prefix) || !key.endsWith(_suffix)) continue;
        final id = key.substring(_prefix.length, key.length - _suffix.length);
        if (!_id.hasMatch(id) || (item['putTime'] as int) <= 0) continue;
        rows.add(
          _QiniuObject(
            id,
            key,
            item['hash'] as String,
            item['fsize'] as int,
            item['putTime'] as int,
            item['endUser'] as String?,
          ),
        );
      }
      return (marker: next, items: rows);
    } on FormatException {
      throw _invalidList;
    }
  }

  Future<List<_QiniuObject>> _objects() async {
    final seen = <String>{};
    final rows = <String, _QiniuObject>{};
    String? marker;
    do {
      final page = await _page(_prefix, 500, marker);
      for (final row in page.items) {
        rows[row.id] = row;
      }
      marker = page.marker;
      if (marker.isEmpty) break;
      if (!seen.add(marker) || seen.length >= 200) throw _invalidList;
    } while (true);
    return rows.values.toList()..sort((a, b) => b.compareTo(a));
  }

  Future<String?> _owner(_QiniuObject row) async {
    final tag = row.tag;
    if (tag != null && tag.startsWith(_tag)) {
      final id = tag.substring(_tag.length);
      if (_uuid.hasMatch(id)) return id;
    }
    try {
      return _snapshotOwner(await _download(row));
    } on PlatformException catch (error) {
      if (error.code == 'qiniu_missing') return null;
      rethrow;
    }
  }

  Future<List<Map<String, String>>> _list(String? owner) async {
    final result = <Map<String, String>>[];
    for (final row in await _objects()) {
      final id = await _owner(row);
      if (id == null || owner != null && owner != id) continue;
      result.add({
        'id': row.id,
        'createdAt': DateTime.fromMillisecondsSinceEpoch(
          row.putTime ~/ 10000,
          isUtc: true,
        ).toIso8601String(),
        'etag': row.hash,
      });
    }
    return result;
  }

  Future<String> _read(String id) async {
    if (!_id.hasMatch(id)) throw _error('id', '七牛备份编号无效。');
    final key = '$_prefix$id$_suffix';
    final page = await _page(key, 1);
    for (final row in page.items) {
      if (row.key == key) return _download(row);
    }
    throw _error('missing', '未找到这份七牛备份，请刷新列表。');
  }

  Future<String> _download(_QiniuObject row) async {
    if (row.size < 1 || row.size > _maxSnapshot) throw _size;
    Future<String> verify(String url, Map<String, String> headers) async {
      final body = await _request('GET', url, row.size, headers: headers);
      if (body.length != row.size || _etag(body) != row.hash) throw _integrity;
      try {
        return utf8.decode(body);
      } on FormatException {
        throw _integrity;
      }
    }

    var alias = bucket;
    if (domain.endsWith('.$_s3')) {
      alias = domain.substring(0, domain.length - _s3.length - 1);
    } else if (domain.isNotEmpty && domain != _s3) {
      final expires = DateTime.now().millisecondsSinceEpoch ~/ 1000 + 600;
      final url = 'https://$domain/${row.key}?e=$expires';
      try {
        return await verify('$url&token=${_encode(_token(url))}', const {});
      } on PlatformException catch (e) {
        if (!const {
          'qiniu_network',
          'qiniu_http',
          'qiniu_auth',
          'qiniu_missing',
          'qiniu_integrity',
          'qiniu_size',
        }.contains(e.code)) {
          rethrow;
        }
      }
    }
    // Always generate a fresh SigV4 for the fixed regional S3 host.
    final path = '/$alias/${row.key}';
    final date = _date();
    final day = date.substring(0, 8);
    final empty = _hash('');
    const signed = 'host;x-amz-content-sha256;x-amz-date';
    final canonical =
        'GET\n$path\n\nhost:$_s3\nx-amz-content-sha256:$empty\nx-amz-date:$date\n\n$signed\n$empty';
    final scope = '$day/cn-east-1/s3/aws4_request';
    final signing = 'AWS4-HMAC-SHA256\n$date\n$scope\n${_hash(canonical)}';
    List<int> key = utf8.encode('AWS4$secret');
    for (final segment in scope.split('/')) {
      key = digest.Hmac(digest.sha256, key).convert(utf8.encode(segment)).bytes;
    }
    final signature = digest.Hmac(
      digest.sha256,
      key,
    ).convert(utf8.encode(signing));
    return verify('https://$_s3$path', {
      'x-amz-content-sha256': empty,
      'x-amz-date': date,
      'Authorization':
          'AWS4-HMAC-SHA256 Credential=$access/$scope, SignedHeaders=$signed, Signature=$signature',
    });
  }

  Future<void> _write(
    String payload,
    String owner,
    Map<String, String> replacing,
  ) async {
    final data = utf8.encode(payload);
    if (data.length > _maxSnapshot) throw _size;
    final current = await _list(owner);
    if (!setEquals(
      current.map((row) => row['id']!).toSet(),
      replacing.keys.toSet(),
    )) {
      throw _conflict;
    }
    final now = DateTime.now().millisecondsSinceEpoch;
    final id = '$now-${_newUuid()}';
    final key = '$_prefix$id$_suffix';
    final policy = base64Url.encode(
      utf8.encode(
        jsonEncode({
          'scope': '$bucket:$key',
          'insertOnly': 1,
          'endUser': '$_tag$owner',
          'deadline': now ~/ 1000 + 3600,
          'fsizeLimit': data.length,
        }),
      ),
    );
    final boundary = 'kodo-${_newUuid()}';
    final header =
        '--$boundary\r\nContent-Disposition: form-data; name="token"\r\n\r\n${_token(policy)}:$policy\r\n'
        '--$boundary\r\nContent-Disposition: form-data; name="key"\r\n\r\n$key\r\n'
        '--$boundary\r\nContent-Disposition: form-data; name="file"; filename="snapshot.vbackup"\r\n'
        'Content-Type: application/octet-stream\r\n\r\n';
    final result = await _request(
      'POST',
      'https://up-z0.qiniup.com/',
      65536,
      headers: {'Content-Type': 'multipart/form-data; boundary=$boundary'},
      body: [utf8.encode(header), data, utf8.encode('\r\n--$boundary--\r\n')],
    );
    try {
      final ack = jsonDecode(utf8.decode(result));
      if (ack is! Map || ack['key'] != key || ack['hash'] != _etag(data)) {
        throw _integrity;
      }
    } on FormatException {
      throw _integrity;
    }
    await _prune(id, payload, owner, replacing);
  }

  Future<void> _prune(
    String id,
    String payload,
    String owner,
    Map<String, String> approved,
  ) async {
    final rows = await _objects();
    final witness = rows.where((row) => row.id == id).firstOrNull;
    if (witness == null) throw _error('pending', '尚未找到刚验证的七牛备份，请刷新后重试。');
    if (await _download(witness) != payload) throw _integrity;
    final removable = <_QiniuObject>[];
    // Validate the entire set before deleting anything. A list tag, client
    // timestamp or successful upload alone cannot authorize removal.
    for (final row in rows) {
      if (row.id == id) continue;
      final expected = approved[row.id];
      if (expected == null) {
        if (await _owner(row) == owner) throw _conflict;
        continue;
      }
      if (row.compareTo(witness) >= 0) throw _conflict;
      final raw = await _download(row);
      if (_snapshotOwner(raw) != owner || _hash(raw) != expected) {
        throw _conflict;
      }
      removable.add(row);
    }
    for (final row in removable) {
      final entry = base64Url.encode(utf8.encode('$bucket:${row.key}'));
      try {
        await _manage('POST', 'rs-z0.qiniuapi.com', '/delete/$entry', 65536);
      } on PlatformException catch (e) {
        if (e.code != 'qiniu_missing' || e.details != 612) rethrow;
      }
    }
  }
}

final class _QiniuObject implements Comparable<_QiniuObject> {
  const _QiniuObject(
    this.id,
    this.key,
    this.hash,
    this.size,
    this.putTime,
    this.tag,
  );

  final String id, key, hash;
  final String? tag;
  final int size, putTime;

  @override
  int compareTo(_QiniuObject other) {
    final order = putTime.compareTo(other.putTime);
    return order != 0 ? order : key.compareTo(other.key);
  }
}
