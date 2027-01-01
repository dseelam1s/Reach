import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:bitchat_messenger/core/nostr_service.dart';
import 'package:bitchat_messenger/core/signaling_service.dart';
import 'package:bitchat_messenger/features/calls/services/call_service.dart';
import 'package:bitchat_messenger/features/calls/services/native_calls.dart';

class _FakeCalls implements CallService {
  final log = <String>[];
  final states = StreamController<CallSession?>.broadcast();
  @override
  CallSession? currentCall;
  @override
  bool usesCallKit = false;
  @override
  bool isMuted = false;
  @override
  Stream<CallSession?> get callStateStream => states.stream;
  @override
  void answerWhenReady(String callId) => log.add('answer $callId');
  @override
  void declineWhenReady(String callId) => log.add('decline later $callId');
  @override
  Future<void> declineCall() async => log.add('decline');
  @override
  Future<void> endCall() async => log.add('end');
  @override
  void toggleMute() => isMuted = !isMuted;
  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

class _Socket implements SignalingService {
  final sent = <Map<String, dynamic>>[];
  @override
  bool get isConnected => true;
  @override
  bool send(Map<String, dynamic> payload) {
    sent.add(payload);
    return true;
  }

  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  const id = '11111111-1111-4111-8111-111111111111';
  const event = 'com.hiennv.flutter_callkit_incoming.ACTION_CALL_';

  late _FakeCalls calls;
  late NativeCalls native;
  late MockStreamHandlerEventSink phone;
  late List<MethodCall> toPhone;
  late String voipToken;
  late List<Map<String, Object?>> active;

  Future<void> settle() =>
      Future<void>.delayed(const Duration(milliseconds: 20));

  Future<void> start() async {
    await native.start();
    await settle();
  }

  Future<void> press(String action, {Map<String, Object?> extra = const {}}) async {
    phone.success({
      'event': '$event$action',
      'body': {'id': id, 'isAccepted': false, ...extra},
    });
    await settle();
  }

  Future<void> state(CallState? s) async {
    calls.currentCall = s == null
        ? null
        : CallSession(
            callId: id,
            remotePubkey: 'peer',
            remoteName: 'Ravi',
            direction: CallDirection.incoming,
            state: s,
            startedAt: DateTime.now(),
            isVideo: true,
          );
    calls.states.add(calls.currentCall);
    await settle();
  }

  List<String> methods() => toPhone
      .map((c) => c.method)
      .where((m) => m == 'showCallkitIncoming' || m == 'endAllCalls')
      .toList();

  setUp(() {
    calls = _FakeCalls();
    native = NativeCalls(calls);
    toPhone = [];
    voipToken = '';
    active = [];
    binding.defaultBinaryMessenger
      ..setMockMethodCallHandler(
          const MethodChannel('flutter_callkit_incoming'), (call) async {
        toPhone.add(call);
        return switch (call.method) {
          'getDevicePushTokenVoIP' => voipToken,
          'activeCalls' => active,
          _ => null,
        };
      })
      ..setMockStreamHandler(
          const EventChannel('flutter_callkit_incoming_events'),
          MockStreamHandler.inline(onListen: (_, sink) => phone = sink));
  });
  tearDown(() {
    native.dispose();
    debugDefaultTargetPlatformOverride = null;
  });

  test('a push rings with the call\'s own id', () async {
    await ringForPush({'callId': id, 'senderName': 'Ravi', 'isVideo': 'true'});
    expect(toPhone.single.arguments['id'], id);
    expect(toPhone.single.arguments['type'], 1);
    await ringForPush({'callId': 'broken', 'senderName': ' '});
    expect(toPhone.last.arguments['id'], hasLength(36)); // iOS needs a UUID
    expect(toPhone.last.arguments['nameCaller'], 'Someone');
  });

  test('declining tells the caller, now or once the call arrives', () async {
    await start();
    await press('DECLINE');
    expect(calls.log, ['decline later $id']);
    await state(CallState.ringing);
    await press('DECLINE');
    await press('TIMEOUT');
    expect(calls.log.skip(1), ['decline', 'decline']);
  });

  test('closing the screen after answering is not declining', () async {
    await start();
    await state(CallState.ringing);
    await press('ACCEPT');
    await press('DECLINE');
    expect(calls.log, ['answer $id']);
  });

  test('answered before the app had started', () async {
    active = [
      {'id': id, 'isAccepted': true}
    ];
    await start();
    expect(calls.log, ['answer $id']);
  });

  test('Android: answering in the app stops the other ringing, once', () async {
    await start();
    await state(CallState.ringing);
    expect(methods(), isEmpty);
    await state(CallState.connected);
    await state(CallState.connected);
    expect(methods(), ['endAllCalls']);
    await press('ENDED');
    expect(calls.log, isEmpty); // the call goes on
  });

  test('iPhone without call pushes rings in the app', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    await start();
    expect(calls.usesCallKit, isFalse);
    await state(CallState.ringing);
    expect(methods(), isEmpty);
  });

  test('iPhone with call pushes uses its own call screen throughout', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    voipToken = 'abc';
    await start();
    expect(calls.usesCallKit, isTrue);
    await state(CallState.ringing);
    await state(CallState.ringing);
    expect(methods(), ['showCallkitIncoming']);
    await press('ACCEPT');
    await state(CallState.connected);
    expect(methods(), hasLength(1)); // stays up during the call

    await press('TOGGLE_MUTE', extra: {'isMuted': true});
    expect(calls.isMuted, isTrue);
    await press('ENDED');
    expect(calls.log, ['answer $id', 'end']);
    await state(null);
    expect(methods().last, 'endAllCalls');
  });

  test('a call declined early is refused when its offer arrives', () async {
    final socket = _Socket();
    final service =
        CallService(nostrService: NostrService(), signalingService: socket)
          ..declineWhenReady(id.toUpperCase());
    await service.handleIncomingOffer(
        callId: id,
        callerPubkey: 'peer',
        callerName: null,
        sdp: '',
        sdpType: 'offer');
    expect(socket.sent.single,
        {'__type': 'call_declined', 'callId': id, 'recipientPubkey': 'peer'});
    expect(service.currentCall, isNull);
  });
}
