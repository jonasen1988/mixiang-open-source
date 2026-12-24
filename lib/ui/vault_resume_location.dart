import 'package:flutter/widgets.dart';

enum SettingsPanel { health, devices }

enum VaultNoteScope { all, unfiled, folder, trash }

/// Only navigation IDs and positions are retained while the vault is locked.
class VaultResumeLocation {
  int page = 0;
  SettingsPanel? settingsPanel;
  int healthTab = 0;
  Alignment jumpPosition = Alignment.centerLeft;
  // These fields are detached before locking. Only Gate hands them to the
  // encrypted device-local navigation store, never to the general ID map.
  final filters = <int, String>{};
  Map<String, String> get filterSnapshot => {
    for (final e in filters.entries)
      if (e.value.isNotEmpty && e.value.length <= 512)
        e.key.toString(): e.value,
  };
  void restoreFilters(Object? saved) {
    filters.clear();
    if (saved is! Map) return;
    for (final i in [0, 1]) {
      final text = saved[i.toString()];
      if (text is String && text.length <= 512) filters[i] = text;
    }
  }

  String? platformId,
      selectedAsset,
      selectedAccount,
      editorPlatformId,
      editingAccountId;
  final List<String> accountHistory = [];
  bool editing = false;

  VaultNoteScope noteScope = VaultNoteScope.all;
  String? noteFolderId, noteId;
  bool newNote = false;
  double noteListOffset = 0, noteEditorOffset = 0;

  final _scroll = <String, double>{};
  double offsetFor(String screen) => _scroll[screen] ?? 0;
  void rememberOffset(String screen, double offset) => _scroll[screen] = offset;

  Map<String, dynamic> toMap() => {
    'page': page,
    if (settingsPanel != null) 'settingsPanel': settingsPanel?.name,
    'healthTab': healthTab,
    if (jumpPosition != Alignment.centerLeft)
      'jumpPosition': [jumpPosition.x, jumpPosition.y],
    'platform': platformId,
    'account': selectedAccount,
    if (selectedAsset != null && selectedAccount != null)
      'asset': selectedAsset,
    if (accountHistory.isNotEmpty) 'accountHistory': [...accountHistory],
    'editorPlatform': editorPlatformId,
    'editingAccount': editingAccountId,
    'editing': editing,
    'noteScope': noteScope.name,
    'folder': noteFolderId,
    'note': noteId,
    'newNote': newNote,
    'listOffset': noteListOffset,
    'noteOffset': noteEditorOffset,
    'scroll': Map<String, double>.of(_scroll),
  };

  void restore(Map<String, dynamic> saved) {
    clear();
    double offset(Object? n) =>
        n is num && n.isFinite && n >= 0 ? n.toDouble() : 0;
    final tab = saved['page'];
    page = tab is int && tab >= 0 && tab < 4 ? tab : 0;
    if (page == 3) {
      settingsPanel = SettingsPanel.values
          .where((t) => t.name == saved['settingsPanel'])
          .firstOrNull;
    }
    if (saved['jumpPosition'] case [
      num x,
      num y,
    ] when x.isFinite && y.isFinite) {
      jumpPosition = Alignment(
        x.toDouble().clamp(-1.0, 1.0),
        y.toDouble().clamp(-1.0, 1.0),
      );
    }
    final index = saved['healthTab'];
    if (index is int && index >= 0 && index < 3) healthTab = index;
    platformId = saved['platform'] as String?;
    selectedAccount = saved['account'] as String?;
    selectedAsset = selectedAccount == null ? null : saved['asset'] as String?;
    final previous = saved['accountHistory'];
    if (selectedAccount != null && previous is List) {
      accountHistory.addAll(previous.whereType<String>());
    }
    editorPlatformId = saved['editorPlatform'] as String?;
    editingAccountId = saved['editingAccount'] as String?;
    editing = saved['editing'] == true && editorPlatformId != null;
    noteScope =
        VaultNoteScope.values
            .where((v) => v.name == saved['noteScope'])
            .firstOrNull ??
        VaultNoteScope.all;
    noteFolderId = saved['folder'] as String?;
    noteId = saved['note'] as String?;
    newNote = saved['newNote'] == true;
    noteListOffset = offset(saved['listOffset']);
    noteEditorOffset = offset(saved['noteOffset']);
    final scroll = saved['scroll'];
    if (scroll is Map) {
      for (final e in scroll.entries) {
        if (e.key is String) _scroll[e.key as String] = offset(e.value);
      }
    }
  }

  void clear() {
    _scroll.clear();
    jumpPosition = Alignment.centerLeft;
    filters.clear();
    settingsPanel = null;
    healthTab = 0;
    page = 0;
    platformId = selectedAsset = selectedAccount = editorPlatformId =
        editingAccountId = null;
    accountHistory.clear();
    editing = false;
    noteScope = VaultNoteScope.all;
    noteFolderId = noteId = null;
    newNote = false;
    noteListOffset = noteEditorOffset = 0;
  }
}

// The controller belongs to the live view; only its numeric offset survives a lock.
class VaultResumeScroll extends StatefulWidget {
  const VaultResumeScroll({
    super.key,
    required this.initialOffset,
    required this.onScroll,
    required this.builder,
  });
  final double initialOffset;
  final ValueChanged<double> onScroll;
  final Widget Function(ScrollController) builder;
  @override
  State<VaultResumeScroll> createState() => _VaultResumeScrollState();
}

class _VaultResumeScrollState extends State<VaultResumeScroll> {
  late final controller = ScrollController(
    initialScrollOffset: widget.initialOffset,
    keepScrollOffset: false,
  )..addListener(_moved);
  void _moved() {
    if (controller.hasClients) {
      widget.onScroll(controller.offset.clamp(0.0, double.infinity));
    }
  }

  @override
  void dispose() {
    controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.builder(controller);
}
