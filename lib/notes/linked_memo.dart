part of 'notes_page.dart';

/// Asset routes share the regular note authorisation, relocking, drafts and
/// voice handling. No separate "unlocked" flag is kept in account state.
extension _LinkedMemo on _VaultNotesPageState {
  Future<void> _openLinked(String id) async {
    final value = _find(id);
    if (value != null && value.deletedAt == null) await _open(value);
  }

  Future<void> _leaveLinked() async {
    if (!await _ready() ||
        !mounted ||
        ModalRoute.of(context)?.isCurrent != true) {
      return;
    }
    Navigator.of(context).pop();
  }

  Widget _linkedEditor(String id) {
    final current = draft;
    final note = _find(id);
    final available = note != null && note.deletedAt == null;
    final showEditor =
        available &&
        current != null &&
        current.value.id == id &&
        _access.canRead(vault, note) &&
        _access.canRead(vault, current.value);
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (popped, _) {
        if (!popped) _leaveLinked();
      },
      child: Scaffold(
        appBar: showEditor
            ? null
            : AppBar(title: Text(tr('关联备忘录', 'Linked note'))),
        body: SafeArea(
          child: showEditor
              ? IosBackSwipe(
                  onBack: _leaveLinked,
                  child: _Editor(
                    key: ObjectKey(current),
                    draft: current,
                    initialOffset: 0,
                    onScroll: (_) {},
                    folderName: folderName(current.value.folderId),
                    compact: true,
                    onBack: _leaveLinked,
                    onMove: _move,
                    onDelete: _remove,
                    onPurge: () => _remove(permanently: true),
                    onRestore: () => _remove(restore: true),
                    onPassword: _password,
                    onLock: _relock,
                  ),
                )
              : Center(
                  child: available
                      ? TextButton.icon(
                          icon: const Icon(Icons.lock_open_outlined),
                          onPressed: () => _openLinked(id),
                          label: Text(tr('打开备忘录', 'Open note')),
                        )
                      : Text(tr('备忘录不可用', 'Note unavailable')),
                ),
        ),
      ),
    );
  }

  Widget _assetPicker() {
    final notes = _visible();
    return Scaffold(
      appBar: AppBar(title: Text(tr('关联备忘录', 'Link note'))),
      body: SafeArea(
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.all(16),
              child: TextField(
                controller: search,
                focusNode: searchFocus,
                onChanged: (_) => _updateLinkedSearch(),
                decoration: InputDecoration(
                  prefixIcon: const Icon(Icons.search),
                  hintText: tr('搜索备忘录', 'Search notes'),
                ),
              ),
            ),
            Expanded(
              child: notes.isEmpty
                  ? Center(child: Text(tr('没有可关联的备忘录', 'No notes found')))
                  : ListView.builder(
                      itemCount: notes.length,
                      itemBuilder: (_, index) {
                        final note = notes[index];
                        final locked = !_access.canRead(vault, note);
                        return ListTile(
                          key: ValueKey('link-note-${note.id}'),
                          leading: Icon(
                            locked
                                ? Icons.lock_outline
                                : Icons.sticky_note_2_outlined,
                            color: leaf,
                          ),
                          title: Text(
                            locked
                                ? tr('已锁定的备忘录', 'Locked note')
                                : note.displayTitle,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                          ),
                          trailing: Icon(
                            locked ? Icons.chevron_right : Icons.link,
                          ),
                          onTap: () async {
                            final latest = _find(note.id);
                            if (latest == null || latest.deletedAt != null) {
                              return;
                            }
                            if (!_access.canRead(vault, latest)) {
                              // Authorise first, then let the user confirm the revealed title.
                              await _unlockForLink(latest);
                              return;
                            }
                            Navigator.of(context).pop(latest.id);
                          },
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
    );
  }
}
