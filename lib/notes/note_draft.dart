part of 'notes_page.dart';

final _waiting = Expando<Set<_NoteDraft>>();

/// Flushes accepted edits, including visible composition on explicit departure.
Future<void> flushPendingNotes(VaultController vault) async {
  await _voiceActive[vault]?.finishForDeparture();
  final drafts = _waiting[vault];
  while (drafts != null && drafts.isNotEmpty) {
    await Future.wait([for (final draft in drafts.toList()) draft.finish()]);
  }
}

/// Invalidates pending follow-up writes when a security lock must proceed.
void discardPendingNotes(VaultController vault) {
  _voiceActive[vault]?._abandon();
  for (final draft in _waiting[vault]?.toList() ?? <_NoteDraft>[]) {
    draft.discard();
  }
}

class _NoteDraft {
  _NoteDraft(this.vault, this.value, {this.baseline})
    : _session = vault.sessionGeneration,
      _vaultId = vault.navigationVaultId;

  final VaultController vault;
  final int _session;
  final String? _vaultId;
  bool get _active =>
      !_discarded &&
      vault.unlocked &&
      vault.sessionGeneration == _session &&
      vault.navigationVaultId == _vaultId;
  VaultNote value;
  VaultNote? baseline;
  VoidCallback? onUpdate, onSaved;
  String? error;
  bool dirty = false;
  bool _discarded = false;
  Future<void>? _saving;
  Timer? _timer;
  final _composing = <Key, VoidCallback>{};
  bool get composing => _composing.isNotEmpty;
  bool get writing => _saving != null;

  void _track() {
    final pending = _waiting[vault] ??= <_NoteDraft>{};
    if (pending.add(this)) vault.addListener(_checkLock);
  }

  void stage(Key field, VoidCallback apply) {
    if (!_active) return;
    _composing[field] = apply;
    _track();
  }

  void clearStage(Key field) {
    _composing.remove(field);
    _forgetIfIdle();
  }

  void change(VaultNote next, {bool typing = false}) {
    if (!_active || value.deletedAt != null) return;
    value = next.copyWith(updatedAt: DateTime.now());
    dirty = true;
    error = null;
    _track();
    _timer?.cancel();
    if (typing) {
      _timer = Timer(const Duration(milliseconds: 400), _backgroundSave);
    } else {
      _backgroundSave();
    }
    onUpdate?.call();
  }

  void _backgroundSave() {
    _timer = null;
    unawaited(_flush().catchError((Object _) {}));
  }

  void _forgetIfIdle() {
    if (!dirty && !composing && _waiting[vault]?.remove(this) == true) {
      vault.removeListener(_checkLock);
    }
  }

  void _checkLock() {
    if (!_active) discard();
  }

  void discard() {
    _discarded = true;
    _timer?.cancel();
    _timer = null;
    _composing.clear();
    dirty = false;
    onSaved = null;
    onUpdate = null;
    _forgetIfIdle();
  }

  Future<void> finish() async {
    if (!_active) {
      discard();
      return;
    }
    do {
      final edits = _composing.values.toList();
      _composing.clear();
      for (final edit in edits) {
        edit();
      }
      _timer?.cancel();
      _timer = null;
      await _flush();
    } while (!_discarded && (dirty || composing));
    _forgetIfIdle();
  }

  Future<void> _flush() {
    if (!_active) discard();
    if (!dirty || _discarded) return _saving ?? Future.value();
    return _saving ??= _drain().whenComplete(() {
      _saving = null;
      if (!_discarded && dirty && _timer == null && error == null) {
        _backgroundSave();
      }
      onUpdate?.call();
    });
  }

  Future<void> _drain() async {
    error = null;
    try {
      while (_active && dirty && _timer == null) {
        final edit = value;
        final saved = await vault.saveNote(edit, baseline: baseline);
        if (!_active) {
          discard();
          return;
        }
        baseline = saved;
        if (identical(value, edit)) {
          value = saved;
          dirty = false;
        } else {
          // The save may have made a conflict copy or reconciled a deleted folder.
          final folder = value.folderId == edit.folderId
              ? saved.folderId
              : value.folderId;
          value = value.copyWith(
            id: saved.id,
            folderId: folder,
            clearFolder: folder == null,
            title: value.title == edit.title ? saved.title : value.title,
          );
        }
        onSaved?.call();
      }
      _forgetIfIdle();
    } catch (e) {
      if (!_discarded) error = displayError(e);
      rethrow;
    }
  }
}
