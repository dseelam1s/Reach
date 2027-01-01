import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:nostr_tools/nostr_tools.dart' show KeyApi;
import 'package:shared_preferences/shared_preferences.dart';

import 'package:bitchat_messenger/core/key_manager.dart';
import 'package:bitchat_messenger/core/server_service.dart';
import 'package:bitchat_messenger/features/auth/screens/onboarding_screen.dart';
import 'package:bitchat_messenger/features/contacts/models/contact.dart';
import 'package:bitchat_messenger/features/profile/screens/backup_form.dart';
import 'package:bitchat_messenger/features/profile/services/backup_password.dart';
import 'package:bitchat_messenger/features/profile/services/backup_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final key = KeyApi().generatePrivateKey();
  final publicKey = KeyApi().getPublicKey(key);
  final id = Contact.shortIdFor(publicKey);
  const password = 'correct horse battery';
  Map<String, dynamic>? stored;
  int? forcedStatus;
  final bodies = <String>[];
  final calls = <String>[];

  Future<bool> create() => BackupService().createBackup(
      privateKey: key, publicKey: publicKey, displayName: 'Me', password: password);

  Future<http.Response> server(http.Request req) async {
    bodies.add(req.body);
    final name = req.url.pathSegments.lastWhere((s) => s.isNotEmpty);
    calls.add(name);
    if (req.url.path.endsWith('health/')) {
      return http.Response('{}', forcedStatus == 0 ? 500 : 200);
    }
    if (name == 'challenge') return http.Response('{"challenge":"c"}', 200);
    if (name == 'auth') {
      return http.Response('{"access":"a","refresh":"r"}', 200);
    }
    if (name == 'register') return http.Response('{}', 200);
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

  setUp(() async {
    stored = null;
    forcedStatus = null;
    bodies.clear();
    calls.clear();
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({'backup_active': true});
    await ServerService().signOut();
  });

  test('comes back with the right ID and password only', () async {
    final backup = BackupService();
    expect(await backup.needsNewBackup(), isTrue); // only an old one so far
    expect(await create(), isTrue);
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
    await create();
    final bytes = base64Decode(stored!['encrypted_backup'] as String);
    bytes[bytes.length - 1] ^= 1;
    stored!['encrypted_backup'] = base64Encode(bytes);
    final r = await BackupService().restoreFromServer(id, password);
    expect(r.error, contains('damaged'));
  });

  test('signs in and registers first when the app has not connected yet',
      () async {
    expect(await create(), isTrue);
    expect(calls, ['health', 'challenge', 'auth', 'register', 'backup']);
  });

  test('the reminder can be put off, and stops for good after a backup',
      () async {
    final backup = BackupService();
    expect(await backup.shouldRemind(), isTrue);
    await backup.snoozeReminder(const Duration(days: 1));
    expect(await backup.shouldRemind(), isFalse);
    await backup.snoozeReminder(Duration.zero);
    expect(await backup.shouldRemind(), isTrue);
    await create();
    expect(await backup.shouldRemind(), isFalse);
  });

  group('screens', () {
    /// Lets real async work (key derivation, fake server) finish.
    Future<void> tap(WidgetTester tester, String label) async {
      await tester.ensureVisible(find.text(label));
      await tester.runAsync(() async {
        await tester.tap(find.text(label));
        await Future<void>.delayed(const Duration(milliseconds: 800));
      });
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
    }

    Future<void> fill(WidgetTester tester, String a, String b) async {
      await tester.enterText(find.byType(TextField).first, a);
      await tester.enterText(find.byType(TextField).last, b);
    }

    /// Walks a new user to the backup step; returns the completion counter.
    Future<List<int>> toBackupStep(WidgetTester tester) async {
      final done = <int>[];
      await tester.pumpWidget(MaterialApp(
        home: OnboardingScreen(
          keyManager: KeyManager(),
          onComplete: (_) async => done.add(1),
        ),
      ));
      await tap(tester, 'Skip');
      await tap(tester, 'Create New Identity');
      await tester.enterText(find.byType(TextField), 'Me');
      await tester.pump();
      await tap(tester, 'Continue');
      expect(find.text('Back up your account'), findsOneWidget);
      expect(done, isEmpty);
      return done;
    }

    testWidgets('onboarding: a failed backup says so, then works',
        (tester) async {
      final done = await toBackupStep(tester);
      await fill(tester, 'password123', 'password123');
      await tap(tester, 'Back up');
      expect(find.textContaining('Too easy'), findsOneWidget);
      await fill(tester, password, 'something else');
      await tap(tester, 'Back up');
      expect(find.textContaining('don\'t match'), findsOneWidget);
      expect(calls, isEmpty);

      forcedStatus = 0; // server unreachable
      await fill(tester, password, password);
      await tap(tester, 'Back up');
      expect(find.textContaining('Not backed up'), findsOneWidget);
      expect(done, isEmpty);

      forcedStatus = null;
      await tap(tester, 'Back up');
      expect(done, [1]);
      expect(stored, isNotNull);
    });

    testWidgets('onboarding: can be skipped', (tester) async {
      final done = await toBackupStep(tester);
      await tap(tester, 'Skip for now');
      expect(done, [1]);
      expect(stored, isNull);
      await tester.runAsync(() async {
        expect(await BackupService().isBackupActive(), isFalse);
        expect(await BackupService().shouldRemind(), isFalse); // not today
      });
    });

    testWidgets('chat list reminder leads to a backup, then disappears',
        (tester) async {
      SharedPreferences.setMockInitialValues({});
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: BackupReminder(
            account: () =>
                (privateKey: key, publicKey: publicKey, name: 'Me'),
          ),
        ),
      ));
      await tester.pump();
      await tester.pump();
      expect(find.textContaining('only on this phone'), findsOneWidget);
      await tap(tester, 'Back up now');
      await fill(tester, password, password);
      await tap(tester, 'Back up');
      await tester.pump();
      expect(stored, isNotNull);
      expect(find.textContaining('only on this phone'), findsNothing);
    });
  });

  test('weak passwords are rejected', () {
    String? problem(String p) => backupPasswordProblem(p, shortId: id);
    for (final weak in [
      '', 'short', 'ninechars', '1234567890', '2027 01 01 99', //
      'password123', 'Password@2027', 'iloveyou123', 'aaaaaaaaaaaa',
      'qwertyuiop12', 'my id is $id',
    ]) {
      expect(problem(weak), isNotNull, reason: weak);
    }
    for (final good in [password, 'mango-river-tiger', 'x9Kf!quB2mZe', 'मेरा पहला घर नीला']) {
      expect(problem(good), isNull, reason: good);
    }
  });
}
