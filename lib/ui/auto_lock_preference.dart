import 'dart:io';

import '../vault/vault.dart';

const _filename = 'auto-lock.json';

Future<bool> loadAutoLockPreference(VaultController vault) async {
  try {
    final file = File.fromUri(vault.localDirectory.uri.resolve(_filename));
    return (await file.readAsString()).trim() != 'false';
  } catch (_) {
    // A missing or unreadable device preference keeps automatic locking on.
    return true;
  }
}

Future<void> writeAutoLockPreference(
  VaultController vault,
  bool enabled,
) async {
  final directory = vault.localDirectory;
  await directory.create(recursive: true);
  final staging = await directory.createTemp('.auto-lock-');
  try {
    final stagedFile = File.fromUri(staging.uri.resolve(_filename));
    await stagedFile.writeAsString(enabled.toString(), flush: true);
    await stagedFile.rename(
      File.fromUri(directory.uri.resolve(_filename)).path,
    );
  } finally {
    await staging.delete(recursive: true);
  }
}
