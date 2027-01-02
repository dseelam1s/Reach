import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:bitchat_messenger/core/device_permissions.dart';
import 'package:bitchat_messenger/features/contacts/models/contact.dart';
import 'package:bitchat_messenger/features/radar/radar_screen.dart';

import 'screen_fakes.dart';

void main() {
  late FakeMessages phone;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    DevicePermissions.instance = FakePhone();
    phone = FakeMessages();
  });

  Future<void> show(WidgetTester tester) async {
    await http.runWithClient(
        () => tester.pumpWidget(
            MaterialApp(home: RadarScreen(messageService: phone))),
        () => MockClient((_) async => http.Response('{}', 401)));
    await tester.pump(const Duration(seconds: 1));
  }

  testWidgets('says who is in range and who was, without distances',
      (tester) async {
    phone
      ..nearbyUsers = {keyOf('Sana'), keyOf('Rohan'), keyOf('Troll')}
      ..nearbyDeviceNames = {keyOf('Sana'): 'Sana #12'}
      ..last = {keyOf('Rohan'): say('hi', 'Rohan')}
      ..peers.blockedKeys.add(keyOf('Troll'));
    phone.db
      ..contacts = [Contact(pubkey: keyOf('Rohan'), name: 'Rohan')]
      ..bleHistory = [
        {
          'pubkey': keyOf('Kabir'),
          'displayName': 'Kabir',
          'lastSeen': DateTime.now()
              .subtract(const Duration(hours: 3))
              .millisecondsSinceEpoch,
        },
      ];
    await show(tester);
    expect(find.text('Sana'), findsNWidgets(2)); // on the radar and below
    expect(find.text('In range · Bluetooth'), findsOneWidget);
    expect(find.text('In range · already chatting'), findsOneWidget);
    expect(find.text('Seen 3h ago'), findsOneWidget);
    expect(find.text('Open'), findsOneWidget);
    expect(find.text('Say hi'), findsNWidgets(2));
    expect(find.textContaining('Troll'), findsNothing);
    expect(find.textContaining(RegExp(r'\d ?m\b')), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('the pill shows whether I am visible, and changes it',
      (tester) async {
    await show(tester);
    expect(find.textContaining('No one here yet'), findsOneWidget);
    await tester.tap(find.text('● Visible'));
    await tester.pump(const Duration(seconds: 3));
    await tester.pump();
    expect(phone.visibility.visible, isFalse);
    expect(find.text('Hidden'), findsOneWidget);
    expect(find.textContaining('hidden from the radar'), findsOneWidget);
  });

  testWidgets('fits a small phone with large text', (tester) async {
    tester.view
      ..physicalSize = const Size(320, 568)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    tester.platformDispatcher.textScaleFactorTestValue = 1.5;
    addTearDown(tester.platformDispatcher.clearAllTestValues);
    phone.nearbyUsers = {
      for (final n in ['A rather long name', 'B', 'C', 'D', 'E']) keyOf(n)
    };
    await show(tester);
    expect(tester.takeException(), isNull);
  });
}
