import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:bitchat_messenger/core/key_manager.dart';
import 'package:bitchat_messenger/features/auth/screens/key_unreadable_screen.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Map<String, String> stored;
  late bool broken;
  late List<Map> options; // what Android was told, per call

  setUp(() {
    stored = {};
    broken = false;
    options = [];
    SharedPreferences.setMockInitialValues({});
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
            const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'),
            (call) async {
      final args = call.arguments as Map;
      options.add(args['options'] as Map);
      if (call.method == 'deleteAll') {
        broken = false;
        stored.clear();
        return null;
      }
      if (broken) throw PlatformException(code: 'KeyStoreException');
      if (call.method == 'write') {
        stored[args['key'] as String] = args['value'] as String;
      }
      return call.method == 'read' ? stored[args['key']] : null;
    });
  });

  test('a key that can\'t be read is an error, not a missing account',
      () async {
    final first = KeyManager();
    expect(await first.loadExistingKeys(), isFalse);
    await first.generateKeyPair();

    broken = true;
    await expectLater(
        KeyManager().loadExistingKeys(), throwsA(isA<PlatformException>()));
    broken = false; // a moment later it works again
    final again = KeyManager();
    expect(await again.loadExistingKeys(), isTrue);
    expect(again.publicKey, first.publicKey);
  });

  test('a restored key is kept even if the storage is broken', () async {
    stored['privateKey'] = 'unreadable';
    broken = true;
    await KeyManager().loadKeys('ab' * 32, 'pub');
    expect(stored, {'privateKey': 'ab' * 32});
  });

  test('Android is never told to delete everything on an error', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    await KeyManager().loadExistingKeys();
    debugDefaultTargetPlatformOverride = null;
    expect(options.single['resetOnError'], 'false');
    // And nothing goes around the shared storage.
    for (final f in Directory('lib').listSync(recursive: true)) {
      if (f is File && !f.path.endsWith('secure_store.dart')) {
        expect(f.readAsStringSync(), isNot(contains('FlutterSecureStorage(')),
            reason: f.path);
      }
    }
  });

  testWidgets('the error screen retries, and asks before giving up',
      (tester) async {
    final log = <String>[];
    await tester.pumpWidget(MaterialApp(
      home: KeyUnreadableScreen(
          onRetry: () => log.add('retry'), onGiveUp: () => log.add('give up')),
    ));
    await tester.tap(find.text('Try again'));
    await tester.tap(find.text('Use a backup or a new account'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(log, ['retry']);
    await tester.tap(find.text('Use a backup or a new account'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Continue'));
    await tester.pumpAndSettle();
    expect(log, ['retry', 'give up']);
  });
}
