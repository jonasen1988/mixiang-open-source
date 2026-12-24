part of 'vault.dart';

/// Opt-in app-level sync policy. Never grants a vault key or unlocks a device.
/// Independent of backup data so restoring a snapshot cannot undo a revocation.
class VaultDevices {
  VaultDevices._(
    this.localId,
    this.localLabel,
    this._version,
    this.epoch,
    this.members,
    this._removed,
  );
  final String localId, localLabel, _version, epoch;
  final Map<String, String> members;
  final Map<String, int> _removed;
  bool get enabled => epoch.isNotEmpty;
  bool get trusted => members.containsKey(localId);
}

class DeviceRequest {
  DeviceRequest._(this.id, this.label, this._code, this.expires);
  final String id, label, _code;
  final DateTime expires;
}

extension DevicePermissions on VaultController {
  String get _registryScope => _hash('devices-v1/${_disk.id}');
  String get _registryContext => '${_disk.id}/device-policy-v1';

  Future<VaultDevices> _readDevices(int generation) async {
    final info = await _bridge.invokeMapMethod<String, String>('deviceList', {
      'scope': _registryScope,
    });
    _checkGeneration(generation);
    if (info == null ||
        info['id']?.isNotEmpty != true ||
        info['value'] == null ||
        info['label'] == null) {
      throw const FormatException();
    }
    final sealed = info['value']!;
    final doc = sealed.isEmpty
        ? <String, dynamic>{'epoch': '', 'devices': {}, 'removed': {}}
        : jsonDecode(
                utf8.decode(
                  await _open(_unlockedKey, sealed, _registryContext),
                ),
              )
              as Map;
    _checkGeneration(generation);
    return VaultDevices._(
      info['id']!,
      info['label']!,
      sealed,
      doc['epoch'] as String,
      Map<String, String>.unmodifiable(
        (doc['devices'] as Map).cast<String, String>(),
      ),
      Map<String, int>.unmodifiable(
        (doc['removed'] as Map).cast<String, int>(),
      ),
    );
  }

  Future<VaultDevices> deviceList() => _run(_readDevices);

  VaultException _notAuthorized() => VaultException(
    tr(
      '本机尚未获准同步，请在设置的设备管理中申请授权。',
      'Authorize this device in Settings → Devices before syncing.',
    ),
    code: 'device_not_authorized',
  );

  Future<void> _checkDevice(int generation) async {
    final current = await _readDevices(generation);
    if (current.enabled && !current.trusted) throw _notAuthorized();
  }

  Future<String> deviceRequest() => _run((generation) async {
    final state = await _readDevices(generation);
    if (!state.enabled || state.trusted) throw _notAuthorized();
    final data = jsonEncode({
      'id': state.localId,
      'label': state.localLabel,
      'issued': DateTime.now().millisecondsSinceEpoch,
    });
    final token = await _seal(
      _unlockedKey,
      utf8.encode(data),
      '${_disk.id}/device-request-v1/${state.epoch}',
    );
    _checkGeneration(generation);
    return 'MX1.$token';
  });

  Future<DeviceRequest> _decodeRequest(
    String code,
    VaultDevices state,
    int generation,
  ) async {
    if (!state.trusted || !state.enabled) throw _notAuthorized();
    try {
      if (!code.startsWith('MX1.') || code.length > 1024) {
        throw const FormatException();
      }
      final data =
          jsonDecode(
                utf8.decode(
                  await _open(
                    _unlockedKey,
                    code.substring(4),
                    '${_disk.id}/device-request-v1/${state.epoch}',
                  ),
                ),
              )
              as Map;
      _checkGeneration(generation);
      final id = data['id'] as String;
      final label = data['label'] as String;
      final issued = data['issued'] as int;
      final elapsed = DateTime.now().millisecondsSinceEpoch - issued;
      if (state.members.containsKey(id) ||
          id.isEmpty ||
          label.isEmpty ||
          label.length > 80 ||
          elapsed < -30000 ||
          elapsed >= 300000 ||
          (state._removed[id] ?? 0) >= issued) {
        throw const FormatException();
      }
      return DeviceRequest._(
        id,
        label,
        code,
        DateTime.fromMillisecondsSinceEpoch(issued + 300000),
      );
    } on VaultException {
      rethrow;
    } catch (_) {
      throw VaultException(
        tr(
          '授权码无效或已过期，请确认两端已解锁同一保险箱并刷新授权码。',
          'Invalid or expired request. Open the same vault on both devices and refresh the code.',
        ),
      );
    }
  }

  Future<DeviceRequest> inspectRequest(String code) => _run((generation) async {
    final current = await _readDevices(generation);
    return _decodeRequest(code.trim(), current, generation);
  });

  /// No command may overwrite a policy that changed while the user reviewed it.
  Future<void> updateDevices(
    VaultDevices preview,
    String password, {
    DeviceRequest? approve,
    String? remove,
    bool? enabled,
  }) => _run((generation) async {
    if ([approve, remove, enabled].whereType<Object>().length != 1) {
      throw const FormatException();
    }
    (await _verifiedMasterKey(password, generation)).destroy();
    _checkGeneration(generation);
    final current = await _readDevices(generation);
    if (current.localId != preview.localId ||
        current._version != preview._version) {
      throw VaultException(
        tr('设备列表已变化，请刷新后重新确认。', 'Device list changed. Refresh and try again.'),
      );
    }
    final roster = {...current.members};
    final removed = {...current._removed};
    String epoch = current.epoch;
    if (enabled != null) {
      // Master-password recovery re-enrols only this device, rotating the epoch.
      epoch = enabled ? _newUuid() : '';
      roster.clear();
      removed.clear();
      if (enabled) roster[current.localId] = current.localLabel;
    } else {
      if (!current.trusted) throw _notAuthorized();
      if (remove != null) {
        if (remove == current.localId || roster.remove(remove) == null) {
          throw _notAuthorized();
        }
        removed[remove] = DateTime.now().millisecondsSinceEpoch;
      } else if (approve != null) {
        final checked = await _decodeRequest(
          approve._code,
          current,
          generation,
        );
        roster[checked.id] = checked.label;
      }
    }
    final payload = await _seal(
      _unlockedKey,
      utf8.encode(
        jsonEncode({'epoch': epoch, 'devices': roster, 'removed': removed}),
      ),
      _registryContext,
    );
    _checkGeneration(generation);
    await _bridge.invokeMethod<void>('deviceWrite', {
      'scope': _registryScope,
      'previous': current._version,
      'value': payload,
    });
    _checkGeneration(generation);
  });
}
