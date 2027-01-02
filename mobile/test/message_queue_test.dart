import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:cryptography/cryptography.dart' show Sha256;
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:nostr_tools/nostr_tools.dart' show KeyApi;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:bitchat_messenger/core/app_files.dart';
import 'package:bitchat_messenger/core/database_service.dart';
import 'package:bitchat_messenger/core/key_manager.dart';
import 'package:bitchat_messenger/core/message_cipher.dart';
import 'package:bitchat_messenger/core/nip44.dart';
import 'package:bitchat_messenger/core/nostr_service.dart';
import 'package:bitchat_messenger/core/peer_settings_service.dart';
import 'package:bitchat_messenger/core/read_receipts.dart';
import 'package:bitchat_messenger/core/photo_cipher.dart';
import 'package:bitchat_messenger/core/server_service.dart';
import 'package:bitchat_messenger/core/signaling_service.dart';
import 'package:bitchat_messenger/features/chat/models/message.dart';
import 'package:bitchat_messenger/features/chat/services/message_service.dart';
import 'package:bitchat_messenger/features/contacts/models/contact.dart';
import 'package:bitchat_messenger/features/mesh/services/bitchat_service.dart';

// Exercises the real MessageService + DatabaseService. Only the edges are
// faked: HTTP, WebSocket, BLE and the connectivity plugin.

class _FakeMesh implements BitChatService {
  @override
  bool isActive = false;
  @override
  Set<String> nearbyPubkeys = {};
  @override
  bool get hasAnyBleConnection => reachablePubkeys.isNotEmpty;
  Set<String> hidden = {};
  @override
  Set<String> get reachablePubkeys => {...nearbyPubkeys, ...hidden};
  bool discoverable = true;
  @override
  Future<void> setDiscoverable(bool on) async => discoverable = on;
  final sent = <Message>[];
  final nearby = StreamController<Set<String>>.broadcast();
  final incoming = StreamController<Message>.broadcast();

  @override
  Stream<Message> get messageStream => incoming.stream;
  @override
  Stream<Message> get relayToNostrStream => const Stream.empty();
  @override
  Stream<Message> get repeatedStream => repeated.stream;
  final repeated = StreamController<Message>.broadcast();
  final photos = <String>[];
  @override
  Future<bool> sendMediaChunked(
      {required Message message,
      required String mediaType,
      required String base64Data}) async {
    photos.add(base64Data);
    return true;
  }
  @override
  Stream<Set<String>> get nearbyChangedStream => nearby.stream;
  @override
  Map<String, String> get nearbyDeviceNames => {};
  @override
  Map<String, String> get nearbyDeviceProfilePictures => {};
  @override
  Future<void> start(String myPubkey,
      {String? username, String? shortId, String? profilePictureUrl}) async {}
  @override
  void setMyName(String? name) {}
  @override
  Future<void> sendMessage(Message message) async => sent.add(message);
  @override
  Future<void> dispose() async {}

  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

class _FakeSocket implements SignalingService {
  final sent = <Map<String, dynamic>>[];
  void Function(String messageId)? ack; // the server's confirmation
  @override
  bool get isConnected => true;
  @override
  bool send(Map<String, dynamic> payload) {
    sent.add(payload);
    if (payload['type'] == 'dm') ack?.call(payload['messageId'] as String);
    return true;
  }

  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

const pathProvider = MethodChannel('plugins.flutter.io/path_provider');
const _audioUrl = 'https://cdn.test/voice.m4a';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final keyApi = KeyApi();
  final myKey = keyApi.generatePrivateKey();
  final me = keyApi.getPublicKey(myKey);
  final peerKey = keyApi.generatePrivateKey();
  final peer = keyApi.getPublicKey(peerKey);

  late Directory tmp;
  late bool online;
  late bool serverAccepts;
  late int uploads;
  late List<Map<String, dynamic>> restSent;
  late Map<String, Map<String, dynamic>> serverPeers;
  late bool isPublic;
  late String serverName;
  late List<Map<String, dynamic>> pendingRows;
  late List<String> acked;
  late _FakeMesh mesh;
  late _FakeSocket socket;
  late MessageService service;
  final db = DatabaseService();

  Future<http.Response> server(http.Request req) async {
    final path = req.url.path;
    if (path.endsWith('health/')) return http.Response('{}', 200);
    if (path.endsWith('media/upload/')) {
      uploads++;
      await Future<void>.delayed(const Duration(milliseconds: 50));
      return serverAccepts
          ? http.Response(jsonEncode({'url': _audioUrl}), 200)
          : http.Response('{}', 500);
    }
    if (path.endsWith('pending/ack/')) {
      acked = List.from((jsonDecode(req.body) as Map)['message_ids'] as List);
      return http.Response('{}', 200);
    }
    if (path.endsWith('messages/pending/')) {
      return http.Response(jsonEncode({'messages': pendingRows}), 200);
    }
    if (path.endsWith('messages/send/')) {
      restSent.add(jsonDecode(req.body) as Map<String, dynamic>);
      return http.Response('{}', serverAccepts ? 200 : 500);
    }
    if (path.endsWith('peers/')) {
      if (!serverAccepts) return http.Response('{}', 500);
      if (req.method == 'POST') {
        final row = jsonDecode(req.body) as Map<String, dynamic>;
        serverPeers[row['pubkey'] as String] = row;
        return http.Response('{"ok":true}', 200);
      }
      return http.Response(
          jsonEncode({'peers': serverPeers.values.toList()}), 200);
    }
    if (path.endsWith('profile/')) {
      if (!serverAccepts) return http.Response('{}', 500);
      final body = jsonDecode(req.body) as Map;
      isPublic = body['is_public'] as bool? ?? isPublic;
      serverName = body['display_name'] as String? ?? serverName;
      return http.Response('{}', 200);
    }
    if (path.endsWith('profile/me/')) {
      return http.Response(
          jsonEncode({'is_public': isPublic, 'display_name': serverName}), 200);
    }
    return http.Response('{}', 404);
  }

  T withServer<T>(T Function() body) =>
      http.runWithClient(body, () => MockClient(server));

  setUpAll(() async {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    tmp = await Directory.systemTemp.createTemp('reach_queue_test');
    await databaseFactory.setDatabasesPath(tmp.path);

    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
      const MethodChannel('dev.fluttercommunity.plus/connectivity'),
      (_) async => [online ? 'wifi' : 'none'],
    );
    messenger.setMockMethodCallHandler(
      const MethodChannel('dev.fluttercommunity.plus/connectivity_status'),
      (_) async => null,
    );

    String b64(Object o) =>
        base64Url.encode(utf8.encode(jsonEncode(o))).replaceAll('=', '');
    FlutterSecureStorage.setMockInitialValues({
      'server_access_token': '${b64({})}.${b64({'exp': 4102444800})}.x',
      'server_refresh_token': 'refresh',
    });
    SharedPreferences.setMockInitialValues({});
    await withServer(() => ServerService().getAccessToken());
    expect(ServerService().isAuthenticated, isTrue);
  });

  tearDownAll(() async {
    await (await db.database).close();
    await tmp.delete(recursive: true);
  });

  setUp(() async {
    online = false;
    serverAccepts = true;
    uploads = 0;
    restSent = [];
    serverPeers = {};
    isPublic = true;
    serverName = '';
    pendingRows = [];
    acked = [];
    SharedPreferences.setMockInitialValues({});
    MessageService.ackTimeout = const Duration(milliseconds: 50);
    mesh = _FakeMesh();
    socket = _FakeSocket();
    await (await db.database).delete('messages');
    await (await db.database).delete('contacts');
    await (await db.database).delete('peer_settings');
    final keys = KeyManager();
    await keys.loadKeys(myKey, me);
    service = MessageService(
      nostrService: NostrService(),
      bitchatService: mesh,
      dbService: db,
      keyManager: keys,
    );
    socket.ack = (id) => scheduleMicrotask(() => service
        .handleWebSocketPayload({'type': 'message_ack', 'messageId': id}));
  });

  tearDown(() => service.dispose());

  test('a new name reaches the server, also after a failed try', () async {
    serverAccepts = false;
    await withServer(() => service.setUsername('Ravi'));
    expect(service.username, 'Ravi');
    expect(serverName, '');

    serverAccepts = true;
    await withServer(service.syncUsername); // the next sign-in
    expect(serverName, 'Ravi');
  });

  test('a restored account gets its name back instead of losing it', () async {
    serverName = 'Ravi';
    final told = <String?>[];
    service.onUsernameChanged = told.add;
    await withServer(service.syncUsername);
    expect(service.username, 'Ravi');
    expect(serverName, 'Ravi');
    expect(told, ['Ravi']);
  });

  int ago(int secs) => DateTime.now().millisecondsSinceEpoch ~/ 1000 - secs;

  Future<void> seed(
    String id, {
    String? from,
    String? to,
    String content = 'hello',
    String type = 'text',
    String status = 'pending',
    int age = 5,
    String? replyToId,
    String? snippet,
    String? groupId,
  }) =>
      db.insertMessage(Message(
        id: id,
        senderPubkey: from ?? me,
        receiverPubkey: to ?? peer,
        content: content,
        type: type,
        timestamp: ago(age),
        status: status,
        replyToId: replyToId,
        replySnippet: snippet,
        groupId: groupId,
      ));

  Future<String?> status(String id) async => (await db.getMessage(id))?.status;

  /// Real time, bounded: async DB/HTTP fakes need a few event-loop turns.
  Future<void> settle() =>
      Future<void>.delayed(const Duration(milliseconds: 400));

  /// (Re)start the service with the given connectivity; also runs the queue.
  Future<void> start({required bool internet}) async {
    online = internet;
    await service.initialize();
    await settle();
  }

  Future<String> openAsPeer(String cipher) async {
    final sealed = jsonDecode(await Nip44().decrypt(peerKey, me, cipher));
    expect(sealed['to'], peer);
    return sealed['content'] as String;
  }

  /// What [peer]'s phone would send me.
  Future<String> sealed(String id, String content,
          {String type = 'text', String? key, String? to}) =>
      MessageCipher().seal(
          privateKey: key ?? peerKey,
          recipient: to ?? me,
          messageId: id,
          type: type,
          content: content);

  Future<String> voiceFile(String name) async {
    final f = File('${tmp.path}/$name.m4a');
    await f.writeAsBytes([1, 2, 3]);
    return 'local:${f.path}';
  }

  group('(a) incoming messages are never re-sent', () {
    test('getPendingMessages returns only my own 1:1 messages', () async {
      await seed('mine');
      await seed('mine-failed', status: 'failed');
      await seed('incoming', from: peer, to: me);
      await seed('group', to: 'g1', groupId: 'g1');
      await seed('done', status: 'sent');

      final ids = (await db.getPendingMessages(me)).map((m) => m.id).toSet();
      expect(ids, {'mine', 'mine-failed'});
    });

    test('expiry does not mark old unread incoming messages failed', () async {
      await seed('old-in', from: peer, to: me, age: 8 * 24 * 3600);
      await seed('old-out', age: 8 * 24 * 3600);
      await db.getPendingMessages(me);
      expect(await status('old-in'), 'pending');
      expect(await status('old-out'), 'failed');
    });

    test('a received unread message is not sent back out', () async {
      await withServer(() async {
        service.setSignalingService(socket);
        await start(internet: true);
        await service.handleWebSocketPayload({
          'type': 'dm',
          'messageId': 'in1',
          'senderPubkey': peer,
          'encryptedContent': await sealed('in1', 'hi'),
          'timestamp': ago(1),
          'messageType': 'text',
        });
        socket.sent.clear(); // drop the delivery receipt
        service.retryPendingMessages();
        await settle();

        expect((await db.getMessage('in1'))!.content, 'hi');
        expect(socket.sent, isEmpty);
        expect(restSent, isEmpty);
        expect((await db.getUnreadCounts(me))[peer], 1);
      });
    });
  });

  group('(b) offline voice notes', () {
    test('are uploaded on retry and sent as URL + duration', () async {
      await withServer(() async {
        await seed('v1',
            type: 'voice_note', content: await voiceFile('v1'), snippet: '7');
        await start(internet: false);
        expect(await status('v1'), 'pending');
        expect(uploads, 0);

        await start(internet: true);
        // Encrypting and uploading takes longer on a busy computer.
        for (var i = 0; i < 20 && await status('v1') != 'sent'; i++) {
          await settle();
        }

        expect(uploads, 1);
        expect(restSent, hasLength(1));
        expect(restSent.single['message_type'], 'voice_note');
        final row = (await db.getMessage('v1'))!;
        expect(
          jsonDecode(await openAsPeer(
              restSent.single['encrypted_content'] as String)),
          {'__type': 'voice_v2', 'url': row.content, 'secs': 7},
        );
        expect(row.status, 'sent');
        expect(row.content, startsWith('$_audioUrl#k='));
      });
    });

    test('overlapping retries upload and send only once', () async {
      await withServer(() async {
        await start(internet: true);
        await seed('v2', type: 'voice_note', content: await voiceFile('v2'));
        service.retryPendingMessages();
        service.retryPendingMessages();
        await settle();
        expect(uploads, 1);
        expect(restSent, hasLength(1));
      });
    });

    test('a peer coming into BLE range never receives the path', () async {
      await withServer(() async {
        await start(internet: false);
        await seed('v3', type: 'voice_note', content: await voiceFile('v3'));
        await seed('t3');
        mesh.isActive = true;
        mesh.nearbyPubkeys = {peer};
        mesh.nearby.add({peer});
        await settle();
        expect(mesh.sent.map((m) => m.id), ['t3']);
        expect(await status('v3'), 'pending');
      });
    });

    test('fail when the recording no longer exists', () async {
      await withServer(() async {
        await seed('v4', type: 'voice_note', content: 'local:/nope.m4a');
        await start(internet: true);
        expect(await status('v4'), 'failed');
        expect(uploads, 0);
        expect(restSent, isEmpty);
      });
    });
  });

  group('(c) manual retry', () {
    test('sends a failed message', () async {
      await withServer(() async {
        await start(internet: true);
        await seed('m1', status: 'failed', age: 600);
        await service.retryMessage('m1');
        expect(restSent.single['message_id'], 'm1');
        expect(await status('m1'), 'sent');
      });
    });

    test('offline puts it back in the queue', () async {
      await withServer(() async {
        await start(internet: false);
        mesh.isActive = true; // radio on, nobody in range
        await seed('m2', status: 'failed', age: 600);
        await service.retryMessage('m2');
        expect(await status('m2'), 'pending');
      });
    });

    test('shows the failure again when the server refuses', () async {
      await withServer(() async {
        serverAccepts = false;
        await start(internet: true);
        await seed('m3', status: 'failed');
        await seed('v5',
            type: 'voice_note',
            content: await voiceFile('v5'),
            status: 'failed');
        await service.retryMessage('m3');
        await service.retryMessage('v5');
        expect(await status('m3'), 'failed');
        expect(await status('v5'), 'failed');
      });
    });

    test('ignores incoming, delivered and deleted messages', () async {
      await withServer(() async {
        await start(internet: true);
        await seed('in', from: peer, to: me, status: 'failed');
        await seed('ok', status: 'delivered');
        await seed('del', status: 'failed', content: '🚫 Message deleted');
        for (final id in ['in', 'ok', 'del', 'missing']) {
          await service.retryMessage(id);
        }
        expect(restSent, isEmpty);
        expect(await status('ok'), 'delivered');
      });
    });
  });

  group('reactions over WebSocket', () {
    test('are sent in an envelope the peer routes and the server stores',
        () async {
      await withServer(() async {
        service.setSignalingService(socket);
        await start(internet: true);
        await service.sendReaction(peer, 'target', '❤️');
        final p = socket.sent.single;
        expect(p['type'], 'dm');
        expect(p['messageType'], 'reaction');
        expect(jsonDecode(await openAsPeer(p['encryptedContent'] as String)),
            {'__type': 'reaction', 'targetId': 'target', 'emoji': '❤️'});
      });
    });

    test('made offline are sent once the connection returns', () async {
      await withServer(() async {
        await start(internet: false);
        await service.sendReaction(peer, 'target', '😂');
        expect((await db.getPendingMessages(me)).single.type, 'reaction');

        service.setSignalingService(socket);
        await start(internet: true);
        final p = socket.sent.single;
        expect(p['messageType'], 'reaction');
        expect(jsonDecode(await openAsPeer(p['encryptedContent'] as String)),
            {'__type': 'reaction', 'targetId': 'target', 'emoji': '😂'});

        service.retryPendingMessages();
        await settle();
        expect(socket.sent, hasLength(1)); // and only once
      });
    });

    for (final envelope in ['dm', 'reaction']) {
      test('are stored when received as "$envelope"', () async {
        await withServer(() async {
          await start(internet: true);
          await service.handleWebSocketPayload({
            'type': envelope,
            'messageId': 'r-$envelope',
            'senderPubkey': peer,
            'encryptedContent': await sealed(
                'r-$envelope',
                jsonEncode({
                  '__type': 'reaction',
                  'targetId': 'target',
                  'emoji': '👍',
                }),
                type: 'reaction'),
            'timestamp': ago(1),
            'messageType': 'reaction',
          });
          final row = (await db.getMessage('r-$envelope'))!;
          expect(row.type, 'reaction');
          expect(row.replyToId, 'target');
          expect(row.content, '👍');
        });
      });
    }
  });

  test('a retried read receipt names the message that was read', () async {
    await withServer(() async {
      // Read while offline: the receipt is queued.
      await start(internet: false);
      await seed('read-me', from: peer, to: me);
      await service.markAsRead(peer);
      service.setSignalingService(socket);
      await start(internet: true);

      final receipt = socket.sent.singleWhere((p) => p['type'] == 'read_receipt');
      expect(receipt['messageId'], 'read-me');
      expect(receipt['recipientPubkey'], peer);
      expect((await db.getPendingMessages(me)), isEmpty);
    });
  });

  test('with read receipts off, reading tells nobody', () async {
    ReadReceipts.enabled.value = false;
    addTearDown(() => ReadReceipts.enabled.value = true);
    await withServer(() async {
      await seed('read-me', from: peer, to: me);
      await start(internet: true);
      await service.markAsRead(peer);
      await settle();
      expect(await status('read-me'), 'read'); // here it is
      expect(socket.sent.where((p) => p['type'] == 'read_receipt'), isEmpty);
      expect((await db.getPendingMessages(me)), isEmpty);
    });
  });

  group('messages to an unresolved contact', () {
    final shortId = Contact.shortIdFor(peer);
    final placeholder = 'pending_$shortId';

    test('stay queued, then move over and send on resolution', () async {
      await withServer(() async {
        await db.insertContact(Contact.pending(shortId: shortId, name: 'P'));
        await seed('p1', to: placeholder, age: 600);
        await seed('p2', to: placeholder, status: 'failed', age: 600);
        await seed('other', to: 'pending_00000001');
        await start(internet: true);
        expect(await status('p1'), 'pending');
        expect(restSent, isEmpty);

        await db.resolvePendingContact(shortId, peer);
        service.notifyContactResolved(peer);
        await settle();

        expect(restSent.map((m) => m['message_id']).toSet(), {'p1', 'p2'});
        expect(restSent.every((m) => m['receiver_pubkey'] == peer), isTrue);
        expect(await status('p1'), 'sent');
        expect(await status('p2'), 'sent');
        expect((await db.getMessages(me, peer)).length, 2);
        expect(
            (await db.getMessage('other'))!.receiverPubkey, 'pending_00000001');
      });
    });

    test('written after resolution are still delivered', () async {
      await withServer(() async {
        await db.insertContact(Contact.pending(shortId: shortId));
        await db.resolvePendingContact(shortId, peer);
        await seed('late', to: placeholder);
        await start(internet: true);
        expect(restSent.single['receiver_pubkey'], peer);
        expect(await status('late'), 'sent');
      });
    });

    test('manual retry keeps them queued instead of failing', () async {
      await withServer(() async {
        await start(internet: true);
        await seed('p3', to: placeholder, status: 'failed');
        await service.retryMessage('p3');
        expect(await status('p3'), 'pending');
      });
    });
  });

  group('block and mute', () {
    Future<void> receive(String id) async =>
        service.handleWebSocketPayload({
          'type': 'dm',
          'messageId': id,
          'senderPubkey': peer,
          'encryptedContent': await sealed(id, 'hi'),
          'timestamp': ago(1),
          'messageType': 'text',
        });

    test('a blocked person reaches me on no path, and learns nothing',
        () async {
      await withServer(() async {
        service.setSignalingService(socket);
        await start(internet: true);
        await seed('unread', from: peer, to: me);
        await service.peerSettings.setBlocked(peer, true);
        await settle();

        await receive('ws');
        mesh.incoming.add(Message(
          id: 'ble',
          senderPubkey: peer,
          receiverPubkey: me,
          content: 'hi',
          timestamp: ago(1),
          transport: 'bitchat',
        ));
        await service.markAsRead(peer);
        await settle();

        expect(await db.getMessage('ws'), isNull);
        expect(await db.getMessage('ble'), isNull);
        expect(socket.sent, isEmpty); // no delivery or read receipt
      });
    });

    test('a blocked person is not shown as nearby', () async {
      await withServer(() async {
        mesh.nearbyPubkeys = {peer, 'other'};
        await service.peerSettings.setBlocked(peer, true);
        expect(service.nearbyUsers, {'other'});
        final next = service.nearbyChangedStream.first;
        mesh.nearby.add({peer, 'other'});
        expect(await next, {'other'});
      });
    });

    test('queued messages wait while blocked and go out after unblocking',
        () async {
      await withServer(() async {
        await start(internet: true);
        await service.peerSettings.setBlocked(peer, true);
        await seed('q1');
        service.retryPendingMessages();
        await settle();
        expect(restSent, isEmpty);

        await service.peerSettings.setBlocked(peer, false);
        await receive('after');
        service.retryPendingMessages();
        await settle();
        expect(restSent.single['message_id'], 'q1');
        expect(await db.getMessage('after'), isNotNull);
      });
    });

    test('changes made offline survive a restart and reach the server later',
        () async {
      await withServer(() async {
        serverAccepts = false;
        await service.peerSettings.setBlocked(peer, true);
        await service.peerSettings
            .setMutedUntil(peer, PeerSettingsService.mutedForever);
        await service.peerSettings.sync();
        expect(serverPeers, isEmpty);

        final restarted = PeerSettingsService(db);
        await restarted.load();
        expect(restarted.isBlocked(peer), isTrue);
        expect(restarted.isMuted(peer), isTrue);

        // An outdated server copy must not undo the local change.
        serverAccepts = true;
        serverPeers[peer] = {
          'pubkey': peer, 'blocked': false, 'muted_until': 0 //
        };
        await restarted.sync();
        expect(serverPeers[peer]!['blocked'], isTrue);
        expect(restarted.isBlocked(peer), isTrue);
      });
    });

    test('a block never lapses while settings are being synced', () async {
      await withServer(() async {
        await service.peerSettings.setBlocked(peer, true);
        var lapsed = false;
        var done = false;
        final sync = Future.wait([
          service.peerSettings.sync(),
          service.peerSettings.load(),
        ]).whenComplete(() => done = true);
        while (!done) {
          lapsed |= !service.peerSettings.isBlocked(peer);
          await Future<void>.delayed(Duration.zero);
        }
        await sync;
        expect(lapsed, isFalse);
      });
    });

    test('a new phone gets the settings back from the server', () async {
      await withServer(() async {
        serverPeers[peer] = {
          'pubkey': peer, 'blocked': true, 'muted_until': ago(60) //
        };
        await service.peerSettings.sync();
        expect(service.peerSettings.isBlocked(peer), isTrue);
        expect(service.peerSettings.isMuted(peer), isFalse); // ran out
      });
    });
  });

  group('Bluetooth message announcements', () {
    late List<Message> announced;
    setUp(() => announced = []);

    Future<void> arrive(String id,
        {String content = 'hi',
        String type = 'text',
        String? to,
        String transport = 'bitchat',
        bool garbled = false}) async {
      mesh.incoming.add(Message(
        id: id,
        senderPubkey: peer,
        receiverPubkey: to ?? me,
        content: garbled
            ? 'not a cipher'
            : await sealed(id, content, type: type, to: to),
        type: type,
        timestamp: ago(1),
        status: 'delivered',
        transport: transport,
        meshEncrypted: true,
      ));
      await settle();
    }

    Future<void> ready() async {
      await start(internet: false);
      service.onMeshMessage = announced.add;
    }

    test('a message for me is announced once', () async {
      await ready();
      await arrive('a1');
      await arrive('a1');
      await arrive('a2',
          content: jsonEncode({'__type': 'text_v2', 'body': 'reply'}));
      expect(announced.map((m) => m.id), ['a1', 'a2']);
      expect(announced.last.content, 'reply');
    });

    test('nothing else is', () async {
      await ready();
      await arrive('other', to: 'f' * 64);
      await arrive('garbled', garbled: true);
      await arrive('server', transport: 'server'); // has its own push
      await arrive('reaction',
          content: jsonEncode(
              {'__type': 'reaction', 'targetId': 'x', 'emoji': '👍'}));
      await arrive('receipt',
          type: 'read_receipt',
          content: jsonEncode(
              {'type': 'read_receipt', 'originalMessageId': 'x'}));
      expect(announced, isEmpty);
    });

    test('muted and blocked people stay quiet', () async {
      await ready();
      await service.peerSettings.setMutedUntil(peer, ago(-3600));
      await arrive('muted');
      expect(await db.getMessage('muted'), isNotNull);
      await service.peerSettings.setMutedUntil(peer, 0);
      await service.peerSettings.setBlocked(peer, true);
      await arrive('blocked');
      expect(announced, isEmpty);
    });
  });

  group('"Sent" is only said when it is true', () {
    test('a socket that swallows messages falls back to HTTP', () async {
      await withServer(() async {
        service.setSignalingService(socket);
        socket.ack = null; // half-open: accepts data, nobody answers
        await start(internet: true);
        final id = (await service.sendMessage(peer, 'hi'))!;
        expect(restSent.single['message_id'], id);
        expect(await status(id), 'sent');

        // The next one doesn't wait for the silent socket again.
        final tries = socket.sent.length;
        await service.sendMessage(peer, 'again');
        expect(socket.sent, hasLength(tries));
        expect(restSent, hasLength(2));
      });
    });

    test('unconfirmed by the server means still waiting', () async {
      await withServer(() async {
        service.setSignalingService(socket);
        socket.ack = null;
        serverAccepts = false;
        await start(internet: true);
        final id = (await service.sendMessage(peer, 'hi'))!;
        expect(await status(id), 'pending');
      });
    });

    test('a late confirmation never undoes "delivered"', () async {
      await withServer(() async {
        await seed('d1', status: 'delivered');
        await start(internet: true);
        final seen = <String>[];
        final sub = service.messageStream.listen((m) => seen.add(m.status));
        await service.handleWebSocketPayload(
            {'type': 'message_ack', 'messageId': 'd1'});
        await settle();
        expect(await status('d1'), 'delivered');
        expect(seen, ['delivered']);
        await sub.cancel();
      });
    });

    test('carried by a stranger, it still goes to the server later', () async {
      await withServer(() async {
        mesh.isActive = true;
        mesh.nearbyPubkeys = {'stranger'};
        await start(internet: false);
        final id = (await service.sendMessage(peer, 'hi'))!;
        expect(mesh.sent.map((m) => m.id), [id]);
        expect(await status(id), 'pending');
        service.retryPendingMessages();
        await settle();
        expect(mesh.sent, hasLength(1)); // not handed over again and again

        await start(internet: true);
        expect(restSent.single['message_id'], id);
        expect(await status(id), 'sent');
      });
    });

    test('out of their range it is queued, not failed', () async {
      await withServer(() async {
        mesh.isActive = true;
        mesh.nearbyPubkeys = {'stranger'};
        await seed('q1', age: 600);
        await start(internet: false);
        expect(await status('q1'), 'pending');
      });
    });
  });

  group('Bluetooth confirmations', () {
    Future<String> hash(List<int> data) async =>
        base64Encode((await Sha256().hash(data)).bytes);

    /// A receipt for [id], encrypted with [key] and claiming to be from peer.
    Future<void> receipt(String id, String hash, {String? key}) async {
      final receiptId = 'rcpt-$id-${hash.hashCode}-${key.hashCode}';
      mesh.incoming.add(Message(
        id: receiptId,
        senderPubkey: peer,
        receiverPubkey: me,
        content: await sealed(receiptId, jsonEncode({'id': id, 'hash': hash}),
            type: 'mesh_receipt', key: key),
        type: 'mesh_receipt',
        timestamp: ago(0),
        transport: 'bitchat',
        meshEncrypted: true,
      ));
      await settle();
    }

    Future<Message> fromPeer(String id, String text, {String? key}) async =>
        Message(
          id: id,
          senderPubkey: peer,
          receiverPubkey: me,
          content: await sealed(id, text, key: key),
          timestamp: ago(1),
          transport: 'bitchat',
          meshEncrypted: true,
        );

    test('only the real receipt says "Delivered"', () async {
      await withServer(() async {
        mesh.isActive = true;
        mesh.nearbyPubkeys = {peer};
        await start(internet: false);
        final id = (await service.sendMessage(peer, 'hi'))!;
        final good = await hash(utf8.encode('hi'));
        expect(await status(id), 'pending');

        await receipt(id, good, key: keyApi.generatePrivateKey());
        mesh.incoming.add(Message(
          id: 'plain',
          senderPubkey: peer,
          receiverPubkey: me,
          content: jsonEncode({'id': id, 'hash': good}),
          type: 'mesh_receipt',
          timestamp: ago(0),
          transport: 'bitchat',
        ));
        await receipt(id, await hash(utf8.encode('something else')));
        expect(await status(id), 'pending');

        expect((await db.getMessage(id))!.transport, 'server');
        await receipt(id, good);
        expect(await status(id), 'delivered');
        expect((await db.getMessage(id))!.transport, 'bitchat');
        final sends = mesh.sent.length;
        service.retryPendingMessages();
        await settle();
        expect(mesh.sent, hasLength(sends));
      });
    });

    test('a receipt from someone else, or for their message, is ignored',
        () async {
      await withServer(() async {
        await start(internet: false);
        await seed('to-other', to: 'f' * 64);
        await seed('theirs', from: peer, to: me);
        final h = await hash(utf8.encode('hello'));
        await receipt('to-other', h);
        await receipt('theirs', h);
        expect(await status('to-other'), 'pending');
        expect(await status('theirs'), 'pending');

        for (final type in ['delivery_receipt', 'read_receipt']) {
          await service.handleWebSocketPayload(
              {'type': type, 'messageId': 'to-other', 'senderPubkey': peer});
          expect(await status('to-other'), 'pending');
        }
      });
    });

    test('without one, it goes through the server', () async {
      await withServer(() async {
        mesh.isActive = true;
        mesh.nearbyPubkeys = {peer};
        await start(internet: false);
        final id = (await service.sendMessage(peer, 'hi'))!;
        await start(internet: true);
        expect(restSent.single['message_id'], id);
        expect(await status(id), 'sent');
      });
    });

    test('unconfirmed in range shows as not delivered after a while', () async {
      await withServer(() async {
        mesh.isActive = true;
        mesh.nearbyPubkeys = {peer};
        await seed('old', age: 600);
        await start(internet: false);
        expect(await status('old'), 'failed');
        await receipt('old', await hash(utf8.encode('hello')));
        expect(await status('old'), 'delivered');
      });
    });

    test('I confirm what arrives, and again when it is repeated', () async {
      await withServer(() async {
        await start(internet: false);
        final quoted = jsonEncode(
            {'__type': 'text_v2', 'body': 'yes', 'replyToId': 'q'});
        for (final (id, text) in [('b1', 'hi'), ('b2', quoted)]) {
          mesh.incoming.add(await fromPeer(id, text));
          await settle();
          final r = mesh.sent.removeLast();
          expect((r.type, r.receiverPubkey), ('mesh_receipt', peer));
          expect(jsonDecode(await openAsPeer(r.content)),
              {'id': id, 'hash': await hash(utf8.encode(text))});
        }
        mesh.repeated.add(await fromPeer('b1', 'hi'));
        await settle();
        expect(mesh.sent, isEmpty); // a copy over another connection

        // A fake with this id came first and was dropped. Here is the real one.
        mesh.repeated.add(await fromPeer('faked-first', 'hi'));
        await settle();
        expect((await db.getMessage('faked-first'))!.content, 'hi');
        expect(mesh.sent.removeLast().type, 'mesh_receipt');

        // After a restart the earlier message is still known.
        await seed('b3', from: peer, to: me, content: 'hi');
        mesh.incoming.add(await fromPeer('b3', 'hi'));
        await settle();
        expect(mesh.sent.single.type, 'mesh_receipt');
      });
    });

    test('nobody can write in someone else\'s name', () async {
      await withServer(() async {
        await start(internet: false);
        mesh.incoming.add(Message(
          id: 'fake1',
          senderPubkey: peer,
          receiverPubkey: me,
          content: 'send money',
          timestamp: ago(1),
          transport: 'bitchat',
        ));
        mesh.incoming.add(
            await fromPeer('fake2', 'send', key: keyApi.generatePrivateKey()));
        await settle();
        expect(await db.getMessage('fake1'), isNull);
        expect(await db.getMessage('fake2'), isNull);
        expect(mesh.sent, isEmpty);

        // Nor by handing it to the server as a message they carried.
        await start(internet: true);
        pendingRows = [
          for (final (id, type) in [('fake3', 'dm'), ('fake4', 'read_receipt')])
            {
              'message_id': id,
              'sender_pubkey': peer,
              'receiver_pubkey': me,
              'encrypted_content': jsonEncode(
                  {'type': 'read_receipt', 'originalMessageId': 'mine'}),
              'timestamp': ago(1),
              'message_type': type,
            }
        ];
        await seed('mine', status: 'sent');
        await service.fetchMissedServerMessages();
        await settle();
        expect(await status('mine'), 'sent');
        expect(await db.getMessage('fake3'), isNull);
        expect(acked, ['fake3', 'fake4']); // looked at, and thrown away
      });
    });

    test('a photo waits for its receipt, and isn\'t sent again too soon',
        () async {
      await withServer(() async {
        mesh.isActive = true;
        mesh.nearbyPubkeys = {peer};
        await start(internet: false);
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(pathProvider, (_) async => tmp.path);
        final file = await File('${tmp.path}/pic.jpg').writeAsBytes([1, 2, 3]);
        final id = (await service.sendImageMessage(file, peer))!;
        expect(await status(id), 'pending');
        service.retryPendingMessages();
        await settle();
        // Sent once, and only the recipient can open it.
        expect(
            await PhotoCipher().decrypt(
                privateKey: peerKey,
                me: peer,
                sender: me,
                messageId: id,
                data: mesh.photos.single),
            [1, 2, 3]);
        await receipt(id, await hash([1, 2, 3]));
        expect(await status(id), 'delivered');
      });
    });
  });

  test('a Bluetooth photo is saved only if its sender encrypted it', () async {
    await withServer(() async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(pathProvider, (_) async => tmp.path);
      await start(internet: false);
      Future<void> photo(String id, String content) async {
        mesh.incoming.add(Message(
          id: id,
          senderPubkey: peer,
          receiverPubkey: me,
          content: content,
          type: 'image',
          timestamp: ago(1),
          transport: 'bitchat',
        ));
        await settle();
      }

      Future<String> sealed(String id, String key) async =>
          'base64img:${await PhotoCipher().encrypt(privateKey: key, recipient: me, messageId: id, photo: [4, 5, 6])}';

      await photo('plain', 'base64img:${base64Encode([1, 2, 3])}');
      await photo('link', 'https://evil.test/p.jpg');
      await photo('forged', await sealed('forged', keyApi.generatePrivateKey()));
      await photo('replayed', await sealed('original', peerKey));
      for (final id in ['plain', 'link', 'forged', 'replayed']) {
        expect(await db.getMessage(id), isNull, reason: id);
      }
      expect(mesh.sent, isEmpty);

      await photo('../real', await sealed('../real', peerKey));
      final path = (await db.getMessage('../real'))!.content;
      expect(path, 'local:img_ble____real.jpg');
      expect(await AppFiles.fromContent(path).readAsBytes(), [4, 5, 6]);
      expect(mesh.sent.single.type, 'mesh_receipt');
    });
  });

  group('visibility', () {
    test('is remembered, and reaches the server when it can', () async {
      await withServer(() async {
        serverAccepts = false;
        await start(internet: true);
        await service.visibility.setVisible(false);
        expect(mesh.discoverable, isFalse);
        expect(service.visibility.synced, isFalse);

        mesh.discoverable = true; // app restarted
        await start(internet: true);
        expect(mesh.discoverable, isFalse);

        serverAccepts = true;
        await service.visibility.sync();
        expect(isPublic, isFalse);
        expect(service.visibility.synced, isTrue);
      });
    });

    test('a restored account stays hidden', () async {
      await withServer(() async {
        isPublic = false;
        await start(internet: true);
        expect(mesh.discoverable, isTrue);
        await service.visibility.sync();
        expect(mesh.discoverable, isFalse);
      });
    });

    test('hidden people get their messages but are not shown', () async {
      await withServer(() async {
        mesh.isActive = true;
        await start(internet: false);
        await seed('h1');
        mesh.hidden = {peer};
        mesh.nearby.add({});
        await settle();
        expect(service.nearbyUsers, isEmpty);
        expect(mesh.sent.map((m) => m.id), ['h1']);
        expect(await status('h1'), 'pending'); // until their phone confirms
      });
    });

    test('the Wi-Fi mesh name carries the request to stay hidden', () {
      expect(meshName(peer, hidden: false), peer);
      expect(parseMeshName(peer), (pubkey: peer, hidden: false));
      expect(parseMeshName(meshName(peer, hidden: true)),
          (pubkey: peer, hidden: true));
    });
  });

  group('delete for everyone', () {
    Future<void> receive(String id, Object content, {String type = 'text'}) async =>
        service.handleWebSocketPayload({
          'type': 'dm',
          'messageId': id,
          'senderPubkey': peer,
          'encryptedContent': await sealed(
              id, content is String ? content : jsonEncode(content),
              type: type),
          'timestamp': ago(1),
          'messageType': type,
        });
    Map<String, String> delete(String target) =>
        {'__type': 'delete', 'targetId': target};
    Future<String?> content(String id) async =>
        (await db.getMessage(id))?.content;

    test('done offline, reaches the peer later, even after clearing the chat',
        () async {
      await withServer(() async {
        await seed('oops', status: 'delivered');
        await start(internet: false);
        await service.deleteMessageForEveryone(peer, 'oops');
        expect(await content('oops'), Message.deletedText);
        expect(restSent, isEmpty);
        // The request itself never shows up as a chat message.
        expect((await db.getMessages(me, peer)).map((m) => m.id), ['oops']);
        await service.deleteConversation(peer);

        await start(internet: true);
        expect(restSent.single['message_type'], 'delete');
        expect(
          jsonDecode(await openAsPeer(
              restSent.single['encrypted_content'] as String)),
          delete('oops'),
        );
        service.retryPendingMessages();
        await settle();
        expect(restSent, hasLength(1)); // only once
      });
    });

    test('goes out over Bluetooth when the peer comes near', () async {
      await withServer(() async {
        await seed('oops', status: 'delivered');
        await start(internet: false);
        await service.deleteMessageForEveryone(peer, 'oops');
        mesh.isActive = true;
        mesh.nearbyPubkeys = {peer};
        mesh.nearby.add({peer});
        await settle();
        expect(mesh.sent.single.type, 'delete');
      });
    });

    test('works for the sender only', () async {
      await withServer(() async {
        await start(internet: true);
        await seed('mine');
        await seed('theirs', from: peer, to: me);
        await receive('d1', delete('mine'));
        await receive('d2', delete('theirs'), type: 'delete');
        expect(await content('mine'), 'hello');
        expect(await content('theirs'), Message.deletedText);

        await service.deleteMessageForEveryone(peer, 'theirs-2');
        await settle();
        expect(restSent.where((m) => m['message_type'] == 'delete'), isEmpty);
      });
    });

    test('also hides a message that arrives after its deletion', () async {
      await withServer(() async {
        await start(internet: true);
        await receive('d3', delete('late'), type: 'delete');
        await receive('late', 'secret');
        expect(await content('late'), Message.deletedText);
      });
    });
  });

  group('a captured message', () {
    Future<void> viaMesh(Message m) async {
      mesh.incoming.add(m);
      await settle();
    }

    Message mail(String id, String content, {String type = 'text'}) => Message(
        id: id,
        senderPubkey: peer,
        receiverPubkey: me,
        content: content,
        type: type,
        timestamp: ago(1),
        transport: 'bitchat',
        meshEncrypted: true);

    test('works only under its own id', () async {
      await withServer(() async {
        await start(internet: false);
        final data = await sealed('real', 'send 500');
        await viaMesh(mail('again', data));
        expect(await db.getMessage('again'), isNull);
        await viaMesh(mail('real', data));
        expect((await db.getMessage('real'))!.content, 'send 500');
      });
    });

    test('cannot come back to its sender as the other person\'s', () async {
      await withServer(() async {
        mesh.isActive = true;
        mesh.nearbyPubkeys = {peer};
        await start(internet: false);
        final id = (await service.sendMessage(peer, 'yes, I agree'))!;
        final mine = mesh.sent.single.content;
        await (await db.database).delete('messages');
        await viaMesh(mail(id, mine));
        expect(await db.getMessage(id), isNull);
      });
    });

    test('keeps the type its sender gave it', () async {
      await withServer(() async {
        await start(internet: false);
        await viaMesh(mail('t', await sealed('t', 'hi'), type: 'voice_note'));
        expect((await db.getMessage('t'))!.type, 'text');
      });
    });

    test('is never confirmed as delivered when it is refused', () async {
      await withServer(() async {
        service.setSignalingService(socket);
        await start(internet: true);
        for (final (id, data) in [
          ('other', await sealed('real', 'hi')),
          ('old', await Nip44().encrypt(peerKey, me, 'hi')), // not sealed
        ]) {
          await service.handleWebSocketPayload({
            'type': 'dm',
            'messageId': id,
            'senderPubkey': peer,
            'encryptedContent': data,
            'timestamp': ago(1),
            'messageType': 'text',
          });
          expect(await db.getMessage(id), isNull);
        }
        expect(socket.sent, isEmpty);
      });
    });
  });

  group('wire format on retry', () {
    test('keeps the quoted reply', () async {
      await withServer(() async {
        await seed('r1', replyToId: 'orig', snippet: 'quoted');
        await start(internet: true);
        expect(
          jsonDecode(await openAsPeer(
              restSent.single['encrypted_content'] as String)),
          {
            '__type': 'text_v2',
            'body': 'hello',
            'replyToId': 'orig',
            'replySnippet': 'quoted',
          },
        );
      });
    });

    test('uses the dm envelope the server accepts over WebSocket', () async {
      await withServer(() async {
        service.setSignalingService(socket);
        await seed('w1');
        await start(internet: true);
        final dm = socket.sent.singleWhere((p) => p['messageId'] == 'w1');
        expect(dm['type'], 'dm');
        expect(dm['messageType'], 'text');
      });
    });
  });
}
