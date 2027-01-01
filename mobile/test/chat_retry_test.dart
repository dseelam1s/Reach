import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:bitchat_messenger/core/database_service.dart';
import 'package:bitchat_messenger/features/chat/models/message.dart';
import 'package:bitchat_messenger/features/chat/screens/chat_screen.dart';
import 'package:bitchat_messenger/features/chat/services/message_service.dart';
import 'package:bitchat_messenger/features/contacts/models/contact.dart';

class _FakeMessages implements MessageService {
  _FakeMessages(this.messages);
  final List<Message> messages;
  final retried = <String>[];
  final loadedChats = <String>[];
  final resolved = StreamController<String>.broadcast();

  @override
  Stream<String> get contactResolvedStream => resolved.stream;

  @override
  String? get publicKey => 'me';
  @override
  DatabaseService get dbService => DatabaseService();
  @override
  Set<String> get nearbyUsers => {};
  @override
  bool get hasInternet => true;
  @override
  bool get hasNearbyDevices => false;
  @override
  Stream<Message> get messageStream => const Stream.empty();
  @override
  Stream<Set<String>> get nearbyChangedStream => const Stream.empty();
  @override
  Stream<Map<String, dynamic>> get typingStream => const Stream.empty();
  @override
  late final Stream<bool> internetStream = const Stream.empty();
  @override
  Future<List<Message>> getChatMessages(String contactPubkey,
      {int limit = 50, int offset = 0}) async {
    loadedChats.add(contactPubkey);
    return messages;
  }

  @override
  Future<void> markAsRead(String contactPubkey) async {}
  @override
  Future<void> retryMessage(String messageId) async => retried.add(messageId);

  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

void main() {
  const peer =
      'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';

  Message msg(String id, String status, {String from = 'me'}) => Message(
        id: id,
        senderPubkey: from,
        receiverPubkey: from == 'me' ? peer : 'me',
        content: 'text $id',
        timestamp: 1700000000,
        status: status,
      );

  testWidgets('tapping a failed message retries exactly that message',
      (tester) async {
    final service = _FakeMessages([
      msg('incoming', 'failed', from: peer),
      msg('ok', 'sent'),
      msg('waiting', 'pending'),
      msg('broken', 'failed'),
    ]);
    await tester.pumpWidget(MaterialApp(
      home: ChatScreen(
        messageService: service,
        contactPubkey: peer,
        contactName: 'Peer',
      ),
    ));
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pump(const Duration(milliseconds: 500));

    final retry =
        find.text('Not delivered · Tap to retry', skipOffstage: false);
    expect(retry, findsOneWidget);
    await tester.ensureVisible(retry);
    await tester.pump();
    await tester.tap(retry);
    expect(service.retried, ['broken']);

    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('an open chat follows its contact when it is resolved',
      (tester) async {
    final service = _FakeMessages([msg('hello', 'pending')]);
    await tester.pumpWidget(MaterialApp(
      home: ChatScreen(
        messageService: service,
        contactPubkey: 'pending_${Contact.shortIdFor(peer)}',
        contactName: 'Peer',
      ),
    ));
    await tester.pump(const Duration(milliseconds: 500));

    service.resolved.add('b' * 64); // someone else
    await tester.pump();
    expect(service.loadedChats, isNot(contains('b' * 64)));

    service.resolved.add(peer);
    await tester.pump(const Duration(milliseconds: 500));
    expect(service.loadedChats.last, peer);

    await tester.pumpWidget(const SizedBox());
  });
}
