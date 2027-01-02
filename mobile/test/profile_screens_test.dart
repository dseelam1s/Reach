import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:bitchat_messenger/core/device_permissions.dart';
import 'package:bitchat_messenger/core/widgets/look.dart';
import 'package:bitchat_messenger/features/contacts/models/contact.dart';
import 'package:bitchat_messenger/features/profile/screens/profile_screen.dart';
import 'package:bitchat_messenger/features/profile/screens/settings_screen.dart';
import 'package:bitchat_messenger/features/safety/safety_ui.dart';

import 'screen_fakes.dart';

class _Phone extends FakePhone {
  bool blocked = false;
  int asked = 0;
  @override
  Future<bool> notificationsBlocked() async => blocked;
  @override
  Future<void> allowNotifications() async {
    asked++;
    blocked = false;
  }
}

void main() {
  late FakeMessages phone;
  late _Phone device;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    DevicePermissions.instance = device = _Phone();
    phone = FakeMessages();
    phone.db.contacts = [
      for (final n in ['Vikram', 'Meera']) Contact(pubkey: keyOf(n), name: n)
    ];
  });

  Future<void> show(WidgetTester tester, Widget screen) async {
    await http.runWithClient(
        () => tester.pumpWidget(MaterialApp(home: screen)),
        () => MockClient((_) async => http.Response('{}', 404)));
    await tester.pumpAndSettle();
  }

  Finder row(String title) =>
      find.ancestor(of: find.text(title), matching: find.byType(SettingRow));
  Finder inRow(String title, String text) =>
      find.descendant(of: row(title), matching: find.text(text));

  testWidgets('the profile says how things are set', (tester) async {
    tester.view
      ..physicalSize = const Size(400, 1200)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    phone.peers
      ..blockedKeys.add(keyOf('Vikram'))
      ..mutedKeys.addAll(['g_1', keyOf('Meera')]);
    await show(tester, ProfileScreen(messageService: phone));

    // The clock and battery are dark on this light page.
    expect(SystemChrome.latestStyle?.statusBarIconBrightness, Brightness.dark);
    expect(find.text('Aarav'), findsOneWidget);
    expect(find.text('#${Contact.shortIdFor(me)}'), findsOneWidget);
    expect(inRow('Muted chats', '2 chats muted'), findsOneWidget);
    expect(inRow('Blocked people', '1 person'), findsOneWidget);
    expect(inRow('Key backup', 'Not done'), findsOneWidget);
    expect(inRow('Notifications', 'On for messages and calls'), findsOneWidget);
    expect(find.text('Delete account'), findsOneWidget);

    // Anywhere on the row switches it.
    await tester.tap(find.text('Visible on Radar'));
    await tester.pumpAndSettle();
    expect(phone.visibility.visible, isFalse);

    // Blocking elsewhere shows up here.
    await phone.peers.setBlocked(keyOf('Meera'), true);
    await tester.pump();
    expect(inRow('Blocked people', '2 people'), findsOneWidget);
  });

  testWidgets('notifications that are off can be turned on here',
      (tester) async {
    device.blocked = true;
    await show(tester, ProfileScreen(messageService: phone));
    expect(inRow('Notifications', 'Turn on'), findsOneWidget);
    await tester.tap(find.text('Notifications'));
    await tester.pumpAndSettle();
    expect(device.asked, 1);
    expect(inRow('Notifications', 'Turn on'), findsNothing);
  });

  testWidgets('a finished key backup is marked', (tester) async {
    SharedPreferences.setMockInitialValues({'backup_active_v2': true});
    await show(tester, ProfileScreen(messageService: phone));
    expect(inRow('Key backup', '✓ Done'), findsOneWidget);
  });

  testWidgets('unblocking asks first', (tester) async {
    phone.peers.blockedKeys.addAll([keyOf('Vikram'), keyOf('Stranger')]);
    await show(tester, BlockedPeopleScreen(messageService: phone));
    expect(find.text('Vikram'), findsOneWidget);
    expect(find.text('Unknown person'), findsOneWidget);
    expect(find.textContaining('see you on Radar'), findsNothing); // untrue

    await tester.tap(find.text('Unblock').first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(phone.peers.isBlocked(keyOf('Vikram')), isTrue);

    await tester.tap(find.text('Unblock').first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Unblock').last);
    await tester.pumpAndSettle();
    expect(phone.peers.isBlocked(keyOf('Vikram')), isFalse);
    expect(find.text('Vikram'), findsNothing);
  });

  testWidgets('someone can be blocked from the list', (tester) async {
    phone.peers.blockedKeys.add(keyOf('Vikram'));
    await show(tester, BlockedPeopleScreen(messageService: phone));
    await tester.tap(find.text('+ Block someone'));
    await tester.pumpAndSettle();
    expect(find.text('Vikram'), findsOneWidget); // not offered again
    await tester.tap(find.text('Meera'));
    await tester.pumpAndSettle();
    expect(find.text('Block Meera?'), findsOneWidget);
    await tester.tap(find.text('Block'));
    await tester.pumpAndSettle();
    expect(phone.peers.isBlocked(keyOf('Meera')), isTrue);
  });

  testWidgets('muted people and groups can be unmuted', (tester) async {
    phone.peers.mutedKeys.addAll(['g_1', 'g_2', keyOf('Meera')]);
    phone.db.groups = [
      {'groupId': 'g_1', 'name': 'Weekend Crew'}
    ];
    await show(tester, MutedChatsScreen(messageService: phone));
    expect(find.text('Weekend Crew'), findsOneWidget);
    expect(find.text('A group you left'), findsOneWidget);
    expect(find.text('Muted always'), findsNWidgets(3));
    await tester.tap(find.text('Unmute').last);
    await tester.pumpAndSettle();
    expect(phone.peers.muted, ['g_1', 'g_2']);
    expect(find.text('Meera'), findsNothing);
  });

  for (final screen in ['profile', 'settings', 'blocked']) {
    testWidgets('$screen fits a small phone with large text', (tester) async {
      tester.view
        ..physicalSize = const Size(320, 568)
        ..devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      tester.platformDispatcher.textScaleFactorTestValue = 1.6;
      addTearDown(tester.platformDispatcher.clearAllTestValues);
      phone.peers.blockedKeys.add(keyOf('Vikram'));
      await show(
          tester,
          switch (screen) {
            'profile' => ProfileScreen(messageService: phone),
            'settings' => SettingsScreen(messageService: phone),
            _ => BlockedPeopleScreen(messageService: phone),
          });
      await tester.drag(find.byType(Scrollable).first, const Offset(0, -3000));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });
  }
}
