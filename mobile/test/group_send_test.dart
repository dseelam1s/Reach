import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:nostr_tools/nostr_tools.dart' show KeyApi;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:bitchat_messenger/core/database_service.dart';
import 'package:bitchat_messenger/core/key_manager.dart';
import 'package:bitchat_messenger/core/message_cipher.dart';
import 'package:bitchat_messenger/core/nip44.dart';
import 'package:bitchat_messenger/core/peer_settings_service.dart';
import 'package:bitchat_messenger/core/server_service.dart';
import 'package:bitchat_messenger/core/signaling_service.dart';
import 'package:bitchat_messenger/core/widgets/look.dart';
import 'package:bitchat_messenger/features/chat/models/message.dart';
import 'package:bitchat_messenger/features/groups/screens/group_chat_screen.dart';
import 'package:bitchat_messenger/features/groups/services/group_service.dart';

class _Socket implements SignalingService {
  final sent = <Map<String, dynamic>>[];
  void Function(String id)? answer;
  int wakeUps = 0;
  @override
  bool isConnected = true;
  @override
  void ensureConnecting() => wakeUps++;
  @override
  bool send(Map<String, dynamic> payload) {
    sent.add(payload);
    final id = payload['messageId'] as String;
    scheduleMicrotask(() => answer?.call(id));
    return true;
  }

  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

class _ScreenDb implements DatabaseService {
  List<Message> messages = [];
  @override
  Future<Map<String, dynamic>?> getGroup(String id) async =>
      {'groupId': id, 'name': 'Family'};
  @override
  Future<List<Message>> getGroupMessages(String id,
          {int limit = 50, int offset = 0}) async =>
      messages;
  @override
  Future<void> updateGroupInfo(String groupId,
      {String? name,
      int? memberCount,
      bool? membersVisible,
      bool? membersCanMessage}) async {}
  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

class _Mutes extends ChangeNotifier implements PeerSettingsService {
  int until = 0;
  @override
  bool isMuted(String id) => until > 0;
  @override
  Future<void> setMutedUntil(String id, int value) async {
    expect(id, 'g1');
    until = value;
    notifyListeners();
  }

  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

class _ScreenGroups implements GroupService {
  int timesRead = 0;
  @override
  Future<void> markRead(String id) async => timesRead++;
  final updates = StreamController<String>.broadcast();
  final retried = <String>[];
  @override
  bool isConnected = true;
  @override
  Stream<String> get groupUpdates => updates.stream;
  @override
  Future<void> retryMessage(String id) async => retried.add(id);
  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final keyApi = KeyApi();
  final myKey = keyApi.generatePrivateKey();
  final me = keyApi.getPublicKey(myKey);
  final groupKey = keyApi.generatePrivateKey();
  final groupPub = keyApi.getPublicKey(groupKey);
  const photo = 'https://cdn.test/p.jpg';
  final db = DatabaseService();

  late Directory tmp;
  late KeyManager keys;
  late _Socket socket;
  late GroupService groups;
  late bool uploadsWork;
  late int uploads;
  // The server client is made once, so this is shared by all tests.
  final relayed = <Map<String, dynamic>>[];

  GroupService newService() =>
      GroupService(db: db, keyManager: keys)..setSignaling(socket);

  Future<Message> only() async => (await db.getGroupMessages('g1')).single;

  T withServer<T>(T Function() body) => http.runWithClient(
      body,
      () => MockClient((req) async {
            if (req.url.path.endsWith('/relay/')) {
              relayed.add(jsonDecode(req.body) as Map<String, dynamic>);
            }
            if (!req.url.path.endsWith('upload/')) {
              return http.Response('{}', 200);
            }
            uploads++;
            return uploadsWork
                ? http.Response(jsonEncode({'url': photo}), 200)
                : http.Response('{}', 500);
          }));

  setUpAll(() async {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    tmp = await Directory.systemTemp.createTemp('reach_group_test');
    await databaseFactory.setDatabasesPath(tmp.path);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
            const MethodChannel('plugins.flutter.io/path_provider'),
            (_) async => tmp.path);
    String b64(Object o) =>
        base64Url.encode(utf8.encode(jsonEncode(o))).replaceAll('=', '');
    FlutterSecureStorage.setMockInitialValues({
      'server_access_token': '${b64({})}.${b64({'exp': 4102444800})}.x',
      'server_refresh_token': 'refresh',
    });
    SharedPreferences.setMockInitialValues({});
    keys = KeyManager();
    await keys.loadKeys(myKey, me);
    await withServer(() => ServerService().getAccessToken());
  });

  tearDownAll(() async {
    await (await db.database).close();
    await tmp.delete(recursive: true);
  });

  setUp(() async {
    GroupService.ackTimeout = const Duration(milliseconds: 50);
    uploadsWork = true;
    uploads = 0;
    relayed.clear();
    await (await db.database).delete('messages');
    await db.upsertGroup({
      'groupId': 'g1',
      'name': 'Family',
      'groupPrivkey': groupKey,
      'groupPubkey': groupPub,
      'adminPubkey': me,
      'membersVisible': 1,
      'membersCanMessage': 1,
      'isAdmin': 1,
      'memberCount': 2,
      'createdAt': 1,
    });
    socket = _Socket();
    groups = newService();
    socket.answer = (id) => groups.handleAck(id, true);
  });

  Future<String> body(Map<String, dynamic> sent) =>
      Nip44().decrypt(groupKey, groupPub, sent['encryptedContent'] as String);

  Future<File> picked() => File('${tmp.path}/picked.jpg').writeAsBytes([1, 2]);

  test('both copies of an invite open for the invited person', () async {
    final friendKey = keyApi.generatePrivateKey();
    final friend = keyApi.getPublicKey(friendKey);
    final id = await withServer(() => groups.createGroup(
        name: 'Trip', membersVisible: true, members: [friend]));
    // The stored copy is sent in the background.
    for (var i = 0; i < 100 && relayed.isEmpty; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    final live = socket.sent.single, stored = relayed.single;
    expect(live['messageId'], isNot(stored['message_id']));
    for (final (messageId, data) in [
      (live['messageId'], live['encryptedContent']),
      (stored['message_id'], stored['encrypted_content']),
    ]) {
      final opened = await MessageCipher().open(
          privateKey: friendKey,
          me: friend,
          sender: me,
          messageId: messageId as String,
          data: data as String);
      final invite = jsonDecode(opened.content) as Map;
      expect((invite['__type'], invite['groupId']), ('group_invite', id));
    }
  });

  test('is sent only when the server confirms it', () async {
    socket.answer = null;
    await groups.sendGroupMessage('g1', 'hi');
    final m = await only();
    expect(m.status, 'pending');
    await groups.handleAck(m.id, true); // a late answer counts too
    expect((await only()).status, 'sent');
  });

  test('waits offline and goes out after a restart, once', () async {
    socket.isConnected = false;
    await groups.sendGroupMessage('g1', 'hi');
    expect(socket.sent, isEmpty);
    expect(socket.wakeUps, 1);

    groups = newService(); // the app was closed in between
    socket.isConnected = true;
    await Future.wait([groups.retryPending(), groups.retryPending()]);
    await groups.retryPending();
    final m = await only();
    expect(m.status, 'sent');
    expect(socket.sent.single['messageId'], m.id);
    expect(socket.sent.single['timestamp'], m.timestamp);
    expect(await body(socket.sent.single), 'hi');
  });

  test('a refused message fails, and only a tap sends it again', () async {
    socket.answer = (id) => groups.handleAck(id, false);
    await groups.sendGroupMessage('g1', 'hi');
    expect((await only()).status, 'failed');
    await groups.retryPending();
    expect(socket.sent, hasLength(1));

    socket.answer = (id) => groups.handleAck(id, true);
    await groups.retryMessage((await only()).id);
    expect((await only()).status, 'sent');
  });

  test('a silent connection is not tried for every message', () async {
    socket.isConnected = false;
    await groups.sendGroupMessage('g1', 'one');
    await groups.sendGroupMessage('g1', 'two');
    socket
      ..isConnected = true
      ..answer = null;
    await groups.retryPending();
    expect(socket.sent, hasLength(1));
  });

  test('a photo taken offline is kept, then uploaded and sent', () async {
    await withServer(() async {
      socket.isConnected = false;
      final file = await picked();
      await groups.sendGroupImage('g1', file);
      await file.delete(); // the system clears temporary files
      final waiting = await only();
      expect(waiting.content, 'local:group_out_${waiting.id}.jpg');
      expect(uploads, 0);

      socket.isConnected = true;
      await groups.retryPending();
      final m = await only();
      expect(m.status, 'sent');
      expect(m.content, startsWith('$photo#k='));
      expect(jsonDecode(await body(socket.sent.single)),
          {'__k': 'img', 'u': m.content});
    });
  });

  test('a photo that keeps failing to upload does not hold up others',
      () async {
    await withServer(() async {
      uploadsWork = false;
      await groups.sendGroupImage('g1', await picked());
      await groups.sendGroupMessage('g1', 'hi');
      expect(socket.sent, hasLength(1));
      for (var i = 0; i < 3; i++) {
        await groups.retryPending();
      }
      final image = (await db.getGroupMessages('g1'))
          .firstWhere((m) => m.type == 'image');
      expect(image.status, 'failed');

      uploadsWork = true;
      await groups.retryMessage(image.id);
      expect((await db.getMessage(image.id))!.status, 'sent');
    });
  });

  testWidgets('the chat says what happened to each message', (tester) async {
    final screenDb = _ScreenDb();
    final service = _ScreenGroups();
    final mutes = _Mutes();
    Message msg(String id, String status) => Message(
        id: id,
        senderPubkey: 'me',
        receiverPubkey: 'g1',
        content: id,
        timestamp: 1,
        status: status,
        groupId: 'g1');
    screenDb.messages = [
      msg('a', 'sent'),
      msg('b', 'failed'),
      msg('c', 'pending'),
      msg('d', 'sent'),
    ];
    await http.runWithClient(
        () => tester.pumpWidget(MaterialApp(
            home: GroupChatScreen(
                groupId: 'g1',
                dbService: screenDb,
                groupService: service,
                myPubkey: 'me',
                peerSettings: mutes))),
        () => MockClient((_) async => http.Response('{}', 404)));
    await tester.pumpAndSettle();
    Finder ticks(String status) => find.byWidgetPredicate(
        (w) => w is MessageTicks && w.status == status);
    expect(ticks('sent'), findsNWidgets(2));
    expect(ticks('pending'), findsOneWidget);
    expect(find.text('Waiting to send'), findsNothing);
    await tester.tap(find.text('Not sent · Tap to retry'));
    expect(service.retried, ['b']);

    service.isConnected = false;
    service.updates.add('g1');
    await tester.pumpAndSettle();
    expect(find.text('Waiting to send'), findsOneWidget);

    // Messages that come in behind another app are read on return.
    final binding = tester.binding;
    for (final s in [
      AppLifecycleState.inactive, AppLifecycleState.hidden, //
      AppLifecycleState.paused,
    ]) {
      binding.handleAppLifecycleStateChanged(s);
    }
    final before = service.timesRead;
    service.updates.add('g1');
    await tester.pump(const Duration(milliseconds: 50));
    expect(service.timesRead, before);
    for (final s in [
      AppLifecycleState.hidden, AppLifecycleState.inactive, //
      AppLifecycleState.resumed,
    ]) {
      binding.handleAppLifecycleStateChanged(s);
    }
    expect(service.timesRead, before + 1);

    expect(GroupChatScreen.isOpen('g1'), isTrue);
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Mute'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Always'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Unmute'));
    await tester.pumpAndSettle();
    expect(mutes.until, 0);
    expect(find.byTooltip('Mute'), findsOneWidget);
  });

  test('reading a group clears its badge and notification', () async {
    final cleared = <String>[];
    groups.onGroupRead = cleared.add;
    await db.insertMessage(Message(
        id: 'in',
        senderPubkey: 'peer',
        receiverPubkey: 'g1',
        content: 'hi',
        timestamp: 1,
        status: 'delivered',
        groupId: 'g1'));
    expect(await db.getGroupUnreadCounts(me), {'g1': 1});
    await groups.markRead('g1');
    expect(await db.getGroupUnreadCounts(me), isEmpty);
    expect(cleared, ['g1']);
  });
}
