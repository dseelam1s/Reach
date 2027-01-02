import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';

import 'package:bitchat_messenger/core/nostr_service.dart';
import 'package:bitchat_messenger/core/signaling_service.dart';
import 'package:bitchat_messenger/features/calls/models/call_log.dart';
import 'package:bitchat_messenger/features/calls/services/call_service.dart';

import 'screen_fakes.dart';

const _up = RTCPeerConnectionState.RTCPeerConnectionStateConnected;
const _dropped = RTCPeerConnectionState.RTCPeerConnectionStateDisconnected;

/// Delivers to the other phone at once, unless it is offline.
class _Socket implements SignalingService {
  _Socket(this.from);
  final String from;
  late CallService other;
  final sent = <String>[];
  @override
  bool isConnected = true;
  @override
  bool send(Map<String, dynamic> payload) {
    if (!isConnected) return false;
    sent.add(payload['__type'] as String);
    other.handleSignal({...payload, 'senderPubkey': from});
    return true;
  }

  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

class _Stream implements MediaStream {
  @override
  List<MediaStreamTrack> getTracks() => [];
  @override
  List<MediaStreamTrack> getVideoTracks() => [];
  @override
  Future<void> dispose() async {}
  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

class _Connection implements RTCPeerConnection {
  final offers = <Map<String, dynamic>>[];
  final remote = <String>[];
  @override
  Function(RTCPeerConnectionState)? onConnectionState;
  @override
  Function(RTCIceCandidate)? onIceCandidate;
  @override
  Function(RTCTrackEvent)? onTrack;
  @override
  Future<RTCSessionDescription> createOffer(
      [Map<String, dynamic>? constraints]) async {
    offers.add(constraints!);
    return RTCSessionDescription('offer${offers.length}', 'offer');
  }

  @override
  Future<RTCSessionDescription> createAnswer(
          [Map<String, dynamic>? constraints]) async =>
      RTCSessionDescription('re:${remote.last}', 'answer');
  @override
  Future<void> setLocalDescription(RTCSessionDescription d) async {}
  @override
  Future<void> setRemoteDescription(RTCSessionDescription d) async =>
      remote.add(d.sdp!);
  @override
  Future<RTCSessionDescription?> getRemoteDescription() async =>
      remote.isEmpty ? null : RTCSessionDescription(remote.last, '');
  @override
  Future<void> close() async {}
  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

class _Phone {
  _Phone(String name) : key = keyOf(name) {
    calls = CallService(nostrService: NostrService(), signalingService: socket)
      ..newConnection = ((_) async => connection = _Connection())
      ..getMedia = ((_) async => _Stream())
      ..onCallLogged = logs.add
      ..callStateStream.listen((s) => seen = s);
  }
  final String key;
  late final socket = _Socket(key);
  late final CallService calls;
  final logs = <CallLog>[];
  late _Connection connection;
  CallSession? seen;
}

void main() {
  late _Phone asha, ravi;

  /// Asha calls Ravi, Ravi answers, and they are talking.
  void inACall(void Function(FakeAsync time) body) => fakeAsync((time) {
        asha = _Phone('Asha');
        ravi = _Phone('Ravi');
        asha.socket.other = ravi.calls;
        ravi.socket.other = asha.calls;
        asha.calls.startCall(ravi.key, remoteName: 'Ravi');
        time.elapse(const Duration(seconds: 1));
        ravi.calls.acceptCall();
        time.elapse(const Duration(seconds: 1));
        asha.connection.onConnectionState!(_up);
        ravi.connection.onConnectionState!(_up);
        expect(asha.calls.currentCall!.state, CallState.connected);
        expect(ravi.calls.currentCall!.state, CallState.connected);
        body(time);
        time.elapse(const Duration(minutes: 2));
      });

  test('a short drop does not end the call', () {
    inACall((time) {
      asha.connection.onConnectionState!(_dropped);
      time.elapse(const Duration(seconds: 1));
      expect(asha.calls.currentCall!.reconnecting, isTrue);
      asha.connection.onConnectionState!(_up);
      time.elapse(const Duration(minutes: 1));
      expect(asha.calls.currentCall!.reconnecting, isFalse);
      expect(asha.calls.currentCall!.state, CallState.connected);
      expect(asha.socket.sent, isNot(contains('call_restart')));
    });
  });

  test('after a change of network the caller, and only the caller, starts over',
      () {
    inACall((time) {
      // Asha changes from Wi-Fi to mobile data: no server for a while either.
      asha.socket.isConnected = false;
      asha.connection.onConnectionState!(_dropped);
      ravi.connection.onConnectionState!(_dropped);
      time.elapse(const Duration(seconds: 6));
      expect(asha.socket.sent, isNot(contains('call_restart')));
      asha.socket.isConnected = true;
      time.elapse(const Duration(seconds: 5));

      expect(asha.connection.offers, hasLength(2));
      expect(asha.connection.offers.last['mandatory']['IceRestart'], isTrue);
      expect(asha.connection.offers.first['mandatory'],
          isNot(contains('IceRestart')));
      expect(ravi.connection.offers, isEmpty);
      expect(ravi.connection.remote, ['offer1', 'offer2']);
      expect(asha.connection.remote, ['re:offer1', 're:offer2']);

      asha.connection.onConnectionState!(_up);
      ravi.connection.onConnectionState!(_up);
      time.elapse(const Duration(minutes: 1));
      expect(asha.calls.currentCall!.reconnecting, isFalse);
      expect(ravi.calls.currentCall!.reconnecting, isFalse);
      expect(asha.connection.offers, hasLength(2)); // and then leaves it
    });
  });

  test('if it stays away the call ends, once, with the reason', () {
    inACall((time) {
      asha.connection.onConnectionState!(_dropped);
      time.elapse(const Duration(seconds: 29));
      expect(asha.calls.currentCall, isNotNull);
      time.elapse(const Duration(seconds: 1));
      expect(asha.seen!.state, CallState.ended);
      expect(asha.seen!.endReason, 'connection_failed');
      time.elapse(const Duration(seconds: 1));
      expect(asha.calls.currentCall, isNull);
      expect(asha.logs, hasLength(1));
      expect(asha.logs.single.status, 'answered');
      expect(ravi.calls.currentCall, isNull); // told, so it doesn't hang
    });
  });

  test('hanging up while reconnecting leaves nothing running', () {
    inACall((time) {
      asha.connection.onConnectionState!(_dropped);
      time.elapse(const Duration(seconds: 3));
      asha.calls.endCall();
      time.elapse(const Duration(seconds: 1));
      final offers = asha.connection.offers.length;
      expect(time.pendingTimers.where((t) => t.duration.inSeconds < 60),
          isEmpty);
      time.elapse(const Duration(minutes: 1));
      expect(asha.connection.offers, hasLength(offers));
      expect(asha.logs, hasLength(1));
    });
  });

  test('calling again right after a call is not cut off', () {
    inACall((time) {
      asha.calls.endCall();
      time.elapse(const Duration(milliseconds: 100));
      asha.calls.startCall(keyOf('Meera'));
      time.elapse(const Duration(seconds: 2));
      expect(asha.calls.currentCall?.remotePubkey, keyOf('Meera'));
      expect(asha.calls.currentCall?.state, CallState.calling);
    });
  });
}
