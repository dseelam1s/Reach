import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:bitchat_messenger/core/read_receipts.dart';
import 'package:bitchat_messenger/core/theme.dart';
import 'package:bitchat_messenger/core/widgets/chat_look.dart';
import 'package:bitchat_messenger/core/widgets/look.dart';
import 'package:bitchat_messenger/features/chat/models/message.dart';
import 'package:bitchat_messenger/features/chat/screens/chat_screen.dart';
import 'package:bitchat_messenger/features/groups/screens/group_chat_screen.dart';

import 'screen_fakes.dart';

void main() {
  late FakeMessages phone;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    ReadReceipts.enabled.value = true;
    phone = FakeMessages();
  });

  Future<void> show(WidgetTester tester, Widget screen) async {
    await http.runWithClient(
        () => tester.pumpWidget(MaterialApp(home: screen)),
        () => MockClient((_) async => http.Response('{}', 404)));
    await tester.pump(const Duration(seconds: 1));
  }

  Future<void> showChat(WidgetTester tester, List<Message> messages) {
    phone.chat = messages;
    return show(
        tester,
        ChatScreen(
            contactPubkey: keyOf('Rohan'),
            contactName: 'Rohan',
            messageService: phone));
  }

  testWidgets('says which messages went by Bluetooth', (tester) async {
    await showChat(tester, [
      say('at gate 3', 'Rohan',
          mine: true, status: 'delivered', transport: 'bitchat'),
      say('two minutes', 'Rohan', transport: 'bitchat'),
      say('by internet', 'Rohan', mine: true, status: 'delivered'),
    ]);
    expect(find.text('via Bluetooth'), findsOneWidget); // mine, after ticks
    expect(find.textContaining('· via Bluetooth'), findsOneWidget); // theirs
    expect(find.text('End-to-end encrypted'), findsOneWidget);
    expect(find.text('Today'), findsOneWidget);
  });

  testWidgets('a voice note waits for internet even if they are nearby',
      (tester) async {
    phone
      ..hasInternet = false
      ..nearbyUsers = {keyOf('Rohan')};
    await showChat(tester, [
      say('local:x', 'Rohan',
          mine: true, status: 'pending', type: 'voice_note', secs: '3'),
      say('hi', 'Rohan', mine: true, status: 'pending'),
    ]);
    expect(find.text('Waiting for internet'), findsOneWidget);
    expect(find.text('Waiting to send'), findsNothing);
  });

  testWidgets('a photo\'s link and key can\'t be copied', (tester) async {
    await showChat(tester, [
      say('https://x/y#key', 'Rohan', type: 'image'),
      say('hello', 'Rohan'),
    ]);
    await tester.longPress(find.byType(ChatBubble).first);
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('Copy'), findsOneWidget);
    await tester.tapAt(const Offset(10, 10));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    await tester.longPress(find.byType(ChatBubble).last);
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('Reply'), findsOneWidget);
    expect(find.text('Copy'), findsNothing);
  });

  testWidgets('a reply names who it answers; reactions are counted',
      (tester) async {
    final question = say('Train or cab?', 'Rohan');
    final answer = Message(
        id: 'r',
        senderPubkey: me,
        receiverPubkey: keyOf('Rohan'),
        content: 'Cab',
        timestamp: question.timestamp,
        status: 'read',
        replyToId: question.id,
        replySnippet: 'Train or cab?');
    Message heart(String id) => Message(
        id: id,
        senderPubkey: me,
        receiverPubkey: keyOf('Rohan'),
        content: '❤️',
        type: 'reaction',
        timestamp: question.timestamp,
        replyToId: question.id);
    await showChat(tester, [question, answer, heart('a'), heart('b')]);
    expect(
        find.descendant(
            of: find.byType(QuotedMessage), matching: find.text('Rohan')),
        findsOneWidget);
    expect(find.text('❤️ 2'), findsOneWidget);
  });

  testWidgets('the round button records, or sends once there is text',
      (tester) async {
    final sent = <String>[];
    final text = TextEditingController();
    addTearDown(text.dispose);
    await show(
        tester,
        Scaffold(
            body: MessageComposer(
                controller: text,
                onSend: () => sent.add(text.text),
                onVoice: (_, __) {})));
    expect(find.byTooltip('Record a voice note'), findsOneWidget);
    await tester.enterText(find.byType(TextField), 'hi');
    await tester.pump();
    expect(find.byTooltip('Record a voice note'), findsNothing);
    await tester.tap(find.byTooltip('Send'));
    expect(sent, ['hi']);
  });

  testWidgets('a group shows coloured names, days and one tick when sent',
      (tester) async {
    phone.db.groups = [
      {'groupId': 'g', 'name': 'Weekend Crew', 'memberCount': 6},
    ];
    phone.db.groupMessages = [
      say('Train or cab?', 'Meera', group: 'g', ago: const Duration(days: 1)),
      say('Cab', 'Priya', group: 'g'),
      say('Split it?', 'Me', group: 'g', mine: true, status: 'sent'),
    ];
    await show(
        tester,
        GroupChatScreen(
            groupId: 'g',
            dbService: phone.db,
            groupService: FakeGroups(),
            myPubkey: me,
            peerSettings: phone.peers));
    expect(find.text('Yesterday'), findsOneWidget);
    expect(find.text('Today'), findsOneWidget);
    expect(tester.widget<Text>(find.text('Meera')).style!.color,
        personColor(keyOf('Meera')));
    expect(tester.widget<MessageTicks>(find.byType(MessageTicks)).status,
        'sent');
    expect(find.textContaining('Delivered to'), findsNothing); // not counted
    expect(tester.takeException(), isNull);
  });

  test('bubble and pill text is readable', () {
    double contrast(Color a, Color b) {
      final x = a.computeLuminance(), y = b.computeLuminance();
      return x > y ? (x + 0.05) / (y + 0.05) : (y + 0.05) / (x + 0.05);
    }

    for (final name in ['Meera', 'Priya', 'Kabir', 'Sana', 'Rohan', 'Aarav']) {
      expect(contrast(personColor(keyOf(name)), Colors.white),
          greaterThanOrEqualTo(4.5),
          reason: name);
    }
    expect(contrast(AppColors.textSecondary, const Color(0xFFC9E2FF)),
        greaterThanOrEqualTo(4.5));
    expect(contrast(AppColors.fire, AppColors.cardHover),
        greaterThanOrEqualTo(4.2));
  });
}
