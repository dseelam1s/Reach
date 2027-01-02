import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:bitchat_messenger/core/widgets/chat_look.dart';
import 'package:bitchat_messenger/core/widgets/look.dart';
import 'package:bitchat_messenger/features/campfire/screens/campfire_screen.dart';
import 'package:bitchat_messenger/features/campfire/services/campfire_service.dart';
import 'package:bitchat_messenger/features/contacts/screens/clink_screen.dart';

import 'screen_fakes.dart';

class _Fire implements CampfireService {
  @override
  List<FireMoment> moments = [];
  @override
  bool inFire = true;
  @override
  BurnedFire? pendingBurn;
  @override
  int headcount = 6;
  @override
  String get litBy => 'Ravi';
  @override
  Stream<void> get roomUpdates => const Stream.empty();
  @override
  Stream<BurnedFire> get burns => const Stream.empty();
  final sent = <(String, bool)>[];
  @override
  Future<void> sendMoment(String body, {bool burnOnly = false}) async =>
      sent.add((body, burnOnly));
  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

FireMoment _moment(String id, String who, String body,
        {bool system = false, bool burnOnly = false}) =>
    FireMoment(
        id: id,
        senderPubkey: who == 'me' ? me : keyOf(who),
        senderName: who,
        body: body,
        system: system,
        burnOnly: burnOnly,
        tsMs: DateTime(2027, 1, 1, 21, 20).millisecondsSinceEpoch);

void main() {
  late FakeMessages phone;
  setUp(() => phone = FakeMessages());

  void smallPhoneLargeText(WidgetTester tester) {
    tester.view
      ..physicalSize = const Size(320, 568)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    tester.platformDispatcher.textScaleFactorTestValue = 1.5;
    addTearDown(tester.platformDispatcher.clearAllTestValues);
  }

  group('campfire room', () {
    late _Fire fire;
    setUp(() => fire = _Fire());

    Future<void> show(WidgetTester tester) => tester.pumpWidget(MaterialApp(
        home: CampfireScreen(campfireService: fire, messageService: phone)));

    testWidgets('says who is here and what happens to it', (tester) async {
      fire.moments = [
        _moment('1', 'Sana', 'Food is ready'),
        _moment('2', 'me', 'On my way', burnOnly: true),
        _moment('3', '', 'Meera walked in', system: true),
      ];
      await show(tester);
      expect(find.text('6 people here · Bluetooth'), findsOneWidget);
      expect(
          find.text('Only people at this fire can read this'), findsOneWidget);
      expect(tester.widget<Text>(find.text('Sana')).style!.color,
          personColor(keyOf('Sana')));
      expect(find.textContaining('9:20'), findsNWidgets(2));
      // As wide as the text needs, mine on the right.
      final mine = tester.getRect(find.byType(ChatBubble).last);
      expect(mine.width, lessThan(300));
      expect(mine.left, greaterThan(400));
      expect(find.text('🔥 burns with the fire'), findsOneWidget);
      // Nobody confirms anything at a fire, and nobody knows when it ends.
      expect(find.byType(MessageTicks), findsNothing);
      expect(find.textContaining('Burns in'), findsNothing);
      expect(
          tester
              .widget<MessageComposer>(find.byType(MessageComposer))
              .onVoice,
          isNull);
    });

    testWidgets('a message marked to burn is sent that way, once',
        (tester) async {
      await show(tester);
      await tester.tap(find.byTooltip("Burns with the fire (can't be kept)"));
      await tester.pump();
      expect(find.textContaining('nobody can keep it'), findsOneWidget);
      for (final text in ['secret', 'hello']) {
        await tester.enterText(find.byType(TextField), text);
        await tester.pump();
        await tester.tap(find.byTooltip('Send'));
        await tester.pump();
      }
      expect(fire.sent, [('secret', true), ('hello', false)]);
    });

    testWidgets('fits a small phone with large text', (tester) async {
      smallPhoneLargeText(tester);
      fire.moments = [_moment('1', 'Sana', 'Food is ready ' * 12)];
      await show(tester);
      expect(tester.takeException(), isNull);
    });
  });

  group('clink', () {
    setUp(() {
      // No motion sensor or screen lock in a test.
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(
          const MethodChannel('dev.fluttercommunity.plus/sensors/method'),
          (_) async => null);
      messenger.setMockStreamHandler(
          const EventChannel('dev.fluttercommunity.plus/sensors/accelerometer'),
          MockStreamHandler.inline(onListen: (_, __) {}));
    });

    Future<void> show(WidgetTester tester) async {
      await tester
          .pumpWidget(MaterialApp(home: ClinkScreen(messageService: phone)));
      await tester.pump(const Duration(milliseconds: 100));
    }

    testWidgets('names the person when only one is near', (tester) async {
      phone
        ..nearbyUsers = {keyOf('Sana'), keyOf('Troll')}
        ..nearbyDeviceNames = {
          keyOf('Sana'): 'Sana #12',
          keyOf('Troll'): 'Troll'
        }
        ..peers.blockedKeys.add(keyOf('Troll'));
      await show(tester);
      expect(find.text('Sana is nearby'), findsOneWidget);
      expect(find.textContaining('Troll'), findsNothing);
      // There is no matching code yet, so none is promised.
      expect(find.textContaining('code matches'), findsNothing);
    });

    testWidgets('with several near, it does not guess', (tester) async {
      phone.nearbyUsers = {keyOf('Sana'), keyOf('Kabir')};
      await show(tester);
      expect(find.text('2 people nearby'), findsOneWidget);
      expect(find.textContaining('is nearby'), findsNothing);
    });

    testWidgets('fits a small phone with large text', (tester) async {
      smallPhoneLargeText(tester);
      await show(tester);
      expect(find.text('Waiting for someone in range…'), findsOneWidget);
      await tester.scrollUntilVisible(find.text('Not now'), 100);
      expect(tester.takeException(), isNull);
    });
  });
}
