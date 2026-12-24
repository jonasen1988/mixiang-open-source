import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../ui/l10n.dart';
import '../ui/pinyin_search.dart';
import '../ui/ios_back_swipe.dart';
import '../ui/style.dart';
import '../ui/platform_support.dart';
import '../ui/vault_resume_location.dart';
import '../vault/vault.dart';

part 'linked_memo.dart';
part 'note_draft.dart';
part 'note_voice.dart';
part 'note_editor.dart';
part 'note_access.dart';

class VaultNotesPage extends StatefulWidget {
  const VaultNotesPage({
    super.key,
    this.bottomClearance = 0,
    required this.vault,
    this.onChanged,
    this.resumeLocation,
    this.linkedNoteId,
    this.pickForAsset = false,
  });
  final VaultResumeLocation? resumeLocation;
  final String? linkedNoteId;
  final bool pickForAsset;
  final double bottomClearance;
  final VaultController vault;
  final VoidCallback? onChanged;
  @override
  State<VaultNotesPage> createState() => _VaultNotesPageState();
}

class _VaultNotesPageState extends State<VaultNotesPage>
    with WidgetsBindingObserver {
  VaultController get vault => widget.vault;
  final _access = _NoteAccess();
  int _session = 0;
  String? _vaultId;
  VaultNoteScope scope = VaultNoteScope.all;
  String? folder;
  final search = TextEditingController();
  final searchFocus = FocusNode();
  _NoteDraft? draft;
  bool mobileEditor = false;
  bool wasUnlocked = false;
  String? error;

  List<VaultNoteFolder> get folders =>
      vault.noteFolders.toList()..sort((a, b) => a.name.compareTo(b.name));
  String folderName(String? id) =>
      folders.where((f) => f.id == id).firstOrNull?.name ??
      tr('未归档', 'Unfiled');
  String get location => switch (scope) {
    VaultNoteScope.all => tr('全部备忘录', 'All notes'),
    VaultNoteScope.unfiled => tr('未归档', 'Unfiled'),
    VaultNoteScope.trash => tr('最近删除', 'Recently Deleted'),
    VaultNoteScope.folder => folderName(folder),
  };
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _subscribe();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.hidden ||
        state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached) {
      _relock();
    }
  }

  void _relock() {
    if (!mounted) return;
    _access.reset();
    if (!vault.unlocked) return;
    final current = draft;
    final close = current != null && !_access.canRead(vault, current.value);
    if (close) {
      // Gate awaits the same pending writes and handles failures on a vault lock.
      _flushHidden(current);
      _attach(null);
      mobileEditor = false;
    }
    _resetLockedFolder();
    if (vault.includeLockedNotesInSearch || close) search.clear();
    error = null;
    _remember();
    setState(() {});
  }

  void _flushHidden(_NoteDraft current) {
    final source = vault;
    final session = source.sessionGeneration;
    final changed =
        current.dirty ||
        current.composing ||
        current.writing ||
        _voiceActive[source] != null;
    if (!changed) return;
    unawaited(
      flushPendingNotes(source)
          .then((_) {
            if (mounted &&
                identical(source, vault) &&
                source.unlocked &&
                session == source.sessionGeneration) {
              widget.onChanged?.call();
            }
          })
          .catchError((Object _) {
            if (mounted &&
                identical(source, vault) &&
                source.unlocked &&
                session == source.sessionGeneration) {
              setState(
                () => error = tr(
                  '备忘录尚未保存，请解锁后重试。',
                  'The note was not saved. Unlock it to retry.',
                ),
              );
            }
          }),
    );
  }

  void _resetLockedFolder() {
    if (!_access.allowed(vault, folder)) {
      scope = VaultNoteScope.all;
      folder = null;
      search.clear();
    }
  }

  @override
  void didUpdateWidget(VaultNotesPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.vault, vault)) {
      oldWidget.vault.removeListener(_external);
      _activeNotePages[oldWidget.vault]?.remove(this);
      _access.reset();
      _attach(null, remember: false);
      scope = VaultNoteScope.all;
      folder = null;
      error = null;
      mobileEditor = false;
      search.clear();
      _subscribe();
    } else if (!identical(oldWidget.resumeLocation, widget.resumeLocation)) {
      _access.reset();
      _attach(null, remember: false);
      search.clear();
      _restoreLocation();
    }
  }

  void _subscribe() {
    vault.addListener(_external);
    (_activeNotePages[vault] ??= {}).add(this);
    wasUnlocked = vault.unlocked;
    if (wasUnlocked) _restoreLocation();
  }

  void _restoreLocation() {
    if (!vault.unlocked) return;
    _session = vault.sessionGeneration;
    _vaultId = vault.navigationVaultId;
    if (widget.pickForAsset) return;
    if (widget.linkedNoteId case final id?) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && vault.unlocked && widget.linkedNoteId == id) {
          _openLinked(id);
        }
      });
      return;
    }
    final saved = widget.resumeLocation;
    scope = saved?.noteScope ?? VaultNoteScope.all;
    folder = scope == VaultNoteScope.folder ? saved?.noteFolderId : null;
    if (scope == VaultNoteScope.folder &&
        !vault.noteFolders.any((f) => f.id == folder)) {
      scope = VaultNoteScope.unfiled;
      folder = null;
    }
    if (!_access.allowed(vault, folder)) {
      _resetLockedFolder();
      _attach(null);
      mobileEditor = false;
      return;
    }
    final selected = saved?.noteId;
    final pending = _waiting[vault]
        ?.where(
          (entry) =>
              entry._active &&
              _access.canRead(vault, entry.value) &&
              _access.canRead(vault, _find(entry.value.id) ?? entry.value),
        )
        .firstOrNull;
    final note = selected == null
        ? null
        : vault.notes.where((n) => n.id == selected).firstOrNull;
    if (pending != null) {
      _attach(pending);
    } else if (note != null && _access.canRead(vault, note)) {
      if (!_inScope(note)) {
        if (note.deletedAt != null) {
          scope = VaultNoteScope.trash;
          folder = null;
        } else {
          folder = note.folderId;
          scope = folder == null
              ? VaultNoteScope.unfiled
              : VaultNoteScope.folder;
        }
      }
      _attach(_NoteDraft(vault, note, baseline: note));
    } else if (note == null &&
        selected != null &&
        saved!.newNote &&
        _access.allowed(vault, selected)) {
      final now = DateTime.now();
      _attach(
        _NoteDraft(
          vault,
          VaultNote(
            id: selected,
            createdAt: now,
            updatedAt: now,
            folderId: folder,
          ),
        ),
      );
    } else {
      _attach(null);
    }
    mobileEditor = draft != null;
  }

  void _remember() {
    final saved = widget.resumeLocation;
    if (saved == null || !vault.unlocked) return;
    if (saved.noteScope != scope || saved.noteFolderId != folder) {
      saved.noteListOffset = 0;
    }
    if (saved.noteId != draft?.value.id) saved.noteEditorOffset = 0;
    saved.noteScope = scope;
    saved.noteFolderId = folder;
    saved.noteId = draft?.value.id;
    saved.newNote = draft != null && draft!.baseline == null;
  }

  void _attach(_NoteDraft? next, {bool remember = true}) {
    draft?.onUpdate = null;
    draft?.onSaved = null;
    draft = next;
    _access.retain(folder: folder, note: next?.value);
    next?.onUpdate = () {
      if (mounted) {
        if (!vault.unlocked || !_access.canRead(vault, next.value)) {
          if (next._active) _flushHidden(next);
          _attach(null);
          mobileEditor = false;
        }
        _remember();
        setState(() {});
      }
    };
    next?.onSaved = () {
      _remember();
      widget.onChanged?.call();
    };
    if (remember) _remember();
  }

  void _external() {
    if (!mounted) return;
    final current = draft;
    if (!vault.unlocked) {
      _access.reset();
      wasUnlocked = false;
      _attach(null);
      scope = VaultNoteScope.all;
      folder = null;
      mobileEditor = false;
      error = null;
      search.clear();
    } else if (!wasUnlocked ||
        _session != vault.sessionGeneration ||
        _vaultId != vault.navigationVaultId) {
      _access.reset();
      _attach(null, remember: false);
      search.clear();
      wasUnlocked = true;
      _restoreLocation();
    } else {
      _access.refresh(vault);
      _resetLockedFolder();
      final latest = current == null ? null : _find(current.value.id);
      if (current != null &&
          (!_access.canRead(vault, current.value) ||
              (latest != null && !_access.canRead(vault, latest)))) {
        // Hide the editor immediately. An accepted edit is committed using
        // the current lock in the vault, never the old editor's verifier.
        _flushHidden(current);
        _attach(null);
        mobileEditor = false;
        search.clear();
        error = null;
        setState(() {});
        return;
      }
      if (scope == VaultNoteScope.folder &&
          !vault.noteFolders.any((f) => f.id == folder)) {
        scope = VaultNoteScope.unfiled;
        folder = null;
      }
      if (current != null &&
          !current.dirty &&
          !current.composing &&
          !current.writing &&
          current.baseline != null) {
        final updated = latest;
        if (updated == null || !_inScope(updated)) {
          _attach(null);
          mobileEditor = false;
        } else {
          current.value = updated;
          current.baseline = updated;
        }
      }
    }
    _remember();
    setState(() {});
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _activeNotePages[vault]?.remove(this);
    _access.reset();
    vault.removeListener(_external);
    _attach(null, remember: false);
    search.dispose();
    searchFocus.dispose();
    super.dispose();
  }

  Future<bool> _ready() async {
    final source = vault;
    final ticket = _access.generation;
    try {
      await _voiceActive[source]?.finishForDeparture();
      await draft?.finish();
      return mounted &&
          identical(source, vault) &&
          vault.unlocked &&
          _access.generation == ticket;
    } catch (_) {
      return false;
    }
  }

  VaultNote? _find(String id) =>
      vault.notes.where((n) => n.id == id).firstOrNull;

  Future<bool> _unlockFolder(String? id) async {
    if (id == null) return true;
    if (!folders.any((f) => f.id == id)) return false;
    return _access.request(context, vault, id, folder: true);
  }

  Future<bool> _authorize(VaultNote value) async {
    final ticket = _access.generation;
    if (!await _unlockFolder(value.folderId) ||
        !mounted ||
        !vault.unlocked ||
        ticket != _access.generation) {
      return false;
    }
    final ok = await _access.request(context, vault, value.id, folder: false);
    if (!mounted || !vault.unlocked || ticket != _access.generation) {
      return false;
    }
    final current = _find(value.id);
    if (!ok ||
        current == null ||
        current.folderId != value.folderId ||
        !_inScope(current) ||
        !_access.canRead(vault, current)) {
      _access.retain(folder: folder, note: draft?.value);
      return false;
    }
    return true;
  }

  Future<void> _open(VaultNote? note) async {
    if (!await _ready()) return;
    if (note != null && !await _authorize(note)) return;
    if (!mounted || !vault.unlocked || !_access.allowed(vault, folder)) return;
    final now = DateTime.now();
    final value = note == null
        ? VaultNote(
            id: VaultNote.newId(),
            createdAt: now,
            updatedAt: now,
            folderId: scope == VaultNoteScope.folder ? folder : null,
          )
        : vault.notes.where((n) => n.id == note.id).firstOrNull;
    if (value == null || !_access.canRead(vault, value)) return;
    final pending = _waiting[vault]
        ?.where(
          (entry) =>
              entry._active &&
              entry.value.id == value.id &&
              _access.canRead(vault, entry.value),
        )
        .firstOrNull;
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() {
      error = null;
      if (note == null && scope == VaultNoteScope.trash) {
        scope = VaultNoteScope.all;
        folder = null;
      }
      _attach(
        pending ??
            _NoteDraft(vault, value, baseline: note == null ? null : value),
      );
      mobileEditor = true;
    });
  }

  Future<void> _back() async {
    if (!await _ready()) return;
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() {
      _attach(null);
      mobileEditor = false;
    });
  }

  Future<void> _focusSearch() async {
    if (searchFocus.context == null && mobileEditor) {
      await _back();
      if (!mounted || mobileEditor) return;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) searchFocus.requestFocus();
      });
    } else {
      searchFocus.requestFocus();
    }
  }

  Future<void> _selectScope(VaultNoteScope value, [String? id]) async {
    if (!await _ready()) return;
    if (!await _unlockFolder(id) ||
        !mounted ||
        !vault.unlocked ||
        !_access.allowed(vault, id)) {
      return;
    }
    setState(() {
      scope = value;
      folder = id;
      error = null;
      search.clear();
      _attach(null);
      mobileEditor = false;
    });
  }

  Future<void> _action(Future<void> Function() operation) async {
    if (!await _ready()) return;
    try {
      await operation();
      if (mounted && vault.unlocked) {
        widget.onChanged?.call();
        setState(() => error = null);
      }
    } catch (e) {
      if (mounted && vault.unlocked) setState(() => error = displayError(e));
    }
  }

  Future<bool> _confirm(String title, String message, String label) async =>
      await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(title),
          content: Text(message),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: Text(tr('取消', 'Cancel')),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(label),
            ),
          ],
        ),
      ) ??
      false;

  Future<void> _editFolder([VaultNoteFolder? existing]) async {
    if (!_access.allowed(vault, existing?.id)) return;
    final ticket = _access.generation;
    var name = existing?.name ?? '';
    final edited = await showDialog<String>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, update) => AlertDialog(
          title: Text(
            existing == null
                ? tr('新建文件夹', 'New folder')
                : tr('重命名文件夹', 'Rename folder'),
          ),
          content: TextFormField(
            initialValue: existing?.name,
            autofocus: true,
            decoration: InputDecoration(labelText: tr('文件夹名称', 'Folder name')),
            onChanged: (s) => update(() => name = s),
            onFieldSubmitted: (s) {
              if (s.trim().isNotEmpty) Navigator.pop(ctx, s.trim());
            },
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: Text(tr('取消', 'Cancel')),
            ),
            FilledButton(
              onPressed: name.trim().isEmpty
                  ? null
                  : () => Navigator.pop(ctx, name.trim()),
              child: Text(tr('保存', 'Save')),
            ),
          ],
        ),
      ),
    );
    if (edited == null ||
        !mounted ||
        !vault.unlocked ||
        ticket != _access.generation ||
        !_access.allowed(vault, existing?.id)) {
      return;
    }
    final id = existing?.id ?? VaultNoteFolder.newId();
    await _action(() async {
      await vault.saveNoteFolder(VaultNoteFolder(id: id, name: edited));
      if (mounted && existing == null) {
        await _selectScope(VaultNoteScope.folder, id);
      }
    });
  }

  Future<void> _deleteFolder(VaultNoteFolder current) async {
    if (!_access.allowed(vault, current.id)) return;
    final ticket = _access.generation;
    if (!await _confirm(
          tr('删除「${current.name}」？', 'Delete “${current.name}”?'),
          vault.noteLock(current.id) == null
              ? tr(
                  '文件夹内的备忘录会移到「未归档」。',
                  'Notes in this folder will move to Unfiled.',
                )
              : tr(
                  '备忘录会移到「未归档」。已设置独立密码的备忘录会保留原密码，其余备忘录将沿用文件夹密码。',
                  'Notes will move to Unfiled. They will keep their individual passwords or use the folder password if none was set.',
                ),
          tr('删除文件夹', 'Delete folder'),
        ) ||
        !mounted ||
        !vault.unlocked ||
        ticket != _access.generation ||
        !_access.allowed(vault, current.id)) {
      return;
    }
    await _action(() async {
      if (ticket == _access.generation && _access.allowed(vault, current.id)) {
        await vault.deleteNoteFolder(current.id);
      }
    });
  }

  Future<void> _password(_PasswordAction action, {String? folderId}) async {
    final current = draft;
    if (!await _ready() || !mounted) return;
    if (folderId == null) {
      if (current == null ||
          !identical(current, draft) ||
          !_access.canRead(vault, current.value) ||
          current.value.deletedAt != null) {
        return;
      }
      if (current.baseline == null) {
        current.change(current.value);
        if (!await _ready() ||
            !mounted ||
            !identical(current, draft) ||
            current.baseline == null) {
          return;
        }
      }
    } else if (folderId != folder || !_access.allowed(vault, folderId)) {
      return;
    }
    if (!mounted || !vault.unlocked) return;
    final id = folderId ?? current!.value.id;
    final saved = await _access.request(
      context,
      vault,
      id,
      folder: folderId != null,
      action: action,
    );
    if (!mounted || !vault.unlocked || !saved) return;
    widget.onChanged?.call();
    _external();
  }

  Future<void> _move() async {
    final d = draft;
    if (d == null) return;
    final target = await showDialog<String>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: Text(tr('移动到文件夹', 'Move to folder')),
        children: [
          for (final f in <VaultNoteFolder?>[null, ...folders])
            SimpleDialogOption(
              onPressed: () => Navigator.pop(ctx, f?.id ?? ''),
              child: ListTile(
                leading: const Icon(Icons.folder_outlined),
                title: Text(f?.name ?? tr('未归档', 'Unfiled')),
                trailing: d.value.folderId == f?.id
                    ? const Icon(Icons.check)
                    : null,
              ),
            ),
        ],
      ),
    );
    if (target == null || !mounted || !identical(draft, d) || !await _ready()) {
      return;
    }
    final destination = target.isEmpty ? null : target;
    if (!await _unlockFolder(destination) ||
        !mounted ||
        !vault.unlocked ||
        !identical(draft, d) ||
        !_access.allowed(vault, destination) ||
        !_access.canRead(vault, d.value)) {
      return;
    }
    d.change(
      d.value.copyWith(folderId: destination, clearFolder: target.isEmpty),
    );
    if (!await _ready() || !identical(draft, d)) return;
    if (scope == VaultNoteScope.folder || scope == VaultNoteScope.unfiled) {
      setState(() {
        folder = destination;
        scope = folder == null ? VaultNoteScope.unfiled : VaultNoteScope.folder;
        _remember();
      });
    }
    _access.retain(folder: folder, note: d.value);
  }

  Future<void> _swipeDelete(VaultNote note) async {
    if (!await _ready() || !await _authorize(note) || !mounted) return;
    final ticket = _access.generation;
    final permanent = note.deletedAt != null;
    try {
      if (permanent && !await _confirmPurge()) return;
      if (!mounted || !vault.unlocked || ticket != _access.generation) return;
      final current = _find(note.id);
      if (current == null ||
          !_inScope(current) ||
          (current.deletedAt != null) != permanent ||
          !_access.canRead(vault, current)) {
        return;
      }
      if (permanent) {
        await vault.purgeNote(note.id);
      } else {
        await vault.deleteNote(note.id);
      }
      if (mounted && vault.unlocked && ticket == _access.generation) {
        widget.onChanged?.call();
        setState(() => error = null);
      }
    } catch (e) {
      if (mounted && vault.unlocked && ticket == _access.generation) {
        setState(() => error = displayError(e));
      }
    } finally {
      _access.retain(folder: folder, note: draft?.value);
    }
  }

  Future<bool> _confirmPurge() => _confirm(
    tr('永久删除这篇备忘录？', 'Permanently delete this note?'),
    tr(
      '删除后无法从「最近删除」恢复。',
      'You will not be able to recover it from Recently Deleted.',
    ),
    tr('永久删除', 'Delete permanently'),
  );

  Future<void> _remove({bool permanently = false, bool restore = false}) async {
    final d = draft;
    if (d == null) return;
    if (permanently && !await _confirmPurge()) return;
    if (!mounted || !identical(draft, d)) return;
    await _action(() async {
      if (!identical(draft, d) || !_access.canRead(vault, d.value)) return;
      if (d.baseline != null) {
        if (permanently) {
          await vault.purgeNote(d.value.id);
        } else if (restore) {
          await vault.restoreNote(d.value.id);
        } else {
          await vault.deleteNote(d.value.id);
        }
      }
      if (mounted) {
        setState(() {
          _attach(null);
          mobileEditor = false;
        });
      }
    });
  }

  Widget _folderControls() {
    final current = folders.where((f) => f.id == folder).firstOrNull;
    return Row(
      children: [
        Expanded(
          child: Align(
            alignment: Alignment.centerLeft,
            child: PopupMenuButton<(VaultNoteScope, String?)>(
              tooltip: tr('选择备忘录文件夹', 'Choose notes folder'),
              onSelected: (result) => _selectScope(result.$1, result.$2),
              itemBuilder: (_) => [
                PopupMenuItem(
                  value: (VaultNoteScope.all, null),
                  child: Text(tr('全部备忘录', 'All notes')),
                ),
                PopupMenuItem(
                  value: (VaultNoteScope.unfiled, null),
                  child: Text(tr('未归档', 'Unfiled')),
                ),
                for (final f in folders)
                  PopupMenuItem(
                    value: (VaultNoteScope.folder, f.id),
                    child: Row(
                      children: [
                        if (vault.noteLock(f.id) != null) ...[
                          const Icon(Icons.lock_outline, size: 17),
                          const SizedBox(width: 8),
                        ],
                        Flexible(child: Text(f.name)),
                      ],
                    ),
                  ),
                const PopupMenuDivider(),
                PopupMenuItem(
                  value: (VaultNoteScope.trash, null),
                  child: Text(tr('最近删除', 'Recently Deleted')),
                ),
              ],
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 9),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(
                      Icons.folder_open_outlined,
                      size: 19,
                      color: leaf,
                    ),
                    const SizedBox(width: 7),
                    Flexible(
                      child: Text(
                        location,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontWeight: FontWeight.w600,
                          color: ink,
                        ),
                      ),
                    ),
                    const Icon(Icons.expand_more, size: 18, color: slate),
                  ],
                ),
              ),
            ),
          ),
        ),
        IconButton(
          tooltip: tr('新建文件夹', 'New folder'),
          onPressed: () => _editFolder(),
          icon: const Icon(Icons.create_new_folder_outlined, size: 20),
        ),
        if (current != null)
          PopupMenuButton<String>(
            tooltip: tr('文件夹操作', 'Folder options'),
            onSelected: (a) {
              if (a == 'rename') _editFolder(current);
              if (a == 'delete') _deleteFolder(current);
              if (a == 'lock') _relock();
              if (a == 'password') {
                _password(
                  vault.noteLock(current.id) == null
                      ? _PasswordAction.create
                      : _PasswordAction.change,
                  folderId: current.id,
                );
              }
              if (a == 'removePassword') {
                _password(_PasswordAction.remove, folderId: current.id);
              }
            },
            itemBuilder: (_) => [
              if (vault.noteLock(current.id) != null)
                PopupMenuItem(
                  value: 'lock',
                  child: Text(tr('锁定文件夹', 'Lock folder')),
                ),
              PopupMenuItem(
                key: const ValueKey('folder-password'),
                value: 'password',
                child: Text(
                  vault.noteLock(current.id) == null
                      ? tr('设置文件夹密码', 'Set folder password')
                      : tr('修改文件夹密码', 'Change folder password'),
                ),
              ),
              if (vault.noteLock(current.id) != null)
                PopupMenuItem(
                  value: 'removePassword',
                  child: Text(tr('移除文件夹密码', 'Remove folder password')),
                ),
              PopupMenuItem(
                value: 'rename',
                child: Text(tr('重命名文件夹', 'Rename folder')),
              ),
              PopupMenuItem(
                value: 'delete',
                child: Text(tr('删除文件夹', 'Delete folder')),
              ),
            ],
          ),
      ],
    );
  }

  bool _inScope(VaultNote note) {
    if ((note.deletedAt != null) != (scope == VaultNoteScope.trash)) {
      return false;
    }
    if (scope == VaultNoteScope.folder) return note.folderId == folder;
    if (scope == VaultNoteScope.unfiled) return note.folderId == null;
    return true;
  }

  void _updateLinkedSearch() => setState(() {});

  Future<void> _unlockForLink(VaultNote note) async {
    if (!await _authorize(note) || !mounted) return;
    _access.retain(note: note);
    setState(() {});
  }

  List<VaultNote> _visible() {
    final query = search.text.trim().toLowerCase();
    return vault.notes.where((n) {
      if (!_inScope(n)) return false;
      if (widget.pickForAsset &&
          query.isNotEmpty &&
          !_access.canRead(vault, n)) {
        return false;
      }
      if (query.isNotEmpty &&
          !vault.includeLockedNotesInSearch &&
          vault.isNoteProtected(n)) {
        return false;
      }
      return query.isEmpty ||
          matchesPinyin(n.displayTitle, query) ||
          [
            n.body,
            ...n.checklist.map((i) => i.text),
          ].any((value) => value.toLowerCase().contains(query));
    }).toList()..sort((a, b) {
      if (scope != VaultNoteScope.trash && a.pinned != b.pinned) {
        return a.pinned ? -1 : 1;
      }
      final order = (b.deletedAt ?? b.updatedAt).compareTo(
        a.deletedAt ?? a.updatedAt,
      );
      return order != 0 ? order : a.id.compareTo(b.id);
    });
  }

  Widget _list(bool compact) {
    final notes = _visible();
    final padding = compact ? 18.0 : 13.0;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: EdgeInsets.fromLTRB(padding, 12, padding, 4),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  tr('备忘录', 'Notes'),
                  style: TextStyle(
                    fontSize: 29,
                    fontWeight: FontWeight.w700,
                    color: ink,
                  ),
                ),
              ),
              if (scope != VaultNoteScope.trash)
                IconButton.filledTonal(
                  key: const ValueKey('note-new'),
                  tooltip: tr('新建备忘录', 'New note'),
                  onPressed: () => _open(null),
                  icon: const Icon(Icons.edit_square, size: 20),
                ),
            ],
          ),
        ),
        Padding(
          padding: EdgeInsets.symmetric(horizontal: padding),
          child: _folderControls(),
        ),
        Padding(
          padding: EdgeInsets.fromLTRB(padding, 3, padding, 12),
          child: TextField(
            controller: search,
            focusNode: searchFocus,
            autocorrect: false,
            enableSuggestions: false,
            enableIMEPersonalizedLearning: false,
            onTapOutside: (_) => searchFocus.unfocus(),
            onChanged: (_) => setState(() {}),
            decoration: InputDecoration(
              hintText: tr('搜索备忘录', 'Search notes'),
              isDense: true,
              prefixIcon: const Icon(Icons.search, size: 20),
              suffixIcon: search.text.isEmpty
                  ? null
                  : IconButton(
                      tooltip: tr('清除搜索', 'Clear search'),
                      onPressed: () => setState(search.clear),
                      icon: const Icon(Icons.close, size: 17),
                    ),
            ),
          ),
        ),
        const Divider(height: 1, color: line),
        if (notes.isEmpty)
          Expanded(
            child: Center(
              child: Text(
                search.text.trim().isNotEmpty
                    ? tr('没有匹配的备忘录', 'No matching notes')
                    : scope == VaultNoteScope.trash
                    ? tr('最近删除为空', 'Recently Deleted is empty')
                    : tr('还没有备忘录', 'No notes yet'),
                style: const TextStyle(color: slate),
              ),
            ),
          )
        else
          Expanded(
            child: VaultResumeScroll(
              key: ValueKey((scope, folder)),
              initialOffset: widget.resumeLocation?.noteListOffset ?? 0,
              onScroll: (offset) {
                if (vault.unlocked) {
                  widget.resumeLocation?.noteListOffset = search.text.isEmpty
                      ? offset
                      : 0;
                }
              },
              builder: (controller) => ListView.separated(
                controller: controller,
                padding: EdgeInsets.only(bottom: widget.bottomClearance),
                itemCount: notes.length,
                separatorBuilder: (_, _) => const Divider(
                  height: 1,
                  indent: 16,
                  endIndent: 16,
                  color: line,
                ),
                itemBuilder: (_, i) {
                  final n = notes[i];
                  final protected = vault.isNoteProtected(n);
                  final locked =
                      protected &&
                      (scope != VaultNoteScope.folder ||
                          vault.noteLock(n.id) != null ||
                          search.text.trim().isNotEmpty ||
                          !_access.canRead(vault, n));
                  final title = locked
                      ? tr('已锁定的备忘录', 'Locked note')
                      : n.displayTitle;
                  final preview = locked ? '' : _preview(n);
                  final d = (n.deletedAt ?? n.updatedAt).toLocal();
                  final now = DateTime.now();
                  final date = DateUtils.isSameDay(d, now)
                      ? '${d.hour.toString().padLeft(2, '0')}:${d.minute.toString().padLeft(2, '0')}'
                      : d.year == now.year
                      ? '${d.month}/${d.day}'
                      : '${d.year}/${d.month}/${d.day}';
                  return Dismissible(
                    key: ValueKey('note-swipe-${n.id}'),
                    direction: DismissDirection.endToStart,
                    background: Container(
                      alignment: Alignment.centerRight,
                      padding: const EdgeInsets.only(right: 24),
                      color: Theme.of(context).colorScheme.error,
                      child: Icon(
                        n.deletedAt == null
                            ? Icons.delete_outline
                            : Icons.delete_forever_outlined,
                        color: Theme.of(context).colorScheme.onError,
                      ),
                    ),
                    confirmDismiss: (_) async {
                      // The vault publishes the deletion to all listeners.
                      // A cancelled challenge or failed write leaves the row intact.
                      await _swipeDelete(n);
                      return false;
                    },
                    child: ListTile(
                      key: ValueKey('note-row-${n.id}'),
                      selected: !compact && draft?.value.id == n.id,
                      selectedTileColor: const Color(0xffe8f1eb),
                      contentPadding: EdgeInsets.symmetric(horizontal: padding),
                      title: Row(
                        children: [
                          if (protected)
                            Padding(
                              padding: const EdgeInsets.only(right: 5),
                              child: Icon(
                                locked
                                    ? Icons.lock_outline
                                    : Icons.lock_open_outlined,
                                size: 16,
                                color: leaf,
                              ),
                            ),
                          if (n.pinned && scope != VaultNoteScope.trash)
                            const Padding(
                              padding: EdgeInsets.only(right: 5),
                              child: Icon(
                                Icons.push_pin,
                                size: 15,
                                color: leaf,
                              ),
                            ),
                          Expanded(
                            child: Text(
                              title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontWeight: FontWeight.w600,
                                color: ink,
                              ),
                            ),
                          ),
                        ],
                      ),
                      subtitle: Text(
                        preview.isEmpty ? date : '$date  $preview',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 13, color: slate),
                      ),
                      onTap: () => _open(n),
                    ),
                  );
                },
              ),
            ),
          ),
      ],
    );
  }

  String _preview(VaultNote note) {
    final lines = LineSplitter.split(note.body)
        .followedBy(note.checklist.map((item) => item.text))
        .map((s) => s.trim())
        .where((s) => s.isNotEmpty);
    final excerpt =
        (note.title.trim().isEmpty ? lines.skip(1) : lines).firstOrNull;
    return excerpt?.characters.take(120).toString() ?? '';
  }

  @override
  Widget build(BuildContext context) {
    if (!vault.unlocked) return const SizedBox.shrink();
    if (widget.pickForAsset) return _assetPicker();
    if (widget.linkedNoteId case final id?) return _linkedEditor(id);
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.keyN, meta: true): () =>
            _open(null),
        const SingleActivator(LogicalKeyboardKey.keyF, meta: true):
            _focusSearch,
      },
      child: Focus(
        autofocus: true,
        child: LayoutBuilder(
          builder: (_, box) {
            final compact = box.maxWidth < 670;
            final d = draft != null && _access.canRead(vault, draft!.value)
                ? draft
                : null;
            final editor = d == null
                ? ColoredBox(
                    color: Colors.white,
                    child: Center(
                      child: Text(
                        tr('选择或新建一篇备忘录', 'Select or create a note'),
                        style: TextStyle(color: slate),
                      ),
                    ),
                  )
                : _Editor(
                    key: ObjectKey(d),
                    draft: d,
                    initialOffset: widget.resumeLocation?.noteEditorOffset ?? 0,
                    onScroll: (offset) {
                      if (vault.unlocked && identical(draft, d)) {
                        widget.resumeLocation?.noteEditorOffset = offset;
                      }
                    },
                    folderName: d.value.deletedAt != null
                        ? tr('最近删除', 'Recently Deleted')
                        : folderName(d.value.folderId),
                    compact: compact,
                    onBack: _back,
                    onMove: _move,
                    onDelete: _remove,
                    onPurge: () => _remove(permanently: true),
                    onRestore: () => _remove(restore: true),
                    onPassword: _password,
                    onLock: _relock,
                  );
            return Column(
              children: [
                if (error != null)
                  Material(
                    color: Theme.of(context).colorScheme.errorContainer,
                    child: ListTile(
                      dense: true,
                      title: Text(error!),
                      trailing: IconButton(
                        tooltip: tr('关闭提示', 'Dismiss'),
                        icon: const Icon(Icons.close),
                        onPressed: () => setState(() => error = null),
                      ),
                    ),
                  ),
                Expanded(
                  child: compact
                      ? mobileEditor && d != null
                            ? IosBackSwipe(onBack: _back, child: editor)
                            : _list(true)
                      : Row(
                          children: [
                            SizedBox(
                              width: (box.maxWidth * .34).clamp(238.0, 325.0),
                              child: _list(false),
                            ),
                            const VerticalDivider(width: 1, color: line),
                            Expanded(child: editor),
                          ],
                        ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}
