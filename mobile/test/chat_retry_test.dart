import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:bitchat_messenger/core/database_service.dart';
import 'package:bitchat_messenger/core/peer_settings_service.dart';
import 'package:bitchat_messenger/core/widgets/look.dart';
import 'package:bitchat_messenger/features/chat/models/message.dart';
import 'package:bitchat_messenger/features/chat/screens/chat_screen.dart';
import 'package:bitchat_messenger/features/chat/services/message_service.dart';
import 'package:bitchat_messenger/features/contacts/models/contact.dart';

class _FakePeerSettings extends ChangeNotifier implements PeerSettingsService {
  final _blocked = <String>{};
  int mutedUntil = 0;

  @override
  bool isBlocked(String pubkey) => _blocked.contains(pubkey);
  @override
  bool isMuted(String pubkey) => mutedUntil > 0;
  @override
  Future<void> setBlocked(String pubkey, bool blocked) async {
    blocked ? _blocked.add(pubkey) : _blocked.remove(pubkey);
    notifyListeners();
  }

  @override
  Future<void> setMutedUntil(String pubkey, int until) async {
    mutedUntil = until;
    notifyListeners();
  }

  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

class _FakeMessages implements MessageService {
  @override
  final _FakePeerSettings peerSettings = _FakePeerSettings();
  @override
  void retryPendingMessages() {}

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
  Set<String> nearbyUsers = {};
  @override
  bool hasInternet = true;
  final internet = StreamController<bool>.broadcast();
  @override
  Stream<Message> get messageStream => incoming.stream;
  final incoming = StreamController<Message>.broadcast();
  int timesRead = 0;
  @override
  Stream<Set<String>> get nearbyChangedStream => const Stream.empty();
  @override
  Stream<Map<String, dynamic>> get typingStream => const Stream.empty();
  @override
  late final Stream<bool> internetStream = internet.stream;
  @override
  Future<List<Message>> getChatMessages(String contactPubkey,
      {int limit = 50, int offset = 0}) async {
    loadedChats.add(contactPubkey);
    final end = (messages.length - offset).clamp(0, messages.length);
    return messages.sublist((end - limit).clamp(0, end), end);
  }

  @override
  Future<void> markAsRead(String contactPubkey) async => timesRead++;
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

  testWidgets('the chat only says what it knows', (tester) async {
    final service = _FakeMessages([msg('m', 'pending')]);
    await tester.pumpWidget(MaterialApp(
      home: ChatScreen(messageService: service, contactPubkey: peer),
    ));
    await tester.pump();
    expect(find.text('Online'), findsNothing); // we can't know that
    Finder ticks(String status) => find.byWidgetPredicate(
        (w) => w is MessageTicks && w.status == status);
    expect(ticks('pending'), findsOneWidget);
    expect(find.text('Waiting to send'), findsNothing); // it is on its way

    service.hasInternet = false;
    service.internet.add(false);
    await tester.pump();
    await tester.pump();
    expect(find.text('Waiting for network…'), findsOneWidget);
    expect(find.text('Waiting to send'), findsOneWidget);
    expect(find.textContaining('messages wait here'), findsOneWidget);
    expect(find.text('Queued messages send automatically'), findsOneWidget);

    service.nearbyUsers = {peer};
    service.internet.add(false);
    await tester.pump();
    await tester.pump();
    expect(find.text('Bluetooth nearby · no internet'), findsOneWidget);
    expect(find.textContaining('sending by Bluetooth'), findsOneWidget);
    expect(find.text('Waiting to send'), findsNothing);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets('the newest message stays visible when the keyboard opens',
      (tester) async {
    addTearDown(tester.view.reset);
    final service = _FakeMessages(
        [for (var i = 0; i < 30; i++) msg('m$i', 'sent', from: peer)]);
    await tester.pumpWidget(MaterialApp(
      home: ChatScreen(messageService: service, contactPubkey: peer),
    ));
    await tester.pump();
    await tester.pump();
    final last = find.textContaining('m29', findRichText: true);
    expect(last.hitTestable(), findsOneWidget);

    tester.view.viewInsets =
        FakeViewPadding(bottom: 300 * tester.view.devicePixelRatio);
    await tester.pump();
    await tester.pump();
    expect(last.hitTestable(), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets('a new message leaves opened history in place', (tester) async {
    final messages = [
      for (var i = 0; i < 120; i++) msg('m$i', 'sent', from: peer)
    ];
    final service = _FakeMessages(messages);
    await tester.pumpWidget(MaterialApp(
      home: ChatScreen(messageService: service, contactPubkey: peer),
    ));
    await tester.pump();
    await tester.pump();
    final oldest = find.textContaining('m0', findRichText: true);
    for (var i = 0; i < 60 && oldest.evaluate().isEmpty; i++) {
      await tester.drag(find.byType(ListView), const Offset(0, 500));
      await tester.pump(const Duration(milliseconds: 50));
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(oldest, findsWidgets);

    messages.add(msg('new', 'delivered', from: peer));
    service.incoming.add(messages.last);
    await tester.pump();
    await tester.pump();
    expect(oldest, findsWidgets);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets('an open chat is not marked read while the phone is locked',
      (tester) async {
    final service = _FakeMessages([]);
    await tester.pumpWidget(MaterialApp(
      home: ChatScreen(messageService: service, contactPubkey: peer),
    ));
    await tester.pump();
    expect(ChatScreen.isOpen(peer), isTrue);
    expect(service.timesRead, 1);

    void go(List<AppLifecycleState> states) =>
        states.forEach(tester.binding.handleAppLifecycleStateChanged);
    go([
      AppLifecycleState.inactive, AppLifecycleState.hidden, //
      AppLifecycleState.paused,
    ]);
    service.incoming.add(msg('new', 'delivered', from: peer));
    await tester.pump();
    expect(service.timesRead, 1);

    go([
      AppLifecycleState.hidden, AppLifecycleState.inactive, //
      AppLifecycleState.resumed,
    ]);
    await tester.pump();
    expect(service.timesRead, 2);

    await tester.pumpWidget(const SizedBox());
    expect(ChatScreen.isOpen(peer), isFalse);
    await tester.pump(const Duration(seconds: 1));
  });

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

  testWidgets('block, unblock and mute from the chat menu', (tester) async {
    final _FakeMessages service = _FakeMessages([msg('hello', 'sent')]);
    await tester.pumpWidget(MaterialApp(
      home: ChatScreen(
        messageService: service,
        contactPubkey: peer,
        contactName: 'Peer',
      ),
    ));
    Future<void> settle() async {
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pump(const Duration(milliseconds: 500));
    }

    Future<void> menu(String item) async {
      await tester.tap(find.byIcon(Icons.more_vert));
      await settle();
      await tester.tap(find.text(item));
      await settle();
    }

    await settle();
    expect(find.byType(TextField), findsOneWidget);

    await menu('Block');
    expect(find.text('Block Peer?'), findsOneWidget);
    await tester.tap(find.widgetWithText(TextButton, 'Cancel'));
    await settle();
    expect(service.peerSettings.isBlocked(peer), isFalse);

    await menu('Block');
    await tester.tap(find.widgetWithText(TextButton, 'Block'));
    await settle();
    expect(service.peerSettings.isBlocked(peer), isTrue);
    expect(find.byType(TextField), findsNothing);
    expect(find.text('You blocked Peer'), findsOneWidget);

    await tester.tap(find.widgetWithText(TextButton, 'Unblock'));
    await settle();
    expect(find.byType(TextField), findsOneWidget);

    await menu('Mute');
    await tester.tap(find.text('Always'));
    await settle();
    expect(service.peerSettings.mutedUntil, PeerSettingsService.mutedForever);
    await menu('Unmute');
    expect(service.peerSettings.mutedUntil, 0);

    await menu('Report');
    final send = find.widgetWithText(TextButton, 'Send report');
    expect(tester.widget<TextButton>(send).onPressed, isNull);
    await tester.tap(find.text('Spam'));
    await settle();
    expect(tester.widget<TextButton>(send).onPressed, isNotNull);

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
