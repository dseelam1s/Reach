import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:nostr_tools/nostr_tools.dart' show KeyApi;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:bitchat_messenger/core/backup_cipher.dart';
import 'package:bitchat_messenger/core/database_service.dart';
import 'package:bitchat_messenger/core/nip44.dart';
import 'package:bitchat_messenger/core/server_service.dart';
import 'package:bitchat_messenger/features/chat/models/message.dart';
import 'package:bitchat_messenger/features/chat/services/message_backup_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final key = KeyApi().generatePrivateKey();
  final me = KeyApi().getPublicKey(key);
  final db = DatabaseService();
  final backup = MessageBackupService();
  late Directory tmp;
  var stored = '';
  var online = true;
  var uploads = 0;

  Future<http.Response> server(http.Request req) async {
    final path = req.url.path;
    if (path.endsWith('messages/backup/fetch/')) {
      return online
          ? http.Response(jsonEncode({'messages_backup': stored}), 200)
          : http.Response('{}', 503);
    }
    if (path.endsWith('messages/backup/')) {
      stored = (jsonDecode(req.body) as Map)['messages_backup'] as String;
      uploads++;
    }
    return http.Response('{}', 200);
  }

  // Random text, which can't be made smaller.
  final random = Random(1);
  Future<void> write(String id, int time, {int bytes = 20}) =>
      db.insertMessage(Message(
        id: id,
        senderPubkey: me,
        receiverPubkey: 'p',
        content: base64Encode(List.generate(bytes, (_) => random.nextInt(256))),
        type: 'text',
        timestamp: time,
        status: 'sent',
      ));

  Future<bool> backUp() =>
      backup.backupNow(dbService: db, privateKey: key, publicKey: me);
  Future<int?> restore() =>
      backup.restoreOnce(dbService: db, privateKey: key, publicKey: me);
  Future<Set<String>> ids() async => {
        for (final m in await db.getRecentMessagesForBackup(limit: 5000)) m.id
      };

  Future<void> newPhone() async {
    SharedPreferences.setMockInitialValues({});
    await db.deleteEverything();
  }

  setUpAll(() async {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    tmp = await Directory.systemTemp.createTemp('reach_backup_test');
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
    MessageBackupService.maxLength = 2900000;
    await newPhone();
  });

  test('a history far over 64 KB comes back on a new phone', () async {
    for (var i = 0; i < 500; i++) {
      await write('m$i', i, bytes: 400);
    }
    expect(await backup.lastBackup(), isNull);
    expect(await backUp(), isTrue);
    expect(await backup.lastBackup(), isNotNull);
    expect(stored.length, greaterThan(65535));

    await newPhone();
    expect(await restore(), 500);
    expect((await ids()).length, 500);
    expect(await restore(), 0); // once is enough
  });

  test('a new phone never replaces a backup it could not fetch', () async {
    await write('old', 1);
    await backUp();
    final full = stored;

    await newPhone();
    await write('new', 2);
    online = false;
    expect(await backUp(), isFalse);
    expect((stored, uploads), (full, 1));

    online = true;
    expect(await backUp(), isTrue);
    await newPhone();
    await restore();
    expect(await ids(), {'old', 'new'});
  });

  test('when it is too big, the oldest messages are left out', () async {
    for (var i = 0; i < 40; i++) {
      await write('m$i', i, bytes: 400);
    }
    MessageBackupService.maxLength = 10000;
    expect(await backUp(), isTrue);
    expect(stored.length, lessThanOrEqualTo(10000));
    await newPhone();
    await restore();
    final kept = await ids();
    expect(kept, contains('m39'));
    expect(kept, isNot(contains('m0')));
  });

  test('backups made by older versions can still be read', () async {
    await write('old', 1);
    final rows = await db.getRecentMessagesForBackup();
    stored = await Nip44()
        .encrypt(key, me, jsonEncode([for (final m in rows) m.toMap()]));
    await newPhone();
    expect(await restore(), 1);
    expect(await ids(), {'old'});
  });

  test('only the owner can read it, and changes are noticed', () async {
    final cipher = BackupCipher();
    final data = await cipher.encrypt(key, me, 'héllo');
    expect(await cipher.decrypt(key, me, data), 'héllo');
    final other = KeyApi().generatePrivateKey();
    await expectLater(cipher.decrypt(other, KeyApi().getPublicKey(other), data),
        throwsA(anything));
    final at = data.length - 10;
    final changed = data.replaceRange(at, at + 1, data[at] == 'A' ? 'B' : 'A');
    await expectLater(cipher.decrypt(key, me, changed), throwsA(anything));
  });
}
