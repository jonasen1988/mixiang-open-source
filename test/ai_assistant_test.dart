import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keyfolio/plugins/ai_assistant.dart';
import 'package:keyfolio/plugins/ai_client.dart';
import 'package:keyfolio/plugins/ai_tools.dart';
import 'package:keyfolio/ui/style.dart';
import 'package:keyfolio/vault/vault.dart';

const config = AiProviderConfig(
  provider: '测试厂商',
  baseUrl: 'https://example.invalid/v1',
  model: 'test-model',
  apiKey: 'only-for-tests',
);

class _Vault extends VaultController {
  @override
  bool unlocked = true;
  @override
  String? get navigationVaultId => 'test-vault';
  AiProviderConfig? config;
  int writes = 0;
  @override
  Future<AiProviderConfig?> aiProviderConfig() async => config;
  @override
  Future<void> saveAiProviderConfig(AiProviderConfig config) async {
    this.config = config;
  }

  @override
  Future<QiniuBackupConfig?> qiniuConfig() async => const QiniuBackupConfig(
    bucket: 'synthetic',
    downloadDomain: '',
    accessKey: 'sample-access',
    secretKey: 'sample-secret',
  );
  @override
  List<VaultPlatform> get platforms => const [
    VaultPlatform(id: 'platform', name: '示例'),
  ];
  @override
  final List<VaultAccount> accounts = [
    VaultAccount(
      id: 'account',
      platformId: 'platform',
      platform: '示例',
      label: '工作',
      password: 'local-only-password',
      assets: [
        VaultAsset(id: 'first', name: '域名甲', expiresAt: DateTime(2030, 4, 1)),
        VaultAsset(id: 'second', name: '域名乙', expiresAt: DateTime(2030, 4, 20)),
      ],
    ),
  ];
  @override
  Future<void> saveAccount(
    VaultAccount value, {
    VaultAccount? baseline,
    void Function(VaultAccount)? onConflictCopy,
  }) async {
    accounts[0] = value;
    writes++;
  }
}

typedef _Reply = Future<String> Function(String text, AiRunTool tool);

class _Client extends AiChatClient {
  _Client(this.reply);
  final _Reply reply;
  final questions = <String>[];
  bool closed = false;
  @override
  Future<String> send({
    required String text,
    required String baseUrl,
    required String model,
    required String apiKey,
    required List<Map<String, dynamic>> tools,
    required AiRunTool runTool,
    String? context,
  }) {
    questions.add(text);
    return reply(text, runTool);
  }

  @override
  void dispose() {
    closed = true;
    super.dispose();
  }
}

final compose = find.byWidgetPredicate(
  (w) => w is TextField && w.decoration?.hintText == '给 AI 助手发消息',
);
Finder field(String label) => find.byWidgetPredicate(
  (w) => w is TextField && w.decoration?.labelText == label,
);
Future<void> pump(WidgetTester t) async {
  await t.pump();
  await t.pump(const Duration(milliseconds: 400));
  await t.pump();
}

Future<void> tap(WidgetTester t, Finder widget) async {
  await t.ensureVisible(widget);
  await t.tap(widget);
  await pump(t);
}

Future<void> send(WidgetTester t, String message) async {
  await t.enterText(compose, message);
  await t.pump();
  await tap(t, find.byTooltip('发送消息'));
}

Future<void> _show(
  WidgetTester t,
  _Vault v,
  _Client client, {
  void Function(AiRecordTarget)? open,
  VoidCallback? changed,
  bool Function()? active,
}) async {
  t.view.devicePixelRatio = 1;
  t.view.physicalSize = const Size(390, 844);
  addTearDown(t.view.resetDevicePixelRatio);
  addTearDown(t.view.resetPhysicalSize);
  await t.pumpWidget(
    MaterialApp(
      theme: vaultTheme(),
      home: AiAssistantPage(
        vault: v,
        active: active ?? () => v.unlocked,
        createClient: () => client,
        onOpen: (_, target) => open?.call(target),
        onChanged: changed ?? () {},
      ),
    ),
  );
  await pump(t);
}

void main() {
  testWidgets('首次配置使用 DeepSeek 且不发请求，更换厂商接口后需要独立密钥', (t) async {
    final vault = _Vault();
    final client = _Client((text, tool) async => '测试');
    await _show(t, vault, client);
    await tap(t, find.text('配置模型'));
    expect(t.widget<TextField>(field('厂商名称')).controller!.text, 'DeepSeek');
    expect(
      t.widget<TextField>(field('模型名称')).controller!.text,
      'deepseek-flash',
    );
    expect(t.widget<TextField>(field('API 密钥')).obscureText, isTrue);
    await t.ensureVisible(field('API 密钥'));
    await t.enterText(field('API 密钥'), 'synthetic-only-secret');
    await tap(t, find.text('保存设置'));
    expect(vault.config!.apiKey, 'synthetic-only-secret');
    await tap(t, find.byTooltip('模型设置'));
    expect(t.widget<TextField>(field('API 密钥')).controller!.text, isEmpty);
    await t.enterText(field('接口地址'), 'https://different.example.invalid');
    await tap(t, find.text('保存设置'));
    expect(find.text('请填写API 密钥'), findsOneWidget);
    expect(vault.config!.baseUrl, AiProviderConfig.defaults.baseUrl);
    expect(client.questions, isEmpty);
  });

  final apple = TargetPlatformVariant({
    TargetPlatform.iOS,
    TargetPlatform.macOS,
  });
  testWidgets('AI 助手可复制完整提问，并在独立选取页查看回复', (t) async {
    const question = '今日到期的资产';
    const answer = '甲\n  乙 📝';
    final copied = <String>[];
    final messenger = t.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        copied.add((call.arguments as Map)['text'] as String);
      }
      if (call.method == 'Clipboard.hasStrings') return {'value': false};
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
    );
    final vault = _Vault()..config = config;
    await _show(t, vault, _Client((_, _) async => answer));
    await send(t, question);
    await t.pumpAndSettle();
    Future<void> selectAction(String text, String action) async {
      final point = t.getCenter(find.text(text));
      if (defaultTargetPlatform == TargetPlatform.macOS) {
        await t.tapAt(
          point,
          kind: PointerDeviceKind.mouse,
          buttons: kSecondaryMouseButton,
        );
      } else {
        await t.longPressAt(point);
      }
      await t.pumpAndSettle();
      await t.tap(find.text(action));
      await t.pumpAndSettle();
    }

    await selectAction(question, '复制整条');
    expect(copied, [question]);
    await selectAction(answer, '选择文本');
    final field = find.byKey(const ValueKey('ai-selection-reader'));
    expect(t.widget<TextField>(field).controller!.text, answer);
    await tap(t, find.text('复制全文'));
    expect(copied, [question, answer]);
  }, variant: apple);

  testWidgets('查询后用本机确认保存第二项提醒，可点回对应资产且不会再次提交写入', (t) async {
    final vault = _Vault()..config = config;
    var secondId = '';
    final client = _Client((text, tool) async {
      if (text == '查到期资产') {
        final found = await tool('list_expiries', {'kind': 'asset'});
        final records = found['items'] as List;
        secondId = records[1]['id'] as String;
        return '域名甲、域名乙';
      }
      final result = await tool('save_asset', {
        'account_id': 'account',
        'asset_id': secondId,
        'advance_days': 7,
      });
      expect(result['status'], 'saved');
      throw const AiChatException('测试断线');
    });
    AiRecordTarget? opened;
    var notifications = 0;
    await _show(
      t,
      vault,
      client,
      open: (target) => opened = target,
      changed: () => notifications++,
    );
    await send(t, '查到期资产');
    expect(find.text('域名甲、域名乙'), findsOneWidget);
    await send(t, '把第二个提前一周提醒');
    expect(find.text('确认修改'), findsOneWidget);
    expect(vault.writes, 0);
    await tap(t, find.widgetWithText(FilledButton, '确认'));
    expect(vault.writes, 1);
    expect(vault.accounts.single.assets[0].advanceReminder.days, 0);
    expect(vault.accounts.single.assets[1].advanceReminder.days, 7);
    expect(notifications, 1);
    expect(find.text('已在秘箱保存更改'), findsOneWidget);
    expect(find.text('测试断线'), findsOneWidget);
    expect(find.text('重试'), findsNothing);
    await tap(t, find.text('打开资产 · 域名乙'));
    expect(opened?.id, 'second');
    expect(opened?.accountId, 'account');
    expect(client.questions, ['查到期资产', '把第二个提前一周提醒']);
  }, variant: apple);

  testWidgets('网络失败时保留输入，允许手动重试；用户输入及记录标题中的秘密不外发', (t) async {
    final vault = _Vault()..config = config;
    final keyAsTitle = VaultAccount(
      id: 'other',
      platform: '示例',
      label: '配置 sample-secret',
    );
    vault.accounts.add(keyAsTitle);
    var attempts = 0;
    final client = _Client((text, tool) async {
      if (++attempts == 1) throw const AiChatException('暂时离线');
      final found = await tool('search_records', {
        'kind': 'account',
        'query': '配置',
      });
      expect(found.values.join(), isNot(contains('sample-secret')));
      expect(found['status'], 'private');
      return '可在本机查看';
    });
    await _show(t, vault, client);
    await send(t, '请记下 local-only-password');
    expect(client.questions, isEmpty);
    expect(find.textContaining('请移除后再发送'), findsOneWidget);
    await send(t, '找配置账户');
    expect(find.text('暂时离线'), findsOneWidget);
    await tap(t, find.text('重试'));
    expect(client.questions, ['找配置账户', '找配置账户']);
    expect(find.text('可在本机查看'), findsOneWidget);
  });

  testWidgets('插件关闭后迟到的工具请求无法写入，确认和密钥随页面销毁', (t) async {
    final ready = Completer<AiRunTool>(), wait = Completer<void>();
    final client = _Client((text, tool) async {
      ready.complete(tool);
      await wait.future;
      return '稍后';
    });
    final vault = _Vault()..config = config;
    await _show(t, vault, client);
    await send(t, '测试关闭');
    final tool = await ready.future;
    await t.pumpWidget(const SizedBox.shrink());
    expect(client.closed, isTrue);
    final result = await tool('save_asset', {
      'account_id': 'account',
      'asset_id': 'second',
      'advance_days': 7,
    });
    expect(result.containsKey('error'), isTrue);
    expect(vault.writes, 0);
    wait.complete();
    await pump(t);
    expect(t.takeException(), isNull);
  });
}
