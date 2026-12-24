import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keyfolio/vault/vault.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const master = 'vault-only';
  const individual = 'my private note 密码 🔑';
  const shared = 'protected-folder-only';
  final folder = VaultNoteFolder(id: VaultNoteFolder.newId(), name: 'Projects');
  late VaultController vault;
  late Directory root;
  late Map<String, String> remote;
  String? backup;
  Completer<void>? started, resume;

  Future<VaultController> device(String name) async {
    final channel = MethodChannel('vault/note-lock-test/$name');
    String? biometric;
    messenger.setMockMethodCallHandler(channel, (call) async {
      switch (call.method) {
        case 'dataDirectory':
          return '${root.path}/$name';
        case 'derivePasswordKey':
          final args = call.arguments;
          expect(args['iterations'], 600000);
          expect(base64Decode(args['salt']), hasLength(16));
          if (started != null && !started!.isCompleted) {
            started!.complete();
            await resume!.future;
          }
          // Fast deterministic stand-in for the native KDF.
          return base64Encode(
            sha256.convert(utf8.encode(jsonEncode(args))).bytes,
          );
        case 'folderRead':
          return remote;
        case 'folderWrite':
          remote.addAll((call.arguments['entries'] as Map).cast());
          return null;
        case 'biometricAvailable':
          return true;
        case 'biometricSave':
          biometric = call.arguments['secret'] as String;
          return null;
        case 'biometricRead':
          return biometric;
        case 'backupExport':
          backup = call.arguments['payload'] as String;
          return true;
        case 'backupPick':
          return backup;
        default:
          throw MissingPluginException(call.method);
      }
    });
    final controller = VaultController(channel: channel);
    addTearDown(() {
      controller.dispose();
      messenger.setMockMethodCallHandler(channel, null);
    });
    await controller.initialize();
    return controller;
  }

  setUp(() async {
    root = await Directory.systemTemp.createTemp('note-lock-test-');
    addTearDown(() => root.delete(recursive: true));
    remote = {};
    backup = null;
    started = resume = null;
    vault = await device('local');
    await vault.setup(master);
    await vault.saveNoteFolder(folder);
  });

  Future<VaultNote> addNote({bool unfiled = false}) => vault.saveNote(
    VaultNote(
      id: VaultNote.newId(),
      createdAt: DateTime.utc(2026),
      updatedAt: DateTime.utc(2026),
      title: 'Test note',
      body: 'Synthetic protected content',
      folderId: unfiled ? null : folder.id,
    ),
  );

  VaultNote current(VaultNote note) =>
      vault.notes.singleWhere((n) => n.id == note.id);
  Future<VaultController> other(String name) async {
    final peer = await device(name);
    await peer.bootstrapFromFolder();
    await peer.unlock(master);
    return peer;
  }

  final rejected = throwsA(isA<VaultException>());

  test(
    'Independent passwords are salted, encrypted and checked before changes',
    () async {
      final a = await addNote(), b = await addNote();
      expect(await vault.verifyNotePassword(a.id, individual), isFalse);
      await expectLater(vault.setNotePassword(a.id, ''), rejected);
      await vault.setNotePassword(a.id, individual);
      await vault.setNotePassword(b.id, individual);
      final hash = vault.noteLock(a.id)!;
      expect(hash, isNot(vault.noteLock(b.id)));
      expect(hash, isNot(contains(individual)));
      expect(await vault.verifyNotePassword(a.id, individual), isTrue);
      expect(await vault.verifyNotePassword(a.id, master), isFalse);
      await expectLater(vault.setNotePassword(a.id, null), rejected);
      await expectLater(
        vault.setNotePassword(a.id, 'new', currentPassword: master),
        rejected,
      );
      await vault.setNotePassword(a.id, 'new', currentPassword: individual);
      expect(await vault.verifyNotePassword(a.id, individual), isFalse);
      expect(await vault.verifyNotePassword(a.id, 'new'), isTrue);
      await vault.setNotePassword(a.id, null, currentPassword: 'new');
      expect(vault.noteLock(a.id), isNull);
      expect(await vault.exportBackupFile(), isTrue);
      await vault.syncFolder();
      final disk = await File(
        '${vault.localDirectory.path}/vault-v1.json',
      ).readAsString();
      for (final data in [disk, backup!, remote.values.join()]) {
        expect(data, isNot(contains(individual)));
        expect(data, isNot(contains(vault.noteLock(b.id)!)));
        expect(data, isNot(contains(b.body)));
      }
      vault.lock();
      expect(vault.noteLock(b.id), isNull);
      await expectLater(vault.verifyNotePassword(b.id, individual), rejected);
      await vault.unlock(master);
      expect(await vault.verifyNotePassword(b.id, individual), isTrue);
    },
  );

  test(
    'Folder rename, moves, deletion and trash keep independent locks',
    () async {
      final a = await addNote(), b = await addNote(), c = await addNote();
      await vault.setNotePassword(folder.id, shared);
      await vault.setNotePassword(a.id, individual);
      await vault.saveNoteFolder(
        VaultNoteFolder(id: folder.id, name: 'Renamed'),
      );
      expect(await vault.verifyNotePassword(folder.id, shared), isTrue);
      expect(current(a).folderLockHash, vault.noteLock(folder.id));
      expect(vault.noteLock(b.id), isNull);
      await vault.saveNote(current(b).copyWith(clearFolder: true));
      expect(await vault.verifyNotePassword(b.id, shared), isTrue);
      await vault.deleteNote(c.id);
      await vault.deleteNoteFolder(folder.id);
      expect(vault.notes.every((n) => n.folderId == null), isTrue);
      expect(vault.notes.every(vault.isNoteProtected), isTrue);
      expect(await vault.verifyNotePassword(a.id, individual), isTrue);
      expect(await vault.verifyNotePassword(c.id, shared), isTrue);
      await vault.restoreNote(c.id);
      expect(await vault.verifyNotePassword(c.id, shared), isTrue);
      expect(current(c).folderLockHash, isNull);
    },
  );

  test(
    'Folder password rotation and removal preserve individually locked children',
    () async {
      await vault.setNotePassword(folder.id, shared);
      final a = await addNote(), b = await addNote();
      await vault.setNotePassword(a.id, individual);
      await vault.setNotePassword(folder.id, 'next', currentPassword: shared);
      expect(current(b).folderLockHash, vault.noteLock(folder.id));
      await vault.setNotePassword(folder.id, null, currentPassword: 'next');
      expect(vault.isNoteProtected(current(b)), isFalse);
      expect(vault.isNoteProtected(current(a)), isTrue);
      expect(await vault.verifyNotePassword(a.id, individual), isTrue);
    },
  );

  test(
    'Only the current master password controls search and bulk removal including trash',
    () async {
      final a = await addNote(), b = await addNote();
      await vault.setNotePassword(a.id, individual);
      await vault.setNotePassword(folder.id, shared);
      await vault.deleteNote(a.id);
      await vault.setBiometricEnabled(true);
      vault.lock();
      await vault.unlockBiometric();
      expect(vault.includeLockedNotesInSearch, isFalse);
      await expectLater(
        vault.setIncludeLockedNotesInSearch(true, shared),
        rejected,
      );
      await expectLater(vault.clearNotePasswords(individual), rejected);
      expect(vault.isNoteProtected(current(b)), isTrue);
      await vault.setIncludeLockedNotesInSearch(true, master);
      expect(vault.includeLockedNotesInSearch, isTrue);
      await vault.syncFolder();
      final peer = await other('peer');
      expect(peer.includeLockedNotesInSearch, isFalse);
      expect(peer.notes.every(peer.isNoteProtected), isTrue);
      vault.lock();
      expect(vault.includeLockedNotesInSearch, isFalse);
      vault = await device('local');
      await vault.unlock(master);
      expect(vault.includeLockedNotesInSearch, isTrue);
      await vault.changeMasterPassword(master, 'changed');
      await expectLater(vault.clearNotePasswords(master), rejected);
      await expectLater(
        vault.setIncludeLockedNotesInSearch(false, master),
        rejected,
      );
      await vault.setIncludeLockedNotesInSearch(false, 'changed');
      await vault.clearNotePasswords('changed');
      expect(vault.noteLock(folder.id), isNull);
      expect(vault.notes.any(vault.isNoteProtected), isFalse);
      expect(current(a).deletedAt, isNotNull);
      await vault.syncFolder();
      await peer.syncFolder();
      expect(peer.notes.any(peer.isNoteProtected), isFalse);
      expect(peer.noteLock(folder.id), isNull);
    },
  );

  test('Restoring an old snapshot cannot downgrade a current lock', () async {
    final a = await addNote();
    await vault.exportBackupFile();
    await vault.setNotePassword(a.id, individual);
    await vault.saveNote(current(a).copyWith(body: 'Updated'));
    final id = (await vault.pickBackupFile())!;
    await vault.restoreBackup(id, noteId: a.id);
    expect(current(a).body, a.body);
    expect(await vault.verifyNotePassword(a.id, individual), isTrue);
    await vault.setNotePassword(a.id, null, currentPassword: individual);
    await vault.setNotePassword(folder.id, shared);
    await vault.exportBackupFile();
    await vault.clearNotePasswords(master);
    final protected = (await vault.pickBackupFile())!;
    await vault.restoreBackup(protected, noteId: a.id);
    expect(await vault.verifyNotePassword(a.id, shared), isTrue);
    await vault.deleteNoteFolder(folder.id);
    await vault.clearNotePasswords(master);
    await vault.restoreBackup(protected, noteId: a.id);
    expect(vault.isNoteProtected(current(a)), isTrue);
    expect(await vault.verifyNotePassword(folder.id, shared), isTrue);
  });

  test(
    'Stale editor and concurrent device edits preserve protection on every copy',
    () async {
      final note = await addNote(unfiled: true);
      await vault.syncFolder();
      final peer = await other('peer');
      await vault.setNotePassword(note.id, individual);
      final copy = await vault.saveNote(
        note.copyWith(body: 'Stale draft'),
        baseline: note,
      );
      expect(await vault.verifyNotePassword(copy.id, individual), isTrue);
      await peer.saveNote(note.copyWith(body: 'Offline edit'));
      await vault.syncFolder();
      await peer.syncFolder();
      await vault.syncFolder();
      final fresh = await other('fresh');
      for (final v in [vault, peer, fresh]) {
        expect(
          v.notes.map((n) => n.body),
          containsAll([note.body, 'Stale draft', 'Offline edit']),
        );
        for (final saved in v.notes) {
          expect(await v.verifyNotePassword(saved.id, individual), isTrue);
        }
      }
    },
  );

  test(
    'Locking the vault cancels an in-flight password reset without publishing',
    () async {
      final note = await addNote();
      await vault.setNotePassword(note.id, individual);
      started = Completer<void>();
      resume = Completer<void>();
      final clearing = expectLater(vault.clearNotePasswords(master), rejected);
      await started!.future;
      vault.lock();
      resume!.complete();
      await clearing;
      await vault.unlock(master);
      expect(await vault.verifyNotePassword(note.id, individual), isTrue);
    },
  );
}
