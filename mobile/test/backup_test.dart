import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:bitchat_messenger/core/server_service.dart';
import 'package:bitchat_messenger/features/profile/services/backup_password.dart';
import 'package:bitchat_messenger/features/profile/services/backup_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const id = '12345678';
  const password = 'correct horse battery';
  final key = 'ab' * 32;
  Map<String, dynamic>? stored;
  int? forcedStatus;
  final bodies = <String>[];

  Future<http.Response> server(http.Request req) async {
    bodies.add(req.body);
    if (req.url.path.endsWith('health/')) {
      return http.Response('{}', forcedStatus == 0 ? 500 : 200);
    }
    if (req.url.path.endsWith('/backup/')) {
      stored = jsonDecode(req.body) as Map<String, dynamic>;
      return http.Response('{}', 200);
    }
    if (forcedStatus != null) return http.Response('{}', forcedStatus!);
    final proof = (jsonDecode(req.body) as Map)['proof'];
    return proof == stored?['proof']
        ? http.Response(
            jsonEncode({'encrypted_backup': stored!['encrypted_backup']}), 200)
        : http.Response('{}', 403);
  }

  setUpAll(() {
    BackupService.iterations = 1000; // 600 000 would take seconds per call
    http.runWithClient(ServerService.new, () => MockClient(server));
  });

  setUp(() {
    stored = null;
    forcedStatus = null;
    bodies.clear();
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({'backup_active': true});
  });

  test('comes back with the right ID and password only', () async {
    final backup = BackupService();
    expect(await backup.needsNewBackup(), isTrue); // only an old one so far
    expect(await backup.backupToServer(key, id, password), isTrue);
    expect(await backup.needsNewBackup(), isFalse);
    expect(await backup.isBackupActive(), isTrue);

    expect((await backup.restoreFromServer(id, password)).privateKey, key);
    for (final (i, p) in [(id, 'correct horse batterY'), ('87654321', password)]) {
      final r = await backup.restoreFromServer(i, p);
      expect(r.privateKey, isNull);
      expect(r.error, contains('Wrong ID or password'));
    }
    // Neither the key nor the password ever leaves the phone.
    expect(bodies.where((b) => b.contains(key) || b.contains('correct')), isEmpty);
  });

  test('says what went wrong', () async {
    for (final (status, text) in [
      (0, 'reach the server'),
      (409, 'old version'),
      (429, 'Too many'),
      (500, 'reach the server'),
    ]) {
      forcedStatus = status;
      final r = await BackupService().restoreFromServer(id, password);
      expect(r.error, contains(text), reason: '$status');
    }
  });

  test('a tampered backup is refused', () async {
    await BackupService().backupToServer(key, id, password);
    final bytes = base64Decode(stored!['encrypted_backup'] as String);
    bytes[bytes.length - 1] ^= 1;
    stored!['encrypted_backup'] = base64Encode(bytes);
    final r = await BackupService().restoreFromServer(id, password);
    expect(r.error, contains('damaged'));
  });

  test('weak passwords are rejected', () {
    String? problem(String p) => backupPasswordProblem(p, shortId: id);
    for (final weak in [
      '', 'short', 'ninechars', '1234567890', '2027 01 01 99', //
      'password123', 'Password@2027', 'iloveyou123', 'aaaaaaaaaaaa',
      'qwertyuiop12', 'my id is 12345678',
    ]) {
      expect(problem(weak), isNotNull, reason: weak);
    }
    for (final good in [password, 'mango-river-tiger', 'x9Kf!quB2mZe', 'मेरा पहला घर नीला']) {
      expect(problem(good), isNull, reason: good);
    }
  });
}
