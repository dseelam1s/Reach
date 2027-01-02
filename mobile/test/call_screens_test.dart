import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';

import 'package:bitchat_messenger/features/calls/screens/call_look.dart';
import 'package:bitchat_messenger/features/calls/screens/in_call_screen.dart';
import 'package:bitchat_messenger/features/calls/screens/incoming_call_screen.dart';
import 'package:bitchat_messenger/features/calls/services/call_service.dart';

import 'screen_fakes.dart';

class FakeCalls implements CallService {
  final changes = StreamController<CallSession?>.broadcast();
  final did = <String>[];
  @override
  CallSession? currentCall;
  @override
  bool isMuted = false, isSpeakerOn = false, isCameraOff = false;
  @override
  Stream<CallSession?> get callStateStream => changes.stream;
  @override
  Stream<MediaStream?> get remoteStreamStream => const Stream.empty();
  @override
  MediaStream? get localStream => null;
  @override
  MediaStream? get remoteStream => null;
  @override
  void toggleMute() => isMuted = !isMuted;
  @override
  void toggleSpeaker() => isSpeakerOn = !isSpeakerOn;
  @override
  Future<void> acceptCall() async => did.add('accept');
  @override
  Future<void> declineCall() async => did.add('decline');
  @override
  Future<void> endCall() async => did.add('end');
  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

void main() {
  late FakeCalls calls;
  setUp(() => calls = FakeCalls());

  CallSession session(CallDirection direction, CallState state,
          {String? name = 'Meera', bool video = false}) =>
      calls.currentCall = CallSession(
          callId: 'c',
          remotePubkey: keyOf('Meera'),
          remoteName: name,
          direction: direction,
          state: state,
          isVideo: video,
          startedAt: DateTime.now());

  /// On top of another screen, as in the app.
  Future<void> open(WidgetTester tester, Widget screen) async {
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: Builder(
                builder: (context) => TextButton(
                onPressed: () => Navigator.push(
                    context, MaterialPageRoute(builder: (_) => screen)),
                child: const Text('open'))))));
    await tester.tap(find.text('open'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
  }

  testWidgets('a voice call: who, how long, and the buttons work',
      (tester) async {
    final call = session(CallDirection.outgoing, CallState.calling);
    await open(tester, InCallScreen(callService: calls));
    expect(find.text('Meera'), findsOneWidget);
    expect(find.text('Calling…'), findsOneWidget);
    expect(find.text('Video'), findsNothing); // can't be added to a call

    call.state = CallState.connected; // answered, no sound yet
    calls.changes.add(call);
    await tester.pump();
    await tester.pump();
    expect(find.text('Connecting…'), findsOneWidget);

    call
      ..state = CallState.connected
      ..connectedAt = DateTime.now().subtract(const Duration(seconds: 272));
    await tester.pump(const Duration(seconds: 1));
    expect(find.textContaining(RegExp(r'^04:3\d · Internet$')), findsOneWidget);
    expect(find.textContaining('quality'), findsNothing); // not measured

    await tester.tap(find.byIcon(Icons.mic));
    await tester.tap(find.byIcon(Icons.volume_up));
    await tester.pump();
    expect(find.text('Unmute'), findsOneWidget);
    expect(calls.isSpeakerOn, isTrue);
    await tester.tap(find.byIcon(Icons.call_end));
    expect(calls.did, ['end']);

    call.reconnecting = true;
    calls.changes.add(call);
    await tester.pump();
    await tester.pump();
    expect(find.text('Reconnecting…'), findsOneWidget);

    call
      ..state = CallState.ended
      ..endReason = 'connection_failed';
    calls.changes.add(call);
    await tester.pumpAndSettle();
    expect(find.text('open'), findsOneWidget);
    expect(find.text('Call ended: the connection was lost'), findsOneWidget);
  });

  testWidgets('an incoming call can be accepted or declined', (tester) async {
    final call =
        session(CallDirection.incoming, CallState.ringing, name: null);
    await open(tester, IncomingCallScreen(session: call, callService: calls));
    expect(find.text('Incoming voice call'), findsOneWidget);
    expect(find.text(callName(call)), findsOneWidget);
    expect(callName(call), startsWith('#'));
    await tester.tap(find.text('Accept'), warnIfMissed: false);
    await tester.tap(find.byIcon(Icons.call));
    await tester.pump();
    expect(calls.did, ['accept']);
    await tester.tap(find.byIcon(Icons.call_end));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(calls.did, ['accept', 'decline']);
    expect(find.text('open'), findsOneWidget);
  });

  testWidgets('fits a small phone with large text', (tester) async {
    tester.view
      ..physicalSize = const Size(320, 568)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.platformDispatcher.clearAllTestValues);
    final call = session(CallDirection.incoming, CallState.ringing,
        name: 'A very long name that needs two lines');
    await open(tester, IncomingCallScreen(session: call, callService: calls));
    expect(tester.takeException(), isNull);
  });

  test('call time', () {
    expect(callTime(const Duration(seconds: 272)), '04:32');
    expect(callTime(const Duration(hours: 1, seconds: 5)), '1:00:05');
  });
}
