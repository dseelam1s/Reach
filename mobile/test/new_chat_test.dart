import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:bitchat_messenger/features/contacts/models/contact.dart';
import 'package:bitchat_messenger/features/contacts/screens/contacts_screen.dart';
import 'package:bitchat_messenger/features/contacts/screens/people_search_sheet.dart';

import 'screen_fakes.dart';

void main() {
  testWidgets('New chat also finds people who are not a contact yet',
      (tester) async {
    final phone = FakeMessages()..hasInternet = false;
    phone.db.contacts.add(Contact(pubkey: keyOf('Meera'), name: 'Meera'));
    await tester.pumpWidget(MaterialApp(
      home: ContactsScreen(
          dbService: phone.db, messageService: phone, showContacts: true),
    ));
    await tester.pumpAndSettle();
    expect(find.text('Meera'), findsOneWidget);
    expect(find.textContaining('on Reach'), findsNothing);

    await tester.enterText(find.byType(TextField), 'meer');
    await tester.pumpAndSettle();
    expect(find.text('Meera'), findsOneWidget);
    expect(find.text('Find “meer” on Reach'), findsOneWidget);

    await tester.enterText(find.byType(TextField), '78138301');
    await tester.pumpAndSettle();
    expect(find.text('Meera'), findsNothing);
    await tester.tap(find.text('Find “78138301” on Reach'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    final sheet =
        tester.widget<PeopleSearchSheet>(find.byType(PeopleSearchSheet));
    expect(sheet.query, '78138301');
    expect(sheet.isContact(keyOf('Meera')), isTrue);
    expect(sheet.isContact(keyOf('Emma')), isFalse);
  });
}
