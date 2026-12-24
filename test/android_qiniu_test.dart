import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keyfolio/vault/vault.dart';

const _config = {
  'accessKey': 'fixtureAccess',
  'secretKey': 'fixtureSecret',
  'bucket': 'fixture-bucket',
  'downloadDomain': '',
};
const _prefix = 'keyfolio/backups/v1/';
const _id = '1704067200000-00000000-0000-4000-8000-000000000001';
const _key = '$_prefix$_id.vbackup';
const _owner = '00000000-0000-4000-8000-00000000000a';
const _s3 = 's3.cn-east-1.qiniucs.com';
const _bridge = AndroidVaultServices();

Matcher _error(String code) => throwsA(
  isA<PlatformException>()
      .having((e) => e.code, 'code', 'qiniu_$code')
      .having(
        (e) => e.toString(),
        'diagnostics',
        isNot(contains('fixtureSecret')),
      ),
);

// Only the socket destination changes. Exercise Dart's real request encoding,
// HTTP response bounds and redirect handling without contacting a cloud host.
class _Loopback implements HttpClient {
  _Loopback(this.server, this.client);
  final HttpServer server;
  final HttpClient client;

  @override
  Future<HttpClientRequest> openUrl(String method, Uri url) async {
    expect(url.scheme, 'https');
    final target = url.replace(
      scheme: 'http',
      host: '127.0.0.1',
      port: server.port,
    );
    final request = await client.openUrl(method, target);
    request.headers.set('X-Fixture-Origin', url.host);
    return request;
  }

  @override
  set connectionTimeout(Duration? value) => client.connectionTimeout = value;
  @override
  set autoUncompress(bool value) => client.autoUncompress = value;
  @override
  void close({bool force = false}) {}
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

String _sign(String value) {
  final hmac = Hmac(sha1, utf8.encode(_config['secretKey']!));
  return 'fixtureAccess:${base64Url.encode(hmac.convert(utf8.encode(value)).bytes)}';
}

Future<void> _local(
  FutureOr<Object> Function(String host, HttpRequest request, String body)
  serve,
  Future<void> Function() run,
) async {
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  final client = HttpClient()..findProxy = (_) => 'DIRECT';
  server.listen((request) async {
    final host = request.headers.value('X-Fixture-Origin')!;
    final body = await utf8.decoder.bind(request).join();
    expect(body.contains('fixtureSecret'), isFalse);
    if (host.endsWith('.qiniuapi.com')) {
      final date = request.headers.value('x-qiniu-date');
      expect(date, matches(RegExp(r'^\d{8}T\d{6}Z$')));
      final signature = _sign(
        '${request.method} ${request.uri}\nHost: $host\n'
        'Content-Type: application/x-www-form-urlencoded\nX-Qiniu-Date: $date\n\n',
      );
      expect(request.headers.value('authorization'), 'Qiniu $signature');
    }
    final reply = await serve(host, request, body);
    request.response.add(
      utf8.encode(reply is String ? reply : jsonEncode(reply)),
    );
    await request.response.close();
  });
  try {
    await HttpOverrides.runZoned(
      run,
      createHttpClient: (_) => _Loopback(server, client),
    );
  } finally {
    client.close(force: true);
    await server.close(force: true);
  }
}

class _Phone extends AndroidVaultServices {
  _Phone(this.path);
  final String path;
  @override
  Future<T?> invokeMethod<T>(String method, [dynamic arguments]) async {
    if (method == 'dataDirectory') return path as T;
    return super.invokeMethod<T>(method, arguments);
  }
}

Map<String, Object> _row(
  String key, {
  String raw = 'opaque fixture',
  int sequence = 0,
  String owner = _owner,
}) => {
  'key': key,
  'fsize': utf8.encode(raw).length,
  'hash': base64Url.encode([0x16, ...sha1.convert(utf8.encode(raw)).bytes]),
  'putTime': 17040672000000000 + sequence,
  'endUser': 'keyfolio-v1:$owner',
};

void main() {
  test('Android 上传、回读、替换并在新设备恢复同一份加密快照', () async {
    final dir = await Directory.systemTemp.createTemp('mixiang-kodo-');
    addTearDown(() => dir.delete(recursive: true));
    const master = 'test-only-master';
    final platform = VaultPlatform(id: VaultPlatform.newId(), name: '私密平台名称');
    Future<VaultController> open(String name) async {
      final phone = VaultController(channel: _Phone('${dir.path}/$name'));
      addTearDown(phone.dispose);
      await phone.initialize();
      if (name == 'original') await phone.setup(master);
      await phone.configureQiniu(
        bucket: _config['bucket']!,
        downloadDomain: '',
        accessKey: _config['accessKey']!,
        secretKey: _config['secretKey']!,
      );
      return phone;
    }

    final objects = <String, String>{};
    final rows = <String, Map<String, Object>>{};
    var uploads = 0;
    await _local(
      (host, request, body) {
        switch (host) {
          case 'rsf-z0.qiniuapi.com':
            final prefix = request.uri.queryParameters['prefix']!;
            return {
              'items': rows.values
                  .where((r) => (r['key'] as String).startsWith(prefix))
                  .toList(),
            };
          case 'up-z0.qiniup.com':
            expect(request.method, 'POST');
            final lines = body.split('\r\n');
            final token = lines.singleWhere(
              (s) => s.startsWith('fixtureAccess:'),
            );
            final policy = token.split(':').last;
            expect(token, '${_sign(policy)}:$policy');
            final fields = jsonDecode(utf8.decode(base64Url.decode(policy)));
            final key = lines.singleWhere((s) => s.startsWith(_prefix));
            final raw = lines.singleWhere((s) => s.startsWith('{'));
            expect(fields['scope'], 'fixture-bucket:$key');
            expect(fields['insertOnly'], 1);
            expect(fields['fsizeLimit'], utf8.encode(raw).length);
            final owner = jsonDecode(jsonDecode(raw)['header'])['id'] as String;
            expect(fields['endUser'], 'keyfolio-v1:$owner');
            expect(objects.containsKey(key), isFalse);
            for (final value in [
              master,
              platform.name,
              'fixtureSecret',
              'fixtureAccess',
            ]) {
              expect(raw.contains(value), isFalse);
            }
            objects[key] = raw;
            final row = rows[key] = _row(
              key,
              raw: raw,
              owner: owner,
              sequence: ++uploads,
            );
            return {'key': key, 'hash': row['hash']};
          case _s3:
            expect(request.uri.path, startsWith('/fixture-bucket/'));
            return objects[request.uri.path.substring(
              '/fixture-bucket/'.length,
            )]!;
          case 'rs-z0.qiniuapi.com':
            expect(request.method, 'POST');
            final target = utf8.decode(
              base64Url.decode(request.uri.pathSegments.last),
            );
            expect(target, 'fixture-bucket:${objects.keys.first}');
            rows.remove(objects.keys.first);
            objects.remove(objects.keys.first);
            return '';
          default:
            fail('unexpected endpoint');
        }
      },
      () async {
        final phone = await open('original');
        await phone.createQiniuBackup();
        final old = objects.keys.single;
        await phone.savePlatform(platform);
        await phone.createQiniuBackup();
        expect(objects.keys.single, isNot(old));
        expect(uploads, 2);
        final latest = (await phone.listQiniuBackups()).single;
        expect(
          (await phone.previewBackupContents(latest.id)).platforms.single.id,
          platform.id,
        );
        final peer = await open('restored');
        await peer.bootstrapFromBackup(
          (await peer.listQiniuBackups()).single.id,
        );
        expect(peer.pendingImport, isTrue);
        expect(peer.platforms, isEmpty);
        await peer.unlock(master);
        expect(peer.platforms.single.name, platform.name);
        expect((await peer.qiniuConfig())!.bucket, 'fixture-bucket');
      },
    );
  }, timeout: const Timeout(Duration(minutes: 2)));

  test('签名分页、旧版对象、归属过滤和重复游标', () async {
    var repeated = false;
    await _local(
      (host, request, body) {
        expect(host, 'rsf-z0.qiniuapi.com');
        final marker = request.uri.queryParameters['marker'];
        if (marker != null) expect(marker, 'a+/=');
        return {
          'items': [
            _row(_key),
            _row('$_prefix../x.vbackup'),
            _row('outside/thing'),
            _row(
              _key.replaceFirst('1704', '1705'),
              owner: _owner.replaceAll('a', 'b'),
            ),
          ],
          'marker': marker == null || repeated ? 'a+/=' : '',
        };
      },
      () async {
        Future<List<dynamic>?> list() => _bridge.invokeListMethod<dynamic>(
          'qiniuBackupList',
          {'config': _config, 'vaultId': _owner},
        );
        expect((await list())!.single, {
          'id': _id,
          'etag': 'Fl3R1SotQeuslgk8Y_FTGNwMF_Qf',
          'createdAt': '2024-01-01T00:00:00.000Z',
        });
        repeated = true;
        await expectLater(list(), _error('list'));
      },
    );
  });

  test('自定义域名只收到临时签名，校验失败回退 S3 并验证跨分块 ETag', () async {
    var large = false;
    var corrupt = false;
    final data = 'a' * (4 * 1024 * 1024 + 1);
    await _local(
      (host, request, body) {
        if (host == 'rsf-z0.qiniuapi.com') {
          final row = _row(_key);
          if (large) {
            row['fsize'] = data.length;
            row['hash'] = 'lieGn00gWdbfwEIHaUpzu4drHeun';
          }
          return {
            'items': [row],
          };
        }
        if (host == 'download.example.test') {
          expect(request.headers.value('authorization'), isNull);
          final url =
              'https://$host/$_key?e=${request.uri.queryParameters['e']}';
          expect(request.uri.queryParameters['token'], _sign(url));
          return 'broken fixture';
        }
        expect(host, _s3);
        expect(request.uri.hasQuery, isFalse);
        expect(
          request.uri.path,
          '/${large ? "alias" : "fixture-bucket"}/$_key',
        );
        expect(
          request.headers.value('authorization'),
          matches(
            RegExp(
              r'^AWS4-HMAC-SHA256 Credential=fixtureAccess/\d{8}/cn-east-1/s3/aws4_request, SignedHeaders=host;x-amz-content-sha256;x-amz-date, Signature=[0-9a-f]{64}$',
            ),
          ),
        );
        return large
            ? data
            : corrupt
            ? 'broken fixture'
            : 'opaque fixture';
      },
      () async {
        Future<String?> read() =>
            _bridge.invokeMethod<String>('qiniuBackupRead', {
              'config': {
                ..._config,
                'downloadDomain': large
                    ? 'alias.$_s3'
                    : 'http://download.example.test',
              },
              'id': _id,
            });
        expect(await read(), 'opaque fixture');
        corrupt = true;
        await expectLater(read(), _error('integrity'));
        large = true;
        expect((await read())!.length, data.length);
      },
    );
  });

  test('读取失败、并发版本、审批摘要不符和虚假归属均不允许删除', () async {
    String snapshot(String id) => jsonEncode({
      'format': 1,
      'header': jsonEncode({
        'format': 1,
        'id': id,
        'auth': 'a',
        'pass': 'b',
        'recovery': 'c',
        'salt': 'd',
      }),
      'body': 'x' * 44,
    });
    final current = snapshot(_owner);
    var prior = snapshot(_owner.replaceAll('a', 'b'));
    final previous = _key.replaceFirst('1704', '1705');
    var concurrent = false;
    var corrupt = true;
    await _local(
      (host, request, body) {
        if (host == 'rsf-z0.qiniuapi.com') {
          return {
            'items': [
              _row(_key, raw: current, sequence: 2),
              _row(previous, raw: prior),
              if (concurrent)
                _row(
                  _key.replaceFirst('1704', '1703'),
                  raw: current,
                  sequence: 3,
                ),
            ],
          };
        }
        expect(host, _s3);
        return request.uri.path.endsWith(_key)
            ? (corrupt ? 'invalid' : current)
            : prior;
      },
      () async {
        Future<void> prune({String? hash}) =>
            _bridge.invokeMethod<void>('qiniuBackupPrune', {
              'config': _config,
              'payload': current,
              'id': _id,
              'replacing': {
                _id.replaceFirst('1704', '1705'):
                    hash ?? sha256.convert(utf8.encode(prior)).toString(),
              },
            });
        await expectLater(prune(), _error('integrity'));
        corrupt = false;
        await expectLater(prune(), _error('conflict'));
        prior = current;
        await expectLater(prune(hash: 'wrong'), _error('conflict'));
        concurrent = true;
        await expectLater(prune(), _error('conflict'));
        await expectLater(
          _bridge.invokeMethod<void>('qiniuBackupWrite', {
            'config': _config,
            'payload': current,
          }),
          _error('conflict'),
        );
      },
    );
  });

  test('拒绝恶意域名和路径、重定向及超大响应，异常不泄漏敏感内容', () async {
    var count = 0;
    var status = 302;
    await _local(
      (host, request, body) {
        count++;
        request.response.statusCode = status;
        if (status == 302) {
          request.response.headers.set('location', '/fixtureSecret');
        }
        return status == 200 ? 'x' * (2 * 1024 * 1024 + 1) : 'fixtureSecret';
      },
      () async {
        Future<void> call(String id, [String domain = '']) =>
            _bridge.invokeMethod<void>('qiniuBackupRead', {
              'config': {..._config, 'downloadDomain': domain},
              'id': id,
            });
        for (final invalid in [
          '../$_id',
          '$_id.vbackup',
          '$_id?e=0',
          '$_id/a',
        ]) {
          await expectLater(call(invalid), _error('id'));
        }
        for (final invalid in [
          'ftp://example.test',
          'http://example.test:9000',
          'example.test/..',
          'https://user@example.test',
          'example.test?x=1',
        ]) {
          await expectLater(call(_id, invalid), _error('config'));
        }
        expect(count, 0);
        await expectLater(call(_id), _error('http'));
        expect(count, 1);
        status = 401;
        await expectLater(call(_id), _error('auth'));
        status = 200;
        await expectLater(call(_id), _error('size'));
      },
    );
  });
}
