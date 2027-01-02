import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dsh_client/dsh_client.dart';
import 'package:test/test.dart';

// A silent old WebSocket stays open while new connections reach the same Host.
// All traffic stays on loopback; no agent or model provider is started.
void main() {
  late HttpServer server;
  late DshConnection connection;
  late AgentChannel channel;
  late List<WebSocket> peers;
  late Set<WebSocket> silent;
  late Set<String> ignoredOperations;
  late List<String> operations;
  late bool legacy;

  setUp(() async {
    peers = [];
    silent = {};
    ignoredOperations = {};
    operations = [];
    legacy = false;
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((request) async {
      final socket = await WebSocketTransformer.upgrade(request);
      peers.add(socket);
      socket.listen((data) {
        final message = jsonDecode(data as String) as Map<String, dynamic>;
        final op = message['op'] as String;
        operations.add(op);
        if (silent.contains(socket) || ignoredOperations.contains(op)) return;
        socket.add(
          jsonEncode({
            'id': message['id'],
            'ok': !(legacy && op == 'ping'),
            if (legacy && op == 'ping')
              'error': {'code': 'unknown-op', 'message': 'unknown op ping'}
            else
              'result': {'connected': true},
          }),
        );
      });
    });
    connection = DshConnection(Uri.parse('http://127.0.0.1:${server.port}'));
    channel = AgentChannel(() => connection.connectWebSocket(agentBackendsChannelPath));
  });

  tearDown(() async {
    await channel.dispose();
    connection.close(force: true);
    for (final socket in peers) {
      unawaited(socket.close());
    }
    await server.close(force: true);
  });

  test('checking an unused channel does not create a connection', () async {
    await channel.checkConnection();
    expect(peers, isEmpty);
  });

  for (final oldHost in [false, true]) {
    test('a responding channel stays connected, including an older Host ($oldHost)', () async {
      legacy = oldHost;
      final downs = <AgentChannelPush>[];
      channel.pushes.listen(downs.add);
      await channel.request('first', {});
      await channel.checkConnection();
      expect(await channel.request('second', {}), {'connected': true});
      expect(peers, hasLength(1));
      expect(operations, ['first', 'ping', 'second']);
      expect(downs, isEmpty);
    });
  }

  test('a silent channel is retired; retry uses a fresh socket without replaying input', () async {
    final downs = <AgentChannelPush>[];
    channel.pushes.listen((push) {
      if (push is AgentChannelDown) downs.add(push);
    });
    await channel.request('first', {});
    silent.add(peers.single);
    final failed = expectLater(
      channel.request('submit', {'text': 'local test input'}),
      throwsA(isA<DshTransportException>()),
    );
    await channel.checkConnection(timeout: const Duration(milliseconds: 100));
    await failed;
    expect(await channel.request('attach', {'key': 'codex/existing'}), {'connected': true});
    await channel.checkConnection();
    expect(peers, hasLength(2));
    expect(downs, hasLength(1));
    expect(operations.where((op) => op == 'submit'), hasLength(1));
  });

  test('overlapping failed checks cannot retire the replacement socket', () async {
    final downs = <AgentChannelPush>[];
    channel.pushes.listen(downs.add);
    await channel.request('first', {});
    silent.add(peers.single);
    final first = channel.checkConnection(timeout: const Duration(milliseconds: 100));
    final second = channel.checkConnection(timeout: const Duration(milliseconds: 200));
    await first;
    await channel.request('attach', {'key': 'codex/existing'});
    await second;
    await channel.checkConnection();
    expect(peers, hasLength(2));
    expect(downs.whereType<AgentChannelDown>(), hasLength(1));
  });

  test('a request timeout retires a silent channel even without a network notification', () async {
    final downs = <AgentChannelPush>[];
    channel.pushes.listen(downs.add);
    await channel.request('first', {});
    silent.add(peers.single);
    await expectLater(
      channel.request('submit', {'text': 'local test input'}, timeout: const Duration(milliseconds: 50)),
      throwsA(isA<DshTransportException>().having((error) => error.message, 'message', 'agent channel dropped')),
    );
    expect(await channel.request('attach', {'key': 'codex/existing'}), {'connected': true});
    expect(peers, hasLength(2));
    expect(downs.whereType<AgentChannelDown>(), hasLength(1));
    expect(operations.where((op) => op == 'submit'), hasLength(1));
  });

  test('a slow request on a responding channel stays a request timeout', () async {
    final downs = <AgentChannelPush>[];
    channel.pushes.listen(downs.add);
    ignoredOperations.add('attach');
    await expectLater(
      channel.request('attach', {'key': 'codex/existing'}, timeout: const Duration(milliseconds: 50)),
      throwsA(
        isA<DshTransportException>().having((error) => error.message, 'message', 'agent channel: attach timed out'),
      ),
    );
    expect(await channel.request('second', {}), {'connected': true});
    expect(peers, hasLength(1));
    expect(downs.whereType<AgentChannelDown>(), isEmpty);
    expect(operations, ['attach', 'ping', 'second']);
  });

  test('a synchronous connect failure does not cache the rejected attempt', () async {
    await channel.dispose();
    var attempts = 0;
    channel = AgentChannel(() {
      if (++attempts == 1) throw const SocketException('local test connection failed');
      return connection.connectWebSocket(agentBackendsChannelPath);
    });
    await expectLater(channel.request('first', {}), throwsA(isA<SocketException>()));
    expect(await channel.request('second', {}), {'connected': true});
    expect(attempts, 2);
  });

  test('disposing an established channel fails pending requests without waiting for their deadline', () async {
    final downs = <AgentChannelPush>[];
    channel.pushes.listen(downs.add);
    await channel.request('first', {});
    silent.add(peers.single);
    final failed = expectLater(
      channel.request('submit', {}, timeout: const Duration(minutes: 10)),
      throwsA(isA<DshTransportException>().having((error) => error.message, 'message', 'agent channel dropped')),
    );
    // request resumes on the existing socket before this continuation.
    await Future<void>.value();
    await channel.dispose();
    await failed;
    expect(downs.whereType<AgentChannelDown>(), isEmpty);
  });

  test('disposing during connect cannot send a late input', () async {
    await channel.dispose();
    final connecting = Completer<WebSocket>();
    channel = AgentChannel(() => connecting.future);
    final failed = expectLater(channel.request('submit', {}), throwsA(isA<DshClosedException>()));
    final disposing = channel.dispose();
    connecting.complete(await connection.connectWebSocket(agentBackendsChannelPath));
    await failed;
    await disposing;
    expect(operations, isEmpty);
  });
}
