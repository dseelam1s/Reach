import 'package:bitchat_messenger/core/labels.dart';
import 'package:bitchat_messenger/features/chat/models/message.dart';
import 'package:bitchat_messenger/features/profile/screens/profile_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('an initial is a whole character', () {
    expect(nameInitial('ravi'), 'R');
    expect(nameInitial('#12345678'), '1');
    expect(nameInitial('😀 Ravi'), '😀');
    expect(nameInitial('  '), '?');
    expect(nameInitial('#'), '?');
  });

  test('shortening never splits an emoji', () {
    expect(shorten('hello', 5), 'hello');
    expect(shorten('hello!', 5), 'hello…');
    expect(shorten('a😀b', 2), 'a😀…');
  });

  test('days are calendar days, and old ones show the date', () {
    final now = DateTime(2027, 1, 15, 0, 30);
    String day(DateTime t) => dayLabel(t, now: now);
    expect(day(DateTime(2027, 1, 15)), 'Today');
    expect(day(DateTime(2027, 1, 14, 23, 50)), 'Yesterday');
    expect(day(DateTime(2027, 1, 9)), 'Saturday');
    expect(dayLabel(DateTime(2027, 1, 9), now: now, short: true), 'Sat');
    expect(day(DateTime(2027, 1, 8)), '8/1/27');
    expect(day(DateTime(2026, 11, 2)), '2/11/26');
  });

  testWidgets('times follow the phone\'s 12 or 24 hour setting',
      (tester) async {
    Future<String> at(DateTime t, {required bool use24}) async {
      late String label;
      await tester.pumpWidget(MediaQuery(
        data: MediaQueryData(alwaysUse24HourFormat: use24),
        child: Builder(builder: (context) {
          label = clockLabel(context, t);
          return const SizedBox();
        }),
      ));
      return label;
    }

    expect(await at(DateTime(2027, 1, 1, 18, 4), use24: false), '6:04 PM');
    expect(await at(DateTime(2027, 1, 1, 0, 5), use24: false), '12:05 AM');
    expect(await at(DateTime(2027, 1, 1, 12), use24: false), '12:00 PM');
    expect(await at(DateTime(2027, 1, 1, 9, 4), use24: true), '09:04');
  });

  test('a quoted photo or voice message never shows its link', () {
    Message of(String type) => Message(
          id: '1',
          senderPubkey: 'a',
          receiverPubkey: 'b',
          content: 'https://example.com/file#key',
          timestamp: 1,
          type: type,
        );
    expect(of('image').preview, '📷 Photo');
    expect(of('voice_note').preview, '🎤 Voice message');
    expect(of('text').preview, 'https://example.com/file#key');
  });

  testWidgets('a name can\'t be saved empty', (tester) async {
    String? saved;
    await tester.pumpWidget(MaterialApp(
      home: Builder(
        builder: (context) => TextButton(
          onPressed: () async => saved = await showDialog<String>(
              context: context, builder: (_) => const EditNameDialog(name: 'Ravi')),
          child: const Text('open'),
        ),
      ),
    ));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), '  ');
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(saved, isNull);
    expect(find.textContaining('enter a name'), findsOneWidget);

    await tester.enterText(find.byType(TextField), ' Ravi K ');
    await tester.pump();
    expect(find.textContaining('enter a name'), findsNothing);
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(saved, 'Ravi K');
  });
}
