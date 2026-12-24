part of 'vault.dart';

/// Device-local services for the Windows runner. All persisted vault and
/// navigation data goes through the same encrypted envelopes as on Apple.
class WindowsVaultServices extends MethodChannel {
  const WindowsVaultServices({Directory? dataDirectory})
    : _directory = dataDirectory,
      super('vault/windows');

  final Directory? _directory;
  static const _files = MethodChannel('vault/windows-files');

  Directory get _dataDirectory {
    if (_directory case final directory?) return directory;
    final local = Platform.environment['LOCALAPPDATA'];
    if (local == null || local.isEmpty) {
      throw const VaultException('无法定位 Windows 用户的本地应用数据目录。');
    }
    return Directory.fromUri(Directory(local).uri.resolve('MixiangOpenSource/'));
  }

  @override
  Future<T?> invokeMethod<T>(String method, [dynamic arguments]) async {
    final Object? result;
    switch (method) {
      case 'backupPick':
      case 'backupExport':
        return _files.invokeMethod<T>(method, arguments);
      case 'passwordlessSave':
        final encoded = arguments is Map ? arguments['key'] : null;
        if (encoded is! String || encoded.length != 44) {
          throw const VaultException('免密解锁密钥无效。');
        }
        final Uint8List bytes;
        try {
          bytes = base64.decode(encoded);
        } on FormatException {
          throw const VaultException('免密解锁密钥无效。');
        }
        try {
          if (bytes.length != 32) {
            throw const VaultException('免密解锁密钥无效。');
          }
          return await super.invokeMethod<T>(method, bytes);
        } finally {
          bytes.fillRange(0, bytes.length, 0);
        }
      case 'passwordlessRead':
        final bytes = await super.invokeMethod<Uint8List>(method);
        if (bytes == null) return null;
        try {
          if (bytes.length != 32) {
            throw const VaultException('本机免密解锁密钥无效，请使用主密码。');
          }
          result = base64.encode(bytes);
        } finally {
          bytes.fillRange(0, bytes.length, 0);
        }
      case 'passwordlessClear':
        return super.invokeMethod<T>(method);
      case 'dataDirectory':
        result = _dataDirectory.path;
      case 'navigationDirectory':
        final navigation = Directory.fromUri(
          _dataDirectory.uri.resolve('DeviceNavigation/'),
        );
        result = (await navigation.create(recursive: true)).path;
      case 'derivePasswordKey':
        final args = arguments as Map;
        final password = args['password'] as String;
        final salt = base64.decode(args['salt'] as String);
        if (password.isEmpty ||
            salt.length != 16 ||
            args['iterations'] != _rounds) {
          throw const VaultException('主密码派生参数无效。');
        }
        result = await compute(_windowsPasswordKey, (password, salt));
      case 'cloudCapabilities':
        result = const {'cloudKit': false, 'documents': false};
      case 'documentDownloadStatus':
        result = const {
          'total': 0,
          'ready': 0,
          'discovering': false,
          'downloading': 0,
        };
      case 'biometricAvailable':
        result = false;
      case 'biometricClear':
      case 'readAiPersonalKey':
      case 'documentChanges':
        result = null;
      default:
        throw const VaultException('当前 Windows 版未提供此功能。');
    }
    return result as T?;
  }
}

Future<String> _windowsPasswordKey((String, Uint8List) input) async {
  final password = _secret(utf8.encode(input.$1));
  try {
    final algorithm = Pbkdf2(
      macAlgorithm: Hmac.sha256(),
      iterations: _rounds,
      bits: 256,
    );
    final key = await algorithm.deriveKey(secretKey: password, nonce: input.$2);
    try {
      return base64.encode(await key.extractBytes());
    } finally {
      key.destroy();
    }
  } finally {
    password.destroy();
  }
}
