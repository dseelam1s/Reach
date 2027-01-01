import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:nostr_tools/nostr_tools.dart' show KeyApi;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:bitchat_messenger/core/account_wipe.dart';
import 'package:bitchat_messenger/core/database_service.dart';
import 'package:bitchat_messenger/core/key_manager.dart';
import 'package:bitchat_messenger/core/server_service.dart';
import 'package:bitchat_messenger/features/chat/models/message.dart';
import 'package:bitchat_messenger/features/chat/services/message_service.dart';
import 'package:bitchat_messenger/features/contacts/models/contact.dart';
import 'package:bitchat_messenger/features/profile/screens/delete_account_dialog.dart';

class _FakeMessages implements MessageService {
  _FakeMessages(this.privateKey, this.publicKey);
  @override
  final String privateKey;
  @override
  final String publicKey;
  @override
  Future<void> Function()? onAccountDeleted;

  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final keys = KeyApi();
  final db = DatabaseService();
  late Directory tmp;
  late String privateKey;
  late String publicKey;
  late int deleteStatus;
  late List<String> calls;

  // ServerService keeps the first http client it sees, so one client serves
  // every test and reads the variables above.
  Future<http.Response> server(http.Request req) async {
    final name = req.url.pathSegments.lastWhere((s) => s.isNotEmpty);
    calls.add('${req.method} $name');
    return switch (name) {
      'health' => http.Response('{}', 200),
      'challenge' => http.Response('{"challenge":"c"}', 200),
      'auth' => http.Response(
          jsonEncode({'access': 'a', 'refresh': 'r', 'is_registered': true}),
          200),
      'account' => http.Response('{}', deleteStatus),
      _ => http.Response('{}', 404),
    };
  }

  setUpAll(() async {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    tmp = await Directory.systemTemp.createTemp('reach_wipe_test');
    await databaseFactory.setDatabasesPath('${tmp.path}/db');
    http.runWithClient(ServerService.new, () => MockClient(server));
  });

  tearDownAll(() async {
    await (await db.database).close();
    await tmp.delete(recursive: true);
  });

  setUp(() {
    privateKey = keys.generatePrivateKey();
    publicKey = keys.getPublicKey(privateKey);
    deleteStatus = 200;
    calls = [];
    FlutterSecureStorage.setMockInitialValues({'privateKey': privateKey});
    SharedPreferences.setMockInitialValues({'username': 'Me'});
  });

  test('wipe erases keys, every table, files and preferences', () async {
    await db.insertContact(Contact(pubkey: 'p', name: 'Peer'));
    await db.insertMessage(Message(
      id: 'm',
      senderPubkey: 'p',
      receiverPubkey: publicKey,
      content: 'secret',
      timestamp: 1,
      transport: 'server',
    ));
    await db.savePeerSetting('p', blocked: true, mutedUntil: 0, synced: true);
    File file(String path) => File('${tmp.path}/$path')
      ..createSync(recursive: true)
      ..writeAsStringSync('x');
    final ours = [
      'docs/img_out_1.jpg', 'docs/img_ble_1.jpg', 'docs/voice_out_1.m4a', //
      'docs/group_out_1.jpg', 'docs/ember_1.jpg', 'docs/avatars/p.jpg', 'cache/rec_1.m4a',
      'cache/pictures/1.jpg',
    ].map(file).toList();
    final notOurs = file('docs/something_else.txt');

    await AccountWipe.markPending();
    expect(await AccountWipe.isPending(), isTrue);
    await AccountWipe.run(
      db,
      documents: Directory('${tmp.path}/docs'),
      cache: Directory('${tmp.path}/cache'),
    );

    expect(await KeyManager().loadExistingKeys(), isFalse);
    final raw = await db.database;
    final tables = await raw.query('sqlite_master',
        where: "type = 'table' AND name NOT LIKE 'sqlite_%'");
    expect(tables.length, greaterThan(5));
    for (final t in tables) {
      expect(await raw.query(t['name'] as String), isEmpty,
          reason: '${t['name']}');
    }
    expect(ours.where((f) => f.existsSync()), isEmpty);
    expect(notOurs.existsSync(), isTrue);
    // The avatar folder must survive: the picture cache remembers its path.
    expect(Directory('${tmp.path}/docs/avatars').existsSync(), isTrue);
    expect((await SharedPreferences.getInstance()).getKeys(), isEmpty);
    expect(await AccountWipe.isPending(), isFalse);

    // The same database is ready for the next account.
    await db.insertContact(Contact(pubkey: 'new', name: 'New'));
    expect((await db.getAllContacts()).single.pubkey, 'new');
  });

  test('a deleted account cannot sign itself back in', () async {
    final server = ServerService();
    expect(await server.deleteAccount(privateKey, publicKey), isTrue);
    expect(calls.last, 'DELETE account');
    expect(server.isAuthenticated, isFalse);

    calls.clear();
    expect(await server.authenticate(privateKey, publicKey), isNull);
    expect(calls, isEmpty);

    // A new account on the same phone is fine.
    final next = keys.generatePrivateKey();
    expect(await server.authenticate(next, keys.getPublicKey(next)), isNotNull);
  });

  test('a refused deletion can be tried again', () async {
    deleteStatus = 503;
    final server = ServerService();
    expect(await server.deleteAccount(privateKey, publicKey), isFalse);
    deleteStatus = 200;
    expect(await server.deleteAccount(privateKey, publicKey), isTrue);
  });

  testWidgets('needs typed confirmation; failure leaves the phone alone',
      (tester) async {
    var wiped = 0;
    final service = _FakeMessages(privateKey, publicKey)
      ..onAccountDeleted = () async => wiped++;
    await tester.pumpWidget(
        MaterialApp(home: DeleteAccountDialog(messageService: service)));

    final button = find.widgetWithText(TextButton, 'Delete account');
    bool enabled() => tester.widget<TextButton>(button).onPressed != null;
    Future<void> tapDelete() async {
      await tester.runAsync(() async {
        await tester.tap(button);
        await Future<void>.delayed(const Duration(milliseconds: 500));
      });
      await tester.pump();
    }

    expect(enabled(), isFalse);
    await tester.enterText(find.byType(TextField), 'delet');
    await tester.pump();
    expect(enabled(), isFalse);
    await tester.enterText(find.byType(TextField), 'delete');
    await tester.pump();
    expect(enabled(), isTrue);

    deleteStatus = 503;
    await tapDelete();
    expect(find.textContaining('nothing on this phone'), findsOneWidget);
    expect(wiped, 0);
    expect(enabled(), isTrue);

    deleteStatus = 200;
    await tapDelete();
    expect(wiped, 1);
  });
}
