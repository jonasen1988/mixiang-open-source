part of 'vault.dart';

// The encrypted envelope lives only in the local vault file. The device
// credential by itself cannot open the shared header or a backup.
extension _DeviceUnlock on VaultController {
  Future<void> _enableDeviceUnlock(String password, int generation) async {
    if (passwordlessEnabled) return;
    final verified = await _verifiedMasterKey(password, generation);
    final deviceBytes = _randomBytes(32);
    final wrappingKey = _secret(deviceBytes);
    var cleanup = false;
    try {
      final disk = _disk.copy();
      disk.deviceEnvelope = await _seal(
        wrappingKey,
        await verified.extractBytes(),
        '${disk.id}/device-unlock-v1',
      );
      _checkGeneration(generation);
      final encoded = base64.encode(deviceBytes);
      await _bridge.invokeMethod<void>('passwordlessSave', {'key': encoded});
      cleanup = true;
      _checkGeneration(generation);
      if (await _bridge.invokeMethod<String>('passwordlessRead') != encoded) {
        throw const VaultException('未能验证本机免密解锁凭据，请重试。');
      }
      _checkGeneration(generation);
      if (disk.biometric) {
        await _bridge.invokeMethod<void>('biometricClear');
        disk.biometric = false;
      }
      disk.passwordlessPaused = false;
      await _saveDevicePreferences(disk, generation);
      cleanup = false;
    } finally {
      verified.destroy();
      wrappingKey.destroy();
      deviceBytes.fillRange(0, deviceBytes.length, 0);
      if (cleanup) {
        // Without a committed envelope this newly generated key is unusable.
        await _bridge.invokeMethod<void>('passwordlessClear');
      }
    }
  }

  Future<void> _removeDeviceUnlock(int generation) async {
    await _bridge.invokeMethod<void>('passwordlessClear');
    final disk = _disk.copy()
      ..deviceEnvelope = null
      ..passwordlessPaused = false;
    await _saveDevicePreferences(disk, generation);
  }

  Future<void> _unlockDevice(int generation) async {
    if (!canUnlockPasswordless) throw const VaultException('请使用主密码解锁。');
    final disk = _disk.copy();
    final encoded = await _bridge.invokeMethod<String>('passwordlessRead');
    _checkGeneration(generation);
    // A copied vault file, missing credential or damaged envelope must
    // fall back to normal authentication. Leave transient OS errors retryable.
    SecretKey? key;
    try {
      if (encoded == null) throw const FormatException();
      final bytes = base64.decode(encoded);
      if (bytes.length != 32) throw const FormatException();
      final wrappingKey = _secret(bytes);
      try {
        final raw = await _open(
          wrappingKey,
          disk.deviceEnvelope!,
          '${disk.id}/device-unlock-v1',
        );
        if (raw.length != 32) throw const FormatException();
        key = _secret(raw);
      } finally {
        wrappingKey.destroy();
        bytes.fillRange(0, bytes.length, 0);
      }
    } on FormatException {
      // Fall through to the same safe fallback as an invalid authentication tag.
    } on SecretBoxAuthenticationError {
      // The device key does not belong to this envelope.
    }
    if (key == null) {
      _checkGeneration(generation);
      await _removeDeviceUnlock(generation);
      throw const VaultException('本机免密凭据已失效，请用主密码解锁后重新开启。');
    }
    await _activate(disk, key, generation);
  }
}
