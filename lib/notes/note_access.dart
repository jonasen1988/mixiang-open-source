part of 'notes_page.dart';

// A native scene can leave the foreground before Flutter sends a lifecycle
// event. Gate and the page both call the same idempotent relock path.
final _activeNotePages = Expando<Set<_VaultNotesPageState>>();

void relockProtectedNotes(VaultController vault) {
  for (final page
      in _activeNotePages[vault]?.toList() ?? <_VaultNotesPageState>[]) {
    page._relock();
  }
}

enum _PasswordAction { unlock, create, change, remove }

/// Grants last only in this view and are bound to the verifier that was
/// checked. A synced password change immediately invalidates a previous grant.
class _NoteAccess {
  final _grants = <String, String>{};
  DialogRoute<bool>? _dialog;
  int generation = 0;

  void reset() {
    generation++;
    _grants.clear();
    final route = _dialog;
    _dialog = null;
    if (route != null && route.isActive) route.navigator?.removeRoute(route);
  }

  void retain({String? folder, VaultNote? note}) {
    _grants.removeWhere(
      (id, _) => id != folder && id != note?.folderId && id != note?.id,
    );
  }

  void refresh(VaultController vault) {
    _grants.removeWhere((id, verifier) => vault.noteLock(id) != verifier);
  }

  bool allowed(VaultController vault, String? id) {
    if (id == null) return true;
    final lock = vault.noteLock(id);
    return lock == null || _grants[id] == lock;
  }

  bool canRead(VaultController vault, VaultNote note) =>
      vault.unlocked &&
      allowed(vault, note.folderId) &&
      allowed(vault, note.id) &&
      // A protected snapshot can arrive before the matching folder record.
      // Missing verifier data never counts as an unlock.
      (note.lockHash == null || vault.noteLock(note.id) != null) &&
      (note.folderLockHash == null ||
          (note.folderId != null && vault.noteLock(note.folderId!) != null));

  Future<bool> request(
    BuildContext context,
    VaultController vault,
    String id, {
    required bool folder,
    _PasswordAction action = _PasswordAction.unlock,
  }) async {
    if (!context.mounted || !vault.unlocked || _dialog != null) return false;
    final verifier = vault.noteLock(id);
    final unlocking = action == _PasswordAction.unlock;
    if (unlocking && allowed(vault, id)) return true;
    if ((action == _PasswordAction.create) != (verifier == null)) return false;
    final ticket = generation;
    final session = vault.sessionGeneration;
    bool current() =>
        context.mounted &&
        vault.unlocked &&
        vault.sessionGeneration == session &&
        generation == ticket;
    final dialog = DialogRoute<bool>(
      context: context,
      barrierDismissible: false,
      builder: (_) => _NotePasswordDialog(
        folder: folder,
        action: action,
        submit: (password, next) async {
          if (!current() || vault.noteLock(id) != verifier) {
            throw VaultException(
              tr('密码设置已更改，请重新打开。', 'Password changed. Open this item again.'),
            );
          }
          if (unlocking) return vault.verifyNotePassword(id, password);
          await vault.setNotePassword(
            id,
            action == _PasswordAction.remove ? null : next,
            currentPassword: verifier == null ? null : password,
          );
          return true;
        },
      ),
    );
    _dialog = dialog;
    try {
      final accepted = await Navigator.of(
        context,
        rootNavigator: true,
      ).push(dialog);
      if (accepted != true || !current()) return false;
      if (unlocking) {
        if (verifier == null || vault.noteLock(id) != verifier) return false;
        _grants[id] = verifier;
      } else {
        _grants.remove(id);
      }
      return true;
    } finally {
      if (_dialog == dialog) _dialog = null;
    }
  }
}

class _NotePasswordDialog extends StatefulWidget {
  const _NotePasswordDialog({
    required this.folder,
    required this.action,
    required this.submit,
  });

  final bool folder;
  final _PasswordAction action;
  final Future<bool> Function(String current, String next) submit;

  @override
  State<_NotePasswordDialog> createState() => _NotePasswordDialogState();
}

class _NotePasswordDialogState extends State<_NotePasswordDialog> {
  final _current = TextEditingController();
  final _next = TextEditingController();
  final _confirm = TextEditingController();
  String? _error;
  bool _busy = false;

  bool get _unlock => widget.action == _PasswordAction.unlock;
  bool get _create => widget.action == _PasswordAction.create;
  bool get _remove => widget.action == _PasswordAction.remove;

  @override
  void dispose() {
    _current.dispose();
    _next.dispose();
    _confirm.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_busy) return;
    if ((!_create && _current.text.isEmpty) ||
        (!_unlock && !_remove && _next.text.isEmpty)) {
      setState(() => _error = tr('请输入密码。', 'Enter a password.'));
      return;
    }
    if (_next.text != _confirm.text) {
      setState(() => _error = tr('两次输入的密码不一致。', 'Passwords do not match.'));
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final ok = await widget.submit(_current.text, _next.text);
      if (!mounted || ModalRoute.of(context)?.isCurrent != true) return;
      if (ok) {
        Navigator.of(context).pop(true);
      } else {
        setState(() {
          _current.clear();
          _error = tr('密码不正确，请重试。', 'Incorrect password. Try again.');
        });
      }
    } catch (e) {
      if (mounted) setState(() => _error = displayError(e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Widget _field(
    String key,
    String label,
    TextEditingController controller, {
    bool last = false,
    bool first = false,
  }) => Padding(
    padding: const EdgeInsets.only(top: 12),
    child: TextField(
      key: ValueKey('note-password-$key'),
      autofocus: first,
      controller: controller,
      enabled: !_busy,
      obscureText: true,
      keyboardType: TextInputType.visiblePassword,
      autocorrect: false,
      enableSuggestions: false,
      enableIMEPersonalizedLearning: false,
      smartQuotesType: SmartQuotesType.disabled,
      smartDashesType: SmartDashesType.disabled,
      textInputAction: last ? TextInputAction.done : TextInputAction.next,
      onSubmitted: last ? (_) => _submit() : null,
      decoration: InputDecoration(labelText: label),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final title = switch (widget.action) {
      _PasswordAction.unlock =>
        widget.folder
            ? tr('解锁文件夹', 'Unlock folder')
            : tr('解锁备忘录', 'Unlock note'),
      _PasswordAction.create =>
        widget.folder
            ? tr('设置文件夹密码', 'Set folder password')
            : tr('设置备忘录密码', 'Set note password'),
      _PasswordAction.change =>
        widget.folder
            ? tr('修改文件夹密码', 'Change folder password')
            : tr('修改备忘录密码', 'Change note password'),
      _PasswordAction.remove =>
        widget.folder
            ? tr('移除文件夹密码', 'Remove folder password')
            : tr('移除备忘录密码', 'Remove note password'),
    };
    return AlertDialog(
      scrollable: true,
      title: Text(title),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (_create || widget.action == _PasswordAction.change)
            Text(
              tr(
                '请妥善保管独立密码。忘记时，可在设置中用主密码移除全部备忘录和文件夹密码。',
                'Keep this password safe. If you forget it, use your master password in Settings to remove all note and folder passwords.',
              ),
            ),
          if (!_create)
            _field(
              'current',
              _unlock ? tr('密码', 'Password') : tr('当前密码', 'Current password'),
              _current,
              first: true,
              last: _unlock || _remove,
            ),
          if (!_unlock && !_remove) ...[
            _field('new', tr('新密码', 'New password'), _next, first: _create),
            _field(
              'confirm',
              tr('确认密码', 'Confirm password'),
              _confirm,
              last: true,
            ),
          ],
          if (_error != null)
            Padding(
              padding: const EdgeInsets.only(top: 12),
              child: Text(
                _error!,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: _busy ? null : () => Navigator.of(context).pop(false),
          child: Text(tr('取消', 'Cancel')),
        ),
        FilledButton(
          key: const ValueKey('note-password-submit'),
          onPressed: _busy ? null : _submit,
          child: Text(
            _busy
                ? tr('处理中…', 'Working…')
                : _unlock
                ? tr('解锁', 'Unlock')
                : _remove
                ? tr('移除', 'Remove')
                : tr('保存', 'Save'),
          ),
        ),
      ],
    );
  }
}
