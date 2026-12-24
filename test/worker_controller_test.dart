import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:keyfolio/vault/vault.dart';

Matcher _error(String code) =>
    throwsA(isA<VaultException>().having((e) => e.code, 'code', code));

Future<VaultController> _open(Directory directory) async {
  final device = VaultController(
    channel: WindowsVaultServices(dataDirectory: directory),
    allowWorkerLoopback: true,
  );
  addTearDown(device.dispose);
  await device.initialize();
  return device;
}

void main() {
  const password = 'controller-test';
  late Directory root;
  late HttpServer server;
  late WorkerConfig config;
  late VaultController vault;
  late VaultPlatform platform;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('mixiang-worker-');
    addTearDown(() => root.delete(recursive: true));
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    config = WorkerConfig(
      endpoint: 'http://127.0.0.1:${server.port}',
      token: 'abcd' * 16,
      allowLoopback: true,
    );
    vault = await _open(root);
    await vault.setup(password);
    platform = VaultPlatform(id: VaultPlatform.newId(), name: '本地记录');
  });

  test('取消挂起和已排队的同步请求，保留本地写入及之后的新请求', () async {
    final started = Completer<void>();
    var requests = 0;
    server.listen((request) async {
      expect(request.uri.path, '/v1/head');
      if (++requests == 1) {
        started.complete();
        return; // No response until the client cancels.
      }
      request.response.headers.contentType = ContentType.json;
      request.response.write('{"vault":null,"head":0}');
      await request.response.close();
    });
    final cancelled = _error('worker_cancelled');
    final active = expectLater(vault.connectWorker(config), cancelled);
    await started.future;
    final queued = expectLater(vault.checkWorker(config), cancelled);
    final saved = vault.savePlatform(platform);
    final sync = expectLater(vault.syncWorker(), cancelled);
    vault.cancelWorkerRequest();
    await Future.wait([
      active,
      queued,
      saved,
      sync,
    ]).timeout(const Duration(seconds: 5));
    expect(requests, 1);
    expect(vault.workerEnabled, isFalse);
    expect((await vault.checkWorker(config)).head, 0);
    expect(requests, 2);
    vault.lock();
    await vault.unlock(password);
    expect(vault.platforms.single.id, platform.id);
  });

  test('无法解析或认证设备凭据时仍可离线解锁，且不会发送网络请求', () async {
    var requests = 0;
    server.listen((request) async {
      requests++;
      request.response.statusCode = HttpStatus.unauthorized;
      await request.response.close();
    });
    await vault.savePlatform(platform);
    vault.lock();
    final file = File('${root.path}/vault-v1.json');
    final disk = jsonDecode(await file.readAsString()) as Map;
    final plain = {'origin': config.endpoint, 'token': config.token};
    for (final damaged in [
      plain,
      jsonEncode(plain),
      base64Encode(List.filled(64, 0)),
    ]) {
      disk['workerEnvelope'] = damaged;
      await file.writeAsString(jsonEncode(disk));
      final restarted = await _open(root);
      await restarted.unlock(password);
      expect(restarted.platforms.single.id, platform.id);
      expect(restarted.workerEndpoint, isNull);
      expect(restarted.workerLastSync, isNull);
      await expectLater(restarted.syncWorker(), _error('worker_auth'));
      restarted.lock();
      expect(requests, 0);
    }
  });

  test('暂存其他保险箱时清除旧库历史，取消后仅重新解锁才能查看', () async {
    // Replay a real encrypted header produced by a second controller.
    final other = await _open(Directory('${root.path}/other'));
    await other.setup('other-vault');
    final nodes = <String, String>{};
    server.listen((request) async {
      final response = request.response;
      response.headers.contentType = ContentType.json;
      final path = request.uri.path;
      final hash = request.uri.pathSegments.last;
      if (path == '/v1/head') {
        response.write(
          jsonEncode({
            'vault': nodes.isEmpty ? null : other.navigationVaultId,
            'head': nodes.length,
          }),
        );
      } else if (path == '/v1/changes') {
        response.write(
          jsonEncode({
            'through': nodes.length,
            'next': nodes.length,
            'hashes': nodes.keys.toList(),
          }),
        );
      } else if (path == '/v1/commit') {
        await request.drain<void>();
        response.write(jsonEncode({'head': nodes.length}));
      } else if (request.method == 'PUT') {
        nodes[hash] = await utf8.decoder.bind(request).join();
        response.write(jsonEncode({'hash': hash}));
      } else {
        response.headers.contentType = ContentType.binary;
        response.add(utf8.encode(nodes[hash]!));
      }
      await response.close();
    });
    await other.connectWorker(config);
    await vault.savePlatform(platform);
    await vault.deletePlatform(platform.id);
    final previous = vault.recoveryEntries.single.id;
    await vault.stageWorkerReplacement(config);
    expect(vault.pendingWorkerImport, isTrue);
    expect(vault.unlocked, isFalse);
    expect(vault.recoveryEntries, isEmpty);
    vault.cancelPendingImport();
    expect(vault.recoveryEntries, isEmpty);
    await vault.unlock(password);
    expect(vault.recoveryEntries.single.id, previous);
  });
}
