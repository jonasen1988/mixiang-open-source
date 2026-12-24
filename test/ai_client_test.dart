import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:keyfolio/plugins/ai_client.dart';

typedef Message = Map<String, dynamic>;

/// Redirects only this test client's outgoing connection into a loopback server.
/// Production request construction, headers, bytes and response parsing run as usual.
class _LoopbackHttp extends Fake implements HttpClient {
  _LoopbackHttp(this.port, this.destinations);
  final int port;
  final List<Uri> destinations;
  final http = HttpClient();

  @override
  set connectionTimeout(Duration? value) => http.connectionTimeout = value;

  @override
  Future<HttpClientRequest> postUrl(Uri url) {
    destinations.add(url);
    return http.postUrl(
      url.replace(scheme: 'http', host: '127.0.0.1', port: port),
    );
  }

  @override
  void close({bool force = false}) => http.close(force: force);
}

class _Service {
  final requests = <Message>[];
  final authorization = <String?>[];
  final destinations = <Uri>[];
  late HttpServer server;
  late AiChatClient client;
  late FutureOr<(int, Message)> Function(Message body) respond;

  static Future<_Service> start({
    Duration timeout = const Duration(seconds: 5),
  }) async {
    final api = _Service();
    api.server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    api.client = AiChatClient(
      timeout: timeout,
      createHttpClient: () => _LoopbackHttp(api.server.port, api.destinations),
    );
    api.server.listen((request) async {
      final body =
          jsonDecode(await utf8.decoder.bind(request).join()) as Message;
      api.requests.add(body);
      api.authorization.add(
        request.headers.value(HttpHeaders.authorizationHeader),
      );
      final (status, data) = await api.respond(body);
      try {
        request.response
          ..statusCode = status
          ..headers.contentType = ContentType.json
          ..write(jsonEncode(data));
        await request.response.close();
      } on IOException {
        // A cancellation test may have already closed the request's socket.
      }
    });
    addTearDown(() async {
      api.client.dispose();
      await api.server.close(force: true);
    });
    return api;
  }

  Future<String> send(
    String text, {
    AiRunTool? runTool,
    String base = AiChatClient.defaultBaseUrl,
  }) => client.send(
    text: text,
    baseUrl: base,
    model: AiChatClient.defaultModel,
    apiKey: 'synthetic-local-only',
    tools: [
      for (final name in ['list_expiries', 'save_asset'])
        {
          'type': 'function',
          'function': {
            'name': name,
            'parameters': {'type': 'object'},
          },
        },
    ],
    runTool: runTool ?? (_, _) async => throw StateError('unexpected tool'),
  );
}

Message _call(String id, String name, String arguments) => {
  'id': id,
  'type': 'function',
  'function': {'name': name, 'arguments': arguments},
};
(int, Message) _response({String? text, List<Message>? calls}) => (
  200,
  {
    'choices': [
      {
        'message': {'role': 'assistant', 'content': text, 'tool_calls': ?calls},
      },
    ],
  },
);

void main() {
  test('base URL accepts full endpoints and retains a vendor prefix', () {
    for (final url in [
      'https://vendor.invalid/v1/',
      'https://vendor.invalid/v1/chat/completions',
    ]) {
      expect(
        AiChatClient.completionsEndpoint(url).toString(),
        'https://vendor.invalid/v1/chat/completions',
      );
    }
    for (final url in [
      'http://vendor.invalid',
      'https://user:key@vendor.invalid',
      'https://vendor.invalid/?key=fake',
      '#invalid',
    ]) {
      expect(
        () => AiChatClient.completionsEndpoint(url),
        throwsA(isA<AiChatException>()),
      );
    }
  });

  test('真实 HTTP 编码完成查询及第二轮修改，并保留首轮展示顺序和工具 ID', () async {
    final api = await _Service.start();
    api.respond = (_) => switch (api.requests.length) {
      1 => _response(calls: [_call('query1', 'list_expiries', '{}')]),
      2 => _response(text: '1. 测试甲\n2. 测试乙'),
      3 => _response(
        calls: [_call('save1', 'save_asset', '{"id":"opaque-two","days":7}')],
      ),
      _ => _response(text: '已将测试乙改为提前一周。'),
    };
    final calls = <String>[];
    Future<Message> tool(String name, Message args) async {
      calls.add(name);
      if (name == 'list_expiries') {
        return {
          'items': [
            {'id': 'opaque-one'},
            {'id': 'opaque-two'},
          ],
        };
      }
      expect(args, {'id': 'opaque-two', 'days': 7});
      return {'status': 'saved'};
    }

    expect(await api.send('列出下个月的项目', runTool: tool), contains('2. 测试乙'));
    expect(await api.send('把第二项提前一周提醒', runTool: tool), contains('测试乙'));
    expect(calls, ['list_expiries', 'save_asset']);
    expect(
      api.destinations.toSet().single.toString(),
      'https://api.deepseek.com/chat/completions',
    );
    expect(api.authorization.toSet(), {'Bearer synthetic-local-only'});
    expect(api.requests.first['thinking'], {'type': 'disabled'});
    final secondTurn = api.requests[2]['messages'] as List;
    expect(secondTurn.map((m) => m['role']), [
      'system',
      'user',
      'assistant',
      'tool',
      'assistant',
      'user',
    ]);
    expect(secondTurn[3]['tool_call_id'], 'query1');
    expect(secondTurn[3]['content'], contains('opaque-two'));
    expect(secondTurn[4]['content'], contains('测试乙'));
    expect(jsonEncode(api.requests), isNot(contains('synthetic-local-only')));
  });

  test('更换厂商后对话不跨服务，兼容服务不会收到 DeepSeek 专用参数', () async {
    final api = await _Service.start();
    api.respond = (_) => _response(text: '回复');
    await api.send('仅首次服务可见的合成记录');
    await api.send('新对话', base: 'https://another.invalid/v1');
    expect(api.requests.last.containsKey('thinking'), isFalse);
    expect(jsonEncode(api.requests.last), isNot(contains('仅首次服务可见的合成记录')));
    expect(api.destinations.last.path, '/v1/chat/completions');
  });

  test('未知工具和无效 JSON 参数反馈给模型，不交给本机执行', () async {
    final api = await _Service.start();
    api.respond = (_) => api.requests.length == 1
        ? _response(
            calls: [
              _call('a', 'export_credentials', '{}'),
              _call('b', 'save_asset', '[]'),
              _call('c', 'save_asset', '{'),
            ],
          )
        : _response(text: '请重新说明操作');
    var actions = 0;
    await api.send(
      '看下提醒',
      runTool: (_, _) async {
        actions++;
        return {};
      },
    );
    expect(actions, 0);
    final replies = (api.requests.last['messages'] as List)
        .where((m) => m['role'] == 'tool')
        .toList();
    expect(replies.map((m) => m['tool_call_id']), ['a', 'b', 'c']);
    expect(
      replies.every(
        (m) => jsonDecode(m['content'] as String)['status'] == 'error',
      ),
      isTrue,
    );
  });

  test('网络失败不重放已完成写入，下一句仍可引用本机保存回执', () async {
    final api = await _Service.start();
    api.respond = (_) => switch (api.requests.length) {
      1 => _response(calls: [_call('w1', 'save_asset', '{}')]),
      2 => (500, {'error': 'vendor-echo-with-credential'}),
      _ => _response(text: '刚才已保存合成记录。'),
    };
    var writes = 0;
    await expectLater(
      api.send(
        '修改提醒',
        runTool: (_, _) async {
          writes++;
          return {'status': 'saved', 'id': 'record-once'};
        },
      ),
      throwsA(
        isA<AiChatException>().having(
          (e) => e.message,
          'message',
          allOf(
            contains('500'),
            isNot(contains('vendor-echo-with-credential')),
          ),
        ),
      ),
    );
    expect(writes, 1);
    await api.send('刚才发生了什么');
    expect(jsonEncode(api.requests.last), contains('record-once'));
    expect(writes, 1);
  });

  test('遇到重复回执 ID，在执行这批操作前返回错误', () async {
    final api = await _Service.start();
    api.respond = (_) => _response(
      calls: [
        _call('same', 'save_asset', '{}'),
        _call('same', 'save_asset', '{}'),
      ],
    );
    var writes = 0;
    await expectLater(
      api.send(
        '修改',
        runTool: (_, _) async {
          writes++;
          return {};
        },
      ),
      throwsA(isA<AiChatException>()),
    );
    expect(writes, 0);
  });

  test('连续工具请求有明确上限', () async {
    final api = await _Service.start();
    api.respond = (_) => _response(
      calls: [_call('read-${api.requests.length}', 'list_expiries', '{}')],
    );
    var count = 0;
    await expectLater(
      api.send(
        '查询',
        runTool: (_, _) async {
          count++;
          return {'status': 'ok'};
        },
      ),
      throwsA(
        isA<AiChatException>().having(
          (e) => e.message,
          'message',
          contains('步数上限'),
        ),
      ),
    );
    expect(count, 8);
    expect(api.requests.length, 9);
  });

  test('厂商未响应时超时结束，不重放请求', () async {
    final api = await _Service.start(
      timeout: const Duration(milliseconds: 350),
    );
    final release = Completer<void>();
    api.respond = (_) async {
      await release.future;
      return _response(text: '迟到的回复');
    };
    try {
      await expectLater(
        api.send('查询'),
        throwsA(
          isA<AiChatException>().having(
            (e) => e.message,
            'message',
            contains('超时'),
          ),
        ),
      );
      expect(api.requests, hasLength(1));
    } finally {
      release.complete();
    }
  });

  test('取消延迟响应后不执行任何迟到工具，可正常发起下一次请求', () async {
    final api = await _Service.start();
    final arrived = Completer<void>(), release = Completer<void>();
    api.respond = (_) async {
      if (api.requests.length > 1) return _response(text: '新消息');
      arrived.complete();
      await release.future;
      return _response(calls: [_call('late', 'save_asset', '{}')]);
    };
    var actions = 0;
    final send = api.send(
      '旧请求',
      runTool: (_, _) async {
        actions++;
        return {};
      },
    );
    final outcome = expectLater(send, throwsA(isA<AiChatCancelled>()));
    await arrived.future;
    await expectLater(api.send('重复发送'), throwsA(isA<AiChatException>()));
    api.client.cancel();
    await outcome;
    release.complete();
    expect(await api.send('继续'), '新消息');
    expect(actions, 0);
  });
}
