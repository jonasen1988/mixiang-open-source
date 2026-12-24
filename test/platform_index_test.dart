import 'package:flutter_test/flutter_test.dart';
import 'package:keyfolio/vault/vault.dart';

void main() {
  VaultPlatform platform(String name) => VaultPlatform(id: 'demo', name: name);

  test('index by first digit or uppercase Latin letter only', () {
    for (var digit = 0; digit < 10; digit++) {
      expect(platform('  $digit 云盘').indexKey, '$digit');
    }
    for (final c in 'abcdefghijklmnopqrstuvwxyz'.split('')) {
      expect(platform('  ${c}Cloud').indexKey, c.toUpperCase());
    }
    for (final name in ['', '  ', '#归档', '📁文件', '-Project']) {
      expect(platform(name).indexKey, isNull);
    }
    expect(platform('#归档').matchesName('归档'), isTrue);
  });

  test('share the same pinyin interpretation for index and search', () {
    const baidu = VaultPlatform(id: 'baidu', name: ' 百度 ');
    expect(baidu.indexKey, 'B');
    for (final query in ['百度', '  度 ', ' bAiDu ', ' bd ', 'aid', '']) {
      expect(baidu.matchesName(query), isTrue, reason: query);
    }
    expect(baidu.matchesName('txy'), isFalse);
    final chongqing = platform('重庆银行');
    expect(chongqing.indexKey, 'C');
    expect(chongqing.matchesName('chongqing'), isTrue);
    expect(chongqing.matchesName('cq'), isTrue);
    expect(chongqing.matchesName('zq'), isFalse);
  });

  test('mixed names support literal text, pinyin and initials', () {
    final mixed = platform('阿里云 ECS');
    expect(mixed.indexKey, 'A');
    for (final q in [
      '里云 ecs',
      'aliyun ecs',
      'aliyunECS',
      'ALYecs',
      'aly ecs',
    ]) {
      expect(mixed.matchesName(q), isTrue, reason: q);
    }
    final latinFirst = platform('Mac腾讯云2');
    expect(latinFirst.indexKey, 'M');
    expect(latinFirst.matchesName('MacTXY2'), isTrue);
    expect(latinFirst.matchesName('tengxunyun2'), isTrue);
    expect(platform('360 云盘').matchesName('360yp'), isTrue);
  });

  test(
    'a new platform name cannot reuse terms from an old name with the same ID',
    () {
      final old = platform('百度');
      expect(old.matchesName('bd'), isTrue);
      final renamed = platform('微信');
      expect(renamed.indexKey, 'W');
      expect(renamed.matchesName('bd'), isFalse);
      expect(renamed.matchesName('WX'), isTrue);
      expect(old.indexKey, 'B');
    },
  );
}
