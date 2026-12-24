import 'package:flutter/material.dart';

import '../ui/library.dart' show accountTitle;
import '../vault/vault.dart';

String _identity(VaultAccount account) {
  final title = accountTitle(account);
  return account.username.isEmpty || account.username == title
      ? title
      : '$title · ${account.username}';
}

class LoginAccountPicker extends StatelessWidget {
  const LoginAccountPicker({
    super.key,
    required this.accountId,
    required this.platformId,
    required this.accounts,
    required this.value,
    required this.onChanged,
  });

  final String accountId, platformId;
  final List<VaultAccount> accounts;
  final String? value;
  final ValueChanged<String?>? onChanged;

  List<VaultAccount> _candidates() => loginAccountCandidates(
    accountId: accountId,
    platformId: platformId,
    accounts: accounts,
  );

  Future<void> _choose(BuildContext context) async {
    FocusScope.of(context).unfocus();
    final candidates = _candidates();
    final id = await showDialog<String>(
      context: context,
      useRootNavigator: false,
      builder: (_) =>
          _LoginAccountDialog(accounts: candidates, selected: value),
    );
    if (context.mounted && id != null) onChanged?.call(id);
  }

  @override
  Widget build(BuildContext context) {
    const key = ValueKey('account-login-picker');
    final choose = onChanged == null ? null : () => _choose(context);
    if (value == null) {
      return Align(
        alignment: Alignment.centerLeft,
        child: Padding(
          padding: const EdgeInsets.only(bottom: 14),
          child: TextButton.icon(
            key: key,
            onPressed: choose,
            icon: const Icon(Icons.link),
            label: const Text('关联登录账户'),
          ),
        ),
      );
    }
    final selected = _candidates().where((a) => a.id == value).firstOrNull;
    final colors = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: Row(
        children: [
          Icon(
            selected == null ? Icons.link_off : Icons.link,
            size: 20,
            color: selected == null ? colors.error : colors.primary,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: selected == null
                ? Text('关联的登录账户已失效', style: TextStyle(color: colors.error))
                : Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '使用 ${selected.platform} 登录',
                        style: const TextStyle(fontWeight: FontWeight.w600),
                      ),
                      Text(
                        _identity(selected),
                        style: TextStyle(color: colors.onSurfaceVariant),
                      ),
                    ],
                  ),
          ),
          TextButton(key: key, onPressed: choose, child: const Text('更换')),
          IconButton(
            tooltip: '解除关联',
            onPressed: onChanged == null ? null : () => onChanged!(null),
            icon: const Icon(Icons.close, size: 20),
          ),
        ],
      ),
    );
  }
}

class _LoginAccountDialog extends StatefulWidget {
  const _LoginAccountDialog({required this.accounts, required this.selected});

  final List<VaultAccount> accounts;
  final String? selected;

  @override
  State<_LoginAccountDialog> createState() => _LoginAccountDialogState();
}

class _LoginAccountDialogState extends State<_LoginAccountDialog> {
  String query = '';

  @override
  Widget build(BuildContext context) {
    final terms = query.toLowerCase().trim().split(RegExp(r'\s+'));
    final results = widget.accounts.where((a) {
      final text = '${a.platform} ${a.label} ${a.username}'.toLowerCase();
      return terms.every(text.contains);
    }).toList();
    return Dialog(
      insetPadding: const EdgeInsets.all(16),
      constraints: const BoxConstraints(maxWidth: 460, maxHeight: 500),
      child: CustomScrollView(
        shrinkWrap: true,
        slivers: [
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(20, 12, 12, 8),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      '选择登录账户',
                      style: Theme.of(context).textTheme.titleLarge,
                    ),
                  ),
                  IconButton(
                    tooltip: '取消',
                    onPressed: () => Navigator.pop(context),
                    icon: const Icon(Icons.close),
                  ),
                ],
              ),
            ),
          ),
          if (widget.accounts.isNotEmpty)
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                child: TextField(
                  key: const ValueKey('account-login-search'),
                  autocorrect: false,
                  enableSuggestions: false,
                  enableIMEPersonalizedLearning: false,
                  decoration: const InputDecoration(
                    prefixIcon: Icon(Icons.search),
                    hintText: '搜索平台、账户别名或用户名',
                  ),
                  onChanged: (text) => setState(() => query = text),
                ),
              ),
            ),
          if (results.isEmpty)
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(20, 12, 20, 24),
                child: Text(
                  widget.accounts.isEmpty
                      ? '暂无可关联的账户，请先在其他平台添加账户。'
                      : '没有找到匹配的账户',
                ),
              ),
            )
          else
            SliverPadding(
              padding: const EdgeInsets.only(bottom: 12),
              sliver: SliverList.builder(
                itemCount: results.length,
                itemBuilder: (context, index) {
                  final a = results[index];
                  final selected = a.id == widget.selected;
                  return ListTile(
                    title: Text(a.platform),
                    subtitle: Text(_identity(a)),
                    selected: selected,
                    trailing: selected ? const Icon(Icons.check) : null,
                    onTap: () => Navigator.pop(context, a.id),
                  );
                },
              ),
            ),
        ],
      ),
    );
  }
}
