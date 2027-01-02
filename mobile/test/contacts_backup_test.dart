import 'dart:convert';
import 'dart:io';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:nostr_tools/nostr_tools.dart' show KeyApi;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:bitchat_messenger/core/backup_cipher.dart';
import 'package:bitchat_messenger/core/database_service.dart';
import 'package:bitchat_messenger/core/server_service.dart';
import 'package:bitchat_messenger/features/contacts/models/contact.dart';
import 'package:bitchat_messenger/features/contacts/services/contacts_backup_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final key = KeyApi().generatePrivateKey();
  final me = KeyApi().getPublicKey(key);
  final db = DatabaseService();
  final backup = ContactsBackupService();
  late Directory tmp;
  var stored = '';
  var online = true;
  var uploads = 0;

  Future<http.Response> server(http.Request req) async {
    final path = req.url.path;
    if (path.endsWith('contacts/backup/fetch/')) {
      return online
          ? http.Response(jsonEncode({'contacts_backup': stored}), 200)
          : http.Response('{}', 503);
    }
    if (path.endsWith('contacts/backup/')) {
      // The first upload is the slowest.
      if (uploads++ == 0) {
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
      stored = (jsonDecode(req.body) as Map)['contacts_backup'] as String;
    }
    return http.Response('{}', 200);
  }

  Future<void> add(String pubkey, {String? name, bool chosen = false}) =>
      db.insertContact(
          Contact(pubkey: pubkey, name: name, isNameCustomized: chosen));
  Future<void> backUp() =>
      backup.backup(dbService: db, privateKey: key, publicKey: me);
  Future<int?> restore() =>
      backup.restoreOnce(dbService: db, privateKey: key, publicKey: me);
  Future<Map<String, String?>> names() async =>
      {for (final c in await db.getAllContacts()) c.pubkey: c.name};
  Future<Set<Object?>> onServer() async => {
        for (final c
            in jsonDecode(await BackupCipher().decrypt(key, me, stored))
                as List)
          (c as Map)['pubkey']
      };

  Future<void> newPhone() async {
    SharedPreferences.setMockInitialValues({});
    await db.deleteEverything();
  }

  setUpAll(() async {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    tmp = await Directory.systemTemp.createTemp('reach_contacts_test');
    await databaseFactory.setDatabasesPath(tmp.path);
    String b64(Object o) =>
        base64Url.encode(utf8.encode(jsonEncode(o))).replaceAll('=', '');
    FlutterSecureStorage.setMockInitialValues({
      'server_access_token': '${b64({})}.${b64({'exp': 4102444800})}.x',
      'server_refresh_token': 'refresh',
    });
    http.runWithClient(ServerService.new, () => MockClient(server));
    await ServerService().getAccessToken();
  });

  tearDownAll(() async {
    await (await db.database).close();
    await tmp.delete(recursive: true);
  });

  setUp(() async {
    stored = '';
    online = true;
    uploads = 0;
    await newPhone();
  });

  test('a new phone never replaces a list it could not fetch', () async {
    await add('asha', name: 'Asha');
    await add('ravi', name: 'Ravi');
    await backUp();
    final full = stored;

    await newPhone();
    await add('new', name: 'New');
    online = false;
    await backUp();
    expect((stored, uploads), (full, 1));

    online = true;
    await backUp();
    expect(await onServer(), {'asha', 'ravi', 'new'});
    expect(await names(), {'asha': 'Asha', 'ravi': 'Ravi', 'new': 'New'});
  });

  test('a name I chose survives adding them again on a new phone', () async {
    await add('mum', name: 'Mum', chosen: true);
    await add('boss', name: 'Boss', chosen: true);
    await backUp();

    await newPhone();
    await add('mum', name: 'sunita_82');
    await add('boss', name: 'Mr Rao', chosen: true);
    expect(await restore(), 0); // nobody was missing
    expect(await names(), {'mum': 'Mum', 'boss': 'Mr Rao'});
  });

  test('a removed contact stays removed', () async {
    await add('asha');
    await add('ravi');
    await backUp();
    await db.deleteContact('ravi');
    await backUp();
    expect(await restore(), 0); // once per phone
    expect(await onServer(), {'asha'});
    expect((await names()).keys, {'asha'});
  });

  test('the newest list wins when two backups overlap', () async {
    await add('asha');
    final first = backUp();
    await Future<void>.delayed(const Duration(milliseconds: 20));
    await add('ravi');
    await Future.wait([first, backUp()]);
    expect(await onServer(), {'asha', 'ravi'});
  });

  test('an unreadable backup does not stop new ones', () async {
    stored = 'damaged';
    await add('asha');
    await backUp();
    expect(await onServer(), {'asha'});
  });
}
