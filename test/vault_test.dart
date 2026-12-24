import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:cryptography/cryptography.dart' as crypt;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keyfolio/accounts/expiry_widget.dart';
import 'package:keyfolio/accounts/reminders.dart';
import 'package:keyfolio/vault/password_policy.dart';
import 'package:keyfolio/vault/vault.dart';

class _CloudFixture {
  var identity = 'private-cloud-account';
  final rows = <String, Map<String, String>>{};
  final backups = <String, String>{};
  final qiniu = <String, String>{};
  int qiniuSerial = 0;
  bool refuseQiniuPrune = false;
  String qiniuOwner(String snapshot) =>
      jsonDecode(jsonDecode(snapshot)['header'] as String)['id'] as String;

  String stageQiniu(String raw) {
    final id = 'snapshot-${++qiniuSerial}';
    qiniu[id] = raw;
    return id;
  }

  String hashOf(String id) => sha256.convert(utf8.encode(qiniu[id]!)).toString();

  void pruneQiniu(String id, String raw, Map replacing) {
    if (qiniu[id] != raw || refuseQiniuPrune) {
      throw PlatformException(code: 'qiniu_pending');
    }
    final owner = qiniuOwner(raw);
    for (final previous in qiniu.keys.takeWhile((k) => k != id).toList()) {
      if (qiniuOwner(qiniu[previous]!) != owner) continue;
      if (replacing[previous] != hashOf(previous)) {
        throw PlatformException(code: 'qiniu_conflict');
      }
      qiniu.remove(previous);
    }
  }

  final acceptedQiniuSecrets = {'only-in-test-qiniu-secret'};
  final qiniuRequests = <({String method, Map<String, String> config})>[];
  int version = 0;
  bool acceptExport = true;
  bool selectFolder = true;
  bool cloudKitUnavailable = false;
  bool keychainBusy = false;
  final folder = <String, String>{};
  final documents = <String, String>{};
  final isolatedDocuments = <String, Map<String, String>>{};
  final documentIndex = <String, Set<String>>{};
  Completer<void>? documentReadStarted;
  Completer<void>? documentReadGate;
  Map<String, dynamic>? downloadMetadata;
  var driveIdentity = 'primary-drive';
  final calls = <String>[];
  final personalAiKeys = <String, String>{};
  final deviceKeys = <String, String>{};
  final isolatedFolders = <String, Map<String, String>>{};
  int? interruptFolderWriteAfter;
  String? fileContents;
  String? failAfterSaving;

  VaultController device(
    Directory dir,
    String name, {
    MethodChannel? autoFill,
  }) {
    final channel = MethodChannel('vault-test/$name');
    String? biometric;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          final args = (call.arguments as Map?) ?? const {};
          calls.add(call.method);
          final deviceIdentity = '${dir.path}/$driveIdentity';
          if ([
            'documentFolderRead',
            'documentFolderWrite',
            'backupRead',
            'backupWrite',
            'backupList',
          ].contains(call.method)) {
            if (args['identity'] != deviceIdentity) {
              throw PlatformException(code: 'account_changed');
            }
            expect(args.containsKey('account'), isFalse);
          }
          switch (call.method) {
            case 'readAiPersonalKey':
              return personalAiKeys[name];
            case 'finishAiPersonalKey':
              personalAiKeys.remove(name);
              return null;
            case 'dataDirectory':
              return dir.path;
            case 'navigationDirectory':
              return (await Directory(
                '${dir.path}/DeviceNavigation',
              ).create()).path;
            case 'derivePasswordKey':
              // Isolate repository tests from the native CommonCrypto KDF.
              expect(args['iterations'], 600000);
              return base64.encode(
                sha256
                    .convert(utf8.encode('${args['salt']}:${args['password']}'))
                    .bytes,
              );
            case 'cloudAccount':
              if (cloudKitUnavailable) {
                throw PlatformException(
                  code: 'cloudkit_500',
                  message: 'CloudKit HTTP 500',
                );
              }
              return identity;
            case 'cloudHeader':
              expect(args['account'], identity);
              return rows['header'];
            case 'cloudList':
              expect(args['account'], identity);
              return rows.values.toList();
            case 'cloudPut':
              expect(args['account'], identity);
              final id = args['id'] as String;
              if (rows[id]?['version'] != args['version']) {
                throw PlatformException(code: 'conflict');
              }
              final row = {
                'id': id,
                'version': '${++version}',
                'payload': args['payload'] as String,
              };
              rows[id] = row;
              if (failAfterSaving == id) {
                failAfterSaving = null;
                throw PlatformException(code: 'interrupted', message: '连接中断');
              }
              return row;
            case 'documentChanges':
              final names =
                  (documentIndex[name] ??
                          (isolatedDocuments[name] ?? documents).keys.toSet())
                      .toList()
                    ..sort();
              final stamp = sha256
                  .convert(utf8.encode(names.join()))
                  .toString();
              return {
                'stamp': stamp,
                if (args['previous'] != stamp) 'keys': names,
              };
            case 'documentDownloadStatus':
              expect(call.arguments, isNull);
              return downloadMetadata;
            case 'documentFolderStatus':
              return {
                'isCloud': true,
                'uploaded': true,
                'identity': deviceIdentity,
              };
            case 'documentFolderRead':
              if (documentReadStarted?.isCompleted == false) {
                documentReadStarted!.complete();
              }
              await documentReadGate?.future;
              return Map.of(isolatedDocuments[name] ?? documents);
            case 'documentFolderWrite':
              (isolatedDocuments[name] ?? documents).addAll(
                (args['entries'] as Map).cast<String, String>(),
              );
              return null;
            case 'folderSelect':
              return selectFolder;
            case 'folderRead':
              return Map.of(isolatedFolders[name] ?? folder);
            case 'folderWrite':
              final target = isolatedFolders[name] ?? folder;
              for (final file
                  in (args['entries'] as Map).cast<String, String>().entries) {
                expect(
                  file.key,
                  sha256.convert(utf8.encode(file.value)).toString(),
                );
                if (target.containsKey(file.key)) {
                  expect(target[file.key], file.value);
                }
                target[file.key] = file.value;
                if (interruptFolderWriteAfter != null) {
                  interruptFolderWriteAfter = interruptFolderWriteAfter! - 1;
                }
                if (interruptFolderWriteAfter == 0) {
                  interruptFolderWriteAfter = null;
                  throw PlatformException(
                    code: 'interrupted',
                    message: '文件传输中断',
                  );
                }
              }
              return null;
            case 'qiniuBackupWrite':
            case 'qiniuBackupList':
            case 'qiniuBackupRead':
            case 'qiniuBackupPrune':
              final config = args['config'] as Map;
              qiniuRequests.add((
                method: call.method,
                config: Map<String, String>.from(config),
              ));
              if (!acceptedQiniuSecrets.contains(config['secretKey'])) {
                throw PlatformException(
                  code: 'qiniu_auth',
                  message: '七牛凭据不可用。',
                );
              }
              if (call.method == 'qiniuBackupWrite') {
                final raw = args['payload'] as String;
                final id = stageQiniu(raw);
                pruneQiniu(id, raw, args['replacing'] as Map);
                return null;
              }
              if (call.method == 'qiniuBackupPrune') {
                pruneQiniu(
                  args['id'] as String,
                  args['payload'] as String,
                  args['replacing'] as Map,
                );
                return null;
              }
              if (call.method == 'qiniuBackupRead') return qiniu[args['id']];
              final owner = args['vaultId'] as String?;
              final ids = qiniu.keys
                  .where(
                    (id) => owner == null || qiniuOwner(qiniu[id]!) == owner,
                  )
                  .toList();
              return [
                for (final id in ids.reversed)
                  {
                    'id': id,
                    'createdAt': DateTime.utc(2026, 1, 1, 0, 0, ids.indexOf(id))
                        .toIso8601String(),
                    'etag': hashOf(id),
                  },
              ];
            case 'backupExport':
              if (!acceptExport) return false;
              fileContents = args['payload'] as String;
              return true;
            case 'backupPick':
              return fileContents;
            case 'backupWrite':
              final id = 'snap-${backups.length}';
              backups[id] = args['payload'] as String;
              return {'id': id, 'createdAt': '2026-01-01T00:00:00Z'};
            case 'backupRead':
              return backups[args['id']];
            case 'backupList':
              return [
                for (final id in backups.keys)
                  {'id': id, 'createdAt': '2026-01-01T00:00:00Z'},
              ];
            case 'passwordlessSave':
              deviceKeys[dir.path] = args['key'] as String;
              return null;
            case 'passwordlessRead':
              return deviceKeys[dir.path];
            case 'passwordlessClear':
              deviceKeys.remove(dir.path);
              return null;
            case 'biometricAvailable':
              return true;
            case 'biometricSave':
              biometric = args['secret'] as String;
              return null;
            case 'biometricRead':
              return biometric;
            case 'biometricClear':
              if (keychainBusy) throw PlatformException(code: 'keychain_busy');
              biometric = null;
              return null;
            default:
              throw MissingPluginException(call.method);
          }
        });
    addTearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null);
    });
    return VaultController(channel: channel, autoFillChannel: autoFill);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const password = 'primary secret password';
  const newPassword = 'new master password';
  const uri = 'otpauth://totp/Example?secret=JBSWY3DPEHPK3PXP';
  late Directory directory;
  late _CloudFixture cloud;
  late VaultController phone;
  late VaultController mac;

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('keyfolio-vault-test-');
    addTearDown(() => directory.delete(recursive: true));
    cloud = _CloudFixture();
    phone = cloud.device(Directory('${directory.path}/phone'), 'phone');
    mac = cloud.device(Directory('${directory.path}/mac'), 'mac');
    await Future.wait([phone.initialize(), mac.initialize()]);
  });

  const examplePlatform = VaultPlatform(
    id: 'b93641dc-5457-4f6b-acc7-5103e453533a',
    name: 'example platform',
  );
  Future<String> setupPhone() async {
    final code = await phone.setup(password);
    await phone.savePlatform(examplePlatform);
    return code;
  }

  test('自动填充仅发布必要字段，换主密码和删除账户会撤销旧凭据', () async {
    const channel = MethodChannel('vault-test/autofill');
    final calls = <String>[];
    Map<String, dynamic>? snapshot;
    List<Map<dynamic, dynamic>> identities = [];
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call.method);
      if (call.method == 'clear') {
        snapshot = null;
        identities = [];
      } else {
        final args = call.arguments as Map;
        snapshot = jsonDecode(
          utf8.decode(args['snapshot'] as List<int>),
        ) as Map<String, dynamic>;
        identities = (args['identities'] as List).cast<Map>();
      }
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final vault = cloud.device(
      Directory('${directory.path}/autofill'),
      'fill',
      autoFill: channel,
    );
    await vault.initialize();
    await vault.setup(password);
    await vault.savePlatform(examplePlatform);
    final accountId = VaultAccount.newId();
    await vault.saveAccount(
      VaultAccount(
        id: accountId,
        platformId: examplePlatform.id,
        label: 'Fixture',
        website: 'https://login.example.test',
        username: 'example-user',
        password: 'example-only-password',
        notes: 'private-note-only',
        otpauthUri: uri,
      ),
    );
    final metadata = snapshot!;
    final vaultId = metadata['id'] as String;
    expect(identities.single, {
      'id': '$vaultId/$accountId',
      'host': 'https://login.example.test',
      'username': 'example-user',
    });
    expect(jsonEncode(metadata), isNot(contains('example-only-password')));
    Future<List<dynamic>> open(String master) async {
      final data = snapshot!;
      final aes = crypt.AesGcm.with256bits();
      final wrapping = crypt.SecretKey(
        sha256.convert(utf8.encode("${data['salt']}:$master")).bytes,
      );
      Future<List<int>> decrypt(
        String field,
        crypt.SecretKey key,
        String aad,
      ) => aes.decrypt(
        crypt.SecretBox.fromConcatenation(
          base64.decode(data[field] as String),
          nonceLength: 12,
          macLength: 16,
        ),
        secretKey: key,
        aad: utf8.encode(aad),
      );
      final key = crypt.SecretKey(
        await decrypt('pass', wrapping, '$vaultId/master'),
      );
      return jsonDecode(
        utf8.decode(await decrypt('payload', key, '$vaultId/autofill-v1')),
      ) as List;
    }

    expect((await open(password)).single, {
      'id': accountId,
      'host': 'https://login.example.test',
      'username': 'example-user',
      'password': 'example-only-password',
      'label': 'Fixture',
    });
    calls.clear();
    await vault.changeMasterPassword(password, newPassword);
    expect(calls, ['clear', 'publish']);
    await expectLater(
      open(password),
      throwsA(isA<crypt.SecretBoxAuthenticationError>()),
    );
    expect((await open(newPassword)).length, 1);
    await vault.setBiometricEnabled(true);
    expect(snapshot!['biometric'], true);
    calls.clear();
    await vault.deleteAccount(accountId);
    expect(calls, ['clear', 'publish']);
    expect(identities, isEmpty);
    expect(await open(newPassword), isEmpty);
    vault.lock();
    expect(snapshot, isNotNull);
  });

  VaultAccount account(String id, String secret) => VaultAccount(
    id: id,
    platformId: examplePlatform.id,
    platform: examplePlatform.name,
    username: 'unique account login',
    password: secret,
    otpauthUri: uri,
    expiresAt: DateTime(2027, 6, 10),
    expiryLabel: '会员',
  );

  test('免密需主密码授权，排斥生物识别，重启可打开，关闭后删除本机密钥', () async {
    await setupPhone();
    expect(phone.maskPasswords, isTrue);
    expect(phone.passwordlessEnabled, isFalse);
    await phone.setBiometricEnabled(true);
    await expectLater(
      phone.enablePasswordless('wrong'),
      throwsA(isA<VaultException>()),
    );
    expect(cloud.deviceKeys, isEmpty);
    expect(phone.biometricEnabled, isTrue);
    cloud.keychainBusy = true;
    await expectLater(
      phone.enablePasswordless(password),
      throwsA(isA<VaultException>()),
    );
    expect(cloud.deviceKeys, isEmpty);
    expect(phone.passwordlessEnabled, isFalse);
    cloud.keychainBusy = false;
    await phone.enablePasswordless(password);
    expect(phone.biometricEnabled, isFalse);
    await expectLater(
      phone.setBiometricEnabled(true),
      throwsA(isA<VaultException>()),
    );
    await phone.setMaskPasswords(false);
    final key = cloud.deviceKeys.values.single;
    expect(base64.decode(key), hasLength(32));
    final local = await File(
      '${phone.localDirectory.path}/vault-v1.json',
    ).readAsString();
    expect(local, isNot(contains(password)));
    expect(local, isNot(contains(key)));
    phone.lock();
    final reopened = cloud.device(phone.localDirectory, 'cold-start');
    await reopened.initialize();
    expect(reopened.maskPasswords, isFalse);
    expect(reopened.canUnlockPasswordless, isTrue);
    await reopened.unlockPasswordless();
    expect(reopened.platforms.single.name, examplePlatform.name);
    await reopened.disablePasswordless();
    expect(cloud.deviceKeys, isEmpty);
    reopened.lock();
    await expectLater(
      reopened.unlockPasswordless(),
      throwsA(isA<VaultException>()),
    );
    await reopened.unlock(password);
    expect(reopened.unlocked, isTrue);
  });

  test('手动锁定后即使重启也需主密码，成功解锁后恢复免密', () async {
    await setupPhone();
    await phone.enablePasswordless(password);
    await phone.pausePasswordless();
    phone.lock();
    final reopened = cloud.device(phone.localDirectory, 'manual-lock');
    await reopened.initialize();
    expect(reopened.canUnlockPasswordless, isFalse);
    await expectLater(
      reopened.unlockPasswordless(),
      throwsA(isA<VaultException>()),
    );
    await expectLater(reopened.unlock('wrong'), throwsA(isA<VaultException>()));
    expect(reopened.canUnlockPasswordless, isFalse);
    await reopened.unlock(password);
    reopened.lock();
    await reopened.unlockPasswordless();
    expect(reopened.unlocked, isTrue);
  });

  for (final missing in [true, false]) {
    test('设备密钥${missing ? "丢失" : "不匹配"}时回退主密码，不破坏数据', () async {
      await setupPhone();
      await phone.enablePasswordless(password);
      phone.lock();
      if (missing) {
        cloud.deviceKeys.clear();
      } else {
        cloud.deviceKeys[phone.localDirectory.path] = base64.encode(
          List.filled(32, 2),
        );
      }
      await expectLater(
        phone.unlockPasswordless(),
        throwsA(isA<VaultException>()),
      );
      expect(phone.unlocked, isFalse);
      expect(phone.passwordlessEnabled, isFalse);
      await phone.unlock(password);
      expect(phone.platforms.single.name, examplePlatform.name);
    });
  }

  test('取消换库保留原免密凭据，完成换库后清除旧凭据并恢复遮挡', () async {
    await setupPhone();
    await phone.syncDocuments();
    await mac.setup(newPassword);
    await mac.enablePasswordless(newPassword);
    await mac.setMaskPasswords(false);
    mac.lock();
    await mac.stageICloudReplacement();
    expect(mac.canUnlockPasswordless, isFalse);
    await expectLater(mac.unlock(newPassword), throwsA(isA<VaultException>()));
    mac.cancelPendingImport();
    expect(mac.canUnlockPasswordless, isTrue);
    await mac.unlockPasswordless();
    expect(mac.maskPasswords, isFalse);
    mac.lock();
    await mac.stageICloudReplacement();
    await mac.unlock(password);
    expect(mac.passwordlessEnabled, isFalse);
    expect(mac.maskPasswords, isTrue);
    expect(cloud.deviceKeys, isEmpty);
  });

  test('免密和明文显示不进入备份及云端，新设备保持默认安全设置', () async {
    await setupPhone();
    await phone.setMaskPasswords(false);
    await phone.enablePasswordless(password);
    await phone.exportBackupFile();
    await phone.syncDocuments();
    final key = cloud.deviceKeys.values.single;
    for (final payload in [cloud.fileContents!, ...cloud.documents.values]) {
      for (final item in [
        key,
        'deviceEnvelope',
        'maskPasswords',
        'passwordlessPaused',
      ]) {
        expect(payload, isNot(contains(item)));
      }
    }
    await mac.bootstrapFromDocuments();
    expect(mac.canUnlockPasswordless, isFalse);
    await mac.unlock(password);
    expect(mac.passwordlessEnabled, isFalse);
    expect(mac.maskPasswords, isTrue);
    expect(phone.passwordlessEnabled, isTrue);
    expect(phone.maskPasswords, isFalse);
  });

  test('平台在本机和同步后按数字、拼音与英文字母、符号排序，改名立即更新位置', () async {
    await phone.setup(password);
    const names = [
      'Zoom',
      '鞍',
      '百度',
      '阿里云',
      '12306',
      '#归档',
      '京东',
      'aPpLe',
      '安',
      '腾讯',
      'Google',
      'byteDance',
      '重庆',
    ];
    final ids = {for (final name in names) name: VaultPlatform.newId()};
    for (final entry in ids.entries) {
      await phone.savePlatform(VaultPlatform(id: entry.value, name: entry.key));
    }
    const expected = [
      '12306',
      '阿里云',
      '安',
      '鞍',
      'aPpLe',
      '百度',
      'byteDance',
      '重庆',
      'Google',
      '京东',
      '腾讯',
      'Zoom',
      '#归档',
    ];
    Iterable<String> namesOn(VaultController v) =>
        v.platforms.map((p) => p.name);
    expect(namesOn(phone), orderedEquals(expected));
    await phone.syncDocuments();
    await mac.bootstrapFromDocuments();
    await mac.unlock(password);
    expect(namesOn(mac), orderedEquals(expected));
    await mac.savePlatform(VaultPlatform(id: ids['京东']!, name: 'Amazon'));
    await mac.syncDocuments();
    await phone.syncDocuments();
    final renamed = expected.where((name) => name != '京东').toList()
      ..insert(2, 'Amazon');
    expect(namesOn(mac), orderedEquals(renamed));
    expect(namesOn(phone), orderedEquals(renamed));
  });

  test('iPhone 到期小组件跟随本机编辑、iCloud 合并与从加密备份恢复', () async {
    const channel = MethodChannel('widget-domain-test');
    final calls = <MethodCall>[];
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return null;
    });
    final publisher = ExpiryWidgetPublisher(phone, channel: channel);
    addTearDown(() {
      publisher.dispose();
      messenger.setMockMethodCallHandler(channel, null);
    });
    Future<List<String>> titles() async {
      await Future<void>.delayed(Duration.zero);
      final data = calls.last.arguments as Map;
      return (data['items'] as List)
          .map((row) => row['title'] as String)
          .toList();
    }

    await setupPhone();
    final id = VaultAccount.newId();
    VaultAccount record(String label) => VaultAccount(
      id: id,
      platformId: examplePlatform.id,
      label: label,
      expiresAt: DateTime(2029, 3, 3),
    );
    await phone.saveAccount(record('本机新增'));
    expect(await titles(), ['本机新增']);
    await phone.saveAccount(record('本机编辑'));
    expect(await titles(), ['本机编辑']);
    await phone.createBackup();
    final backup = (await phone.listBackups()).single.id;
    await phone.syncDocuments();
    await mac.bootstrapFromDocuments();
    await mac.unlock(password);
    await mac.saveAccount(record('Mac 上修改'));
    await mac.syncDocuments();
    await phone.syncDocuments();
    expect(await titles(), ['Mac 上修改']);
    await phone.deleteAccount(id);
    expect(await titles(), isEmpty);
    await phone.restoreBackup(backup);
    expect(await titles(), ['本机编辑']);
    final last = calls.length;
    phone.lock();
    await Future<void>.delayed(Duration.zero);
    expect(calls.length, last);
  });

  Future<void> qiniuSetup(
    VaultController v, {
    String secret = 'only-in-test-qiniu-secret',
  }) => v.configureQiniu(
    bucket: 'fake-vault-space',
    downloadDomain: '',
    accessKey: 'only-in-test-access',
    secretKey: secret,
  );

  group('Recovery and merge safety', () {
    final accountId = VaultAccount.newId();
    final first = VaultAsset.newId();
    final second = VaultAsset.newId();
    VaultAccount version({
      String password = 'initial value',
      bool kept = true,
      String a = '',
      String b = '',
    }) => VaultAccount(
      id: accountId,
      platformId: examplePlatform.id,
      platform: examplePlatform.name,
      label: 'Demo',
      username: 'sample',
      website: 'example.test',
      password: password,
      assets: [
        if (kept)
          VaultAsset(
            id: first,
            name: 'Subscription',
            expiresAt: DateTime(2037, 1, 1),
            notes: a,
          ),
        VaultAsset(id: second, name: 'Subscription', notes: b),
      ],
    );

    test('a stale device cannot roll back the sole Qiniu backup', () async {
      await setupPhone();
      await qiniuSetup(phone);
      await phone.saveAccount(version());
      await phone.syncDocuments();
      await mac.bootstrapFromDocuments();
      await mac.unlock(password);
      await mac.saveAccount(version(password: 'on Mac'));
      await mac.syncDocuments();
      await mac.createQiniuBackup();
      final before = (await mac.listQiniuBackups()).single.id;
      await expectLater(
        phone.createQiniuBackup(),
        throwsA(
          isA<VaultException>().having((e) => e.code, 'code', 'qiniu_conflict'),
        ),
      );
      expect((await mac.listQiniuBackups()).single.id, before);
      expect((await mac.previewBackup(before)).single.password, 'on Mac');
      await phone.syncDocuments();
      await phone.saveAccount(version(password: 'synced edit'));
      await phone.createQiniuBackup();
      expect(cloud.qiniu, hasLength(1));
      final latest = (await mac.listQiniuBackups()).single.id;
      expect((await mac.previewBackup(latest)).single.password, 'synced edit');
    });

    test(
      'an interrupted Qiniu cleanup leaves the original recoverable',
      () async {
        await setupPhone();
        await qiniuSetup(phone);
        await phone.saveAccount(version());
        await phone.createQiniuBackup();
        final first = (await phone.listQiniuBackups()).single.id;
        await phone.saveAccount(version(password: 'revision'));
        cloud.refuseQiniuPrune = true;
        await expectLater(
          phone.createQiniuBackup(),
          throwsA(isA<VaultException>()),
        );
        expect(await phone.listQiniuBackups(), hasLength(2));
        expect(
          (await phone.previewBackup(first)).single.password,
          'initial value',
        );
        cloud.refuseQiniuPrune = false;
        await phone.createQiniuBackup();
        final latest = (await phone.listQiniuBackups()).single.id;
        expect(cloud.qiniu, hasLength(1));
        expect((await phone.previewBackup(latest)).single.password, 'revision');
      },
    );

    test('mass deletion prompts even after a successful device sync', () async {
      await setupPhone();
      await qiniuSetup(phone);
      await phone.saveAccount(version());
      await phone.syncDocuments();
      await phone.createQiniuBackup();
      final original = cloud.qiniu.values.single;
      await mac.bootstrapFromDocuments();
      await mac.unlock(password);
      await mac.deleteAccount(accountId);
      await mac.syncDocuments();
      await phone.syncDocuments();
      expect(phone.accounts, isEmpty);
      late QiniuRemovalWarning review;
      try {
        await phone.createQiniuBackup();
        fail('silent overwrite');
      } on QiniuRemovalWarning catch (warning) {
        review = warning;
      }
      expect(cloud.qiniu.values.single, original);
      await phone.savePlatform(
        VaultPlatform(id: VaultPlatform.newId(), name: 'extra'),
      );
      await expectLater(
        phone.confirmQiniuBackup(review),
        throwsA(isA<QiniuRemovalWarning>()),
      );
      expect(cloud.qiniu.values.single, original);
      try {
        await phone.createQiniuBackup();
        fail('silent overwrite');
      } on QiniuRemovalWarning catch (warning) {
        await phone.confirmQiniuBackup(warning);
      }
      final latest = (await phone.listQiniuBackups()).single.id;
      expect(await phone.previewBackup(latest), isEmpty);
      expect(cloud.qiniu, hasLength(1));
    });

    test(
      'restoring a copy creates independent account and asset IDs',
      () async {
        await setupPhone();
        await phone.saveAccount(version(a: 'backup'));
        await phone.createBackup();
        final backup = (await phone.listBackups()).single.id;
        await phone.saveAccount(version(password: 'local', a: 'here'));
        await phone.restoreBackup(
          backup,
          accountId: accountId,
          assetId: first,
          asCopy: true,
        );
        final current = phone.accounts.single;
        expect(current.assets, hasLength(3));
        expect(current.assets.first.notes, 'here');
        expect(current.assets.last.notes, 'backup');
        expect(current.assets.last.id, isNot(first));
        await phone.restoreBackup(backup, accountId: accountId, asCopy: true);
        final copy = phone.accounts.singleWhere((a) => a.id != accountId);
        expect(copy.assets.first.id, isNot(first));
        expect(copy.password, 'initial value');
        expect(
          phone.accounts.singleWhere((a) => a.id == accountId).password,
          'local',
        );
        await phone.syncDocuments();
        await mac.bootstrapFromDocuments();
        await mac.unlock(password);
        expect(mac.accounts, hasLength(2));
        expect(
          mac.accounts.singleWhere((a) => a.id == accountId).assets,
          hasLength(3),
        );
      },
    );

    test(
      'restoring an asset preserves its current login, OTP and other asset details on peers',
      () async {
        await setupPhone();
        await phone.saveAccount(version(a: 'old asset'));
        await phone.createBackup();
        final backup = (await phone.listBackups()).single.id;
        final parent = VaultPlatform(id: VaultPlatform.newId(), name: 'parent');
        final linked = VaultAccount(
          id: VaultAccount.newId(),
          platformId: parent.id,
          username: 'identity',
        );
        await phone.savePlatform(parent);
        await phone.saveAccount(linked);
        final memo = VaultNote.newId();
        final due = DateTime(2041, 2, 3);
        await phone.saveAccount(
          VaultAccount(
            id: accountId,
            platformId: examplePlatform.id,
            loginAccountId: linked.id,
            otpauthUri: uri,
            password: 'local secret',
            assets: [
              VaultAsset(
                id: second,
                name: 'Subscription',
                notes: 'other',
                memoId: memo,
                expiresAt: due,
              ),
            ],
          ),
        );
        await phone.syncDocuments();
        await mac.bootstrapFromDocuments();
        await mac.unlock(password);
        await phone.restoreBackup(backup, accountId: accountId, assetId: first);
        await phone.syncDocuments();
        await mac.syncDocuments();
        final result = mac.accounts.singleWhere((a) => a.id == accountId);
        expect(result.loginAccountId, linked.id);
        expect(result.password, 'local secret');
        expect(result.otpauthUri, uri);
        expect(
          result.assets.singleWhere((a) => a.id == first).notes,
          'old asset',
        );
        final other = result.assets.singleWhere((a) => a.id == second);
        expect(other.notes, 'other');
        expect(other.memoId, memo);
        expect(other.expiresAt, due);
        final file = await File(
          '${directory.path}/phone/vault-v1.json',
        ).readAsString();
        expect(file, isNot(contains('local secret')));
        expect(file, isNot(contains(uri)));
      },
    );

    test('recover one asset and undo without rolling back another', () async {
      await setupPhone();
      await phone.saveAccount(version(a: 'old asset'));
      await phone.createBackup();
      final backup = (await phone.listBackups()).single.id;
      await phone.saveAccount(
        version(password: 'local', kept: false, b: 'revised'),
      );
      await expectLater(
        phone.restoreBackup(backup, accountId: accountId, assetId: 'missing'),
        throwsA(isA<VaultException>()),
      );
      expect(phone.hasRestorePoint, isFalse);
      await phone.restoreBackup(backup, accountId: accountId, assetId: first);
      final restored = phone.accounts.single;
      expect(restored.password, 'local');
      expect(restored.assets, hasLength(2));
      expect(
        restored.assets.firstWhere((a) => a.id == first).notes,
        'old asset',
      );
      expect(
        restored.assets.firstWhere((a) => a.id == second).notes,
        'revised',
      );
      final point = phone.restorePointId!;
      phone.lock();
      expect(phone.hasRestorePoint, isFalse);
      await phone.unlock(password);
      expect(phone.restorePointId, point);
      await phone.restoreBackup(point);
      expect(phone.accounts.single.assets.single.notes, 'revised');
      expect(phone.accounts.single.password, 'local');
      await expectLater(
        phone.restoreBackup(point),
        throwsA(isA<VaultException>()),
      );
      await phone.restoreBackup(phone.restorePointId!);
      expect(phone.accounts.single.assets, hasLength(2));
    });

    for (final documents in [true, false]) {
      Future<void> sync(VaultController v) =>
          documents ? v.syncDocuments() : v.sync();
      Future<void> prepare() async {
        await setupPhone();
        await phone.saveAccount(version());
        await sync(phone);
        await (documents
            ? mac.bootstrapFromDocuments()
            : mac.bootstrapFromCloud());
        await mac.unlock(password);
      }

      Future<void> converge() async {
        await sync(phone);
        await sync(mac);
        await sync(phone);
        await sync(mac);
      }

      test(
        'six peers converge on six asset edits (Drive: $documents)',
        () async {
          final devices = [phone, mac];
          for (var i = 2; i < 6; i++) {
            final peer = cloud.device(
              Directory('${directory.path}/peer-$i'),
              'peer-$i',
            );
            await peer.initialize();
            devices.add(peer);
          }
          final assetIds = [for (final _ in devices) VaultAsset.newId()];
          VaultAccount edit(int index) => version().withAssets([
            for (var i = 0; i < devices.length; i++)
              VaultAsset(
                id: assetIds[i],
                name: 'Same label',
                notes: i == index ? '$i' : '',
              ),
          ]);
          await setupPhone();
          await phone.saveAccount(edit(-1));
          await sync(phone);
          for (final peer in devices.skip(1)) {
            await (documents
                ? peer.bootstrapFromDocuments()
                : peer.bootstrapFromCloud());
            await peer.unlock(password);
          }
          for (var i = 0; i < devices.length; i++) {
            await devices[i].saveAccount(edit(i));
          }
          for (final i in [2, 1, 5, 4, 0, 3]) {
            await sync(devices[i]);
          }
          for (final peer in devices.reversed) {
            await sync(peer);
            expect(peer.accounts.single.assets.map((a) => a.notes), [
              '0',
              '1',
              '2',
              '3',
              '4',
              '5',
            ]);
          }
        },
      );

      test(
        'separate assets merge on one account (Drive: $documents)',
        () async {
          await prepare();
          await phone.saveAccount(version(a: 'A'));
          await mac.saveAccount(version(b: 'B'));
          await converge();
          for (final vault in [phone, mac]) {
            expect(vault.accounts.single.assets.map((a) => a.notes), [
              'A',
              'B',
            ]);
            expect(VaultReminders.entriesFor(vault.accounts), hasLength(1));
          }
        },
      );

      test(
        'credentials survive an independent asset deletion (Drive: $documents)',
        () async {
          await prepare();
          await phone.saveAccount(version(password: 'changed'));
          await mac.saveAccount(version(kept: false));
          await converge();
          for (final vault in [phone, mac]) {
            expect(vault.accounts.single.password, 'changed');
            expect(vault.accounts.single.assets.single.id, second);
          }
        },
      );

      test('same asset edits keep both versions (Drive: $documents)', () async {
        await prepare();
        await phone.saveAccount(version(a: 'A'));
        await mac.saveAccount(version(a: 'B'));
        await converge();
        for (final vault in [phone, mac]) {
          expect(
            vault.accounts.map((a) => a.assets.first.notes),
            unorderedEquals(['A', 'B']),
          );
        }
      });
    }
  });

  const manual = QiniuBackupConfig(
    bucket: 'fixture-space',
    downloadDomain: 'https://manual.example.test',
    accessKey: 'fixture-manual-ak',
    secretKey: 'only-in-test-qiniu-secret',
  );
  const initial = QiniuBackupConfig(
    bucket: 'fixture-space',
    downloadDomain: 'https://initial.example.test',
    accessKey: 'fixture-initial-ak',
    secretKey: 'fixture-initial-sk',
  );
  Map<String, String> fields(QiniuBackupConfig value) => {
    'bucket': value.bucket,
    'downloadDomain': value.downloadDomain,
    'accessKey': value.accessKey,
    'secretKey': value.secretKey,
  };
  Future<void> configure(VaultController vault, QiniuBackupConfig value) =>
      vault.configureQiniu(
        bucket: value.bucket,
        downloadDomain: value.downloadDomain,
        accessKey: value.accessKey,
        secretKey: value.secretKey,
      );

  // Build an authenticated v1 service record like the removed installer did.
  // The caller provides an empty synthetic vault, with no other records.
  Future<VaultController> reopenWithInstallerRecord(
    String name,
    VaultController running,
  ) async {
    await configure(running, initial);
    running.dispose();
    final dir = Directory('${directory.path}/$name');
    final file = File('${dir.path}/vault-v1.json');
    final disk = jsonDecode(await file.readAsString()) as Map;
    final header = jsonDecode(disk['header']['payload']) as Map;
    final vaultId = header['id'];
    final aes = crypt.AesGcm.with256bits();
    final key = crypt.SecretKey(
      await aes.decrypt(
        crypt.SecretBox.fromConcatenation(
          base64.decode(header['pass']),
          nonceLength: 12,
          macLength: 16,
        ),
        secretKey: crypt.SecretKey(
          sha256.convert(utf8.encode("${header['salt']}:$password")).bytes,
        ),
        aad: utf8.encode('$vaultId/master'),
      ),
    );
    final service = (disk['records'] as Map).entries.single;
    final legacy = {
      'kind': 'service',
      'id': service.key,
      'service': 'qiniu',
      'initial': true,
      'values': fields(initial),
    };
    final sealed = await aes.encrypt(
      utf8.encode(jsonEncode(legacy)),
      secretKey: key,
      aad: utf8.encode('$vaultId/account/${service.key}'),
    );
    service.value['payload'] = base64.encode(sealed.concatenation());
    await file.writeAsString(jsonEncode(disk));
    final upgraded = cloud.device(dir, 'upgraded-$name');
    await upgraded.initialize();
    await upgraded.unlock(password);
    return upgraded;
  }

  test('Qiniu settings reach a locked phone via Documents and all four values authorize subsequent backups', () async {
    await mac.setup(password);
    await mac.syncDocuments();
    await phone.bootstrapFromDocuments();
    await phone.unlock(password);
    await phone.syncDocuments();
    await phone.hasIncomingDocuments();
    phone.lock();

    await configure(mac, manual);
    await mac.syncDocuments();
    expect(await phone.qiniuConfig(), isNull);
    await phone.unlock(password);
    expect(await phone.hasIncomingDocuments(), isTrue);
    cloud.documentReadStarted = Completer<void>();
    cloud.documentReadGate = Completer<void>();
    final sync = phone.syncDocuments();
    await cloud.documentReadStarted!.future;
    final configDuringSync = phone.qiniuConfig();
    cloud.documentReadGate!.complete();
    await sync;
    expect(fields((await configDuringSync)!), fields(manual));
    expect(await phone.listQiniuBackups(), isEmpty);
    await phone.createQiniuBackup();
    expect(await phone.listQiniuBackups(), hasLength(1));
    expect(cloud.qiniuRequests.map((r) => r.method), [
      'qiniuBackupList',
      'qiniuBackupList',
      'qiniuBackupWrite',
      'qiniuBackupList',
    ]);
    for (final call in cloud.qiniuRequests) {
      expect(call.config, fields(manual));
    }
    for (final raw in [
      cloud.documents.values.join(),
      cloud.qiniu.values.single,
    ]) {
      for (final value in fields(manual).values) {
        expect(raw, isNot(contains(value)));
      }
    }
  });

  for (final documents in [true, false]) {
    for (final defaultUploadsFirst in [true, false]) {
      test(
        'manual Qiniu setup wins concurrent installation defaults on ${documents ? 'Documents' : 'CloudKit'} (defaults upload first: $defaultUploadsFirst)',
        () async {
          Future<void> sync(VaultController vault) =>
              documents ? vault.syncDocuments() : vault.sync();
          await mac.setup(password);
          await sync(mac);
          if (documents) {
            await phone.bootstrapFromDocuments();
          } else {
            await phone.bootstrapFromCloud();
          }
          await phone.unlock(password);
          await sync(phone);
          mac = await reopenWithInstallerRecord('mac', mac);
          expect(await mac.qiniuConfig(), isNull);
          await configure(phone, manual);
          final first = defaultUploadsFirst ? mac : phone;
          final second = defaultUploadsFirst ? phone : mac;
          for (final device in [first, second, first, second]) {
            await sync(device);
          }
          for (final device in [mac, phone]) {
            expect(fields((await device.qiniuConfig())!), fields(manual));
            device.lock();
            await device.unlock(password);
            expect(fields((await device.qiniuConfig())!), fields(manual));
          }
        },
      );
    }
  }

  test('new devices require explicit recovery credentials and retain them only after unlocking the backup', () async {
    cloud.acceptedQiniuSecrets.add(initial.secretKey);
    await mac.setup(password);
    await configure(mac, manual);
    await mac.createQiniuBackup();

    final file = File('${directory.path}/phone/vault-v1.json');
    expect(await phone.qiniuConfig(), isNull);
    final requests = cloud.qiniuRequests.length;
    await expectLater(
      phone.listQiniuBackups(),
      throwsA(
        isA<VaultException>().having(
          (e) => e.code,
          'code',
          'qiniu_unconfigured',
        ),
      ),
    );
    expect(cloud.qiniuRequests, hasLength(requests));
    await configure(phone, initial);
    final snapshot = (await phone.listQiniuBackups()).single.id;
    expect(cloud.qiniuRequests.last.config, fields(initial));
    expect(await file.exists(), isFalse);
    final secondProcess = cloud.device(file.parent, 'separate-before-recovery');
    await secondProcess.initialize();
    expect(await secondProcess.qiniuConfig(), isNull);
    secondProcess.dispose();

    await phone.bootstrapFromBackup(snapshot);
    expect(cloud.qiniuRequests.last.method, 'qiniuBackupRead');
    expect(cloud.qiniuRequests.last.config, fields(initial));
    expect(await file.exists(), isFalse);
    await expectLater(
      phone.unlock('invalid master'),
      throwsA(isA<VaultException>()),
    );
    expect(await file.exists(), isFalse);
    await phone.unlock(password);
    expect(fields((await phone.qiniuConfig())!), fields(initial));
    await phone.createQiniuBackup();
    expect(cloud.qiniuRequests.last.config, fields(initial));
    phone.lock();
    await phone.unlock(password);
    expect(fields((await phone.qiniuConfig())!), fields(initial));
  });

  test('the latest independent Qiniu snapshot restores configuration and voice without iCloud', () async {
    await setupPhone();
    await qiniuSetup(phone);
    final accountId = VaultAccount.newId();
    await phone.saveAccount(account(accountId, 'historical credential'));
    final bytes = List.generate(268000, (n) => n % 251);
    final clip = VaultVoiceClip(
      id: VaultVoiceClip.newId(),
      bytes: bytes,
      mimeType: 'audio/mp4',
      durationMs: 34000,
    );
    final when = DateTime.utc(2026, 1, 1);
    final note = await phone.saveNote(
      VaultNote(
        id: VaultNote.newId(),
        createdAt: when,
        updatedAt: when,
        title: 'test private voice',
        voiceClips: [clip],
      ),
    );
    await phone.createQiniuBackup();
    final first = (await phone.listQiniuBackups()).single.id;
    final firstCipher = cloud.qiniu.values.single;
    await phone.saveAccount(account(accountId, 'later credential'));
    await phone.saveNote(note.copyWith(voiceClips: []));
    await phone.syncDocuments();
    for (final secret in [
      'only-in-test-qiniu-secret',
      'test private voice',
      'historical credential',
      base64.encode(bytes.sublist(0, 40)),
    ]) {
      expect(firstCipher.contains(secret), isFalse);
      expect(
        (await File(
          '${directory.path}/phone/vault-v1.json',
        ).readAsString()).contains(secret),
        isFalse,
      );
      expect(cloud.documents.values.join().contains(secret), isFalse);
    }
    await phone.restoreBackup(first, noteId: note.id);
    expect(phone.notes.single.voiceClips.single.bytes, bytes);
    expect(phone.accounts.single.password, 'later credential');
    await phone.restoreBackup(first, accountId: accountId);
    expect(phone.accounts.single.password, 'historical credential');
    cloud.documents.clear();
    cloud.backups.clear();
    cloud.cloudKitUnavailable = true;
    cloud.calls.clear();
    await qiniuSetup(mac, secret: 'invalid');
    await expectLater(mac.listQiniuBackups(), throwsA(isA<VaultException>()));
    final dataFile = File('${directory.path}/mac/vault-v1.json');
    expect(await dataFile.exists(), false);
    await qiniuSetup(mac);
    await mac.bootstrapFromBackup(first);
    await expectLater(
      mac.unlock('wrong master'),
      throwsA(isA<VaultException>()),
    );
    expect(await dataFile.exists(), false);
    await mac.unlock(password);
    expect((await mac.qiniuConfig())?.secretKey, 'only-in-test-qiniu-secret');
    expect(mac.accounts.single.password, 'historical credential');
    expect(mac.notes.single.voiceClips.single.bytes, bytes);
    expect(
      cloud.calls.any(
        (c) =>
            c.startsWith('document') ||
            c.startsWith('cloud') ||
            c.startsWith('backup'),
      ),
      isFalse,
    );
    mac.lock();
    expect(await mac.qiniuConfig(), null);
    expect(mac.notes, isEmpty);
    await expectLater(qiniuSetup(mac), throwsA(isA<VaultException>()));
    await mac.unlock(password);
    await mac.syncDocuments();
    expect(cloud.documents, isNotEmpty);
    await phone.saveNote(phone.notes.single.copyWith(voiceClips: []));
    await phone.createQiniuBackup();
    final replacement = (await phone.listQiniuBackups()).single;
    expect(replacement.id, isNot(first));
    expect(cloud.qiniu.values.single.length, lessThan(firstCipher.length ~/ 2));
    await expectLater(
      phone.previewBackupContents(first),
      throwsA(isA<VaultException>()),
    );
  });

  test('Qiniu listing authenticates the latest legacy snapshot before pruning that vault only', () async {
    await setupPhone();
    await qiniuSetup(phone);
    await phone.createQiniuBackup();
    final original = cloud.qiniu.values.single;
    final oldId = cloud.qiniu.keys.single;
    await mac.setup(password);
    await qiniuSetup(mac);
    await mac.createQiniuBackup();
    final otherId = cloud.qiniu.keys.last;
    final latest = cloud.stageQiniu(original);
    cloud.qiniuRequests.clear();
    cloud.refuseQiniuPrune = true;
    final pending = (await phone.listQiniuBackups()).single;
    expect(pending.id, endsWith(latest));
    expect(pending.notice, isNotEmpty);
    expect(cloud.qiniu, contains(oldId));
    expect(cloud.qiniuRequests.map((r) => r.method), [
      'qiniuBackupList',
      'qiniuBackupRead',
      'qiniuBackupPrune',
    ]);
    cloud.refuseQiniuPrune = false;
    expect((await phone.listQiniuBackups()).single.id, pending.id);
    expect(cloud.qiniu.keys, [otherId, latest]);

    final bad = Map.of(jsonDecode(original) as Map<String, dynamic>);
    final bytes = base64.decode(bad['body'] as String);
    bytes[bytes.length - 1] ^= 1;
    bad['body'] = base64.encode(bytes);
    final badId = cloud.stageQiniu(jsonEncode(bad));
    cloud.qiniuRequests.clear();
    final duplicates = await phone.listQiniuBackups();
    expect(duplicates, hasLength(2));
    expect(duplicates.first.notice, isNotEmpty);
    expect(cloud.qiniuRequests.map((r) => r.method), ['qiniuBackupList']);
    await expectLater(
      phone.previewBackup(duplicates.first.id),
      throwsA(isA<VaultException>()),
    );
    await expectLater(phone.createQiniuBackup(), throwsA(isA<VaultException>()));
    expect(cloud.qiniu.keys, [otherId, latest, badId]);
    expect((await mac.listQiniuBackups()).single.id, endsWith(otherId));
  });

  test('concurrent encrypted Qiniu settings and voice folder sync converge without losing either backup configuration', () async {
    await setupPhone();
    final when = DateTime.utc(2026, 1, 1);
    final clip = VaultVoiceClip(
      id: VaultVoiceClip.newId(),
      bytes: [23, 65, 87],
      mimeType: 'audio/mp4',
      durationMs: 1700,
    );
    await phone.saveNote(
      VaultNote(
        id: VaultNote.newId(),
        createdAt: when,
        updatedAt: when,
        title: 'talk',
        voiceClips: [clip],
      ),
    );
    await qiniuSetup(phone);
    await phone.syncDocuments();
    await mac.bootstrapFromDocuments();
    await mac.unlock(password);
    expect(mac.notes.single.voiceClips.single.bytes, clip.bytes);
    expect((await mac.qiniuConfig())?.accessKey, 'only-in-test-access');
    await qiniuSetup(mac, secret: 'mac edit');
    await qiniuSetup(phone, secret: 'phone edit');
    await mac.syncDocuments();
    await phone.syncDocuments();
    await mac.syncDocuments();
    for (final v in [mac, phone]) {
      expect(
        {
          (await v.qiniuConfig())!.secretKey,
          ...v.qiniuConfigConflicts.map((x) => x.secretKey),
        },
        {'mac edit', 'phone edit'},
      );
    }
    await mac.clearQiniuConfig();
    await mac.syncDocuments();
    await phone.syncDocuments();
    expect(await phone.qiniuConfig(), null);
    expect(phone.qiniuConfigConflicts, isEmpty);
    expect(await mac.qiniuConfig(), null);
    expect(mac.notes.single.voiceClips.single.id, clip.id);
  });

  test('a legacy installer credential cannot authorize requests or reappear in a new backup', () async {
    await mac.setup(password);
    expect(await mac.qiniuConfig(), isNull);
    mac = await reopenWithInstallerRecord('mac', mac);
    expect(await mac.qiniuConfig(), isNull);
    expect(mac.qiniuConfigConflicts, isEmpty);
    for (final request in [
      () async {
        await mac.listQiniuBackups();
      },
      mac.createQiniuBackup,
    ]) {
      await expectLater(
        request(),
        throwsA(
          isA<VaultException>().having(
            (e) => e.code,
            'code',
            'qiniu_unconfigured',
          ),
        ),
      );
    }
    expect(cloud.qiniuRequests, isEmpty);
    await mac.createBackup();
    final snapshot = (await mac.listBackups()).single.id;
    await phone.bootstrapFromBackup(snapshot);
    await phone.unlock(password);
    final restored = jsonDecode(
      await File('${directory.path}/phone/vault-v1.json').readAsString(),
    );
    expect(restored['records'], isEmpty);
    expect(await phone.qiniuConfig(), isNull);
    // Entering even those same values explicitly is a user-owned setting.
    await configure(mac, initial);
    mac.lock();
    await mac.unlock(password);
    expect(fields((await mac.qiniuConfig())!), fields(initial));
  });

  test('个人 AI 初始配置解锁后仅导入一次，手动配置在离线合并中优先', () async {
    await setupPhone();
    await phone.syncDocuments();
    await mac.bootstrapFromDocuments();
    cloud.personalAiKeys['mac'] = 'synthetic-install-key';
    expect(await mac.applyPersonalAiConfig(), isFalse);
    expect(cloud.personalAiKeys, contains('mac'));
    await mac.unlock(password);
    expect(await mac.applyPersonalAiConfig(), isTrue);
    expect(await mac.applyPersonalAiConfig(), isFalse);
    expect(cloud.personalAiKeys, isEmpty);
    final seeded = (await mac.aiProviderConfig())!;
    expect(seeded.baseUrl, AiProviderConfig.defaults.baseUrl);
    expect(seeded.apiKey, 'synthetic-install-key');
    expect(
      await File('${directory.path}/mac/vault-v1.json').readAsString(),
      isNot(contains(seeded.apiKey)),
    );
    const manual = AiProviderConfig(
      provider: 'custom',
      baseUrl: 'https://custom.example/v1',
      model: 'test',
      apiKey: 'test-user-key',
    );
    await phone.saveAiProviderConfig(manual);
    cloud.personalAiKeys['phone'] = 'another-install-key';
    expect(await phone.applyPersonalAiConfig(), isFalse);
    expect(cloud.personalAiKeys, isEmpty);
    await mac.syncDocuments();
    await phone.syncDocuments();
    await mac.syncDocuments();
    for (final device in [phone, mac]) {
      expect((await device.aiProviderConfig())!.apiKey, manual.apiKey);
      expect((await device.aiProviderConfig())!.baseUrl, manual.baseUrl);
    }
  });

  test('AI 厂商配置加密保存，同库设备可读取，锁定后不可访问', () async {
    await setupPhone();
    expect(await phone.aiProviderConfig(), isNull);
    const config = AiProviderConfig(
      provider: '测试厂商',
      model: 'test-model',
      baseUrl: 'https://provider.example/v1',
      apiKey: 'synthetic-key-for-test',
    );
    await phone.saveAiProviderConfig(config);
    expect(
      await File('${directory.path}/phone/vault-v1.json').readAsString(),
      isNot(contains(config.apiKey)),
    );
    await phone.syncDocuments();
    await mac.bootstrapFromDocuments();
    await mac.unlock(password);
    final synced = (await mac.aiProviderConfig())!;
    expect(
      [synced.provider, synced.model, synced.baseUrl, synced.apiKey],
      [config.provider, config.model, config.baseUrl, config.apiKey],
    );
    expect(await mac.qiniuConfig(), isNull);
    await expectLater(
      mac.saveAiProviderConfig(
        const AiProviderConfig(
          provider: 'bad',
          baseUrl: 'http://insecure.invalid',
          model: 'm',
          apiKey: 'x',
        ),
      ),
      throwsA(isA<VaultException>()),
    );
    mac.lock();
    await expectLater(mac.aiProviderConfig(), throwsA(isA<VaultException>()));
    await expectLater(
      mac.saveAiProviderConfig(config),
      throwsA(isA<VaultException>()),
    );
  });

  test('authenticated service records in old snapshots round-trip without being exposed as accounts or backup settings', () async {
    await setupPhone();
    final login = account(VaultAccount.newId(), 'unrelated password');
    await phone.saveAccount(login);
    final file = File('${directory.path}/phone/vault-v1.json');
    final disk = jsonDecode(await file.readAsString());
    final header = jsonDecode(disk['header']['payload']);
    final vaultId = header['id'];
    final aes = crypt.AesGcm.with256bits();
    Future<List<int>> open(String cipher, crypt.SecretKey key, String aad) =>
        aes.decrypt(
          crypt.SecretBox.fromConcatenation(
            base64.decode(cipher),
            nonceLength: 12,
            macLength: 16,
          ),
          secretKey: key,
          aad: utf8.encode(aad),
        );
    final wrapping = crypt.SecretKey(
      sha256.convert(utf8.encode("${header['salt']}:$password")).bytes,
    );
    final key = crypt.SecretKey(
      await open(header['pass'], wrapping, '$vaultId/master'),
    );
    Future<String> seal(Object body, String aad) async => base64.encode(
      (await aes.encrypt(
        utf8.encode(jsonEncode(body)),
        secretKey: key,
        aad: utf8.encode(aad),
      )).concatenation(),
    );
    final oldId = VaultAccount.newId();
    final oldService = {
      'kind': 'service',
      'id': oldId,
      'service': 'ai',
      'values': {
        'provider': 'old',
        'baseUrl': 'https://test.invalid',
        'apiKey': 'fake-retired-key',
        'model': 'example',
      },
    };
    final records = <String, dynamic>{
      for (final entry in (disk['records'] as Map).entries)
        entry.key as String: entry.value['payload'],
    };
    records[oldId] = await seal(oldService, '$vaultId/account/$oldId');
    cloud.backups['old-version'] = jsonEncode({
      'format': 1,
      'header': disk['header']['payload'],
      'body': await seal(records, '$vaultId/snapshot'),
    });

    await mac.bootstrapFromBackup('old-version');
    await mac.unlock(password);
    expect(mac.accounts.single.id, login.id);
    expect(await mac.qiniuConfig(), null);
    await mac.syncDocuments();
    await phone.syncDocuments();
    await phone.restoreBackup('old-version');
    await qiniuSetup(phone);
    await phone.clearQiniuConfig();
    await phone.createBackup();
    final newVersion = cloud.backups.keys.last;
    final envelope = jsonDecode(cloud.backups[newVersion]!);
    final roundTripped = jsonDecode(
      utf8.decode(await open(envelope['body'], key, '$vaultId/snapshot')),
    );
    expect(
      jsonDecode(
        utf8.decode(
          await open(roundTripped[oldId], key, '$vaultId/account/$oldId'),
        ),
      ),
      oldService,
    );
    expect(cloud.backups[newVersion], isNot(contains('fake-retired-key')));
    expect(phone.accounts.single.password, 'unrelated password');
  });

  test('自备恢复密钥经过格式校验，空值或无效密钥不会创建保险箱', () async {
    final code = base64Url.encode(List.generate(32, (i) => i)).substring(0, 43);
    for (final input in [
      '',
      '   ',
      code.substring(1),
      '${code}AA',
      '${code.substring(0, 42)}B', // Non-canonical trailing bits.
      '${code.substring(0, 42)}+',
      '${code.substring(0, 42)}字',
      'A' * 43,
      base64Url.encode(List.filled(32, 7)),
    ]) {
      await expectLater(
        phone.setup(password, recoveryCode: input),
        throwsA(isA<VaultException>()),
      );
    }
    await expectLater(
      phone.setup(code, recoveryCode: code),
      throwsA(isA<VaultException>()),
    );
    expect(phone.hasVault, isFalse);
    expect(phone.unlocked, isFalse);
    expect(
      await File('${directory.path}/phone/vault-v1.json').exists(),
      isFalse,
    );
    final generated = await phone.setup(password);
    expect(generated, matches(r'^[A-Za-z0-9_-]{43}$'));
    expect(base64Url.decode(base64Url.normalize(generated)), hasLength(32));
    expect(generated, isNot(await mac.setup(password)));
  });

  test('手动输入系统生成的 43 位密钥仍会创建独立保险箱', () async {
    final code = await phone.setup(password);
    await phone.savePlatform(examplePlatform);
    expect(await mac.setup(password, recoveryCode: code), code);
    expect(mac.navigationVaultId, isNot(phone.navigationVaultId));
    expect(mac.platforms, isEmpty);
    mac.lock();
    await mac.recover(code, 'reset');
    expect(mac.unlocked, isTrue);
  });

  test('手动恢复密钥与系统生成的密钥格式兼容，可在另一台设备上恢复备份', () async {
    final padded = base64Url.encode(List.generate(32, (i) => 255 - i));
    final code = padded.substring(0, 43);
    expect(await phone.setup(password, recoveryCode: '  $padded\n'), code);
    await phone.savePlatform(examplePlatform);
    await phone.saveAccount(account(VaultAccount.newId(), 'preserved'));
    await phone.createBackup();
    final backup = (await phone.listBackups()).single.id;
    final disk = File('${directory.path}/phone/vault-v1.json');
    expect(await disk.readAsString(), isNot(contains(code)));
    expect(cloud.backups[backup], isNot(contains(code)));
    phone.lock();
    final wrong = base64Url.encode(List.generate(32, (i) => i));
    await expectLater(
      phone.recover(wrong, 'reset'),
      throwsA(isA<VaultException>()),
    );
    expect(phone.unlocked, isFalse);
    await phone.recover(code, 'new-master');
    phone.lock();
    await phone.unlock('new-master');
    expect(phone.accounts.single.password, 'preserved');
    await mac.bootstrapFromBackup(backup);
    await mac.recover(code, 'another-master');
    expect(mac.accounts.single.password, 'preserved');
    mac.lock();
    await mac.unlock('another-master');
  });

  test('one-character master password rotation syncs, preserves recovery and historical backups', () async {
    await expectLater(phone.setup(''), throwsA(isA<VaultException>()));
    final recovery = await phone.setup('1');
    await phone.savePlatform(examplePlatform);
    await phone.saveAccount(account(VaultAccount.newId(), 'retained password'));
    await phone.setBiometricEnabled(true);
    await phone.syncDocuments();
    await mac.bootstrapFromDocuments();
    await mac.unlock('1');
    await mac.syncDocuments();
    await phone.createBackup();
    final backup = (await phone.listBackups()).single.id;

    final disk = File('${directory.path}/phone/vault-v1.json');
    final original = await disk.readAsString();
    for (final invalid in [('wrong', 'x'), ('1', ''), ('1', '中')]) {
      await expectLater(
        phone.changeMasterPassword(invalid.$1, invalid.$2),
        throwsA(isA<VaultException>()),
      );
    }
    expect(await disk.readAsString(), original);
    await phone.changeMasterPassword('1', ' ');
    expect(
      jsonDecode(await disk.readAsString())['records'],
      jsonDecode(original)['records'],
    );
    expect(phone.biometricEnabled, isTrue);
    expect(phone.accounts.single.password, 'retained password');
    await phone.syncDocuments();
    await mac.syncDocuments();
    mac.lock();
    await expectLater(mac.unlock('1'), throwsA(isA<VaultException>()));
    await mac.unlock(' ');
    expect(mac.accounts.single.password, 'retained password');

    phone.lock();
    await expectLater(
      phone.changeMasterPassword(' ', 'x'),
      throwsA(isA<VaultException>()),
    );
    await phone.unlockBiometric();
    expect(phone.accounts.single.password, 'retained password');
    phone.lock();
    await phone.recover(recovery, 'x');
    phone.lock();
    await phone.unlock('x');

    final archived = cloud.device(
      Directory('${directory.path}/archive'),
      'archive',
    );
    await archived.initialize();
    await archived.bootstrapFromBackup(backup);
    await expectLater(archived.unlock(' '), throwsA(isA<VaultException>()));
    await archived.unlock('1');
    expect(archived.accounts.single.password, 'retained password');
  });

  test('new passwords use ASCII and the 1.1.4 wrapper opens unchanged from all imports', () async {
    expect(isPrintablePassword(''), isTrue);
    final ascii = String.fromCharCodes(List.generate(95, (i) => 32 + i));
    expect(isPrintablePassword(ascii), isTrue);
    for (final invalid in [
      '\u0000',
      '\t',
      '\n',
      '\r',
      '\u007f',
      '\u00a0',
      'é',
      '密',
      'Ａ',
      '🔑',
    ]) {
      expect(isPrintablePassword('ordinary${invalid}space'), isFalse);
      await expectLater(
        phone.setup('twelve or more$invalid'),
        throwsA(isA<VaultException>()),
      );
    }
    expect(phone.hasVault, isFalse);
    await expectLater(phone.setup(''), throwsA(isA<VaultException>()));
    final recovery = await setupPhone();
    final id = VaultAccount.newId();
    final forged = account(id, '假冒的旧密码');
    await expectLater(
      phone.saveAccount(forged, baseline: forged),
      throwsA(isA<VaultException>()),
    );
    await phone.saveAccount(account(id, ''));
    await phone.saveAccount(account(id, ascii));
    await expectLater(
      phone.saveAccount(account(id, 'different\nsecret')),
      throwsA(isA<VaultException>()),
    );
    expect(phone.accounts.single.password, ascii);
    await expectLater(
      phone.recover(recovery, 'unacceptable 密码'),
      throwsA(isA<VaultException>()),
    );
    await phone.createBackup();
    await phone.syncDocuments();
    await phone.sync();
    final backup = (await phone.listBackups()).single.id;
    final original = cloud.rows['header']!['payload']!;
    expect(
      base64.decode(jsonDecode(original)['auth'] as String),
      hasLength(29),
    );
    final imports = <String, Future<void> Function(VaultController)>{
      'drive': (device) => device.bootstrapFromDocuments(),
      'cloud': (device) => device.bootstrapFromCloud(),
      'snapshot': (device) => device.bootstrapFromBackup(backup),
    };
    for (final entry in imports.entries) {
      final dir = Directory('${directory.path}/import-${entry.key}');
      final device = cloud.device(dir, 'import-${entry.key}');
      await device.initialize();
      await entry.value(device);
      await device.unlock(password);
      expect(device.accounts.single.password, ascii);
      final stored = jsonDecode(
        await File('${dir.path}/vault-v1.json').readAsString(),
      );
      expect(stored['header']['payload'], original);
    }
  });

  for (final documents in [true, false]) {
    test(
      'six independent devices converge after offline edits, deletions and concurrent platform renames (${documents ? 'Drive' : 'CloudKit'})',
      () async {
        const names = [
          'phone',
          'mac',
          'mac-2',
          'phone-2',
          'phone-3',
          'phone-4',
        ];
        final devices = [phone, mac];
        for (final name in names.skip(2)) {
          final device = cloud.device(
            Directory('${directory.path}/$name'),
            name,
          );
          await device.initialize();
          devices.add(device);
        }
        Future<void> sync(VaultController device) =>
            documents ? device.syncDocuments() : device.sync();
        Future<void> bootstrap(VaultController device) => documents
            ? device.bootstrapFromDocuments()
            : device.bootstrapFromCloud();
        final independent = [for (final _ in names) VaultAccount.newId()];
        final shared = VaultAccount.newId();
        final removed = VaultAccount.newId();
        final empty = VaultPlatform(
          id: VaultPlatform.newId(),
          name: 'empty platform',
        );
        await setupPhone();
        await phone.savePlatform(empty);
        for (final id in [...independent, shared, removed]) {
          await phone.saveAccount(account(id, 'base'));
        }
        await sync(phone);
        for (final device in devices.skip(1)) {
          await bootstrap(device);
          await device.unlock(password);
        }
        if (documents) {
          for (final name in names) {
            cloud.isolatedDocuments[name] = Map.of(cloud.documents);
          }
        }
        final assetIds = [for (final _ in names) VaultAsset.newId()];
        final emptyIds = <String>[];
        for (var i = 0; i < devices.length; i++) {
          final device = devices[i];
          await device.saveAccount(account(independent[i], 'independent-$i'));
          await device.saveAccount(
            VaultAccount(
              id: shared,
              platformId: examplePlatform.id,
              password: 'shared-$i',
              otpauthUri: 'otp-$i',
              assets: [
                VaultAsset(
                  id: assetIds[i],
                  name: 'asset-$i',
                  expiresAt: DateTime(2090 - i * 9, 1, 1),
                ),
              ],
            ),
          );
          if (i == 0) {
            await device.deleteAccount(removed);
          } else if (i <= 3) {
            await device.saveAccount(account(removed, 'after-delete-$i'));
          }
          if (i <= 2) {
            await device.savePlatform(
              VaultPlatform(id: examplePlatform.id, name: 'rename-$i'),
            );
          }
          final newEmpty = VaultPlatform(
            id: VaultPlatform.newId(),
            name: 'new-empty-$i',
          );
          emptyIds.add(newEmpty.id);
          await device.savePlatform(newEmpty);
          if (documents) {
            await sync(device); // The device sees only its isolated replica.
          }
        }
        // A deletion can arrive after other devices have uploaded their edits.
        const reconnect = [5, 2, 1, 0, 4, 3];
        if (documents) {
          // Pairs see overlapping subsets and independently generate joins before
          // either the other pairs' edits or their generated copies have arrived.
          final isolated = [
            for (final name in names) Map.of(cloud.isolatedDocuments[name]!),
          ];
          for (final i in reconnect) {
            cloud.isolatedDocuments[names[i]]!.addAll(
              isolated[(i + 1) % names.length],
            );
            await sync(devices[i]);
          }
          for (final name in names.reversed) {
            cloud.documents.addAll(cloud.isolatedDocuments[name]!);
          }
          cloud.isolatedDocuments.clear();
        }
        for (final i in reconnect) {
          await sync(devices[i]);
        }
        for (final i in reconnect.reversed) {
          await sync(devices[i]);
        }
        Map<String, String> fingerprint(VaultController d) => {
          for (final a in d.accounts)
            a.id: jsonEncode([
              a.platformId,
              a.platform,
              a.label,
              a.password,
              a.otpauthUri,
              for (final x in a.assets)
                [x.id, x.name, x.expiresAt?.toIso8601String()],
            ]),
        };
        final expected = fingerprint(phone);
        final totalVersions = documents
            ? cloud.documents.length
            : cloud.version;
        for (final device in devices) {
          expect(
            device.platforms.map((p) => p.id),
            unorderedEquals([examplePlatform.id, empty.id, ...emptyIds]),
          );
          final parent = device.platforms.singleWhere(
            (p) => p.id == examplePlatform.id,
          );
          expect(parent.name, isIn(['rename-0', 'rename-1', 'rename-2']));
          expect(
            device.accounts.every(
              (a) => a.platformId == parent.id && a.platform == parent.name,
            ),
            isTrue,
          );
          expect(fingerprint(device), expected);
          expect(device.accounts, hasLength(15));
          for (var i = 0; i < names.length; i++) {
            expect(
              device.accounts
                  .singleWhere((a) => a.id == independent[i])
                  .password,
              'independent-$i',
            );
            final one = device.accounts.singleWhere(
              (a) => a.password == 'shared-$i',
            );
            expect(one.otpauthUri, 'otp-$i');
            expect(one.assets.single.id, assetIds[i]);
            expect(one.assets.single.name, 'asset-$i');
            expect(one.assets.single.expiresAt, DateTime(2090 - i * 9, 1, 1));
          }
          expect(device.accounts.any((a) => a.id == removed), isFalse);
          expect(
            device.accounts
                .where((a) => a.password.startsWith('after-delete-'))
                .map((a) => a.password),
            unorderedEquals([
              'after-delete-1',
              'after-delete-2',
              'after-delete-3',
            ]),
          );
          await sync(device);
          expect(fingerprint(device), expected);
        }
        expect(
          documents ? cloud.documents.length : cloud.version,
          totalVersions,
        );
      },
    );
  }
  test('download status bypasses blocked iCloud reads and cancelling never stages a late import', () async {
    await setupPhone();
    await phone.syncDocuments();
    final started = cloud.documentReadStarted = Completer<void>();
    final readGate = cloud.documentReadGate = Completer<void>();
    final request = mac.bootstrapFromDocuments();
    await started.future;
    expect(mac.pendingImport, isFalse);
    cloud.downloadMetadata = {
      'total': 10,
      'ready': 3,
      'downloading': 5,
      'discovering': false,
    };
    final before = cloud.calls.length;
    final poll = mac.documentsDownloadStatus();
    final samePoll = mac.documentsDownloadStatus();
    expect(await poll.timeout(const Duration(seconds: 2)), (
      total: 10,
      ready: 3,
      downloading: 5,
      discovering: false,
    ));
    expect(await samePoll, await poll);
    expect(cloud.calls.skip(before), ['documentDownloadStatus']);
    cloud.downloadMetadata = null;
    expect(await mac.documentsDownloadStatus(), (
      total: 0,
      ready: 0,
      downloading: 0,
      discovering: true,
    ));
    mac.cancelPendingImport();
    final cancelled = expectLater(
      request,
      throwsA(
        isA<VaultException>().having((e) => e.code, 'code', 'import_cancelled'),
      ),
    );
    readGate.complete();
    await cancelled;
    expect(mac.pendingImport, isFalse);
    expect(mac.hasVault, isFalse);
    await mac.bootstrapFromDocuments();
    expect(mac.pendingImport, isTrue);
    await mac.unlock(password);
    expect(mac.platforms.single.id, examplePlatform.id);
  });

  test('only missing synchronized dependencies or header are retryable during new-device download', () async {
    final id = VaultAccount.newId();
    await setupPhone();
    await phone.saveAccount(account(id, 'original'));
    await phone.syncDocuments();
    await phone.saveAccount(account(id, 'updated'));
    await phone.syncDocuments();
    final complete = Map.of(cloud.documents);
    final accountHead = complete.values
        .map((v) => jsonDecode(v) as List)
        .firstWhere(
          (node) => node[2] == 'record-$id' && (node[3] as List).isNotEmpty,
        );
    final pending = throwsA(
      isA<VaultException>().having((e) => e.code, 'code', 'folder_downloading'),
    );
    cloud.documents.remove((accountHead[3] as List).first);
    await expectLater(mac.bootstrapFromDocuments(), pending);
    expect(mac.pendingImport, isFalse);
    cloud.documents
      ..clear()
      ..addAll(complete)
      ..removeWhere((_, value) => (jsonDecode(value) as List)[2] == 'header');
    await expectLater(mac.bootstrapFromDocuments(), pending);
    cloud.documents.clear();
    await expectLater(
      mac.bootstrapFromDocuments(),
      throwsA(
        isA<VaultException>().having(
          (e) => e.code,
          'code',
          'cloud_vault_not_found',
        ),
      ),
    );
    cloud.documents
      ..addAll(complete)
      ..['0' * 64] = 'wrong hash';
    await expectLater(
      mac.bootstrapFromDocuments(),
      throwsA(
        isA<VaultException>().having(
          (e) => e.code,
          'code',
          isNot('folder_downloading'),
        ),
      ),
    );
    expect(mac.hasVault, isFalse);
    cloud.documents
      ..clear()
      ..addAll(complete);
    await mac.bootstrapFromDocuments();
    await mac.unlock(password);
    expect(mac.accounts.single.password, 'updated');
  });

  test('managed Drive backups recover and guard Apple ID changes despite a CloudKit 500', () async {
    await setupPhone();
    final id = VaultAccount.newId();
    await phone.saveAccount(account(id, 'drive-only backup'));
    cloud.cloudKitUnavailable = true;
    await expectLater(phone.sync(), throwsA(isA<VaultException>()));
    cloud.calls.clear();
    await phone.createBackup();
    final backup = (await mac.listBackups()).single.id;
    await mac.bootstrapFromBackup(backup);
    await mac.unlock(password);
    expect(mac.accounts.single.password, 'drive-only backup');
    await phone.deleteAccount(id);
    await phone.restoreBackup(backup);
    expect(phone.accounts.single.id, id);
    mac.lock();
    expect(mac.canUnlockWithCloudPassword, isFalse);
    expect(mac.canUnlockWithDocumentsPassword, isFalse);
    expect(cloud.calls.contains('cloudAccount'), isFalse);
    expect(cloud.rows, isEmpty);
    expect(cloud.documents, isEmpty);
    cloud.driveIdentity = 'switched';
    await expectLater(phone.createBackup(), throwsA(isA<VaultException>()));
    await expectLater(phone.listBackups(), throwsA(isA<VaultException>()));
    expect(cloud.backups, hasLength(1));
  });

  test('an open editor preserves a background update or deletion without losing the edited assets and OTP', () async {
    await setupPhone();
    final id = VaultAccount.newId();
    await phone.saveAccount(account(id, 'original'));
    await phone.syncDocuments();
    await mac.bootstrapFromDocuments();
    await mac.unlock(password);
    final baseline = mac.accounts.single;
    final assetId = VaultAsset.newId();
    final edited = VaultAccount(
      id: id,
      platformId: examplePlatform.id,
      password: 'local form',
      otpauthUri: 'local-otp',
      assets: [VaultAsset(id: assetId, name: 'local asset')],
    );
    await phone.saveAccount(account(id, 'background update'));
    await phone.syncDocuments();
    await mac.syncDocuments();
    final copies = <VaultAccount>[];
    await mac.saveAccount(
      edited,
      baseline: baseline,
      onConflictCopy: copies.add,
    );
    await mac.saveAccount(
      edited,
      baseline: baseline,
      onConflictCopy: copies.add,
    );
    expect(mac.accounts, hasLength(2));
    expect(copies.first.id, copies.last.id);
    expect(copies.first.otpauthUri, 'local-otp');
    expect(copies.first.assets.single.id, assetId);
    expect(
      mac.accounts.singleWhere((a) => a.id == id).password,
      'background update',
    );
    await mac.syncDocuments();
    await phone.syncDocuments();
    final openOnPhone = phone.accounts.singleWhere((a) => a.id == id);
    for (final account in mac.accounts.toList()) {
      await mac.deleteAccount(account.id);
    }
    await mac.deletePlatform(examplePlatform.id);
    await mac.syncDocuments();
    await phone.syncDocuments();
    expect(phone.platforms, isEmpty);
    await phone.saveAccount(openOnPhone, baseline: openOnPhone);
    expect(phone.accounts, isEmpty);
    await phone.saveAccount(
      edited,
      baseline: openOnPhone,
      onConflictCopy: copies.add,
    );
    expect(phone.accounts.single.id, isNot(id));
    expect(phone.accounts.single.assets.single.id, assetId);
    expect(phone.platforms.single.id, examplePlatform.id);
  });

  test('application container opens a second device without a picker or CloudKit and preserves account identity', () async {
    cloud.identity = ''; // No CloudKit account lookup is required.
    final recovery = await setupPhone();
    final id = VaultAccount.newId();
    await phone.saveAccount(account(id, 'synced using the app container'));
    await phone.syncDocuments();
    expect(await phone.documentsStatus(), (isCloud: true, uploaded: true));
    await mac.bootstrapFromDocuments();
    await mac.unlock(password);
    expect(mac.accounts.single.password, 'synced using the app container');
    mac.lock();
    expect(mac.canUnlockWithDocumentsPassword, isTrue);
    expect(mac.canUnlockWithFolderPassword, isFalse);
    expect(mac.canUnlockWithCloudPassword, isFalse);
    await phone.recover(recovery, newPassword);
    await phone.syncDocuments();
    await mac.unlockWithDocumentsPassword(newPassword);
    await mac.saveAccount(account(id, 'pending edit after switching Apple ID'));
    final saved = Map.of(cloud.documents);
    cloud.driveIdentity = 'another-drive';
    await expectLater(mac.syncDocuments(), throwsA(isA<VaultException>()));
    expect(cloud.documents, saved);
    expect(
      cloud.calls.where(
        (m) => [
          'folderSelect',
          'folderRead',
          'folderWrite',
          'cloudAccount',
          'cloudPut',
        ].contains(m),
      ),
      isEmpty,
    );
    expect(cloud.rows, isEmpty);
    expect(cloud.folder, isEmpty);
  });

  test('switching file transports copies encrypted revisions only to the chosen replica', () async {
    await setupPhone();
    final id = VaultAccount.newId();
    await phone.saveAccount(account(id, 'initial'));
    await phone.syncFolder();
    phone.lock();
    expect(phone.canUnlockWithFolderPassword, isTrue);
    expect(phone.canUnlockWithDocumentsPassword, isFalse);
    await phone.unlock(password);
    await phone.syncDocuments();
    expect(cloud.folder, cloud.documents);
    final selectedBefore = Map.of(cloud.folder);
    await mac.bootstrapFromDocuments();
    await mac.unlock(password);
    await mac.saveAccount(account(id, 'document-only edit'));
    await mac.syncDocuments();
    expect(cloud.folder, selectedBefore);
    await phone.saveAccount(account(id, 'selected-folder edit'));
    await phone.syncFolder();
    await phone.syncDocuments();
    await mac.syncDocuments();
    final newerDocs = Map.of(cloud.documents);
    expect(
      phone.accounts.map((a) => a.password),
      unorderedEquals(['document-only edit', 'selected-folder edit']),
    );
    expect(
      mac.accounts.map((a) => a.id).toSet(),
      phone.accounts.map((a) => a.id).toSet(),
    );
    await phone.syncFolder();
    expect(cloud.folder, newerDocs);
    phone.lock();
    expect(phone.canUnlockWithFolderPassword, isTrue);
    expect(phone.canUnlockWithDocumentsPassword, isTrue);
    final restarted = cloud.device(
      Directory('${directory.path}/phone'),
      'restarted',
    );
    await restarted.initialize();
    expect(restarted.canUnlockWithDocumentsPassword, isTrue);
    expect(restarted.canUnlockWithFolderPassword, isTrue);
  });
  test('platforms exist independently, account credentials and multiple asset expirations survive recovery', () async {
    final recovery = await phone.setup(password);
    final id = VaultAccount.newId();
    await expectLater(
      phone.saveAccount(account(id, 'no platform')),
      throwsA(isA<VaultException>()),
    );
    await phone.savePlatform(examplePlatform);
    final empty = VaultPlatform(
      id: VaultPlatform.newId(),
      name: 'empty provider',
    );
    await phone.savePlatform(empty);
    final grant = VaultAsset(
      id: VaultAsset.newId(),
      name: 'membership',
      type: 'subscription',
      identifier: 'member-123',
      notes: 'asset note',
      expiresAt: DateTime(2028, 2, 1),
      advanceReminder: AssetAdvanceReminder.sevenDays,
    );
    final ticket = VaultAsset(
      id: VaultAsset.newId(),
      name: 'voucher',
      type: 'license',
      identifier: 'license-ref',
      expiresAt: DateTime.utc(2028, 3, 5, 3, 30),
      expiryDateOnly: false,
    );
    final second = VaultAccount.newId();
    const secondOtp = 'otpauth://totp/other?secret=TEST';
    await phone.saveAccount(
      VaultAccount(
        id: id,
        platformId: examplePlatform.id,
        label: 'primary',
        otpauthUri: uri,
        assets: [grant, ticket],
      ),
    );
    await phone.saveAccount(
      VaultAccount(
        id: second,
        platformId: examplePlatform.id,
        otpauthUri: secondOtp,
      ),
    );
    await expectLater(
      phone.deletePlatform(examplePlatform.id),
      throwsA(isA<VaultException>()),
    );
    await phone.savePlatform(
      VaultPlatform(id: examplePlatform.id, name: 'renamed provider'),
    );
    expect(phone.accounts.map((a) => a.platform).toSet(), {'renamed provider'});
    expect(
      phone.platforms.map((p) => p.id),
      unorderedEquals([empty.id, examplePlatform.id]),
    );
    await phone.createBackup();
    final backup = (await phone.listBackups()).single.id;
    expect((await phone.previewBackupContents(backup)).platforms, hasLength(2));
    await phone.deleteAccount(id);
    await phone.deleteAccount(second);
    await phone.deletePlatform(examplePlatform.id);
    await phone.deletePlatform(empty.id);
    await phone.restoreBackup(backup, accountId: id);
    expect(phone.platforms.single.id, examplePlatform.id);
    expect(phone.accounts.single.assets.map((a) => a.id), [
      grant.id,
      ticket.id,
    ]);
    await phone.restoreBackup(backup);
    expect(phone.platforms, hasLength(2));
    await mac.bootstrapFromBackup(backup);
    await mac.recover(recovery, newPassword);
    expect(
      mac.platforms.map((p) => p.id),
      unorderedEquals([empty.id, examplePlatform.id]),
    );
    final restored = mac.accounts.singleWhere((a) => a.id == id);
    expect(restored.platformId, examplePlatform.id);
    expect(restored.otpauthUri, uri);
    expect(restored.assets[0].notes, 'asset note');
    expect(restored.assets[0].expiresAt, DateTime(2028, 2, 1));
    expect(restored.assets[0].advanceReminder, AssetAdvanceReminder.sevenDays);
    expect(restored.assets[1].expiresAt!.toUtc(), ticket.expiresAt);
    expect(restored.assets[1].expiryDateOnly, isFalse);
    expect(restored.assets[1].advanceReminder, AssetAdvanceReminder.none);
    expect(
      mac.accounts.singleWhere((a) => a.id == second).otpauthUri,
      secondOtp,
    );
    final persisted = await File('${directory.path}/phone/vault-v1.json')
        .readAsString();
    for (final secret in [
      'renamed provider',
      'empty provider',
      'asset note',
      'member-123',
      'license-ref',
      secondOtp,
    ]) {
      expect(persisted, isNot(contains(secret)));
      expect(cloud.backups[backup], isNot(contains(secret)));
    }
  });

  for (final folder in [false, true]) {
    test(
      'platform/asset links survive ${folder ? 'folder' : 'CloudKit'} sync and concurrent empty-platform deletion',
      () async {
        Future<void> sync(VaultController device) =>
            folder ? device.syncFolder() : device.sync();
        await setupPhone();
        final extra = VaultPlatform(
          id: VaultPlatform.newId(),
          name: 'previously empty',
        );
        await phone.savePlatform(extra);
        await sync(phone);
        if (folder) {
          await mac.bootstrapFromFolder();
        } else {
          await mac.bootstrapFromCloud();
        }
        await mac.unlock(password);
        expect(mac.platforms, hasLength(2));
        expect(mac.accounts, isEmpty);
        final id = VaultAccount.newId();
        final asset = VaultAsset(
          id: VaultAsset.newId(),
          name: 'device entitlement',
          expiresAt: DateTime(2030, 2, 28),
          advanceReminder: AssetAdvanceReminder.oneDay,
        );
        await mac.saveAccount(
          VaultAccount(
            id: id,
            platformId: extra.id,
            assets: [asset],
            otpauthUri: uri,
          ),
        );
        await phone.deletePlatform(extra.id);
        await sync(phone);
        await sync(mac);
        await sync(phone);
        for (final device in [phone, mac]) {
          expect(device.platforms.any((p) => p.id == extra.id), isTrue);
          expect(device.accounts.single.platformId, extra.id);
          expect(device.accounts.single.assets.single.id, asset.id);
          expect(
            device.accounts.single.assets.single.advanceReminder,
            AssetAdvanceReminder.oneDay,
          );
        }
        await mac.savePlatform(
          VaultPlatform(id: extra.id, name: 'renamed elsewhere'),
        );
        await sync(mac);
        await sync(phone);
        expect(phone.accounts.single.platform, 'renamed elsewhere');
        // Two edits to one account retain complete independent credentials
        // and asset sets, both still linked to the same stable platform.
        for (final (device, suffix) in [(phone, 'phone'), (mac, 'mac')]) {
          await device.saveAccount(
            VaultAccount(
              id: id,
              platformId: extra.id,
              password: 'pass-$suffix',
              otpauthUri: 'otp-$suffix',
              assets: [
                asset,
                VaultAsset(id: VaultAsset.newId(), name: 'asset-$suffix'),
              ],
            ),
          );
        }
        await sync(phone);
        await sync(mac);
        await sync(phone);
        for (final device in [phone, mac]) {
          expect(device.accounts.map((a) => a.platformId).toSet(), {extra.id});
          expect(
            device.accounts.map((a) => a.otpauthUri),
            unorderedEquals(['otp-phone', 'otp-mac']),
          );
          for (final account in device.accounts) {
            final suffix = account.password.split('-').last;
            expect(account.assets.first.id, asset.id);
            expect(account.assets.last.name, 'asset-$suffix');
          }
        }
      },
    );
  }

  test('upgrading an old encrypted vault materializes stable, case-insensitive platforms on every device', () async {
    final recovery = await phone.setup(password);
    const oldMaster = '原样保留的旧版主密码 🔑';
    final file = File('${directory.path}/phone/vault-v1.json');
    final disk = jsonDecode(await file.readAsString()) as Map<String, dynamic>;
    final header =
        jsonDecode(disk['header']['payload'] as String) as Map<String, dynamic>;
    final derived = sha256
        .convert(utf8.encode('${header['salt']}:$password'))
        .bytes;
    final aes = crypt.AesGcm.with256bits();
    final dek = await aes.decrypt(
      crypt.SecretBox.fromConcatenation(
        base64.decode(header['pass'] as String),
        nonceLength: 12,
        macLength: 16,
      ),
      secretKey: crypt.SecretKey(derived),
      aad: utf8.encode("${header['id']}/master"),
    );
    // Generate the actual old wrapper: arbitrary UTF-8 master password and
    // an AES-GCM authentication box whose plaintext was empty.
    final oldWrapping = sha256
        .convert(utf8.encode('${header['salt']}:$oldMaster'))
        .bytes;
    final oldPass = await aes.encrypt(
      dek,
      secretKey: crypt.SecretKey(oldWrapping),
      aad: utf8.encode("${header['id']}/master"),
    );
    header['pass'] = base64.encode(oldPass.concatenation());
    final context = [
      'keyfolio-header-1',
      header['id'],
      header['revision'],
      header['salt'],
      header['rounds'],
      header['pass'],
      header['recovery'],
    ];
    final legacyAuth = await aes.encrypt(
      const [],
      secretKey: crypt.SecretKey(dek),
      aad: utf8.encode(jsonEncode(context)),
    );
    header['auth'] = base64.encode(legacyAuth.concatenation());
    disk['header']['payload'] = jsonEncode(header);
    final ids = [VaultAccount.newId(), VaultAccount.newId()];
    for (var i = 0; i < ids.length; i++) {
      final value = {
        'id': ids[i],
        'platform': i == 0 ? 'Old Service' : 'old service ',
        'username': 'legacy-$i',
        'password': '旧密码 🔑-$i',
        'otpauthUri': i == 0 ? uri : null,
      };
      final box = await aes.encrypt(
        utf8.encode(jsonEncode(value)),
        secretKey: crypt.SecretKey(dek),
        aad: utf8.encode("${header['id']}/account/${ids[i]}"),
      );
      disk['records'][ids[i]] = {
        'payload': base64.encode(box.concatenation()),
        'dirty': true,
        'version': null,
      };
    }
    await file.writeAsString(jsonEncode(disk));
    final otherFile = File('${directory.path}/mac/vault-v1.json');
    await file.copy(otherFile.path);
    final first = cloud.device(file.parent, 'legacy-phone');
    final second = cloud.device(otherFile.parent, 'legacy-mac');
    for (final device in [first, second]) {
      await device.initialize();
      await device.unlock(oldMaster);
      expect(device.platforms, hasLength(1));
      expect(device.accounts.map((a) => a.platformId).toSet(), {
        device.platforms.single.id,
      });
      expect(
        device.accounts.map((a) => a.password),
        unorderedEquals(['旧密码 🔑-0', '旧密码 🔑-1']),
      );
      expect(
        device.accounts.singleWhere((a) => a.id == ids.first).otpauthUri,
        uri,
      );
      expect(device.accounts.every((a) => a.assets.isEmpty), isTrue);
    }
    expect(first.platforms.single.id, second.platforms.single.id);
    final persisted = jsonDecode(await file.readAsString()) as Map;
    expect(persisted['records'], hasLength(3));
    await first.sync();
    await second.sync();
    expect(second.accounts, hasLength(2));
    expect(second.platforms, hasLength(1));
    final baseline = first.accounts.firstWhere((a) => a.id == ids.first);
    VaultAccount edit(String secret, String note) => VaultAccount(
      id: baseline.id,
      platformId: baseline.platformId,
      password: secret,
      notes: note,
      otpauthUri: uri,
    );
    await first.saveAccount(edit(baseline.password, '修改备注'));
    await expectLater(
      first.saveAccount(edit('修改后的旧密码 🔑', '修改备注')),
      throwsA(isA<VaultException>()),
    );
    await first.createBackup();
    final snapshot = (await first.listBackups()).single.id;
    final fresh = cloud.device(
      Directory('${directory.path}/legacy-import'),
      'legacy-import',
    );
    await fresh.initialize();
    await fresh.bootstrapFromCloud();
    fresh.cancelPendingImport();
    await fresh.bootstrapFromBackup(snapshot);
    await fresh.unlock(oldMaster);
    expect(
      fresh.accounts.where((a) => a.password == baseline.password).single.notes,
      '修改备注',
    );
    final openForm = fresh.accounts.singleWhere((a) => a.id == baseline.id);
    final savedForm = await fresh.sealEditorDraft((
      account: edit(openForm.password, '离线的备注'),
      baseline: openForm,
      form: <String, dynamic>{},
    ));
    fresh.lock();
    await fresh.unlock(oldMaster);
    await fresh.saveAccount(edit('new ASCII password', ''));
    final reopened = await fresh.openEditorDraft(savedForm);
    await fresh.saveAccount(reopened.account, baseline: reopened.baseline);
    expect(
      fresh.accounts.singleWhere((a) => a.notes == '离线的备注').password,
      baseline.password,
    );
    fresh.lock();
    await expectLater(
      fresh.recover(recovery, oldMaster),
      throwsA(isA<VaultException>()),
    );
    await fresh.recover(recovery, newPassword);
    fresh.lock();
    await expectLater(fresh.unlock(oldMaster), throwsA(isA<VaultException>()));
    await fresh.unlock(newPassword);
    expect(fresh.accounts.any((a) => a.password == '旧密码 🔑-1'), isTrue);
  });

  test('editor drafts only reopen in the unlocked originating vault and never write draft data', () async {
    await setupPhone();
    await mac.setup('separate test password');
    final origin = phone.navigationVaultId;
    final id = VaultAccount.newId();
    await phone.saveAccount(account(id, 'saved password'));
    final accountFile = File('${directory.path}/phone/vault-v1.json');
    final previousDisk = await accountFile.readAsString();
    final form = <String, dynamic>{
      'draftAsset': ['unsaved identifier', 2],
      'date': 'partial date',
      'expanded': true,
    };
    final sealed = await phone.sealEditorDraft((
      account: account(id, 'unsaved secret'),
      baseline: phone.accounts.single,
      form: form,
    ));
    expect(sealed, isNot(contains('unsaved')));
    expect(await accountFile.readAsString(), previousDisk);
    phone.lock();
    expect(phone.navigationVaultId, null);
    await expectLater(
      phone.openEditorDraft(sealed),
      throwsA(isA<VaultException>()),
    );
    await expectLater(
      mac.openEditorDraft(sealed),
      throwsA(isA<VaultException>()),
    );
    await phone.unlock(password);
    expect(phone.navigationVaultId, origin);
    final opened = await phone.openEditorDraft(sealed);
    expect(opened.account.password, 'unsaved secret');
    expect(opened.baseline?.password, 'saved password');
    expect(opened.form, form);
    final modified = base64.decode(sealed);
    modified[20] ^= 1;
    await expectLater(
      phone.openEditorDraft(base64.encode(modified)),
      throwsA(isA<VaultException>()),
    );
    final forged = account(id, '伪造的旧密码');
    final forgedEnvelope = await phone.sealEditorDraft((
      account: forged,
      baseline: forged,
      form: <String, dynamic>{},
    ));
    final invalid = await phone.openEditorDraft(forgedEnvelope);
    await expectLater(
      phone.saveAccount(invalid.account, baseline: invalid.baseline),
      throwsA(isA<VaultException>()),
    );
    expect(await accountFile.readAsString(), previousDisk);
  });

  test('local navigation is encrypted, atomic, read once by a new controller, and excluded from cloud recovery', () async {
    await setupPhone();
    final originalId = phone.navigationVaultId!;
    final state = {
      'tab': 2,
      'search': 'test private navigation',
      'scroll': 310.75,
    };
    await phone.persistNavigation({'tab': 1});
    await phone.persistNavigation(state);
    final local = Directory('${directory.path}/phone/DeviceNavigation');
    final file = (await local.list().toList()).single as File;
    final suffix = 'v1-${sha256.convert(utf8.encode(originalId))}.sealed';
    expect(file.uri.pathSegments.last, 'navigation-$suffix');
    // Older builds may leave other device-only files alongside this state.
    // Restoring navigation must neither open nor delete another feature's data.
    final legacy = File('${local.path}/legacy-$suffix');
    await legacy.writeAsString('unrelated legacy data');
    final sealed = await file.readAsString();
    expect(sealed, isNot(contains('test private navigation')));
    await phone.createBackup();
    await phone.syncDocuments();
    final backup = (await phone.listBackups()).single.id;
    await mac.bootstrapFromBackup(backup);
    await mac.unlock(password);
    expect(await mac.consumeNavigation(), null);
    await mac.syncDocuments();
    expect(await mac.consumeNavigation(), null);
    phone.lock();
    await expectLater(
      phone.consumeNavigation(),
      throwsA(isA<VaultException>()),
    );
    final restarted = cloud.device(
      Directory('${directory.path}/phone'),
      'navigation-restart',
    );
    await restarted.initialize();
    await restarted.unlock(password);
    expect(await restarted.consumeNavigation(), state);
    expect(await restarted.consumeNavigation(), null);
    expect(await file.exists(), false);
    await restarted.persistNavigation(state);
    final corrupt = base64.decode(await file.readAsString());
    corrupt[7] ^= 1;
    await file.writeAsString(base64.encode(corrupt));
    await expectLater(
      restarted.consumeNavigation(),
      throwsA(isA<VaultException>()),
    );
    expect(await file.exists(), true);
    expect(restarted.platforms.single.id, examplePlatform.id);
    await restarted.persistNavigation({'tab': 4});
    expect(await restarted.consumeNavigation(), {'tab': 4});
    expect(await legacy.readAsString(), 'unrelated legacy data');
  });

  test(
    'lock, disk confidentiality, biometric unlock and recovery after restart',
    () async {
      final recoveryCode = await setupPhone();
      final id = VaultAccount.newId();
      await phone.saveAccount(account(id, 'account password 987'));
      final file = File('${directory.path}/phone/vault-v1.json');
      final raw = await file.readAsString();
      for (final value in [
        password,
        recoveryCode,
        'example platform',
        'unique account login',
        'account password 987',
        uri,
      ]) {
        expect(raw.contains(value), isFalse);
      }
      await phone.setBiometricEnabled(true);
      phone.lock();
      expect(phone.accounts, isEmpty);
      await expectLater(
        phone.unlock('incorrect pass'),
        throwsA(isA<VaultException>()),
      );
      await phone.unlockBiometric();
      expect(phone.accounts.single.otpauthUri, uri);
      await phone.setBiometricEnabled(false);
      phone.lock();
      await expectLater(
        phone.unlockBiometric(),
        throwsA(isA<VaultException>()),
      );
      final restarted = cloud.device(file.parent, 'restarted');
      await restarted.initialize();
      expect(restarted.unlocked, isFalse);
      await restarted.recover(recoveryCode, newPassword);
      expect(restarted.accounts.single.expiresAt, DateTime(2027, 6, 10));
      restarted.lock();
      await expectLater(
        restarted.unlock(password),
        throwsA(isA<VaultException>()),
      );
      await restarted.unlock(newPassword);
      expect(restarted.accounts.single.password, 'account password 987');
    },
  );

  test('concurrent offline edits produce a copy, retries are idempotent, and deletions sync', () async {
    await setupPhone();
    final id = VaultAccount.newId();
    await phone.saveAccount(account(id, 'original'));
    await phone.sync();
    await mac.bootstrapFromCloud();
    expect(mac.pendingImport, isTrue);
    await mac.unlock(password);
    await phone.saveAccount(account(id, 'phone change'));
    await mac.saveAccount(account(id, 'mac change'));
    await phone.sync();
    await mac.sync();
    await phone.sync();
    for (final device in [phone, mac]) {
      expect(
        device.accounts.map((a) => a.password),
        unorderedEquals(['phone change', 'mac change']),
      );
      expect(
        device.accounts.singleWhere((a) => a.label.contains('冲突副本')).password,
        'mac change',
      );
    }
    await phone.saveAccount(account(id, 'ack lost'));
    cloud.failAfterSaving = 'record-$id';
    await expectLater(phone.sync(), throwsA(isA<VaultException>()));
    await phone.sync();
    await mac.sync();
    expect(mac.accounts, hasLength(2));
    await mac.deleteAccount(id);
    await mac.sync();
    await phone.sync();
    expect(phone.accounts, hasLength(1));
    expect(phone.accounts.single.id, isNot(id));
    cloud.identity = 'another user';
    await expectLater(phone.sync(), throwsA(isA<VaultException>()));
  });

  test('encrypted snapshots restore one account, restore whole vault, or open a fresh device', () async {
    final recovery = await setupPhone();
    final first = VaultAccount.newId();
    final second = VaultAccount.newId();
    await phone.saveAccount(account(first, 'snapshot password'));
    await phone.createBackup();
    final snapshot = (await phone.listBackups()).single.id;
    expect(cloud.backups[snapshot], isNot(contains('snapshot password')));
    expect(cloud.backups[snapshot], isNot(contains(recovery)));
    await phone.deleteAccount(first);
    await phone.saveAccount(account(second, 'later password'));
    expect((await phone.previewBackup(snapshot)).single.id, first);
    await phone.restoreBackup(snapshot, accountId: first);
    expect(phone.accounts, hasLength(2));
    await phone.restoreBackup(snapshot);
    expect(phone.accounts.single.id, first);
    await mac.bootstrapFromBackup(snapshot);
    await expectLater(
      mac.unlock('wrong password'),
      throwsA(isA<VaultException>()),
    );
    mac.cancelPendingImport();
    expect(mac.hasVault, isFalse);
    await mac.bootstrapFromBackup(snapshot);
    await mac.recover(recovery, newPassword);
    expect(mac.accounts.single.password, 'snapshot password');
    expect(mac.pendingImport, isFalse);
  });

  test('portable files support fresh-device and selective recovery without iCloud entitlements', () async {
    cloud.identity = ''; // Native CloudKit identity is unavailable.
    final recovery = await setupPhone();
    final id = VaultAccount.newId();
    await phone.saveAccount(account(id, 'portable credential'));
    cloud.acceptExport = false;
    expect(await phone.exportBackupFile(), isFalse);
    expect(cloud.fileContents, isNull);
    cloud.acceptExport = true;
    expect(await phone.exportBackupFile(), isTrue);
    final portable = cloud.fileContents!;
    expect(portable, isNot(contains('portable credential')));
    expect(portable, isNot(contains(recovery)));
    await phone.deleteAccount(id);
    final selected = (await phone.pickBackupFile())!;
    expect((await phone.previewBackup(selected)).single.id, id);
    await phone.restoreBackup(selected, accountId: id);
    expect(phone.accounts.single.password, 'portable credential');
    phone.lock();
    await phone.unlock(password);
    await expectLater(
      phone.previewBackup(selected),
      throwsA(isA<VaultException>()),
    );

    final picked = (await mac.pickBackupFile())!;
    await mac.bootstrapFromBackup(picked);
    await expectLater(
      mac.unlock('wrong password'),
      throwsA(isA<VaultException>()),
    );
    expect(mac.unlocked, isFalse);
    expect(await File('${directory.path}/mac/vault-v1.json').exists(), isFalse);
    await mac.unlock(password);
    expect(mac.accounts.single.password, 'portable credential');

    // Cancelling a fresh picker also invalidates the previous selection.
    final previous = (await mac.pickBackupFile())!;
    cloud.fileContents = null;
    expect(await mac.pickBackupFile(), isNull);
    await expectLater(
      mac.previewBackup(previous),
      throwsA(isA<VaultException>()),
    );
    cloud.fileContents = '[]';
    await expectLater(mac.pickBackupFile(), throwsA(isA<VaultException>()));
  });

  test('managed and portable backups use identical interoperable ciphertext envelopes', () async {
    await setupPhone();
    final id = VaultAccount.newId();
    await phone.saveAccount(account(id, 'compatible password'));
    await phone.createBackup();
    final managedId = (await phone.listBackups()).single.id;
    cloud.fileContents = cloud.backups[managedId];
    final selected = (await mac.pickBackupFile())!;
    await mac.bootstrapFromBackup(selected);
    await mac.unlock(password);
    expect(mac.accounts.single.id, id);
    await mac.exportBackupFile();
    cloud.backups['imported'] = cloud.fileContents!;
    expect(
      (await phone.previewBackup('imported')).single.password,
      'compatible password',
    );

    final other = cloud.device(Directory('${directory.path}/other'), 'other');
    await other.initialize();
    await other.setup('other master pass');
    final foreign = (await other.pickBackupFile())!;
    await expectLater(
      other.restoreBackup(foreign),
      throwsA(isA<VaultException>()),
    );
    expect(other.accounts, isEmpty);
  });

  test('folder synchronization converges after simultaneous offline edits and independent additions', () async {
    cloud.identity = '';
    final recovery = await setupPhone();
    final id = VaultAccount.newId();
    await phone.saveAccount(account(id, 'original secret'));
    cloud.selectFolder = false;
    expect(await phone.selectSyncFolder(), isFalse);
    cloud.selectFolder = true;
    expect(await phone.selectSyncFolder(), isTrue);
    await phone.syncFolder();
    expect(await mac.selectSyncFolder(), isTrue);
    await mac.bootstrapFromFolder();
    await expectLater(
      mac.unlock('wrong password'),
      throwsA(isA<VaultException>()),
    );
    await mac.unlock(password);
    expect(mac.accounts.single.password, 'original secret');
    cloud.isolatedFolders['phone'] = Map.of(cloud.folder);
    cloud.isolatedFolders['mac'] = Map.of(cloud.folder);
    await phone.saveAccount(account(id, 'phone edit'));
    await mac.saveAccount(account(id, 'mac edit'));
    await phone.saveAccount(account(VaultAccount.newId(), 'phone addition'));
    await mac.saveAccount(account(VaultAccount.newId(), 'mac addition'));
    await phone.syncFolder();
    await mac.syncFolder();
    for (final replica in cloud.isolatedFolders.values) {
      cloud.folder.addAll(replica);
    }
    cloud.isolatedFolders.clear();
    // Independently merge the same history before exchanging generated joins.
    cloud.isolatedFolders['phone'] = Map.of(cloud.folder);
    cloud.isolatedFolders['mac'] = Map.of(cloud.folder);
    await phone.syncFolder();
    await mac.syncFolder();
    expect(cloud.isolatedFolders['phone'], cloud.isolatedFolders['mac']);
    cloud.folder.addAll(cloud.isolatedFolders['phone']!);
    cloud.isolatedFolders.clear();
    final commits = cloud.folder.length;
    await phone.syncFolder();
    await mac.syncFolder();
    expect(cloud.folder.length, commits);
    for (final device in [phone, mac]) {
      expect(
        device.accounts.map((a) => a.password),
        unorderedEquals([
          'phone edit',
          'mac edit',
          'phone addition',
          'mac addition',
        ]),
      );
    }
    final copy = phone.accounts.singleWhere((a) => a.label.contains('冲突副本'));
    expect(
      mac.accounts.singleWhere((a) => a.id == copy.id).password,
      copy.password,
    );
    await phone.deleteAccount(copy.id);
    await phone.syncFolder();
    await mac.syncFolder();
    expect(mac.accounts.any((a) => a.id == copy.id), isFalse);
    for (final value in cloud.folder.values) {
      for (final sensitive in [
        password,
        recovery,
        uri,
        'phone edit',
        'mac edit',
        'original secret',
        'example platform',
      ]) {
        expect(value.contains(sensitive), isFalse);
      }
    }
  });

  test('folder retries interrupted writes, propagates deletions, protects offline concurrent edits and new passwords', () async {
    final recovery = await setupPhone();
    final id = VaultAccount.newId();
    await phone.saveAccount(account(id, 'original'));
    cloud.interruptFolderWriteAfter = 1;
    await expectLater(phone.syncFolder(), throwsA(isA<VaultException>()));
    final partial = Map.of(cloud.folder);
    await phone.syncFolder();
    expect(cloud.folder.length, greaterThan(partial.length));
    for (final e in partial.entries) {
      expect(cloud.folder[e.key], e.value);
    }
    await mac.bootstrapFromFolder();
    await mac.unlock(password);
    await mac.saveAccount(account(id, 'unseen local edit'));
    await phone.deleteAccount(id);
    await phone.recover(recovery, newPassword);
    await phone.syncFolder();
    mac.lock();
    expect(mac.canUnlockWithFolderPassword, isTrue);
    final before = Map.of(cloud.folder);
    await expectLater(
      mac.unlockWithFolderPassword('bad password'),
      throwsA(isA<VaultException>()),
    );
    expect(cloud.folder, before);
    await mac.unlockWithFolderPassword(newPassword);
    expect(mac.accounts.single.password, 'unseen local edit');
    await mac.syncFolder();
    await phone.syncFolder();
    for (final device in [mac, phone]) {
      expect(device.accounts.single.id, isNot(id));
      expect(device.accounts.single.password, 'unseen local edit');
    }
    final fresh = cloud.device(Directory('${directory.path}/fresh'), 'fresh');
    await fresh.initialize();
    await fresh.bootstrapFromFolder();
    await expectLater(fresh.unlock(password), throwsA(isA<VaultException>()));
    await fresh.unlock(newPassword);
    expect(fresh.accounts.single.id, phone.accounts.single.id);
  });

  test('different iCloud vault stages read-only, cancels, and replaces only after its password verifies', () async {
    await setupPhone();
    final remote = account(VaultAccount.newId(), 'remote-record');
    await phone.saveAccount(remote);
    await phone.syncDocuments();
    final cloudBefore = Map.of(cloud.documents);
    await mac.setup(newPassword);
    await mac.savePlatform(examplePlatform);
    await mac.saveAccount(account(VaultAccount.newId(), 'old-only-record'));
    await mac.setBiometricEnabled(true);
    final active = File('${directory.path}/mac/vault-v1.json');
    final oldBytes = await active.readAsBytes();
    final backups = Directory('${directory.path}/mac/replaced-vaults');

    await expectLater(
      mac.syncDocuments(),
      throwsA(
        isA<VaultException>().having((e) => e.code, 'code', 'foreign_vault'),
      ),
    );
    expect(cloud.documents, cloudBefore);
    await mac.stageICloudReplacement();
    expect(mac.hasStagedReplacement, isTrue);
    expect(mac.unlocked, isFalse);
    expect(mac.biometricEnabled, isFalse);
    await expectLater(mac.unlock(newPassword), throwsA(isA<VaultException>()));
    expect(await active.readAsBytes(), oldBytes);
    expect(await backups.exists(), isFalse);
    expect(cloud.calls.where((c) => c == 'biometricClear'), isEmpty);
    mac.cancelPendingImport();
    expect(mac.hasStagedReplacement, isFalse);
    expect(mac.hasVault, isTrue);
    expect(mac.biometricEnabled, isTrue);
    await mac.unlock(newPassword);
    expect(mac.accounts.single.password, 'old-only-record');
    mac.lock();

    // A locked phone can switch without knowing the old local password.
    await mac.stageICloudReplacement();
    await mac.unlock(password);
    expect(mac.unlocked, isTrue);
    expect(mac.hasStagedReplacement, isFalse);
    expect(mac.biometricEnabled, isFalse);
    expect(mac.accounts.single.password, remote.password);
    expect(cloud.documents, cloudBefore);
    expect(cloud.calls.where((c) => c == 'biometricClear'), hasLength(1));
    final backup = await backups.list().where((e) => e is File).single as File;
    expect(await backup.readAsBytes(), oldBytes);
    final reopened = cloud.device(active.parent, 'reopened-switch');
    await reopened.initialize();
    expect(reopened.canUnlockWithDocumentsPassword, isTrue);
    await reopened.unlock(password);
    expect(reopened.accounts.single.id, remote.id);
  });

  test('failed rollback archive leaves original intact and keychain cleanup retries after a successful replacement', () async {
    await setupPhone();
    await phone.syncDocuments();
    await mac.setup(newPassword);
    await mac.setBiometricEnabled(true);
    final file = File('${directory.path}/mac/vault-v1.json');
    final bytes = await file.readAsBytes();
    await mac.stageICloudReplacement();
    final blockedDir = File('${file.parent.path}/replaced-vaults');
    await blockedDir.create();
    await expectLater(mac.unlock(password), throwsA(isA<VaultException>()));
    expect(mac.hasStagedReplacement, isTrue);
    expect(await file.readAsBytes(), bytes);
    expect(cloud.calls.where((c) => c == 'biometricClear'), isEmpty);
    await blockedDir.delete();
    cloud.keychainBusy = true;
    await mac.unlock(password);
    expect(mac.unlocked, isTrue);
    expect(mac.biometricEnabled, isFalse);
    expect(mac.hasStagedReplacement, isFalse);
    cloud.keychainBusy = false;
    final reopened = cloud.device(file.parent, 'keychain-retry');
    await reopened.initialize();
    expect(cloud.calls.where((c) => c == 'biometricClear'), hasLength(2));
    final rollback = await Directory(blockedDir.path).list().single as File;
    expect(await rollback.readAsBytes(), bytes);
  });

  test('same iCloud vault leaves unsynchronized edits intact, and cancelling an in-flight replacement keeps the old vault', () async {
    await setupPhone();
    await phone.syncDocuments();
    await phone.saveAccount(account(VaultAccount.newId(), 'pending edit'));
    final file = File('${directory.path}/phone/vault-v1.json');
    final before = await file.readAsBytes();
    await expectLater(
      phone.stageICloudReplacement(),
      throwsA(
        isA<VaultException>().having((e) => e.code, 'code', 'same_vault'),
      ),
    );
    expect(phone.unlocked, isTrue);
    expect(await file.readAsBytes(), before);

    await mac.setup(newPassword);
    cloud.documentReadStarted = Completer<void>();
    cloud.documentReadGate = Completer<void>();
    final staging = mac.stageICloudReplacement();
    await cloud.documentReadStarted!.future;
    mac.cancelPendingImport();
    cloud.documentReadGate!.complete();
    await expectLater(
      staging,
      throwsA(
        isA<VaultException>().having((e) => e.code, 'code', 'import_cancelled'),
      ),
    );
    expect(mac.unlocked, isTrue);
    expect(mac.hasStagedReplacement, isFalse);
    expect(mac.hasVault, isTrue);
  });

  test('updates discovered after a successful sync remain pending until actually ingested, with no self-write loop', () async {
    await setupPhone();
    final id = VaultAccount.newId();
    await phone.saveAccount(account(id, 'initial'));
    await phone.syncDocuments();
    await mac.bootstrapFromDocuments();
    await mac.unlock(password);
    expect(await mac.hasIncomingDocuments(), isFalse);
    final earlier = Map.of(cloud.documents);
    await phone.saveAccount(account(id, 'delayed update'));
    await phone.syncDocuments();
    final current = Map.of(cloud.documents);
    cloud.documentIndex['mac'] = current.keys.toSet();
    cloud.isolatedDocuments['mac'] = earlier;
    cloud.calls.clear();
    // The index notification can precede visibility in the hydrated directory.
    expect(await mac.hasIncomingDocuments(), isTrue);
    await mac.syncDocuments();
    expect(mac.accounts.single.password, 'initial');
    expect(await mac.hasIncomingDocuments(), isTrue);
    cloud.isolatedDocuments['mac'] = current;
    await mac.syncDocuments();
    expect(mac.accounts.single.password, 'delayed update');
    expect(await mac.hasIncomingDocuments(), isFalse);
    expect(await mac.hasIncomingDocuments(), isFalse);
    expect(cloud.calls.where((c) => c == 'documentFolderWrite'), isEmpty);
    mac.lock();
    final count = cloud.calls.length;
    expect(await mac.hasIncomingDocuments(), isFalse);
    expect(cloud.calls.length, count);
  });

  test('folder rejects foreign vaults and authenticated history tampering without overwriting local data', () async {
    await setupPhone();
    await phone.saveAccount(account(VaultAccount.newId(), 'known good'));
    await phone.syncFolder();
    final original = Map.of(cloud.folder);
    await mac.setup(password);
    await expectLater(mac.syncFolder(), throwsA(isA<VaultException>()));
    expect(cloud.folder, original);

    final raw = cloud.folder.values.first;
    final originalNode = jsonDecode(raw) as List;
    originalNode[6] = base64.encode(List<int>.filled(32, 0));
    final forged = jsonEncode(originalNode);
    cloud.folder[sha256.convert(utf8.encode(forged)).toString()] = forged;
    final oldFile = await File('${directory.path}/phone/vault-v1.json')
        .readAsString();
    await expectLater(phone.syncFolder(), throwsA(isA<VaultException>()));
    expect(
      await File('${directory.path}/phone/vault-v1.json').readAsString(),
      oldFile,
    );
    expect(phone.accounts.single.password, 'known good');
  });

  test('a locked device can adopt a newer cloud password without uploading or dropping pending edits', () async {
    final recovery = await setupPhone();
    final id = VaultAccount.newId();
    await phone.saveAccount(account(id, 'old entry'));
    await phone.sync();
    final oldHeader = Map.of(cloud.rows['header']!);
    await mac.bootstrapFromCloud();
    await mac.unlock(password);
    await mac.saveAccount(account(id, 'offline edit'));
    mac.lock();
    expect(mac.canUnlockWithCloudPassword, isTrue);

    await phone.recover(recovery, newPassword);
    await phone.sync();
    final newerHeader = Map.of(cloud.rows['header']!);
    final cloudBefore = jsonEncode(cloud.rows);
    final file = File('${directory.path}/mac/vault-v1.json');
    final before = await file.readAsString();

    await expectLater(mac.unlock(newPassword), throwsA(isA<VaultException>()));
    await expectLater(
      mac.unlockWithCloudPassword('invalid password'),
      throwsA(isA<VaultException>()),
    );
    expect(mac.unlocked, isFalse);
    expect(await file.readAsString(), before);
    expect(cloudBefore, jsonEncode(cloud.rows));
    // An old valid wrapper cannot be promoted by editing its revision.
    final altered = jsonDecode(oldHeader['payload']!) as Map<String, dynamic>;
    altered['revision'] = 999;
    cloud.rows['header'] = {...oldHeader, 'payload': jsonEncode(altered)};
    await expectLater(
      mac.unlockWithCloudPassword(password),
      throwsA(isA<VaultException>()),
    );
    expect(mac.unlocked, isFalse);
    expect(await file.readAsString(), before);
    cloud.rows['header'] = newerHeader;
    await mac.unlockWithCloudPassword(newPassword);
    expect(mac.accounts.single.password, 'offline edit');
    expect(mac.canUnlockWithCloudPassword, isFalse);
    expect(cloudBefore, jsonEncode(cloud.rows));

    mac.lock();
    cloud.rows['header'] = oldHeader;
    await expectLater(
      mac.unlockWithCloudPassword(password),
      throwsA(isA<VaultException>()),
    );
    expect(mac.unlocked, isFalse);
    cloud.rows['header'] = newerHeader;
    await expectLater(mac.unlock(password), throwsA(isA<VaultException>()));
    await mac.unlock(newPassword);
    await mac.sync();
    await phone.sync();
    expect(phone.accounts.single.password, 'offline edit');
  });

  test('password reset propagates across devices and a different vault cannot overwrite cloud', () async {
    final recovery = await setupPhone();
    await phone.sync();
    await mac.bootstrapFromCloud();
    await mac.unlock(password);
    await phone.recover(recovery, newPassword);
    await phone.sync();
    await mac.sync();
    mac.lock();
    await expectLater(mac.unlock(password), throwsA(isA<VaultException>()));
    await mac.unlock(newPassword);
    final other = cloud.device(Directory('${directory.path}/other'), 'other');
    await other.initialize();
    await other.setup(password);
    final saved = Map.of(cloud.rows);
    await expectLater(other.sync(), throwsA(isA<VaultException>()));
    expect(cloud.rows, saved);
  });
  group('encrypted notes', () {
    final start = DateTime.utc(2026, 2, 15, 9);
    VaultNote note({
      required String id,
      required String body,
      String title = '机密备忘录标题',
      String? folderId,
      bool pinned = false,
      List<VaultChecklistItem> checklist = const [],
    }) => VaultNote(
      id: id,
      folderId: folderId,
      title: title,
      body: body,
      checklist: checklist,
      pinned: pinned,
      createdAt: start,
      updatedAt: start,
    );

    test('remain encrypted, lock with the vault, and restore from snapshots together with accounts', () async {
      await setupPhone();
      final login = account(
        VaultAccount.newId(),
        'example-note-account-password',
      );
      await phone.saveAccount(login);
      final folder = VaultNoteFolder(
        id: VaultNoteFolder.newId(),
        name: '机密文件夹',
      );
      await phone.saveNoteFolder(folder);
      final check = VaultChecklistItem(
        id: VaultChecklistItem.newId(),
        text: '机密清单事项',
        checked: true,
      );
      final original = await phone.saveNote(
        note(
          id: VaultNote.newId(),
          body: '机密正文\n第二行',
          folderId: folder.id,
          pinned: true,
          checklist: [check],
        ),
      );
      final archived = await phone.saveNote(
        note(id: VaultNote.newId(), title: '回收站备忘录', body: '待恢复正文'),
      );
      await phone.deleteNote(archived.id);
      await phone.createBackup();
      final snapshot = (await phone.listBackups()).single.id;
      await phone.syncDocuments();
      await phone.sync();
      for (final text in [
        await File('${directory.path}/phone/vault-v1.json').readAsString(),
        cloud.backups[snapshot]!,
        jsonEncode(cloud.documents),
        jsonEncode(cloud.rows),
      ]) {
        for (final secret in [
          login.password,
          folder.name,
          original.title,
          original.body,
          check.text,
          archived.body,
        ]) {
          expect(text.contains(secret), isFalse);
        }
      }

      phone.lock();
      expect(phone.notes, isEmpty);
      expect(phone.noteFolders, isEmpty);
      await phone.unlock(password);
      await mac.bootstrapFromBackup(snapshot);
      await mac.unlock(password);
      for (final vault in [phone, mac]) {
        expect(vault.accounts.single.id, login.id);
        expect(vault.noteFolders.single.name, folder.name);
        expect(vault.notes, hasLength(2));
        final actual = vault.notes.singleWhere((n) => n.id == original.id);
        expect(actual.folderId, folder.id);
        expect(actual.pinned, isTrue);
        expect(actual.createdAt.isAtSameMomentAs(original.createdAt), isTrue);
        expect(actual.updatedAt.isAtSameMomentAs(original.updatedAt), isTrue);
        expect(actual.title, original.title);
        expect(actual.body, original.body);
        expect(actual.checklist.single.id, check.id);
        expect(actual.checklist.single.text, check.text);
        expect(actual.checklist.single.checked, isTrue);
        expect(
          vault.notes.singleWhere((n) => n.id == archived.id).deletedAt,
          isNotNull,
        );
      }
      await mac.restoreNote(archived.id);
      expect(
        mac.notes.singleWhere((n) => n.id == archived.id).deletedAt,
        isNull,
      );
      await phone.deleteNote(original.id);
      await phone.purgeNote(original.id);
      expect(phone.notes.any((n) => n.id == original.id), isFalse);
      await phone.deleteNoteFolder(folder.id);
      final later = await phone.saveNote(
        note(id: VaultNote.newId(), body: 'later edit'),
      );
      await phone.saveAccount(account(login.id, 'changed'));
      await phone.restoreBackup(snapshot, accountId: login.id);
      expect(phone.accounts.single.password, login.password);
      expect(
        phone.notes.singleWhere((n) => n.id == later.id).body,
        'later edit',
      );
      expect(phone.notes.any((n) => n.id == original.id), isFalse);
      await phone.restoreBackup(snapshot);
      expect(
        phone.notes.map((n) => n.id),
        unorderedEquals([original.id, archived.id]),
      );
      expect(phone.noteFolders.single.id, folder.id);
      expect(
        phone.notes.singleWhere((n) => n.id == original.id).body,
        original.body,
      );
      expect(
        phone.notes.singleWhere((n) => n.id == archived.id).deletedAt,
        isNotNull,
      );
    });

    for (final documents in [true, false]) {
      test(
        'converge after offline edits and deletion without orphaning records (${documents ? 'Drive' : 'CloudKit'})',
        () async {
          Future<void> sync(VaultController v) =>
              documents ? v.syncDocuments() : v.sync();
          await setupPhone();
          final folder = VaultNoteFolder(
            id: VaultNoteFolder.newId(),
            name: 'offline folder',
          );
          // Keep the folder empty on the deleting device. Its peer can still add a note while offline.
          await phone.saveNoteFolder(folder);
          final shared = VaultNote.newId();
          final trashed = VaultNote.newId();
          final purged = VaultNote.newId();
          for (final id in [shared, trashed, purged]) {
            await phone.saveNote(note(id: id, body: 'base'));
          }
          await sync(phone);
          if (documents) {
            await mac.bootstrapFromDocuments();
          } else {
            await mac.bootstrapFromCloud();
          }
          await mac.unlock(password);
          final left = VaultChecklistItem(
            id: VaultChecklistItem.newId(),
            text: 'Mac checklist',
          );
          final right = VaultChecklistItem(
            id: VaultChecklistItem.newId(),
            text: 'iPhone checklist',
            checked: true,
          );
          await phone.saveNote(
            note(
              id: shared,
              body: 'phone version',
              checklist: [right],
              pinned: true,
            ),
          );
          await mac.saveNote(
            note(id: shared, body: 'mac version', checklist: [left]),
          );
          await phone.deleteNote(trashed);
          await mac.saveNote(note(id: trashed, body: 'edited during trash'));
          await phone.deleteNote(purged);
          await phone.purgeNote(purged);
          await mac.saveNote(note(id: purged, body: 'edited during purge'));
          await phone.deleteNoteFolder(folder.id);
          final addedId = VaultNote.newId();
          await mac.saveNote(
            note(id: addedId, body: 'offline creation', folderId: folder.id),
          );
          // The purge arrives first on Drive and last on CloudKit.
          for (final v
              in documents
                  ? [phone, mac, phone, mac]
                  : [mac, phone, mac, phone]) {
            await sync(v);
          }
          Map<String, Object> view(VaultController v) => {
            for (final n in v.notes)
              n.id: [
                n.body,
                n.title,
                n.deletedAt?.toUtc().toIso8601String(),
                n.folderId,
                n.pinned,
                for (final c in n.checklist) [c.id, c.text, c.checked],
              ],
          };
          final settled = view(phone);
          expect(view(mac), settled);
          for (final v in [phone, mac]) {
            for (final (body, expected) in [
              ('phone version', right),
              ('mac version', left),
            ]) {
              final branch = v.notes.singleWhere((n) => n.body == body);
              expect(branch.deletedAt, isNull);
              expect(branch.checklist.single.id, expected.id);
              expect(branch.checklist.single.text, expected.text);
              expect(branch.checklist.single.checked, expected.checked);
            }
            expect(
              v.notes.singleWhere((n) => n.id == trashed).deletedAt,
              isNotNull,
            );
            expect(
              v.notes
                  .singleWhere((n) => n.body == 'edited during trash')
                  .deletedAt,
              isNull,
            );
            expect(v.notes.any((n) => n.id == purged), isFalse);
            expect(
              v.notes
                  .singleWhere((n) => n.body == 'edited during purge')
                  .deletedAt,
              isNull,
            );
            final carried = v.notes.singleWhere((n) => n.id == addedId);
            expect(carried.body, 'offline creation');
            final reachable = {null, ...v.noteFolders.map((f) => f.id)};
            expect(
              v.notes.every((n) => reachable.contains(n.folderId)),
              isTrue,
            );
            await sync(v);
            expect(view(v), settled);
          }
        },
      );
    }

    test('single-note recovery brings back its own folder and preserves later data and folder names', () async {
      await setupPhone();
      final login = account(VaultAccount.newId(), 'then');
      await phone.saveAccount(login);
      final home = VaultNoteFolder(id: VaultNoteFolder.newId(), name: '私人资料');
      await phone.saveNoteFolder(home);
      final saved = await phone.saveNote(
        note(id: VaultNote.newId(), folderId: home.id, body: 'snapshot text'),
      );
      await phone.createBackup();
      final snapshot = (await phone.listBackups()).single.id;
      final preview = await phone.previewBackupContents(snapshot);
      expect(preview.noteFolders.single.id, home.id);
      expect(preview.notes.single.id, saved.id);
      await phone.saveAccount(account(login.id, 'current secret'));
      await phone.deleteNote(saved.id);
      await phone.purgeNote(saved.id);
      await phone.deleteNoteFolder(home.id);
      final other = VaultNoteFolder(
        id: VaultNoteFolder.newId(),
        name: home.name,
      );
      await phone.saveNoteFolder(other);
      final later = await phone.saveNote(
        note(id: VaultNote.newId(), folderId: other.id, body: 'unrelated text'),
      );
      await phone.restoreBackup(snapshot, noteId: saved.id);
      final restored = phone.notes.singleWhere((n) => n.id == saved.id);
      expect(restored.folderId, home.id);
      expect(restored.body, 'snapshot text');
      expect(
        phone.noteFolders.map((f) => f.id),
        unorderedEquals([home.id, other.id]),
      );
      expect(
        phone.noteFolders.singleWhere((f) => f.id == other.id).name,
        home.name,
      );

      final renamed = VaultNoteFolder(id: home.id, name: '已更名');
      await phone.saveNoteFolder(renamed);
      await phone.saveNote(
        restored.copyWith(body: 'modified later'),
        baseline: restored,
      );
      await phone.restoreBackup(snapshot, noteId: saved.id);
      expect(phone.notes.singleWhere((n) => n.id == saved.id).body, saved.body);
      expect(
        phone.noteFolders.singleWhere((f) => f.id == home.id).name,
        renamed.name,
      );
      expect(phone.accounts.single.password, 'current secret');
      expect(
        phone.notes.singleWhere((n) => n.id == later.id).folderId,
        other.id,
      );
      expect(
        phone.notes.singleWhere((n) => n.id == later.id).body,
        'unrelated text',
      );
    });

    test('new kinds are authenticated and cannot be mistaken for account rows by older readers', () async {
      await setupPhone();
      final login = account(VaultAccount.newId(), 'synthetic password');
      await phone.saveAccount(login);
      final folder = VaultNoteFolder(
        id: VaultNoteFolder.newId(),
        name: 'folder',
      );
      await phone.saveNoteFolder(folder);
      final saved = await phone.saveNote(
        note(
          id: VaultNote.newId(),
          body: 'synthetic note',
          folderId: folder.id,
        ),
      );
      final disk = jsonDecode(
        await File('${directory.path}/phone/vault-v1.json').readAsString(),
      ) as Map;
      final header = jsonDecode(disk['header']['payload'] as String) as Map;
      final wrapping = sha256
          .convert(utf8.encode('${header['salt']}:$password'))
          .bytes;
      final aes = crypt.AesGcm.with256bits();
      Future<List<int>> open(String cipher, List<int> key, String aad) =>
          aes.decrypt(
            crypt.SecretBox.fromConcatenation(
              base64.decode(cipher),
              nonceLength: 12,
              macLength: 16,
            ),
            secretKey: crypt.SecretKey(key),
            aad: utf8.encode(aad),
          );
      final key = await open(
        header['pass'] as String,
        wrapping,
        "${header['id']}/master",
      );
      Future<String?> kind(String id) async {
        final bytes = await open(
          disk['records'][id]['payload'] as String,
          key,
          "${header['id']}/account/$id",
        );
        return (jsonDecode(utf8.decode(bytes)) as Map)['kind'] as String?;
      }

      // Version 1.1.x aborts before writes on any kind outside these three.
      const oldKinds = {null, 'platform', 'account'};
      expect(oldKinds, contains(await kind(examplePlatform.id)));
      expect(oldKinds, contains(await kind(login.id)));
      expect(oldKinds, isNot(contains(await kind(saved.id))));
      expect(oldKinds, isNot(contains(await kind(folder.id))));
    });

    test('an open note editor retains its changes after another device saved a newer revision', () async {
      await setupPhone();
      final base = await phone.saveNote(
        note(id: VaultNote.newId(), body: 'base note'),
      );
      await phone.syncDocuments();
      await mac.bootstrapFromDocuments();
      await mac.unlock(password);
      final open = mac.notes.single;
      await phone.saveNote(
        note(id: base.id, body: 'a remote revision'),
        baseline: base,
      );
      await phone.syncDocuments();
      await mac.syncDocuments();
      final manual = note(id: base.id, body: 'work from the stale editor');
      final saved = await mac.saveNote(manual, baseline: open);
      expect(saved.id, isNot(base.id));
      expect(
        mac.notes.singleWhere((n) => n.id == base.id).body,
        'a remote revision',
      );
      expect(mac.notes.singleWhere((n) => n.id == saved.id).body, manual.body);
      await mac.syncDocuments();
      await phone.syncDocuments();
      expect(
        phone.notes.map((n) => n.id),
        unorderedEquals([saved.id, base.id]),
      );
    });

    test(
      'identical stale drafts on different notes keep separate stable copies',
      () async {
        await setupPhone();
        final originals = <VaultNote>[];
        for (var i = 0; i < 2; i++) {
          final base = await phone.saveNote(
            note(id: VaultNote.newId(), body: 'base'),
          );
          originals.add(base);
          await phone.saveNote(base.copyWith(body: 'newer'));
        }
        final ids = <String>{};
        for (final base in originals) {
          final draft = base.copyWith(body: 'same offline content');
          final copy = await phone.saveNote(draft, baseline: base);
          expect((await phone.saveNote(draft, baseline: base)).id, copy.id);
          ids.add(copy.id);
        }
        expect(ids, hasLength(2));
        expect(phone.notes, hasLength(4));
      },
    );

    test('stale edits of trashed and purged notes are retained once without resurrecting their original IDs', () async {
      await setupPhone();
      final file = File('${directory.path}/phone/vault-v1.json');
      for (final purge in [false, true]) {
        final original = await phone.saveNote(
          note(id: VaultNote.newId(), body: 'before deletion'),
        );
        await phone.deleteNote(original.id);
        if (purge) {
          await phone.purgeNote(original.id);
          await expectLater(
            phone.saveNote(original, baseline: original),
            throwsA(isA<VaultException>()),
          );
        } else {
          expect(
            (await phone.saveNote(original, baseline: original)).deletedAt,
            isNotNull,
          );
        }
        final draft = original.copyWith(body: 'typed during deletion');
        final copy = await phone.saveNote(draft, baseline: original);
        expect(copy.id, isNot(original.id));
        expect(copy.deletedAt, isNull);
        expect(copy.body, draft.body);
        final bytes = await file.readAsString();
        expect((await phone.saveNote(draft, baseline: original)).id, copy.id);
        expect(
          (await phone.saveNote(
            copy.copyWith(updatedAt: DateTime.now()),
            baseline: copy,
          )).id,
          copy.id,
        );
        expect(await file.readAsString(), bytes);
        final source = phone.notes
            .where((n) => n.id == original.id)
            .firstOrNull;
        if (purge) {
          expect(source, isNull);
        } else {
          expect(source?.deletedAt, isNotNull);
        }
      }
    });

    test('a staged iCloud open picks up a parent that arrives after its note, without publishing', () async {
      await setupPhone();
      final folder = VaultNoteFolder(
        id: VaultNoteFolder.newId(),
        name: 'late folder',
      );
      await phone.saveNoteFolder(folder);
      final original = await phone.saveNote(
        note(id: VaultNote.newId(), body: 'synthetic', folderId: folder.id),
      );
      await phone.syncDocuments();
      final parent = cloud.documents.entries.singleWhere(
        (e) => (jsonDecode(e.value) as List)[2] == 'record-${folder.id}',
      );
      cloud.documents.remove(parent.key);
      await mac.bootstrapFromDocuments();
      cloud.calls.clear();
      await expectLater(
        mac.unlock('wrong master'),
        throwsA(
          isA<VaultException>().having(
            (e) => e.code,
            'code',
            isNot('folder_downloading'),
          ),
        ),
      );
      expect(cloud.calls, isNot(contains('documentFolderRead')));
      await expectLater(
        mac.unlock(password),
        throwsA(
          isA<VaultException>().having(
            (e) => e.code,
            'code',
            'folder_downloading',
          ),
        ),
      );
      expect(mac.unlocked, isFalse);
      expect(mac.pendingImport, isTrue);
      expect(
        await File('${directory.path}/mac/vault-v1.json').exists(),
        isFalse,
      );
      cloud.documents[parent.key] = parent.value;
      await mac.unlock(password);
      expect(mac.notes.single.id, original.id);
      expect(mac.notes.single.folderId, folder.id);
      expect(cloud.calls, isNot(contains('documentFolderWrite')));
    });

    test(
      'reject accidental cross-type record ID overwrites in either direction',
      () async {
        await setupPhone();
        final archived = await phone.saveNote(
          note(id: VaultNote.newId(), body: 'preserve me'),
        );
        await phone.deleteNote(archived.id);
        await expectLater(
          phone.saveAccount(account(archived.id, 'collision')),
          throwsA(isA<VaultException>()),
        );
        await expectLater(
          phone.savePlatform(VaultPlatform(id: archived.id, name: 'collision')),
          throwsA(isA<VaultException>()),
        );
        final login = account(VaultAccount.newId(), 'keep this account');
        await phone.saveAccount(login);
        await expectLater(
          phone.saveNote(note(id: login.id, body: 'overwriting')),
          throwsA(isA<VaultException>()),
        );
        await expectLater(
          phone.saveNoteFolder(
            VaultNoteFolder(id: examplePlatform.id, name: 'overwriting'),
          ),
          throwsA(isA<VaultException>()),
        );
        expect(phone.notes.single.body, 'preserve me');
        expect(phone.accounts.single.password, login.password);
        expect(phone.platforms.single.name, examplePlatform.name);
      },
    );
  });
}
