import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keyfolio/accounts/account_details.dart';
import 'package:keyfolio/accounts/asset_fields.dart';
import 'package:keyfolio/accounts/asset_memo.dart';
import 'package:keyfolio/accounts/asset_renewal.dart';
import 'package:keyfolio/accounts/login_graph.dart';
import 'package:keyfolio/accounts/reminders.dart';
import 'package:keyfolio/accounts/server_fields.dart';
import 'package:keyfolio/notes/notes_page.dart';
import 'package:keyfolio/ui/style.dart';
import 'package:keyfolio/vault/vault.dart';

class _Vault extends VaultController {
  @override
  bool unlocked = true;
  @override
  final notes = [
    VaultNote(
      id: 'n',
      title: '内部项目',
      body: '保密内容',
      folderId: 'folder',
      createdAt: DateTime(2026),
      updatedAt: DateTime(2026),
    ),
    VaultNote(
      id: 'public',
      title: '百度服务',
      createdAt: DateTime(2026),
      updatedAt: DateTime(2026),
    ),
    VaultNote(
      id: 'deleted',
      title: '已删除资料',
      deletedAt: DateTime(2026),
      createdAt: DateTime(2026),
      updatedAt: DateTime(2026),
    ),
  ];
  @override
  final noteFolders = [const VaultNoteFolder(id: 'folder', name: '归档')];
  final locks = {'folder': 'folder-pass', 'n': 'note-pass'};
  @override
  String? noteLock(String id) => locks[id];
  @override
  Future<bool> verifyNotePassword(String id, String password) async =>
      locks[id] == password;
  @override
  List<VaultAccount> accounts = [];
  VaultAccount? lastBaseline;
  @override
  Future<void> saveAccount(
    VaultAccount account, {
    VaultAccount? baseline,
    void Function(VaultAccount)? onConflictCopy,
  }) async {
    lastBaseline = baseline;
    accounts = [account];
    notifyListeners();
  }
}

void main() {
  setUp(() {
    final dispatcher =
        TestWidgetsFlutterBinding.ensureInitialized().platformDispatcher;
    dispatcher.localesTestValue = const [Locale('zh', 'CN')];
    addTearDown(dispatcher.clearLocalesTestValue);
  });
  Widget app(Widget child) => MaterialApp(
    theme: vaultTheme(),
    home: Scaffold(body: child),
  );
  const server =
      '192.0.2.1 密码demo!\nhttps://192.0.2.1:8443/admin\n用户名：alice\npassword: "a b"';
  test('中英文服务器参数、SSH、重复地址和无效输入', () {
    final fields = serverValues(server);
    expect(
      fields,
      containsAll([
        (field: ServerField.address, value: '192.0.2.1'),
        (field: ServerField.password, value: 'demo!'),
        (field: ServerField.port, value: '8443'),
        (field: ServerField.url, value: 'https://192.0.2.1:8443/admin'),
        (field: ServerField.username, value: 'alice'),
        (field: ServerField.password, value: 'a b'),
      ]),
    );
    expect(fields, hasLength(6));
    expect(
      serverValues('ssh -p 2222 alice@example.org'),
      containsAll([
        (field: ServerField.username, value: 'alice'),
        (field: ServerField.address, value: 'example.org'),
        (field: ServerField.port, value: '2222'),
      ]),
    );
    expect(serverValues('账号：abc\n密码：192.0.2.2\n999.1.1.1'), isEmpty);
    expect(serverValues('[2001:db8::1]:0'), [
      (field: ServerField.address, value: '2001:db8::1'),
    ]);
    expect(serverValues('平常的备注'), isEmpty);
  });
  testWidgets('服务器解析不重复展示密码，点单项走安全复制', (tester) async {
    final copies = <String>[];
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(accountChannel, (call) async {
      expect(call.method, 'copy');
      copies.add(call.arguments as String);
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(accountChannel, null));
    await tester.pumpWidget(app(const ServerCopyActions(notes: server)));
    await tester.tap(find.text('服务器资料'));
    await tester.pumpAndSettle();
    expect(find.text('demo!'), findsNothing);
    await tester.tap(find.text('********').first);
    await tester.pump();
    expect(copies, ['demo!']);
  });

  const root = VaultAccount(id: 'root', platform: 'Provider');
  const child = VaultAccount(
    id: 'child',
    platform: 'Branch',
    loginAccountId: 'root',
  );
  const leaf = VaultAccount(
    id: 'leaf',
    platform: 'Leaf',
    loginAccountId: 'child',
  );
  const sibling = VaultAccount(
    id: 'sibling',
    platform: 'Shared',
    loginAccountId: 'root',
  );
  const all = [sibling, leaf, child, root, VaultAccount(id: 'other')];
  test('登录树按稳定标识查找上下游，排除无关节点，循环引用可终止', () {
    final tree = loginGraph(child, all);
    expect(tree.map((n) => n.account.id), ['root', 'child', 'leaf', 'sibling']);
    expect(tree.map((n) => n.depth), [0, 1, 2, 1]);
    expect(
      loginGraph(child, [
        child,
        const VaultAccount(id: 'root', loginAccountId: 'child'),
      ]),
      hasLength(2),
    );
    expect(loginGraph(child, [child]), hasLength(1));
  });
  testWidgets('从账户详情关联图直接跳转到另一个分支', (tester) async {
    VaultAccount? opened;
    await tester.pumpWidget(
      app(
        AccountDetails(
          platform: const VaultPlatform(id: 'p', name: 'Branch'),
          account: child,
          accounts: all,
          onOpenAccount: (a) => opened = a,
        ),
      ),
    );
    await tester.tap(find.text('登录关联图'));
    await tester.pumpAndSettle();
    final row = find.byKey(const ValueKey('login-node-sibling'));
    await tester.ensureVisible(row);
    await tester.tap(row);
    await tester.pumpAndSettle();
    expect(opened, sibling);
  });

  final asset = VaultAsset(
    id: 'server',
    name: '测试服务器',
    memoId: 'n',
    notes: '备注',
    expiresAt: DateTime(2052, 1, 31, 10, 30),
    expiryDateOnly: false,
    advanceReminder: AssetAdvanceReminder.sevenDays,
  );
  final account = VaultAccount(
    id: 'a',
    loginAccountId: 'p',
    password: 'mock',
    otpauthUri: 'JBSWY3DPEHPK3PXP',
    assets: [
      asset,
      const VaultAsset(id: 'unrelated', name: '另一个'),
    ],
  );
  test('续费按自然月截断月末，已过期的从今天延长，备注引用不丢失', () {
    expect(
      renewalDate(asset, 1, DateTime(2052, 1)),
      DateTime(2052, 2, 29, 10, 30),
    );
    expect(
      renewalDate(asset, 1, DateTime(2053, 1, 31)),
      DateTime(2053, 2, 28, 10, 30),
    );
    expect(
      renewalDate(asset, 12, DateTime(2053, 1, 31)),
      DateTime(2054, 1, 31, 10, 30),
    );
    expect(AssetDraft.fromAsset(asset).toAsset().memoId, 'n');
    expect(AssetDraft.empty().toAsset().memoId, isNull);
  });
  testWidgets('确认才续费，保留关联、提前提醒、凭据和其他资产', (tester) async {
    final vault = _Vault()..accounts = [account];
    var changes = 0;
    await tester.pumpWidget(
      app(
        AssetRenewal(
          vault: vault,
          accountId: 'a',
          asset: asset,
          onChanged: () => changes++,
        ),
      ),
    );
    await tester.tap(find.text('续费'));
    await tester.pumpAndSettle();
    expect(find.text('2052-02-29 10:30'), findsOneWidget);
    expect(vault.lastBaseline, isNull);
    await tester.tap(find.text('确认更新'));
    await tester.pumpAndSettle();
    final saved = vault.accounts.single;
    expect(vault.lastBaseline, same(account));
    expect(changes, 1);
    expect(saved.loginAccountId, account.loginAccountId);
    expect(saved.password, account.password);
    expect(saved.otpauthUri, account.otpauthUri);
    expect(saved.assets.last.id, 'unrelated');
    expect(saved.assets.first.expiresAt, DateTime(2052, 2, 29, 10, 30));
    expect(saved.assets.first.memoId, 'n');
    expect(saved.assets.first.notes, asset.notes);
    expect(saved.assets.first.advanceReminder, AssetAdvanceReminder.sevenDays);
    expect(VaultReminders.entriesFor([saved]), hasLength(2));
  });
  testWidgets('续费弹窗期间同步更新了到期日，阻止旧日期覆盖', (tester) async {
    final vault = _Vault()..accounts = [account];
    await tester.pumpWidget(
      app(AssetRenewal(vault: vault, accountId: 'a', asset: asset)),
    );
    await tester.tap(find.text('续费'));
    await tester.pumpAndSettle();
    vault.accounts = [
      account.withAssets([asset.withExpiry(DateTime(2053, 1, 1))]),
    ];
    await tester.tap(find.text('确认更新'));
    await tester.pumpAndSettle();
    expect(vault.lastBaseline, isNull);
    expect(find.text('资产已更新，请重新确认日期'), findsOneWidget);
  });

  Future<void> unlock(WidgetTester tester) async {
    for (final entry in {
      '解锁文件夹': 'folder-pass',
      '解锁备忘录': 'note-pass',
    }.entries) {
      expect(find.text(entry.key), findsOneWidget);
      expect(find.text('内部项目'), findsNothing);
      await tester.enterText(
        find.byKey(const ValueKey('note-password-current')),
        entry.value,
      );
      await tester.tap(find.byKey(const ValueKey('note-password-submit')));
      await tester.pumpAndSettle();
    }
  }

  testWidgets('选择关联备忘录支持拼音搜索并验证双层密码，关闭后不保留解锁授权', (tester) async {
    final vault = _Vault();
    String? selected;
    await tester.pumpWidget(
      app(
        AssetMemo(vault: vault, memoId: null, onSelect: (id) => selected = id),
      ),
    );
    await tester.tap(find.text('关联备忘录'));
    await tester.pumpAndSettle();
    expect(find.text('已删除资料'), findsNothing);
    expect(find.text('内部项目'), findsNothing);
    await tester.enterText(find.byType(TextField), 'baidu');
    await tester.pump();
    expect(find.text('百度服务'), findsOneWidget);
    expect(find.text('已锁定的备忘录'), findsNothing);
    await tester.enterText(find.byType(TextField), '');
    await tester.pump();
    await tester.tap(find.text('已锁定的备忘录'));
    await tester.pumpAndSettle();
    await unlock(tester);
    expect(selected, isNull);
    await tester.tap(find.text('内部项目'));
    await tester.pumpAndSettle();
    expect(selected, 'n');
    expect(find.text('内部项目'), findsNothing);
  });
  testWidgets('资产打开加密备忘录先认证，再次锁定立即隐藏编辑器', (tester) async {
    final vault = _Vault();
    await tester.pumpWidget(app(AssetMemo(vault: vault, memoId: 'n')));
    expect(find.text('内部项目'), findsNothing);
    await tester.tap(find.text('已锁定的备忘录'));
    await tester.pumpAndSettle();
    await unlock(tester);
    expect(find.text('保密内容'), findsOneWidget);
    relockProtectedNotes(vault);
    await tester.pumpAndSettle();
    expect(find.text('保密内容'), findsNothing);
    expect(find.text('内部项目'), findsNothing);
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.text('已锁定的备忘录'), findsOneWidget);
  });
}
