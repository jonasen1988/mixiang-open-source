import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:keyfolio/vault/vault.dart';

Matcher _error(String code) =>
    throwsA(isA<VaultException>().having((e) => e.code, 'code', code));

// Forward the real requests to the loopback Worker but break the connection
// after all PUTs, before the commit reaches the Worker. Neither the device nor
// any other reader should consider those staged revisions published.
Future<void> _interruptCommit(
  VaultController device,
  WorkerConfig config,
) async {
  final proxy = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  final client = HttpClient()..findProxy = (_) => 'DIRECT';
  final origin = Uri.parse(config.endpoint);
  var staged = 0;
  var interrupted = false;
  proxy.listen((request) async {
    if (request.uri.path == '/v1/commit') {
      interrupted = true;
      await request.drain<void>();
      (await request.response.detachSocket(writeHeaders: false)).destroy();
      return;
    }
    final upstream = await client.openUrl(
      request.method,
      origin.replace(path: request.uri.path, query: request.uri.query),
    );
    upstream.followRedirects = false;
    upstream.headers.set(
      HttpHeaders.authorizationHeader,
      request.headers.value(HttpHeaders.authorizationHeader)!,
    );
    if (request.method == 'PUT') {
      upstream.headers.contentType = ContentType.binary;
      upstream.contentLength = request.contentLength;
      await upstream.addStream(request);
      staged++;
    }
    final result = await upstream.close();
    request.response.statusCode = result.statusCode;
    request.response.headers.contentType = result.headers.contentType;
    await result.pipe(request.response);
  });
  try {
    await expectLater(
      device.connectWorker(
        WorkerConfig(
          endpoint: 'http://127.0.0.1:${proxy.port}',
          token: config.token,
          allowLoopback: true,
        ),
      ),
      _error('worker_network'),
    );
    expect(staged, greaterThan(0));
    expect(interrupted, isTrue);
    expect(device.workerEnabled, isFalse);
  } finally {
    client.close(force: true);
    await proxy.close(force: true);
  }
}

void main() {
  final url = Platform.environment['MIXIANG_TEST_URL'];
  final tokens = Platform.environment['MIXIANG_TEST_TOKENS']?.split(',');
  test(
    'four independent vaults converge through the loopback Worker',
    () async {
      final origin = Uri.parse(url!);
      expect(origin.scheme, 'http');
      expect(origin.host, '127.0.0.1');
      expect(origin.hasPort, isTrue);
      expect(origin.userInfo, isEmpty);
      expect(tokens!.length, 4);
      expect(tokens.toSet().length, 4);
      final configs = [
        for (final token in tokens)
          WorkerConfig(endpoint: url, token: token, allowLoopback: true),
      ];
      final unauthorized = WorkerConfig(
        endpoint: url,
        token: '0' * 64,
        allowLoopback: true,
      );
      final reader = WorkerTransport(configs.last);
      addTearDown(reader.close);
      final dir = await Directory.systemTemp.createTemp('mixiang-four-');
      addTearDown(() => dir.delete(recursive: true));
      Future<VaultController> start(String name) async {
        final device = VaultController(
          channel: WindowsVaultServices(
            dataDirectory: Directory('${dir.path}/$name'),
          ),
          allowWorkerLoopback: true,
        );
        addTearDown(device.dispose);
        await device.initialize();
        return device;
      }

      final devices = [for (var i = 0; i < 4; i++) await start('$i')];
      final [first, second, third, fourth] = devices;
      const master = 'test-only-master';
      const reset = 'reset-on-fourth';
      final random = Random.secure();
      final recovery = base64Url
          .encode(List.generate(32, (_) => random.nextInt(256)))
          .substring(0, 43);
      void verifyEncrypted(String data) {
        // Keep credentials and raw file contents out of test diagnostics.
        for (final secret in [
          ...tokens,
          url,
          master,
          reset,
          recovery,
          'demo@example.invalid',
          '跨分片测试',
          'offline-B',
          'offline-C',
        ]) {
          expect(data.contains(secret), isFalse);
        }
      }

      Future<void> verifyDisk() async {
        await for (final entry in dir.list(recursive: true)) {
          if (entry is File) verifyEncrypted(await entry.readAsString());
        }
      }

      expect(await first.setup(master, recoveryCode: recovery), recovery);
      final platform = VaultPlatform(id: VaultPlatform.newId(), name: '测试平台');
      final id = VaultAccount.newId();
      VaultAccount account(String value) => VaultAccount(
        id: id,
        platformId: platform.id,
        username: 'demo@example.invalid',
        password: value,
      );
      await first.savePlatform(platform);
      await first.saveAccount(account('initial'));
      final now = DateTime.utc(2026);
      final clip = VaultVoiceClip(
        id: VaultVoiceClip.newId(),
        bytes: Uint8List(256 * 1024 + 1)..last = 42,
        mimeType: 'audio/mp4',
        durationMs: 5000,
      );
      await first.saveNote(
        VaultNote(
          id: VaultNote.newId(),
          createdAt: now,
          updatedAt: now,
          title: '跨分片测试',
          voiceClips: [clip],
        ),
      );

      await expectLater(
        first.connectWorker(unauthorized),
        _error('worker_auth'),
      );
      expect(first.workerEnabled, isFalse);
      await _interruptCommit(first, configs.first);
      expect((await reader.read(local: const {})).files, isEmpty);
      expect(first.accounts.single.password, 'initial');
      await first.connectWorker(configs.first);
      expect(first.workerEndpoint, url);
      expect(first.workerLastSync, isNotNull);
      final published = await reader.read(local: const {});
      expect(published.head, greaterThan(3));
      expect(published.vault, first.navigationVaultId);
      verifyEncrypted(published.files.values.join());
      await verifyDisk();

      await expectLater(
        second.bootstrapFromWorker(unauthorized),
        _error('worker_auth'),
      );
      expect(second.hasVault, isFalse);
      for (var i = 1; i < devices.length; i++) {
        final peer = devices[i];
        await peer.bootstrapFromWorker(configs[i]);
        expect(peer.pendingWorkerImport, isTrue);
        expect(peer.accounts, isEmpty);
        expect(peer.workerEndpoint, isNull);
        if (peer == second) {
          await expectLater(
            peer.unlock('wrong-password'),
            throwsA(isA<VaultException>()),
          );
          expect(peer.pendingWorkerImport, isTrue);
          expect(peer.unlocked, isFalse);
          expect(await peer.localDirectory.list().isEmpty, isTrue);
        }
        await peer.unlock(master);
        expect(peer.pendingWorkerImport, isFalse);
        expect(peer.workerEndpoint, url);
        expect(peer.accounts.single.password, 'initial');
        expect(peer.notes.single.voiceClips.single.bytes, clip.bytes);
      }
      await verifyDisk();

      first.lock();
      expect(first.workerEndpoint, isNull);
      expect(first.canUnlockWithWorkerPassword, isTrue);
      await first.unlock(master);
      expect(first.workerEndpoint, url);
      await first.syncWorker();
      expect((await reader.status()).head, published.head);

      // A local vault stays intact if switching vaults is cancelled.
      final other = await start('replacement');
      await other.setup('local-only-password');
      final originalId = other.navigationVaultId;
      await expectLater(
        other.connectWorker(configs.last),
        _error('foreign_vault'),
      );
      await other.stageWorkerReplacement(configs.last);
      expect(other.pendingWorkerImport, isTrue);
      expect(other.hasStagedReplacement, isTrue);
      other.cancelPendingImport();
      expect(other.pendingImport, isFalse);
      await other.unlock('local-only-password');
      expect(other.navigationVaultId, originalId);
      expect(other.workerEnabled, isFalse);
      other.lock();

      // Concurrent offline edits must converge to one original and one copy.
      await second.saveAccount(account('offline-B'));
      await third.saveAccount(account('offline-C'));
      await Future.wait([second.syncWorker(), third.syncWorker()]);
      await fourth.syncWorker();
      final copy = fourth.accounts.singleWhere((a) => a.id != id);
      for (final device in devices) {
        await device.syncWorker();
        expect(
          device.accounts.map((a) => a.id),
          unorderedEquals([id, copy.id]),
        );
        expect(
          device.accounts.map((a) => a.password),
          unorderedEquals(['offline-B', 'offline-C']),
        );
      }
      await fourth.deleteAccount(copy.id);
      await fourth.syncWorker();
      for (final device in devices) {
        await device.syncWorker();
        expect(device.accounts.single.id, id);
      }

      first.lock();
      fourth.lock();
      await fourth.recover(recovery, reset);
      await fourth.syncWorker();
      await expectLater(
        first.unlockWithWorkerPassword(master, configs.first),
        throwsA(isA<VaultException>()),
      );
      expect(first.unlocked, isFalse);
      await first.unlockWithWorkerPassword(reset, configs.first);
      await first.syncWorker();
      expect(first.accounts.single.id, id);
      expect(first.notes.single.voiceClips.single.bytes, clip.bytes);
      await second.syncWorker();
      second.lock();
      final restarted = await start('1');
      expect(restarted.canUnlockWithWorkerPassword, isTrue);
      await restarted.unlock(reset);
      expect(restarted.workerEndpoint, url);
      await restarted.syncWorker();
      final beforeDisconnect = await reader.status();
      await verifyDisk();
      await restarted.disconnectWorker();
      expect(restarted.workerEnabled, isFalse);
      restarted.lock();
      final disconnected = await start('1');
      expect(disconnected.canUnlockWithWorkerPassword, isFalse);
      await disconnected.unlock(reset);
      expect(disconnected.accounts.single.id, id);
      await expectLater(disconnected.syncWorker(), _error('worker_auth'));
      expect(await reader.status(), beforeDisconnect);
      await disconnected.connectWorker(configs[1]);
      expect(disconnected.workerEndpoint, url);
      final updated = await reader.read(local: const {});
      verifyEncrypted(updated.files.values.join());
      await verifyDisk();
    },
    timeout: const Timeout(Duration(minutes: 5)),
    skip: url == null && tokens == null
        ? 'Requires a fresh local Worker'
        : false,
  );
}
