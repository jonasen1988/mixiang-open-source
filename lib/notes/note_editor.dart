part of 'notes_page.dart';

class _Editor extends StatelessWidget {
  const _Editor({
    super.key,
    required this.draft,
    required this.initialOffset,
    required this.onScroll,
    required this.folderName,
    required this.compact,
    required this.onBack,
    required this.onMove,
    required this.onDelete,
    required this.onRestore,
    required this.onPurge,
    required this.onPassword,
    required this.onLock,
  });

  final _NoteDraft draft;
  final double initialOffset;
  final ValueChanged<double> onScroll;
  final String folderName;
  final bool compact;
  final VoidCallback onBack, onMove, onDelete, onRestore, onPurge;
  final ValueChanged<_PasswordAction> onPassword;
  final VoidCallback onLock;

  @override
  Widget build(BuildContext context) {
    final note = draft.value;
    final deleted = note.deletedAt != null;
    final hasPassword = draft.vault.noteLock(note.id) != null;
    final title = TextStyle(
      fontSize: compact ? 27 : 30,
      height: 1.28,
      fontWeight: FontWeight.w700,
      color: ink,
    );
    void editItem(String id, {String? text, bool? checked}) {
      final current = draft.value;
      draft.change(
        current.copyWith(
          checklist: [
            for (final item in current.checklist)
              if (item.id != id)
                item
              else
                VaultChecklistItem(
                  id: id,
                  text: text ?? item.text,
                  checked: checked ?? item.checked,
                ),
          ],
        ),
        typing: text != null,
      );
    }

    return ColoredBox(
      color: Colors.white,
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 4),
            child: Row(
              children: [
                if (compact)
                  IconButton(
                    tooltip: tr('返回备忘录列表', 'Back to notes'),
                    onPressed: onBack,
                    icon: const Icon(Icons.arrow_back_rounded),
                  ),
                const SizedBox(width: 6),
                const Icon(Icons.folder_outlined, size: 16, color: slate),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    folderName,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(color: slate, fontSize: 13),
                  ),
                ),
                if (!deleted) ...[
                  IconButton(
                    tooltip: note.pinned
                        ? tr('取消置顶', 'Unpin')
                        : tr('置顶备忘录', 'Pin note'),
                    onPressed: () =>
                        draft.change(note.copyWith(pinned: !note.pinned)),
                    color: note.pinned ? leaf : slate,
                    icon: Icon(
                      note.pinned ? Icons.push_pin : Icons.push_pin_outlined,
                      size: 20,
                    ),
                  ),
                  PopupMenuButton<String>(
                    tooltip: tr('备忘录操作', 'Note options'),
                    onSelected: (action) {
                      if (action == 'move') onMove();
                      if (action == 'delete') onDelete();
                      if (action == 'lock') onLock();
                      if (action == 'password') {
                        onPassword(
                          hasPassword
                              ? _PasswordAction.change
                              : _PasswordAction.create,
                        );
                      }
                      if (action == 'removePassword') {
                        onPassword(_PasswordAction.remove);
                      }
                    },
                    itemBuilder: (_) => [
                      if (draft.vault.isNoteProtected(note))
                        PopupMenuItem(
                          value: 'lock',
                          child: Text(tr('立即锁定', 'Lock now')),
                        ),
                      PopupMenuItem(
                        key: const ValueKey('note-password'),
                        value: 'password',
                        child: Text(
                          hasPassword
                              ? tr('修改备忘录密码', 'Change note password')
                              : tr('设置备忘录密码', 'Set note password'),
                        ),
                      ),
                      if (hasPassword)
                        PopupMenuItem(
                          value: 'removePassword',
                          child: Text(tr('移除备忘录密码', 'Remove note password')),
                        ),
                      PopupMenuItem(
                        value: 'move',
                        child: Text(tr('移动到文件夹', 'Move to folder')),
                      ),
                      PopupMenuItem(
                        value: 'delete',
                        child: Text(tr('移到最近删除', 'Move to Recently Deleted')),
                      ),
                    ],
                  ),
                ] else ...[
                  TextButton(
                    onPressed: onRestore,
                    child: Text(tr('恢复备忘录', 'Restore note')),
                  ),
                  IconButton(
                    tooltip: tr('永久删除备忘录', 'Delete note permanently'),
                    onPressed: onPurge,
                    icon: const Icon(Icons.delete_forever_outlined),
                  ),
                ],
              ],
            ),
          ),
          const Divider(height: 1, color: line),
          if (draft.error != null)
            Material(
              color: Theme.of(context).colorScheme.errorContainer,
              child: ListTile(
                dense: true,
                title: Text(
                  tr('未保存 · ${draft.error}', 'Not saved · ${draft.error}'),
                ),
                trailing: TextButton(
                  onPressed: () =>
                      unawaited(draft.finish().catchError((Object _) {})),
                  child: Text(tr('重试保存', 'Retry save')),
                ),
              ),
            ),
          Expanded(
            child: VaultResumeScroll(
              initialOffset: initialOffset,
              onScroll: onScroll,
              builder: (controller) => ListView(
                controller: controller,
                padding: EdgeInsets.fromLTRB(
                  compact ? 20 : 28,
                  22,
                  compact ? 20 : 28,
                  70,
                ),
                children: [
                  Text(
                    deleted
                        ? tr(
                            '删除于 ${shortDate(note.deletedAt!, includeTime: true)}',
                            'Deleted ${shortDate(note.deletedAt!, includeTime: true)}',
                          )
                        : draft.writing || draft.dirty
                        ? tr('正在保存…', 'Saving…')
                        : draft.baseline == null
                        ? tr('新备忘录', 'New note')
                        : tr(
                            '${shortDate(note.updatedAt, includeTime: true)} 更新',
                            'Updated ${shortDate(note.updatedAt, includeTime: true)}',
                          ),
                    style: const TextStyle(fontSize: 12, color: slate),
                  ),
                  const SizedBox(height: 12),
                  _NoteText(
                    draft: draft,
                    key: const ValueKey('note-title'),
                    value: note.title,
                    hint: tr('标题', 'Title'),
                    autofocus:
                        draft.baseline == null &&
                        note.title.isEmpty &&
                        note.body.isEmpty,
                    style: title,
                    readOnly: deleted,
                    onChanged: (text) => draft.change(
                      draft.value.copyWith(title: text),
                      typing: true,
                    ),
                  ),
                  const SizedBox(height: 12),
                  _NoteText(
                    draft: draft,
                    key: const ValueKey('note-body'),
                    value: note.body,
                    hint: tr('写点什么…', 'Start writing…'),
                    style: const TextStyle(
                      fontSize: 16,
                      color: ink,
                      height: 1.55,
                    ),
                    readOnly: deleted,
                    minLines: 3,
                    onChanged: (text) => draft.change(
                      draft.value.copyWith(body: text),
                      typing: true,
                    ),
                  ),
                  if (note.checklist.isNotEmpty) const SizedBox(height: 10),
                  for (final item in note.checklist)
                    Row(
                      key: ValueKey('note-check-row-${item.id}'),
                      children: [
                        Checkbox(
                          value: item.checked,
                          semanticLabel: item.text.isEmpty
                              ? tr('清单项', 'Checklist item')
                              : item.text,
                          onChanged: deleted
                              ? null
                              : (value) =>
                                    editItem(item.id, checked: value ?? false),
                        ),
                        Expanded(
                          child: _NoteText(
                            draft: draft,
                            key: ValueKey('note-check-${item.id}'),
                            value: item.text,
                            hint: tr('清单项', 'Checklist item'),
                            readOnly: deleted,
                            style: TextStyle(
                              fontSize: 15,
                              color: item.checked ? slate : ink,
                              decoration: item.checked
                                  ? TextDecoration.lineThrough
                                  : null,
                            ),
                            onChanged: (text) => editItem(item.id, text: text),
                          ),
                        ),
                        if (!deleted)
                          IconButton(
                            tooltip: tr('移除清单项', 'Remove item'),
                            iconSize: 17,
                            icon: const Icon(Icons.close),
                            onPressed: () => draft.change(
                              draft.value.copyWith(
                                checklist: draft.value.checklist
                                    .where((x) => x.id != item.id)
                                    .toList(),
                              ),
                            ),
                          ),
                      ],
                    ),
                  if (!deleted)
                    Align(
                      alignment: Alignment.centerLeft,
                      child: TextButton.icon(
                        key: const ValueKey('note-add-check'),
                        onPressed: () {
                          draft.change(
                            draft.value.copyWith(
                              checklist: [
                                ...draft.value.checklist,
                                VaultChecklistItem(
                                  id: VaultChecklistItem.newId(),
                                  text: '',
                                ),
                              ],
                            ),
                          );
                        },
                        icon: const Icon(Icons.checklist_rounded, size: 19),
                        label: Text(tr('添加清单项', 'Add item')),
                      ),
                    ),
                  _VoicePanel(draft: draft),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

// Retain the platform's active composing region and caret across saves and
// list reorders. Apply an external update only when the actual text changes.
class _NoteText extends StatefulWidget {
  const _NoteText({
    required super.key,
    required this.draft,
    required this.value,
    required this.hint,
    required this.style,
    required this.readOnly,
    required this.onChanged,
    this.minLines = 1,
    this.autofocus = false,
  });
  final _NoteDraft draft;
  final String value, hint;
  final TextStyle style;
  final bool readOnly, autofocus;
  final int minLines;
  final ValueChanged<String> onChanged;
  @override
  State<_NoteText> createState() => _NoteTextState();
}

class _NoteTextState extends State<_NoteText> {
  late final controller = TextEditingController(text: widget.value)
    ..addListener(_input);
  late final focus = FocusNode()..addListener(_focusChanged);
  late String accepted = widget.value;
  bool applying = false;
  bool hadFocus = false;

  void _focusChanged() {
    final lostFocus = hadFocus && !focus.hasFocus;
    hadFocus = focus.hasFocus;
    if (lostFocus && (widget.draft.dirty || widget.draft.composing)) {
      unawaited(widget.draft.finish().catchError((Object _) {}));
    }
  }

  void _input() {
    if (applying || widget.readOnly) return;
    final value = controller.value;
    final id = widget.key!;
    if (!value.composing.isCollapsed && value.isComposingRangeValid) {
      final apply = widget.onChanged;
      widget.draft.stage(id, () => apply(value.text));
      return;
    }
    widget.draft.clearStage(id);
    if (accepted == value.text) return;
    accepted = value.text;
    widget.onChanged(value.text);
  }

  @override
  void didUpdateWidget(_NoteText oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (controller.text == widget.value ||
        !controller.value.composing.isCollapsed ||
        oldWidget.value == widget.value) {
      return;
    }
    final selection = controller.selection;
    accepted = widget.value;
    applying = true;
    controller.value = TextEditingValue(
      text: widget.value,
      selection: TextSelection(
        baseOffset: selection.baseOffset.clamp(0, widget.value.length),
        extentOffset: selection.extentOffset.clamp(0, widget.value.length),
      ),
    );
    applying = false;
  }

  @override
  void dispose() {
    controller.dispose();
    focus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => TextField(
    controller: controller,
    focusNode: focus,
    autofocus: widget.autofocus,
    style: widget.style,
    readOnly: widget.readOnly,
    minLines: widget.minLines,
    maxLines: null,
    autocorrect: false,
    enableSuggestions: false,
    enableIMEPersonalizedLearning: false,
    decoration: InputDecoration(
      isCollapsed: true,
      filled: false,
      border: InputBorder.none,
      enabledBorder: InputBorder.none,
      focusedBorder: InputBorder.none,
      hintText: widget.readOnly ? null : widget.hint,
      hintStyle: widget.style.copyWith(color: const Color(0xff85938b)),
    ),
  );
}
