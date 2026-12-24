part of 'vault.dart';

/// Only files, clipboard, and Keystore access cross to Android.
/// The vault format, password derivation and sync algorithm are shared.
class AndroidVaultServices extends MethodChannel {
  const AndroidVaultServices() : super('vault/android');

  // ACTION_OPEN_DOCUMENT and ACTION_CREATE_DOCUMENT temporarily cover the
  // Flutter activity. The gate uses this only during a system file selection.
  static bool _pickingBackup = false;
  static bool get pickingBackup => _pickingBackup;

  @override
  Future<T?> invokeMethod<T>(String method, [dynamic arguments]) async {
    final Object? value;
    switch (method) {
      case 'backupPick':
      case 'backupExport':
        if (_pickingBackup) throw const VaultException('已有文件选择器打开。');
        _pickingBackup = true;
        try {
          return await super.invokeMethod<T>(method, arguments);
        } finally {
          _pickingBackup = false;
        }
      case 'dataDirectory':
      case 'navigationDirectory':
      case 'passwordlessSave':
      case 'passwordlessRead':
      case 'passwordlessClear':
      case 'biometricAvailable':
      case 'biometricSave':
      case 'biometricRead':
      case 'biometricClear':
        return super.invokeMethod<T>(method, arguments);
      case 'qiniuBackupList':
      case 'qiniuBackupRead':
      case 'qiniuBackupWrite':
      case 'qiniuBackupPrune':
        value = await _AndroidQiniu.invoke(method, arguments);
      case 'derivePasswordKey':
        final args = arguments as Map;
        final password = args['password'] as String;
        final salt = base64.decode(args['salt'] as String);
        if (password.isEmpty ||
            salt.length != 16 ||
            args['iterations'] != _rounds) {
          throw const VaultException('主密码派生参数无效。');
        }
        value = await compute(_windowsPasswordKey, (password, salt));
      case 'cloudCapabilities':
        value = const {'cloudKit': false, 'documents': false};
      case 'documentDownloadStatus':
        value = const {
          'total': 0,
          'ready': 0,
          'discovering': false,
          'downloading': 0,
        };
      case 'readAiPersonalKey':
      case 'documentChanges':
        return null;
      default:
        throw const VaultException('当前 Android 版未提供此功能。');
    }
    return value as T?;
  }
}
