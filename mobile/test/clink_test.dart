import 'dart:convert';

import 'package:fake_async/fake_async.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:bitchat_messenger/features/chat/models/message.dart';
import 'package:bitchat_messenger/features/contacts/models/contact.dart';
import 'package:bitchat_messenger/features/contacts/screens/clink_screen.dart';
import 'package:bitchat_messenger/features/contacts/services/clink_service.dart';

import 'screen_fakes.dart';

class _Db extends FakeDb {
  @override
  Future<int> insertContact(Contact contact) async {
    contacts.add(contact);
    return 1;
  }
}

/// A phone in a room with others: what it sends, the [room] hears.
class _Phone extends FakeMessages {
  _Phone(this.username, this.room) {
    room.add(this);
  }
  final List<_Phone> room;
  @override
  final String username;
  @override
  late final String publicKey = keyOf(username);
  @override
  final _Db db = _Db();

  /// Packets that get lost, or are changed on the way.
  Map<String, dynamic>? Function(Map<String, dynamic>) air = (p) => p;
  final sent = <Map<String, dynamic>>[];

  @override
  Future<void> sendBleSignal(String type, String content,
      {List<String>? toPubkeys}) async {
    final packet = jsonDecode(content) as Map<String, dynamic>;
    sent.add(packet);
    for (final other in [...room]) {
      if (other == this) continue;
      if (toPubkeys != null && !toPubkeys.contains(other.publicKey)) continue;
      await Future<void>.delayed(const Duration(milliseconds: 20));
      final arrived = air({...packet});
      if (arrived != null) other.hear(publicKey, arrived);
    }
  }

  void hear(String from, Map<String, dynamic> packet) =>
      onClinkSignal?.call(Message(
          id: 'x',
          senderPubkey: from,
          receiverPubkey: publicKey,
          content: jsonEncode(packet),
          type: 'clink',
          timestamp: 0));

  @override
  Future<void> triggerContactsBackup() async {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late List<_Phone> room;
  late _Phone asha, ravi;

  setUp(() {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
        const MethodChannel('dev.fluttercommunity.plus/sensors/method'),
        (_) async => null);
    messenger.setMockStreamHandler(
        const EventChannel('dev.fluttercommunity.plus/sensors/accelerometer'),
        MockStreamHandler.inline(onListen: (_, __) {}));
    room = [];
    asha = _Phone('Asha', room);
    ravi = _Phone('Ravi', room);
  });

  (ClinkService, List<ClinkPairing?>) arm(_Phone phone) {
    final service = ClinkService(messageService: phone, dbService: phone.db)
      ..arm();
    final seen = <ClinkPairing?>[];
    service.pairings.listen(seen.add);
    return (service, seen);
  }

  void clink(
          void Function(FakeAsync time, ClinkService a, List<ClinkPairing?> atA,
                  ClinkService b, List<ClinkPairing?> atB)
              body) =>
      fakeAsync((time) {
        final (a, atA) = arm(asha);
        final (b, atB) = arm(ravi);
        a.simulateJolt();
        b.simulateJolt();
        time.elapse(const Duration(seconds: 1));
        body(time, a, atA, b, atB);
        a.dispose();
        b.dispose();
        time.elapse(const Duration(seconds: 10));
      });

  test('a tap shows the same code on both, and saves only who confirms', () {
    clink((time, a, atA, b, atB) {
      expect(atA.last!.name, 'Ravi');
      expect(atB.last!.name, 'Asha');
      expect(atA.last!.code, matches(r'^\d{6}$'));
      expect(atA.last!.code, atB.last!.code);
      expect(asha.db.contacts, isEmpty);

      a.confirm();
      time.flushMicrotasks();
      expect(asha.db.contacts.single.pubkey, ravi.publicKey);
      expect(ravi.db.contacts, isEmpty);
      b.confirm();
      time.flushMicrotasks();
      expect(ravi.db.contacts.single.pubkey, asha.publicKey);
    });
  });

  test('one lost hello is no problem; the next clink has a new code', () {
    asha.air = (p) => p['phase'] == 'hello' ? null : p;
    clink((time, a, atA, b, atB) {
      final first = atA.last!.code;
      expect(first, isNotNull);
      expect(first, atB.last!.code);
      a.cancel();
      b.cancel();
      a.simulateJolt();
      b.simulateJolt();
      time.elapse(const Duration(seconds: 1));
      expect(atA.last!.code, atB.last!.code);
      expect(atA.last!.code, isNot(first));
    });
  });

  test('the secret is told only after the other side is committed', () {
    clink((time, a, atA, b, atB) {
      for (final phone in [asha, ravi]) {
        final phases = [for (final p in phone.sent) p['phase']];
        expect(phases.where((p) => p == 'reveal'), hasLength(1));
        expect(phases.last, 'reveal');
      }
    });
  });

  test('a changed secret gives no code, and it gives up', () {
    asha.air = (p) => p['phase'] == 'reveal' ? {...p, 'secret': 'other'} : p;
    clink((time, a, atA, b, atB) {
      expect(atB.last!.code, isNull);
      b.confirm();
      time.elapse(const Duration(seconds: 6));
      expect(atB.last, isNull);
      expect(ravi.db.contacts, isEmpty);
    });
  });

  test('someone in between gets two different codes', () {
    // Each phone hears only the one in between, who passes for the other.
    fakeAsync((time) {
      final (a, atA) = arm(asha);
      final (b, atB) = arm(ravi);
      room.clear();
      final toAsha = _Phone('Fake Ravi', [asha])..room.add(asha);
      final toRavi = _Phone('Fake Asha', [ravi])..room.add(ravi);
      final (x, atX) = arm(toAsha);
      final (y, atY) = arm(toRavi);
      asha.room.add(toAsha);
      // Asha talks to toAsha only; Ravi's packets go to toRavi by hand.
      ravi.air = (p) {
        toRavi.hear(ravi.publicKey, p);
        return null;
      };
      for (final s in [a, b, x, y]) {
        s.simulateJolt();
      }
      time.elapse(const Duration(seconds: 1));
      expect(atA.last!.code, atX.last!.code);
      expect(atB.last!.code, atY.last!.code);
      expect(atA.last!.code, isNot(atB.last!.code));
      for (final s in [a, b, x, y]) {
        s.dispose();
      }
      time.elapse(const Duration(seconds: 10));
    });
  });

  test('without a tap of mine, nobody can start one', () {
    fakeAsync((time) {
      final (a, atA) = arm(asha);
      final (b, _) = arm(ravi);
      b.simulateJolt();
      time.elapse(const Duration(seconds: 1));
      expect(atA, isEmpty);
      asha.hear(ravi.publicKey, {'phase': 'hello', 'commit': 5});
      a.dispose();
      b.dispose();
    });
  });

  testWidgets('the screen: tap, compare, connect', (tester) async {
    tester.view
      ..physicalSize = const Size(320, 568)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final (b, atB) = arm(ravi);
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(body: ClinkScreen(messageService: asha))));
    await tester.pump();
    b.simulateJolt();
    await tester.longPress(find.byIcon(Icons.auto_awesome));
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    final code = atB.last!.code!;
    expect(find.text('${code.substring(0, 3)} ${code.substring(3)}'),
        findsOneWidget);
    expect(find.text('Ravi is nearby'), findsOneWidget);
    await tester.ensureVisible(find.text('Codes match — connect'));
    await tester.tap(find.text('Codes match — connect'));
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('Saved to your contacts'), findsOneWidget);
    expect(asha.db.contacts.single.name, 'Ravi');
    expect(tester.takeException(), isNull);
    b.dispose();
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 7));
  });
}
