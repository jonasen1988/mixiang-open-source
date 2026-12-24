part of 'vault.dart';

class QiniuBackupConfig {
  const QiniuBackupConfig({
    required this.bucket,
    required this.downloadDomain,
    required this.accessKey,
    required this.secretKey,
  });
  final String bucket, downloadDomain, accessKey, secretKey;
  Map<String, String> _toMap() => {
    'bucket': bucket,
    'downloadDomain': downloadDomain,
    'accessKey': accessKey,
    'secretKey': secretKey,
  };
  factory QiniuBackupConfig._fromMap(Map values) => QiniuBackupConfig(
    bucket: values['bucket'] as String,
    downloadDomain: values['downloadDomain'] as String,
    accessKey: values['accessKey'] as String,
    secretKey: values['secretKey'] as String,
  );
}

class _QiniuRecord implements _CopyableItem {
  const _QiniuRecord(this.id, this.config, {this.initial = false});
  @override
  final String id;
  final QiniuBackupConfig config;
  final bool initial;
  static String primaryId(_Disk disk) =>
      _conflictCopyId('service-setting-v1/${disk.id}/qiniu');
  factory _QiniuRecord.primary(_Disk disk, QiniuBackupConfig config) =>
      _QiniuRecord(primaryId(disk), config);
  @override
  _QiniuRecord _conflictCopy(String id) =>
      _QiniuRecord(id, config, initial: initial);
  @override
  Map<String, dynamic> _toMap() => {
    'kind': 'service',
    'id': id,
    'service': 'qiniu',
    if (initial) 'initial': true,
    'values': config._toMap(),
  };
}

class AiProviderConfig {
  const AiProviderConfig({
    required this.provider,
    required this.baseUrl,
    required this.model,
    required this.apiKey,
  });

  static const defaults = AiProviderConfig(
    provider: 'DeepSeek',
    baseUrl: 'https://api.deepseek.com',
    model: 'deepseek-flash',
    apiKey: '',
  );

  final String provider, baseUrl, model, apiKey;

  bool get validEndpoint {
    final uri = Uri.tryParse(baseUrl);
    return uri != null &&
        uri.scheme == 'https' &&
        uri.host.isNotEmpty &&
        uri.userInfo.isEmpty &&
        !uri.hasQuery &&
        !uri.hasFragment;
  }

  Map<String, String> _toMap() => {
    'provider': provider,
    'baseUrl': baseUrl,
    'model': model,
    'apiKey': apiKey,
  };
}

// Keep unknown fields from older clients intact when syncing their records.
class _AiProviderRecord implements _CopyableItem {
  const _AiProviderRecord(this.data);
  final Map<String, dynamic> data;
  static String primaryId(_Disk disk) =>
      _conflictCopyId('service-setting-v1/${disk.id}/ai');
  @override
  String get id => data['id'] as String;
  bool get initial => data['initial'] == true;
  AiProviderConfig? get config {
    if (data['values'] case {
      'provider': final String provider,
      'baseUrl': final String baseUrl,
      'model': final String model,
      'apiKey': final String apiKey,
    }) {
      final config = AiProviderConfig(
        provider: provider,
        baseUrl: baseUrl,
        model: model,
        apiKey: apiKey,
      );
      if (config.validEndpoint &&
          provider.trim().isNotEmpty &&
          model.trim().isNotEmpty) {
        return config;
      }
    }
    return null;
  }

  @override
  _AiProviderRecord _conflictCopy(String id) =>
      _AiProviderRecord({...data, 'id': id});
  @override
  Map<String, dynamic> _toMap() => Map.of(data);
}

extension _VaultServices on VaultController {
  Future<void> _writeAiConfig(
    AiProviderConfig config,
    int generation, {
    bool initial = false,
  }) async {
    final key = _unlockedKey;
    final disk = _disk.copy();
    final id = _AiProviderRecord.primaryId(disk);
    _checkRecordType<_AiProviderRecord>(id);
    final record = _AiProviderRecord({
      'kind': 'service',
      'id': id,
      'service': 'ai',
      if (initial) 'initial': true,
      'values': config._toMap(),
    });
    if (_mergeContent(_items[id]) == _mergeContent(record)) return;
    disk.records[id] = await _encryptItem(disk, key, id, record);
    await _publish(disk, key, generation);
  }

  QiniuBackupConfig? get _currentQiniu {
    final record = _items[_QiniuRecord.primaryId(_disk)];
    return record is _QiniuRecord && !record.initial ? record.config : null;
  }

  Map<String, String> get _qiniuArgs {
    final config = unlocked ? _currentQiniu : _recoveryQiniu;
    if (config == null) {
      throw const VaultException('请先填写七牛云备份配置。', code: 'qiniu_unconfigured');
    }
    return config._toMap();
  }

  Future<void> _saveQiniu(_QiniuRecord record, int generation) async {
    final key = _unlockedKey;
    _checkRecordType<_QiniuRecord>(record.id);
    if (_mergeContent(_items[record.id]) == _mergeContent(record)) return;
    final disk = _disk.copy();
    disk.records[record.id] = await _encryptItem(disk, key, record.id, record);
    await _publish(disk, key, generation);
  }
}
