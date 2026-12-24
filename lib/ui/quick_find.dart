import 'package:flutter/material.dart';
import '../accounts/quick_account_row.dart';
import '../vault/vault.dart';
import 'l10n.dart';
import 'pinyin_search.dart';
import 'style.dart';

/// Transient and deliberately separate from both the platform filter and
/// the app-privacy activation gesture. Never index passwords or OTP secrets.
class QuickFind extends StatefulWidget {
  const QuickFind({super.key, required this.vault, required this.onOpen});
  final VaultController vault;
  final void Function(VaultAccount, VaultAsset?) onOpen;
  @override
  State<QuickFind> createState() => _QuickFindState();
}

class _QuickFindState extends State<QuickFind> {
  String query = '';
  final _search = LibrarySearch();
  final _scroll = ScrollController();
  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.vault,
    builder: (context, _) {
      if (!widget.vault.unlocked) return const SizedBox.shrink();
      final byId = {for (final a in widget.vault.accounts) a.id: a};
      bool hit(String text) => _search.matches(text, query);
      final results = <(VaultAccount, VaultAsset?)>[];
      for (final account in byId.values) {
        final provider = byId[account.loginAccountId];
        if ([
          account.platform,
          account.label,
          account.username,
          account.website,
          account.notes,
          if (provider != null) ...[
            provider.label,
            provider.username,
            provider.platform,
          ],
        ].any(hit)) {
          results.add((account, null));
        }
        if (query.isNotEmpty) {
          for (final asset in account.assets) {
            if (hit(asset.name) || hit(asset.notes)) {
              results.add((account, asset));
            }
          }
        }
      }
      return Dialog(
        clipBehavior: Clip.antiAlias,
        insetPadding: const EdgeInsets.all(18),
        backgroundColor: Colors.white,
        child: SizedBox(
          width: 660,
          height: 500,
          child: Column(
            children: [
              TextField(
                autofocus: true,
                autocorrect: false,
                enableSuggestions: false,
                enableIMEPersonalizedLearning: false,
                onSubmitted: (_) {
                  if (results.isNotEmpty) {
                    widget.onOpen(results.first.$1, results.first.$2);
                  }
                },
                onChanged: (text) {
                  if (_scroll.hasClients) _scroll.jumpTo(0);
                  setState(() => query = text.toLowerCase().trim());
                },
                decoration: InputDecoration(
                  prefixIcon: const Icon(Icons.search),
                  hintText: tr(
                    '快速搜索平台、账户或资产',
                    'Find platforms, accounts or assets',
                  ),
                  suffixIcon: IconButton(
                    tooltip: MaterialLocalizations.of(
                      context,
                    ).closeButtonTooltip,
                    icon: const Icon(Icons.close),
                    onPressed: () => Navigator.pop(context),
                  ),
                ),
              ),
              Expanded(
                child: results.isEmpty
                    ? Center(child: Text(tr('没有匹配的结果', 'No results')))
                    : ListView.separated(
                        controller: _scroll,
                        itemCount: results.length,
                        separatorBuilder: (_, _) => const Divider(height: 1),
                        itemBuilder: (_, i) {
                          final (account, asset) = results[i];
                          void open() => widget.onOpen(account, asset);
                          if (asset != null) {
                            return ListTile(
                              leading: const Icon(
                                Icons.inventory_2_outlined,
                                color: leaf,
                              ),
                              title: Text(asset.name),
                              subtitle: Text(
                                [
                                  account.platform,
                                  account.label,
                                  account.username,
                                ].where((s) => s.isNotEmpty).join(' · '),
                              ),
                              onTap: open,
                            );
                          }
                          return Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Padding(
                                padding: const EdgeInsets.fromLTRB(
                                  16,
                                  8,
                                  16,
                                  0,
                                ),
                                child: Text(
                                  account.platform,
                                  style: const TextStyle(
                                    color: leaf,
                                    fontSize: 13,
                                  ),
                                ),
                              ),
                              QuickAccountRow(
                                key: ValueKey(account.id),
                                account: account,
                                provider: byId[account.loginAccountId],
                                onOpen: open,
                              ),
                            ],
                          );
                        },
                      ),
              ),
            ],
          ),
        ),
      );
    },
  );
}
