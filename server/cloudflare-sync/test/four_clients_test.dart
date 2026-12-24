import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:keyfolio/vault/vault.dart';

// Test adapter only. Keep the app's Dart key derivation, local storage, node
// serialization and conflict handling. Replace only the selected-folder I/O.
class _WorkerReplica extends WindowsVaultServices {
  _WorkerReplica(Directory directory, this.origin, this.token)
    : super(dataDirectory: directory);

  final Uri origin;
  final String token;
  final http = HttpClient()..findProxy = (_) => 'DIRECT';
  int base = 0;
  bool disconnectBeforeCommit = false;

  Future<String> request(String method, String path, [String? body]) async {
    final req = await http.openUrl(method, origin.resolve('/v1/$path'));
    req.followRedirects = false;
    req.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
    if (body != null) {
      final bytes = utf8.encode(body);
      req.headers.set(
        HttpHeaders.contentTypeHeader,
        method == 'PUT' ? 'application/octet-stream' : 'application/json',
      );
      req.contentLength = bytes.length;
      req.add(bytes);
    }
    final response = await req.close();
    final result = await response.transform(utf8.decoder).join();
    if (response.statusCode ~/ 100 != 2) {
      fail('$method $path returned HTTP ${response.statusCode}');
    }
    return result;
  }

  Future<Map<String, String>> read() async {
    base = jsonDecode(await request('GET', 'head'))['head'] as int;
    final files = <String, String>{};
    for (var after = 0; after < base;) {
      final page = jsonDecode(
        await request('GET', 'changes?after=$after&through=$base&limit=3'),
      );
      expect(page['through'], base);
      for (final hash in (page['hashes'] as List).cast<String>()) {
        expect(hash, matches(r'^[a-f0-9]{64}$'));
        files[hash] = await request('GET', 'nodes/$hash');
      }
      final next = page['next'] as int? ?? base;
      expect(next, inInclusiveRange(after + 1, base));
      after = next;
    }
    return files;
  }

  @override
  Future<T?> invokeMethod<T>(String method, [dynamic arguments]) async {
    if (method == 'folderRead') return await read() as T;
    if (method != 'folderWrite') {
      return super.invokeMethod<T>(method, arguments);
    }
    final files = (arguments['entries'] as Map).cast<String, String>();
    for (final file in files.entries) {
      await request('PUT', 'nodes/${file.key}', file.value);
    }
    if (disconnectBeforeCommit) {
      disconnectBeforeCommit = false;
      throw const SocketException('simulated disconnect before commit');
    }
    await request(
      'POST',
      'commit',
      jsonEncode({
        'base': base,
        'vault': jsonDecode(files.values.first)[1],
        'hashes': files.keys.toList(),
      }),
    );
    return null;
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
      expect(tokens.every(RegExp(r'^[a-fA-F0-9]{64}$').hasMatch), isTrue);
      final dir = await Directory.systemTemp.createTemp('mixiang-four-');
      addTearDown(() => dir.delete(recursive: true));
      final devices = <VaultController>[];
      final replicas = <_WorkerReplica>[];
      for (var i = 0; i < 4; i++) {
        final replica = _WorkerReplica(
          Directory('${dir.path}/$i'),
          origin,
          tokens[i],
        );
        addTearDown(() => replica.http.close(force: true));
        replicas.add(replica);
        final device = VaultController(channel: replica);
        addTearDown(device.dispose);
        await device.initialize();
        devices.add(device);
      }
      final [first, second, third, fourth] = devices;
      const master = 'test-only-master';
      final random = Random.secure();
      final recovery = base64Url
          .encode(List.generate(32, (_) => random.nextInt(256)))
          .substring(0, 43);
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
      replicas.first.disconnectBeforeCommit = true;
      await expectLater(first.syncFolder(), throwsA(isA<SocketException>()));
      expect(await replicas.last.read(), isEmpty);
      expect(first.accounts.single.password, 'initial');
      await first.syncFolder();
      final published = await replicas.last.read();
      expect(published.length, greaterThan(3));
      for (final secret in [
        master,
        recovery,
        'demo@example.invalid',
        '跨分片测试',
      ]) {
        expect(published.values.join(), isNot(contains(secret)));
      }
      for (final peer in devices.skip(1)) {
        await peer.bootstrapFromFolder();
        expect(peer.accounts, isEmpty);
        await peer.unlock(master);
        expect(peer.accounts.single.password, 'initial');
        expect(peer.notes.single.voiceClips.single.bytes, clip.bytes);
      }

      // Both edits were authored before either peer saw the other's edit.
      await second.saveAccount(account('offline-B'));
      await third.saveAccount(account('offline-C'));
      await second.syncFolder();
      await third.syncFolder();
      await fourth.syncFolder();
      final copy = fourth.accounts.singleWhere((a) => a.id != id);
      for (final device in devices) {
        await device.syncFolder();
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
      await fourth.syncFolder();
      for (final device in devices) {
        await device.syncFolder();
        expect(device.accounts.single.id, id);
      }
      fourth.lock();
      await fourth.recover(recovery, 'reset-on-fourth');
      await fourth.syncFolder();
      await first.syncFolder();
      first.lock();
      await first.unlock('reset-on-fourth');
      expect(first.accounts.single.id, id);
      expect(first.notes.single.voiceClips.single.bytes, clip.bytes);
      final updated = (await replicas.last.read()).values.join();
      expect(updated, isNot(contains(recovery)));
      expect(updated, isNot(contains('reset-on-fourth')));
    },
    timeout: const Timeout(Duration(minutes: 2)),
    skip: url == null && tokens == null
        ? 'Requires a fresh local Worker'
        : false,
  );
}
