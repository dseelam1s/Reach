import 'dart:async';
import 'dart:convert';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:nostr_tools/nostr_tools.dart' show KeyApi;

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
  bool Function() otherIsOnline = () => true;
  final sent = <String>[];
  final payloads = <Map<String, dynamic>>[];

  /// How long the other phone and the network take.
  Duration delay = Duration.zero;

  /// A server that changes what it passes on.
  Map<String, dynamic> Function(Map<String, dynamic>) server = (p) => p;
  @override
  bool isConnected = true;
  @override
  bool send(Map<String, dynamic> payload) {
    if (!isConnected) return false;
    sent.add(payload['__type'] as String);
    payloads.add(payload);
    void deliver() {
      // The server forgets it if the other phone isn't connected.
      if (!otherIsOnline()) return;
      other.handleSignal(server({...payload, 'senderPubkey': from}));
    }

    delay == Duration.zero ? deliver() : Timer(delay, deliver);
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
  final candidates = <String?>[];
  @override
  Future<void> addCandidate(RTCIceCandidate c) async =>
      candidates.add(c.candidate);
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
  _Phone() {
    calls = CallService(nostrService: NostrService(), signalingService: socket)
      ..setMyKeys(publicKey: key, privateKey: _private)
      ..newConnection = ((config) async {
        servers = config['iceServers'] as List;
        return connection = _Connection();
      })
      ..getMedia = ((_) async => _Stream())
      ..onCallLogged = logs.add
      ..callStateStream.listen((s) => seen = s);
  }
  final _private = KeyApi().generatePrivateKey();
  late final key = KeyApi().getPublicKey(_private);
  late final socket = _Socket(key);
  late final CallService calls;
  final logs = <CallLog>[];
  late _Connection connection;
  List? servers; // what the call was set up with
  CallSession? seen;
}

void main() {
  late _Phone asha, ravi;

  /// Asha calls Ravi, Ravi answers, and they are talking.
  void inACall(void Function(FakeAsync time) body) => fakeAsync((time) {
        asha = _Phone();
        ravi = _Phone();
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

  test('the server sees who calls whom, but not how to listen in', () {
    inACall((time) {
      asha.connection.onIceCandidate!(RTCIceCandidate('my-address', '0', 0));
      time.elapse(const Duration(seconds: 1));
      final seen = jsonEncode([...asha.socket.payloads, ...ravi.socket.payloads]);
      expect(seen, contains('call_offer'));
      expect(seen, contains('call_answer'));
      expect(seen, contains('call_ice'));
      expect(seen, isNot(contains('offer1')));
      expect(seen, isNot(contains('my-address')));
      expect(ravi.connection.candidates, ['my-address']);
    });
  });

  test('a changed, exchanged or open call setup is ignored', () {
    final stranger = _Phone();
    final changes = <String, Map<String, dynamic> Function(Map<String, dynamic>)>{
      'changed': (p) => {
            ...p,
            'sealed': '${p['sealed']}'.replaceRange(60, 64, 'AAAA')
          },
      'not sealed': (p) => {...p, 'sdp': 'x', 'sdpType': 'offer'}
        ..remove('sealed'),
      'other call': (p) => {...p, 'callId': 'another'},
      'other kind': (p) => {...p, '__type': 'call_answer'},
      'other sender': (p) => {...p, 'senderPubkey': stranger.key},
    };
    for (final MapEntry(key: what, value: change) in changes.entries) {
      fakeAsync((time) {
        asha = _Phone();
        ravi = _Phone();
        asha.socket
          ..other = ravi.calls
          ..server = change;
        ravi.socket.other = asha.calls;
        asha.calls.startCall(ravi.key);
        time.elapse(const Duration(seconds: 1));
        expect(ravi.calls.currentCall, isNull, reason: what);
        time.elapse(const Duration(minutes: 2));
      });
    }
  });

  test('nobody else can end a call', () {
    inACall((time) {
      final id = asha.calls.currentCall!.callId;
      asha.calls.handleSignal({
        '__type': 'call_ended',
        'callId': id,
        'senderPubkey': keyOf('Troll'),
      });
      time.elapse(const Duration(seconds: 2));
      expect(asha.calls.currentCall?.state, CallState.connected);
    });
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

  test('the phone that was away says so, and the caller tries at once', () {
    inACall((time) {
      asha.socket.otherIsOnline = () => ravi.socket.isConnected;
      ravi.socket.isConnected = false;
      asha.connection.onConnectionState!(_dropped);
      ravi.connection.onConnectionState!(_dropped);
      time.elapse(const Duration(seconds: 23)); // tries at 2, 12 and 22
      expect(ravi.connection.remote, ['offer1']);
      ravi.socket.isConnected = true;
      ravi.calls.serverBack();
      time.elapse(const Duration(seconds: 1));
      expect(ravi.connection.remote, hasLength(2));
      expect(asha.connection.remote.last, 're:${ravi.connection.remote.last}');
      expect(ravi.connection.offers, isEmpty);
    });
  });

  test('a slow answer still counts', () {
    inACall((time) {
      // Seen on a real phone: more than five seconds there and back.
      asha.socket.delay = ravi.socket.delay = const Duration(seconds: 4);
      asha.connection.onConnectionState!(_dropped);
      ravi.connection.onConnectionState!(_dropped);
      time.elapse(const Duration(seconds: 11));
      expect(asha.connection.remote, ['re:offer1', 're:offer2']);
    });
  });

  test('without a dropped call, a new server connection changes nothing', () {
    inACall((time) {
      asha.calls.serverBack();
      ravi.calls.serverBack();
      time.elapse(const Duration(seconds: 20));
      expect(asha.connection.offers, hasLength(1));
      expect(ravi.socket.sent, isNot(contains('call_restart')));
    });
  });

  test('if it stays away the call ends, once, with the reason', () {
    inACall((time) {
      asha.connection.onConnectionState!(_dropped);
      time.elapse(const Duration(seconds: 44));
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

  group('the call relay', () {
    const relay = [
      {'urls': 'turn:t.test:443', 'username': 'u', 'credential': 'c'}
    ];

    /// Starts a call from Asha to Ravi; the server answers after [wait].
    void calling(Duration wait, CallRelay? Function() answer,
            void Function(FakeAsync time) body) =>
        fakeAsync((time) {
          asha = _Phone();
          ravi = _Phone();
          asha.socket.other = ravi.calls;
          ravi.socket.other = asha.calls;
          for (final phone in [asha, ravi]) {
            phone.calls.fetchRelay = () => Future.delayed(wait, answer);
          }
          asha.calls.startCall(ravi.key);
          body(time);
          time.elapse(const Duration(minutes: 3));
        });

    test('both phones get it before the call is set up', () {
      calling(const Duration(seconds: 1),
          () => CallRelay(relay, const Duration(hours: 24)), (time) {
        time.elapse(const Duration(milliseconds: 900));
        expect(asha.servers, isNull);
        expect(asha.seen!.state, CallState.calling); // the screen is there
        time.elapse(const Duration(seconds: 2));
        expect(asha.servers, relay);
        expect(ravi.servers, relay);
      });
    });

    test('a server that fails or is slow does not stop the call', () {
      for (final wait in [Duration.zero, const Duration(seconds: 30)]) {
        calling(wait, () => null, (time) {
          time.elapse(const Duration(seconds: 10));
          expect(asha.servers, CallService.stunOnly);
          expect(ravi.servers, CallService.stunOnly);
          expect(ravi.seen!.state, CallState.ringing);
        });
      }
    });

    test('hanging up while waiting for it sets nothing up', () {
      calling(const Duration(seconds: 2), () => null, (time) {
        time.elapse(const Duration(seconds: 1));
        asha.calls.endCall();
        time.elapse(const Duration(seconds: 5));
        expect(asha.servers, isNull);
        expect(asha.socket.sent, isNot(contains('call_offer')));
      });
    });
  });

  test('an answered call that never connects says so and ends', () {
    fakeAsync((time) {
      asha = _Phone();
      ravi = _Phone();
      asha.socket.other = ravi.calls;
      ravi.socket.other = asha.calls;
      asha.calls.startCall(ravi.key);
      time.elapse(const Duration(seconds: 1));
      ravi.calls.acceptCall();
      time.elapse(const Duration(seconds: 20));
      asha.connection
          .onConnectionState!(RTCPeerConnectionState.RTCPeerConnectionStateFailed);
      time.elapse(const Duration(seconds: 20));
      // No running clock: nobody can hear anything.
      expect(asha.calls.currentCall!.connectedAt, isNull);
      time.elapse(const Duration(seconds: 5));
      expect(asha.seen!.endReason, 'not_connected');
      expect(asha.logs.single.status, 'failed');
      expect(asha.logs.single.duration, 0);
      time.elapse(const Duration(seconds: 2));
      expect(ravi.calls.currentCall, isNull);
      time.elapse(const Duration(minutes: 2));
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
