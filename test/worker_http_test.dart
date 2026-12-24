import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keyfolio/vault/vault.dart';

const _vault = '12345678-1234-4123-8123-000000000001';
const _other = '12345678-1234-4123-8123-000000000002';
final _token = 'abcd' * 16;
Matcher _error(String code) => throwsA(
  isA<VaultException>()
      .having((e) => e.code, 'code', code)
      .having((e) => e.message, 'message', isNot(contains(_token))),
);

String _hash(String raw) => sha256.convert(utf8.encode(raw)).toString();

// Synthetic transport envelopes only. VaultController validates real MACs
// and encrypted records in the end-to-end tests.
String _node(String data, {String vault = _vault}) => jsonEncode([
  1,
  vault,
  'record-$_other',
  [],
  data,
  null,
  base64Encode(List.filled(32, 0)),
]);

Future<WorkerTransport> _server(
  FutureOr<Object> Function(HttpRequest req, String body) respond,
) async {
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  final transport = WorkerTransport(
    WorkerConfig(
      endpoint: 'http://127.0.0.1:${server.port}',
      token: _token,
      allowLoopback: true,
    ),
  );
  addTearDown(() async {
    transport.close();
    await server.close(force: true);
  });
  server.listen((req) async {
    expect(req.headers.value('authorization'), 'Bearer $_token');
    expect(req.uri.toString(), isNot(contains(_token)));
    final body = await utf8.decoder.bind(req).join();
    if (body.isNotEmpty) {
      expect(req.contentLength, utf8.encode(body).length);
      expect(body, isNot(contains(_token)));
    }
    final data = await respond(req, body);
    try {
      if (data is String) {
        req.response.headers.contentType = ContentType.binary;
        req.response.add(utf8.encode(data));
      } else {
        req.response.headers.contentType = ContentType.json;
        req.response.write(jsonEncode(data));
      }
      await req.response.close();
    } on IOException {
      // A cancellation may have already closed the connection.
    }
  });
  return transport;
}

void main() {
  test('仅接收 HTTPS 根地址和 64 位十六进制令牌，回环 HTTP 只用于测试', () {
    final config = WorkerConfig(
      endpoint: ' HTTPS://Sync.Example.org:443/ ',
      token: ' $_token ',
    );
    expect(config.endpoint, 'https://sync.example.org');
    expect(config.token, _token);
    for (final value in [
      '',
      'http://example.org',
      'http://127.0.0.1:4777/',
      'https://host:0',
      'https://host:99999',
      'https://no..host',
      'https://user:$_token@host/',
      'https://example.org/?secret=$_token',
      'https://host/#$_token',
      'https://host/v1',
      'https://host/path/..',
      'https://example.org\\anything',
      'https://host%2f.othersite',
    ]) {
      expect(
        () => WorkerConfig(endpoint: value, token: _token),
        _error('worker_endpoint'),
      );
    }
    expect(
      () => WorkerConfig(
        endpoint: 'http://example.org',
        token: _token,
        allowLoopback: true,
      ),
      _error('worker_endpoint'),
    );
    for (final value in ['', 'a' * 63, 'z' * 64, 'A' * 64, '$_token\nextra']) {
      expect(
        () => WorkerConfig(endpoint: config.endpoint, token: value),
        _error('worker_token'),
      );
    }
  });

  test('冻结远端版本，跨页复用已缓存节点，不把本机待上传节点当作远端数据', () async {
    final a = _node('cache'), b = _node('server'), c = _node('pending');
    final paths = <String>[];
    final service = await _server((req, body) {
      paths.add(req.uri.toString());
      if (req.uri.path == '/v1/head') return {'vault': _vault, 'head': 2};
      if (req.uri.path == '/v1/changes') {
        final after = int.parse(req.uri.queryParameters['after']!);
        expect(req.uri.queryParameters['through'], '2');
        return {
          'through': 2,
          'next': after + 1,
          'hashes': [_hash(after == 0 ? a : b)],
        };
      }
      expect(req.uri.path, '/v1/nodes/${_hash(b)}');
      return b;
    });
    final read = await service.read(
      expectedVault: _vault,
      minimumHead: 1,
      local: {_hash(a): a, _hash(c): c},
    );
    expect(read.files, {_hash(a): a, _hash(b): b});
    expect(read.head, 2);
    expect(read.vault, _vault);
    expect(paths.length, 4);
  });

  test('拒绝远端库 ID 变化、历史回退及不一致的头部', () async {
    var head = <String, Object?>{'vault': _other, 'head': 2};
    final service = await _server((req, body) {
      expect(req.uri.path, '/v1/head');
      return head;
    });
    await expectLater(
      service.read(local: {}, expectedVault: _vault),
      _error('foreign_vault'),
    );
    head = {'vault': null, 'head': 0};
    await expectLater(
      service.read(local: {}, minimumHead: 2),
      _error('worker_rollback'),
    );
    expect(
      (await service.read(local: {'unsent': 'only local'})).files,
      isEmpty,
    );
    head = {'vault': null, 'head': 1};
    await expectLater(service.status(), _error('worker_invalid'));
    head = {'vault': 'invalid', 'head': 1};
    await expectLater(service.status(), _error('worker_invalid'));
    head = {'vault': _vault, 'head': 999999999};
    await expectLater(service.status(), _error('worker_size'));
  });

  test('拒绝游标不前进、重复或越界的页及不合法的下载路径', () async {
    final data = _node('one');
    final hash = _hash(data);
    final local = {hash: data};
    late Map page;
    final service = await _server((req, body) {
      if (req.uri.path == '/v1/head') return {'vault': _vault, 'head': 2};
      expect(req.uri.path, '/v1/changes');
      return page;
    });
    for (final row in [
      {'through': 2, 'next': 0, 'hashes': []},
      {
        'through': 2,
        'next': 2,
        'hashes': [hash],
      },
      {
        'through': 1,
        'next': 1,
        'hashes': [hash],
      },
      {
        'through': 2,
        'next': 1,
        'hashes': ['../other'],
      },
      {
        'through': 2,
        'next': 2,
        'hashes': [hash, hash],
      },
      {
        'through': 2,
        'next': 3,
        'hashes': [hash, hash, hash],
      },
    ]) {
      page = row;
      await expectLater(service.read(local: local), _error('worker_invalid'));
    }
  });

  test('下载与本机缓存都校验散列、原始字节及所属库', () async {
    final data = _node('original');
    var hash = _hash(data);
    var response = _node('different');
    final service = await _server((req, body) {
      if (req.uri.path == '/v1/head') return {'vault': _vault, 'head': 1};
      if (req.uri.path == '/v1/changes') {
        return {
          'through': 1,
          'next': 1,
          'hashes': [hash],
        };
      }
      return response;
    });
    await expectLater(service.read(local: {}), throwsA(isA<VaultException>()));
    await expectLater(
      service.read(local: {hash: response}),
      throwsA(isA<VaultException>()),
    );
    response = '\uFEFF$data';
    await expectLater(service.read(local: {}), _error('worker_invalid'));
    response = _node('different', vault: _other);
    hash = _hash(response);
    await expectLater(service.read(local: {}), _error('foreign_vault'));
  });

  test('上传前校验整批，只在所有节点确认后提交一次，保留并发冲突信号', () async {
    final a = _node('one'), b = _node('two');
    final entries = {_hash(a): a, _hash(b): b};
    final calls = <String>[];
    var stale = false;
    final service = await _server((req, body) {
      calls.add(req.method);
      if (req.method == 'PUT') {
        expect(req.headers.contentType?.mimeType, 'application/octet-stream');
        expect(req.uri.path, '/v1/nodes/${_hash(body)}');
        return {'hash': _hash(body)};
      }
      expect(req.uri.path, '/v1/commit');
      expect(req.headers.contentType?.mimeType, 'application/json');
      expect(jsonDecode(body), {
        'vault': _vault,
        'base': 4,
        'hashes': entries.keys.toList(),
      });
      if (stale) {
        req.response.statusCode = 409;
        return {'error': 'stale_base', 'head': 5};
      }
      return {'head': 6};
    });
    await expectLater(
      service.write(vault: _vault, base: 4, entries: {...entries, 'bad': b}),
      throwsA(isA<VaultException>()),
    );
    await expectLater(
      service.write(vault: _other, base: 4, entries: entries),
      _error('foreign_vault'),
    );
    expect(calls, isEmpty);
    expect(await service.write(vault: _vault, base: 4, entries: entries), 6);
    expect(calls, ['PUT', 'PUT', 'POST']);
    stale = true;
    await expectLater(
      service.write(vault: _vault, base: 4, entries: entries),
      _error('worker_stale'),
    );
  });

  test('一条暂存确认不匹配时停止提交', () async {
    final raw = _node('new');
    final calls = <String>[];
    final service = await _server((req, body) {
      calls.add(req.method);
      return {'hash': _hash('other')};
    });
    await expectLater(
      service.write(vault: _vault, base: 1, entries: {_hash(raw): raw}),
      _error('worker_invalid'),
    );
    expect(calls, ['PUT']);
  });

  test('关闭传输会取消正在等待响应的请求', () async {
    final started = Completer<void>();
    final release = Completer<void>();
    final service = await _server((req, body) async {
      started.complete();
      await release.future;
      return {'vault': null, 'head': 0};
    });
    final cancelled = expectLater(service.status(), _error('worker_cancelled'));
    await started.future;
    service.close();
    release.complete();
    await cancelled;
  });

  test('拒绝重定向，错误不回显响应内容或令牌，并限制响应大小', () async {
    var status = 307;
    var calls = 0;
    final service = await _server((req, body) {
      calls++;
      req.response.statusCode = status;
      req.response.headers.set('location', '/redirect?token=$_token');
      return {'error': status == 200 ? 'x' * 33000 : _token};
    });
    await expectLater(service.status(), _error('worker_redirect'));
    expect(calls, 1);
    status = 401;
    await expectLater(service.status(), _error('worker_auth'));
    status = 503;
    await expectLater(service.status(), _error('worker_busy'));
    status = 200;
    await expectLater(service.status(), _error('worker_size'));
    service.close();
    await expectLater(service.status(), _error('worker_cancelled'));
    expect(calls, 4);
  });
}
