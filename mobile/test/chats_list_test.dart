import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:bitchat_messenger/core/device_permissions.dart';
import 'package:bitchat_messenger/core/read_receipts.dart';
import 'package:bitchat_messenger/core/theme.dart';
import 'package:bitchat_messenger/core/widgets/look.dart';
import 'package:bitchat_messenger/features/chat/screens/chats_screen.dart';
import 'package:bitchat_messenger/features/contacts/models/contact.dart';

import 'screen_fakes.dart';

void main() {
  late FakeMessages phone;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    DevicePermissions.instance = FakePhone();
    ReadReceipts.enabled.value = true;
    phone = FakeMessages();
    phone.db.contacts = [
      for (final n in ['Meera', 'Sana', 'Rohan', 'Kabir', 'Ananya'])
        Contact(pubkey: keyOf(n), name: n),
    ];
    phone.last = {
      keyOf('Meera'): say('See you at 6 then', 'Meera', mine: true),
      keyOf('Sana'): say('x', 'Sana',
          type: 'voice_note', secs: '42', ago: const Duration(hours: 24)),
      keyOf('Rohan'): say('Got it, thanks!', 'Rohan',
          mine: true, status: 'delivered', ago: const Duration(hours: 25)),
      keyOf('Kabir'): say('Call me', 'Kabir',
          mine: true, status: 'pending', ago: const Duration(days: 3)),
    };
    phone.unread = {keyOf('Meera'): 2};
    phone.nearbyUsers = {keyOf('Rohan')};
    phone.db.groups = [
      {'groupId': 'g1', 'name': 'Weekend Crew', 'createdAt': 1},
    ];
    phone.db.groupLast = {
      'g1': say('booking the cab now', 'Priya',
          group: 'g1', ago: const Duration(minutes: 26)),
    };
    phone.db.groupUnread = {'g1': 5};
  });

  Future<void> show(WidgetTester tester) async {
    await http.runWithClient(
        () => tester.pumpWidget(MaterialApp(
            home: ChatsScreen(
                dbService: phone.db,
                messageService: phone,
                groupService: FakeGroups()))),
        () => MockClient((_) async => http.Response('[]', 401)));
    await tester.pump(const Duration(seconds: 3));
  }

  Icon ticks(WidgetTester tester, String status) => tester.widget<Icon>(
      find.descendant(
          of: find.byWidgetPredicate(
              (w) => w is MessageTicks && w.status == status),
          matching: find.byType(Icon)));

  testWidgets('people and groups are one list, latest first', (tester) async {
    await show(tester);
    double y(String name) => tester.getTopLeft(find.text(name)).dy;
    expect(y('Meera'), lessThan(y('Weekend Crew')));
    expect(y('Weekend Crew'), lessThan(y('Sana')));
    expect(y('Kabir'), lessThan(y('Ananya'))); // no chat yet: last
    expect(find.text('Priya: booking the cab now'), findsOneWidget);
    expect(find.text('🎤 Voice note · 0:42'), findsOneWidget);
    expect(find.text('5'), findsOneWidget);
    expect(find.text('Bluetooth'), findsOneWidget); // Rohan
    expect(tester.takeException(), isNull);
  });

  testWidgets('ticks are blue only for read, and only with receipts on',
      (tester) async {
    await show(tester);
    expect(ticks(tester, 'read').color, AppColors.primary);
    expect(ticks(tester, 'delivered').color, isNot(AppColors.primary));
    ReadReceipts.enabled.value = false;
    await tester.pump();
    expect(ticks(tester, 'read').color, ticks(tester, 'delivered').color);
  });

  testWidgets('a message that can\'t go out says it is waiting',
      (tester) async {
    await show(tester);
    expect(find.text('Call me'), findsOneWidget); // on its way
    phone.hasInternet = false;
    await tester.pumpWidget(const SizedBox());
    await show(tester);
    expect(find.text('Waiting to send…'), findsOneWidget);
  });

  testWidgets('search finds chats, or offers to look on Reach',
      (tester) async {
    await show(tester);
    await tester.enterText(find.byType(TextField), 'week');
    await tester.pump();
    expect(find.text('Weekend Crew'), findsOneWidget);
    expect(find.text('Meera'), findsNothing);
    await tester.tap(find.text('Find “week” on Reach'));
    await tester.pumpAndSettle();
    expect(find.text('Couldn\'t search. Check your connection.'),
        findsOneWidget);
  });

  testWidgets('the menu still leads to groups, calls and my status',
      (tester) async {
    await show(tester);
    await tester.tap(find.byIcon(Icons.more_vert));
    await tester.pumpAndSettle();
    expect(find.text('New group'), findsOneWidget);
    expect(find.text('Calls'), findsOneWidget);
    await tester.tap(find.text('My status'));
    await tester.pumpAndSettle();
    expect(find.text('Today\'s status'), findsOneWidget);
  });
}
