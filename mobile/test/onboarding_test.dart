import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:bitchat_messenger/core/key_manager.dart';
import 'package:bitchat_messenger/core/theme.dart';
import 'package:bitchat_messenger/features/auth/screens/onboarding_screen.dart';

class _BrokenStorage extends KeyManager {
  bool broken = true;
  @override
  Future<void> generateKeyPair() async {
    if (broken) throw PlatformException(code: 'storage');
    await super.generateKeyPair();
  }
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
  });

  Future<KeyManager> show(WidgetTester tester,
      {KeyManager? keys, bool dark = false}) async {
    final manager = keys ?? KeyManager();
    await tester.pumpWidget(MaterialApp(
        theme: dark ? ThemeData.dark() : null,
        home: OnboardingScreen(keyManager: manager, onComplete: (_) async {})));
    return manager;
  }

  testWidgets('a name makes an account; a missing one is asked for',
      (tester) async {
    final keys = await show(tester);
    await tester.tap(find.text('Create my account'));
    await tester.pump();
    expect(find.textContaining('enter a name'), findsOneWidget);
    expect(keys.hasKeys, isFalse);

    await tester.enterText(find.byType(TextField), ' Aarav ');
    await tester.pump();
    expect(find.textContaining('enter a name'), findsNothing);
    await tester.tap(find.text('Create my account'));
    await tester.pumpAndSettle();
    expect(keys.hasKeys, isTrue);
    expect(keys.username, 'Aarav');
    expect(find.text('Back up your account'), findsOneWidget);
  });

  testWidgets('says so when the phone can\'t save the account',
      (tester) async {
    final keys = _BrokenStorage();
    await show(tester, keys: keys);
    await tester.enterText(find.byType(TextField), 'Aarav');
    await tester.tap(find.text('Create my account'));
    await tester.pumpAndSettle();
    expect(find.textContaining('couldn\'t save your account'), findsOneWidget);
    keys.broken = false;
    await tester.tap(find.text('Create my account'));
    await tester.pumpAndSettle();
    expect(find.text('Back up your account'), findsOneWidget);
  });

  testWidgets('restore opens, and the back button returns', (tester) async {
    await show(tester, dark: true);
    await tester.tap(find.text('I have a backup'));
    await tester.pumpAndSettle();
    expect(find.text('Restore backup'), findsOneWidget);
    // In dark mode this was light text on a light page.
    expect(
        Theme.of(tester.element(find.byType(AppBar))).scaffoldBackgroundColor,
        isNot(AppColors.bg));
    await tester.tap(find.text('Restore'));
    await tester.pump();
    expect(find.text('Your ID has 8 digits.'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('Create my account'), findsOneWidget);
  });

  testWidgets('fits a small phone with large text and the keyboard open',
      (tester) async {
    tester.view
      ..physicalSize = const Size(320, 568)
      ..viewInsets = const FakeViewPadding(bottom: 260)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    tester.platformDispatcher.textScaleFactorTestValue = 1.5;
    addTearDown(tester.platformDispatcher.clearAllTestValues);
    await show(tester);
    await tester.ensureVisible(find.text('I have a backup'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });
}
