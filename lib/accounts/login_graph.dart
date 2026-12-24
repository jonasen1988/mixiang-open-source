import 'package:flutter/material.dart';

import '../ui/l10n.dart';
import '../ui/style.dart';
import '../vault/vault.dart';

typedef LoginNode = ({VaultAccount account, int depth});

/// Follow providers up to the root, then show the entire related subtree.
/// Imported broken chains and cycles must never cause an unbounded traversal.
List<LoginNode> loginGraph(VaultAccount selected, List<VaultAccount> accounts) {
  final byId = {for (final a in accounts) a.id: a, selected.id: selected};
  final children = <String, List<VaultAccount>>{};
  for (final a in byId.values) {
    final parent = a.loginAccountId;
    if (parent != null && parent != a.id) (children[parent] ??= []).add(a);
  }
  final visited = <String>{};
  var root = selected;
  while (visited.add(root.id)) {
    final parent = byId[root.loginAccountId];
    if (parent == null) break;
    root = parent;
  }
  visited.clear();
  final stack = <LoginNode>[(account: root, depth: 0)];
  final result = <LoginNode>[];
  while (stack.isNotEmpty) {
    final node = stack.removeLast();
    if (!visited.add(node.account.id)) continue;
    result.add(node);
    final branches = children[node.account.id];
    if (branches == null) continue;
    branches.sort(
      (a, b) => a.platform.toLowerCase().compareTo(b.platform.toLowerCase()),
    );
    for (final child in branches.reversed) {
      stack.add((account: child, depth: node.depth + 1));
    }
  }
  return result;
}

class LoginGraphButton extends StatelessWidget {
  const LoginGraphButton({
    super.key,
    required this.selected,
    required this.accounts,
    required this.onOpen,
  });
  final VaultAccount selected;
  final List<VaultAccount> accounts;
  final ValueChanged<VaultAccount>? onOpen;

  Future<void> _show(BuildContext context) async {
    final nodes = loginGraph(selected, accounts);
    final chosen = await showDialog<VaultAccount>(
      context: context,
      useRootNavigator: false,
      builder: (dialog) => AlertDialog(
        title: Text(tr('登录关联图', 'Linked sign-ins')),
        contentPadding: const EdgeInsets.fromLTRB(12, 12, 12, 0),
        content: SizedBox(
          width: 450,
          height: (nodes.length * 80.0 + 56).clamp(160, 440),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                child: Text(
                  tr(
                    '下级平台使用上一级账户登录',
                    'Each child signs in with the account above it.',
                  ),
                  style: const TextStyle(color: slate, fontSize: 13),
                ),
              ),
              const SizedBox(height: 10),
              Expanded(
                child: ListView.builder(
                  itemCount: nodes.length,
                  itemBuilder: (_, index) {
                    final node = nodes[index];
                    final account = node.account;
                    final current = account.id == selected.id;
                    final description = [
                      account.label,
                      account.username,
                    ].where((s) => s.isNotEmpty).toSet().join(' · ');
                    final canOpen = !current && onOpen != null;
                    return Padding(
                      padding: EdgeInsets.only(
                        left: node.depth.clamp(0, 4) * 12.0,
                      ),
                      child: ListTile(
                        key: ValueKey('login-node-${account.id}'),
                        selected: current,
                        selectedTileColor: const Color(0xffe8f1eb),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(10),
                        ),
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: 10,
                        ),
                        leading: Icon(
                          node.depth == 0
                              ? Icons.account_tree_outlined
                              : Icons.subdirectory_arrow_right_rounded,
                          size: 20,
                          color: leaf,
                        ),
                        minLeadingWidth: 20,
                        horizontalTitleGap: 8,
                        title: Text(
                          account.platform,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                        subtitle: description.isEmpty
                            ? null
                            : Text(
                                description,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                              ),
                        trailing: current
                            ? const Icon(
                                Icons.check_circle_outline,
                                color: leaf,
                                size: 19,
                              )
                            : canOpen
                            ? const Icon(Icons.chevron_right_rounded, size: 19)
                            : null,
                        onTap: canOpen
                            ? () => Navigator.of(dialog).pop(account)
                            : null,
                      ),
                    );
                  },
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialog).pop(),
            child: Text(tr('关闭', 'Close')),
          ),
        ],
      ),
    );
    if (context.mounted && chosen != null) onOpen?.call(chosen);
  }

  @override
  Widget build(BuildContext context) => TextButton.icon(
    onPressed: () => _show(context),
    icon: const Icon(Icons.account_tree_outlined, size: 18),
    label: Text(tr('登录关联图', 'Linked sign-ins')),
  );
}
