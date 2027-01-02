import 'dart:async';
import 'dart:convert';

import 'package:clock/clock.dart';
import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:uuid/uuid.dart';

import 'package:bitchat_messenger/features/calls/models/call_log.dart';
import 'package:bitchat_messenger/core/message_cipher.dart';
import 'package:bitchat_messenger/core/nostr_service.dart';
import 'package:bitchat_messenger/core/signaling_service.dart';

enum CallState { idle, calling, ringing, connected, ended }
enum CallDirection { outgoing, incoming }

/// The servers for a call, with a login that works until [_expires].
class CallRelay {
  CallRelay(this.servers, Duration lifetime)
      : _expires = clock.now().add(lifetime);
  final List<Map<String, dynamic>> servers;
  final DateTime _expires;

  bool lasts(Duration time) => clock.now().add(time).isBefore(_expires);
}

class CallSession {
  final String callId;
  final String remotePubkey;
  final String? remoteName;
  final CallDirection direction;
  final bool isVideo;
  CallState state;

  /// The connection dropped and may come back.
  bool reconnecting = false;

  /// Once it has ended: 'declined', 'busy', 'no_answer', 'connection_failed'…
  String? endReason;
  final DateTime startedAt;

  /// When the two phones reached each other, not when it was answered: until
  /// then nobody hears anything.
  DateTime? connectedAt;

  CallSession({
    required this.callId,
    required this.remotePubkey,
    this.remoteName,
    required this.direction,
    required this.state,
    required this.startedAt,
    this.isVideo = false,
  });

  Duration? get duration {
    if (connectedAt == null) return null;
    return DateTime.now().difference(connectedAt!);
  }
}

class CallService {
  final NostrService _nostrService;
  final SignalingService _signalingService;
  final _uuid = const Uuid();

  RTCPeerConnection? _peerConnection;
  MediaStream? _localStream;
  MediaStream? _remoteStream;

  CallSession? _currentCall;
  bool _isMuted = false;
  bool _isSpeakerOn = false;
  bool _isCameraOff = false;

  /// The call the user answered on the phone's own ringing screen. If the app
  /// was closed, the offer arrives moments later via WS replay. HomeScreen
  /// then accepts immediately instead of ringing again.
  String? autoAnswerCallId;
  String? _declinedCallId;

  /// Incoming calls ring on the iPhone's own call screen, not in the app.
  bool usesCallKit = false;

  bool shouldAutoAnswer(CallSession call) =>
      call.state == CallState.ringing &&
      call.callId.toLowerCase() == autoAnswerCallId;

  void answerWhenReady(String callId) {
    autoAnswerCallId = callId.toLowerCase();
    if (_currentCall?.state == CallState.ringing) _notifyState();
  }

  /// Declined on the phone's own screen before the offer arrived. The caller
  /// is told as soon as it does.
  void declineWhenReady(String callId) =>
      _declinedCallId = callId.toLowerCase();

  String? _myPubkey;
  String? _myName;

  final _callStateController = StreamController<CallSession?>.broadcast();
  final _remoteStreamController = StreamController<MediaStream?>.broadcast();

  // Pending ICE candidates collected before remote description is set
  final List<RTCIceCandidate> _pendingCandidates = [];

  // Local candidates already sent — re-sent when the answer arrives, because
  // candidates sent while the receiver's app was killed are lost (the server
  // stores/replays only the call offer, not ICE candidates).
  final List<Map<String, dynamic>> _sentLocalCandidates = [];

  // Rate limiting: track last call offer time per remote pubkey
  final Map<String, DateTime> _lastCallOfferTime = {};

  /// Enough when the phones can reach each other directly. The relay for when
  /// they can't needs a login, which only the server hands out.
  static const stunOnly = <Map<String, dynamic>>[
    {'urls': 'stun:stun.relay.metered.ca:80'},
    {'urls': 'stun:stun.cloudflare.com:3478'},
  ];

  /// Asks the server for the call relay and its temporary login. Wired in
  /// main.dart.
  Future<CallRelay?> Function()? fetchRelay;
  CallRelay? _relay;
  Future<void>? _asking;

  /// A login that expires cuts off the call using it: get a new one in time.
  static const _renewBefore = Duration(hours: 1);

  /// How long a call waits for the relay before it tries without.
  static const _relayWait = Duration(seconds: 4);

  /// What a call started now uses.
  List<Map<String, dynamic>> get iceServers =>
      _relay?.lasts(Duration.zero) == true ? _relay!.servers : stunOnly;

  /// Called after sign-in, so that a call rarely has to wait for it, and before
  /// each call. Does nothing while the login is good for long enough.
  Future<void> refreshRelay() {
    if (_relay?.lasts(_renewBefore) == true) return Future.value();
    return _asking ??= _askForRelay().whenComplete(() => _asking = null);
  }

  Future<void> _askForRelay() async {
    try {
      final relay = await fetchRelay?.call();
      if (relay != null) {
        _relay = relay;
      } else {
        debugPrint('[CALL] the server has no relay');
      }
    } catch (e) {
      debugPrint('[CALL] no relay from the server: $e');
    }
  }

  static Map<String, dynamic> _sdpConstraints({bool video = false}) => {
    'mandatory': {
      'OfferToReceiveAudio': true,
      'OfferToReceiveVideo': video,
    },
    'optional': [],
  };

  CallService({
    required NostrService nostrService,
    required SignalingService signalingService,
  })  : _nostrService = nostrService,
        _signalingService = signalingService;

  Stream<CallSession?> get callStateStream => _callStateController.stream;
  Stream<MediaStream?> get remoteStreamStream => _remoteStreamController.stream;
  CallSession? get currentCall => _currentCall;
  bool get isMuted => _isMuted;
  bool get isSpeakerOn => _isSpeakerOn;
  bool get isCameraOff => _isCameraOff;
  MediaStream? get localStream => _localStream;
  MediaStream? get remoteStream => _remoteStream;
  bool get hasActiveCall => _currentCall != null &&
      (_currentCall!.state == CallState.calling ||
          _currentCall!.state == CallState.ringing ||
          _currentCall!.state == CallState.connected);

  /// Send a call signal via WebSocket signaling server.
  ///
  /// What sets up the sound and picture is sealed for the other person. It
  /// contains the fingerprint each phone checks the other by: a server that
  /// could change it could sit in between and listen.
  Future<void> _sendSignal(
      String recipientPubkey, Map<String, dynamic> payload) {
    // One after the other, or the sealing could mix up their order.
    return _sending = _sending.then((_) async {
      try {
        final secret = {
          for (final e in payload.entries)
            if (_sealedFields.contains(e.key)) e.key: e.value
        };
        final open = {
          for (final e in payload.entries)
            if (!_sealedFields.contains(e.key)) e.key: e.value,
          'recipientPubkey': recipientPubkey,
        };
        if (secret.isNotEmpty) {
          open['sealed'] = await _cipher.seal(
            privateKey: _myPrivateKey!,
            recipient: recipientPubkey,
            messageId: payload['callId'] as String,
            type: payload['__type'] as String,
            content: jsonEncode(secret),
          );
        }
        _signalingService.send(open);
      } catch (e) {
        debugPrint('[CALL] could not send ${payload['__type']}: $e');
      }
    });
  }

  static const _sealedFields = {
    'sdp', 'sdpType', 'candidate', 'sdpMid', 'sdpMLineIndex', 'attempt',
  };
  static const _sealedTypes = {
    'call_offer', 'call_answer', 'call_ice', 'call_restart',
  };
  final _cipher = MessageCipher();
  String? _myPrivateKey;
  Future<void> _sending = Future.value();
  Future<void> _receiving = Future.value();

  /// Null if it isn't from the person it should be from, or was changed.
  Future<Map<String, dynamic>?> _open(Map<String, dynamic> payload) async {
    final type = (payload['__type'] ?? payload['type']) as String? ?? '';
    final sender = payload['senderPubkey'] as String? ?? '';
    final call = _currentCall;
    if (type != 'call_offer' && call != null && sender != call.remotePubkey) {
      return null;
    }
    if (!_sealedTypes.contains(type)) return payload;
    final opened = await _cipher.open(
      privateKey: _myPrivateKey!,
      me: _myPubkey!,
      sender: sender,
      messageId: payload['callId'] as String,
      data: payload['sealed'] as String,
    );
    if (opened.type != type) return null;
    return {
      for (final e in payload.entries)
        if (!_sealedFields.contains(e.key)) e.key: e.value,
      ...jsonDecode(opened.content) as Map<String, dynamic>,
    };
  }

  /// Wired in main.dart to persist call logs to the database.
  void Function(CallLog log)? onCallLogged;

  // Replaced in tests, which have no microphone or network.
  Future<RTCPeerConnection> Function(Map<String, dynamic>) newConnection =
      createPeerConnection;
  Future<MediaStream> Function(Map<String, dynamic>) getMedia =
      (wanted) => navigator.mediaDevices.getUserMedia(wanted);

  void setMyKeys({required String publicKey, required String privateKey}) {
    _myPubkey = publicKey;
    _myPrivateKey = privateKey;
  }

  void setMyName(String? name) => _myName = name;

  // ── Outgoing call ────────────────────────────────────────────────────────

  /// Wired to PeerSettingsService in main.dart.
  bool Function(String pubkey)? isBlocked;

  /// Asks for the microphone (and camera), explaining if they're blocked.
  /// Wired in main.dart.
  Future<bool> Function({required bool video})? ensureMediaAccess;

  /// Returns null on success, or an error string if the call can't be started.
  Future<String?> startCall(String remotePubkey, {String? remoteName, bool isVideo = false}) async {
    if (isBlocked?.call(remotePubkey) == true) {
      return 'You blocked this person. Unblock them to call.';
    }
    if (hasActiveCall) return null;
    if (_myPubkey != null && remotePubkey == _myPubkey) return null;
    if (!_signalingService.isConnected) return 'Not connected to server — please wait a moment and try again';
    if (await ensureMediaAccess?.call(video: isVideo) == false) {
      return isVideo
          ? 'Video calls need the microphone and camera.'
          : 'Calls need the microphone.';
    }
    if (hasActiveCall) return null; // one came in while we were asking

    final callId = _uuid.v4();
    _currentCall = CallSession(
      callId: callId,
      remotePubkey: remotePubkey,
      remoteName: remoteName,
      direction: CallDirection.outgoing,
      state: CallState.calling,
      startedAt: DateTime.now(),
      isVideo: isVideo,
    );
    _notifyState();

    await _setupPeerConnection();
    if (_peerConnection == null) return null; // hung up meanwhile
    try {
      await _startLocalStream(isVideo: isVideo);
    } catch (e) {
      debugPrint('[CALL] no microphone/camera: $e');
      await _endCallLocally(reason: 'no_media');
      return isVideo
          ? 'Couldn\'t use the microphone or camera.'
          : 'Couldn\'t use the microphone.';
    }

    // Capture local ref — _endCallLocally may null this out concurrently
    final pc = _peerConnection;
    if (pc == null) return null;

    // Create WebRTC offer
    final offer = await pc.createOffer(_sdpConstraints(video: isVideo));
    await pc.setLocalDescription(offer);

    // Send offer to remote — WebSocket first, Nostr fallback
    await _sendSignal(remotePubkey, {
      '__type': 'call_offer',
      'callId': callId,
      'sdp': offer.sdp,
      'sdpType': offer.type,
      'callerName': _myName ?? '',
      'isVideo': isVideo,
    });

    // No client-side push here: the signaling server sends the call push
    // itself when it routes/stores the offer — sending both produced
    // duplicate incoming-call notifications.

    // Auto-timeout after 60 seconds if no answer
    Timer(const Duration(seconds: 60), () {
      if (_currentCall?.callId == callId &&
          _currentCall?.state == CallState.calling) {
        _endCallLocally(reason: 'no_answer');
      }
    });
    return null;
  }

  // ── Incoming call ────────────────────────────────────────────────────────

  Future<void> handleIncomingOffer({
    required String callId,
    required String callerPubkey,
    required String? callerName,
    required String sdp,
    required String sdpType,
    bool isVideo = false,
  }) async {
    if (isBlocked?.call(callerPubkey) == true) return;
    if (callId.toLowerCase() == _declinedCallId) {
      _declinedCallId = null;
      await _sendSignal(
          callerPubkey, {'__type': 'call_declined', 'callId': callId});
      return;
    }

    // Rate limit: ignore repeated offers from the same caller within 5 seconds
    // (prevents duplicate delivery spam, but allows quick re-dial)
    final lastOffer = _lastCallOfferTime[callerPubkey];
    if (lastOffer != null && DateTime.now().difference(lastOffer).inSeconds < 5) return;
    _lastCallOfferTime[callerPubkey] = DateTime.now();

    if (hasActiveCall) {
      // Already in a call — send busy signal
      await _sendSignal(callerPubkey, {'__type': 'call_busy', 'callId': callId});
      return;
    }

    _currentCall = CallSession(
      callId: callId,
      remotePubkey: callerPubkey,
      remoteName: callerName,
      direction: CallDirection.incoming,
      state: CallState.ringing,
      startedAt: DateTime.now(),
      isVideo: isVideo,
    );
    _notifyState();

    await _setupPeerConnection();
    if (_peerConnection == null) return; // they hung up meanwhile
    try {
      await _startLocalStream(isVideo: isVideo);
    } catch (e) {
      // Keep ringing; acceptCall asks again once the user answers.
      debugPrint('[CALL] no microphone/camera yet: $e');
    }

    // Capture local ref — _endCallLocally may null this out concurrently
    final pc = _peerConnection;
    if (pc == null) return;

    // Set remote description from offer
    await pc.setRemoteDescription(
      RTCSessionDescription(sdp, sdpType),
    );

    // Flush any ICE candidates that arrived before the offer
    debugPrint('[CALL] offer handled, flushing ${_pendingCandidates.length} queued candidates');
    for (final candidate in _pendingCandidates) {
      try {
        await pc.addCandidate(candidate);
      } catch (e) {
        debugPrint('[CALL] flush addCandidate failed: $e');
      }
    }
    _pendingCandidates.clear();
  }

  /// Answers the ringing call. It keeps ringing if there's no microphone.
  Future<void> acceptCall() async {
    final call = _currentCall;
    if (call == null || call.state != CallState.ringing) {
      debugPrint('[CALL] acceptCall skipped: state=${call?.state}');
      return;
    }

    // Cold-start race: auto-answer can fire while handleIncomingOffer is
    // still setting up. The peer connection existing isn't enough — the
    // REMOTE OFFER must be installed before createAnswer is legal. Wait
    // for that exact condition (observed gaps of 150-350ms on device).
    RTCPeerConnection? pc;
    var ready = false;
    for (var i = 0; i < 20 && _currentCall?.callId == call.callId; i++) {
      pc = _peerConnection;
      if (pc != null && (await pc.getRemoteDescription()) != null) {
        ready = true;
        break;
      }
      debugPrint('[CALL] acceptCall waiting for remote offer…');
      await Future.delayed(const Duration(milliseconds: 300));
    }
    if (!ready || pc == null) {
      debugPrint('[CALL] acceptCall gave up: remote offer never installed');
      return;
    }

    if (_localStream == null && !await _startMediaForAnswer(call)) return;

    try {
      final answer = await pc.createAnswer(_sdpConstraints(video: call.isVideo));
      await pc.setLocalDescription(answer);
      debugPrint('[CALL] answer created');

      call.state = CallState.connected;
      _waitForConnection(call);
      _notifyState();

      // The answer must survive a cold start (accepted from the killed-app
      // ringing UI): the WS may still be handshaking. Retry until it's up.
      var sent = false;
      for (var i = 0; i < 6 && !sent; i++) {
        if (_signalingService.isConnected) {
          await _sendSignal(call.remotePubkey, {
            '__type': 'call_answer',
            'callId': call.callId,
            'sdp': answer.sdp,
            'sdpType': answer.type,
          });
          sent = true;
          debugPrint('[CALL] answer sent (attempt ${i + 1})');
        } else {
          debugPrint('[CALL] WS not ready for answer — retrying');
          await Future.delayed(const Duration(seconds: 2));
        }
      }
      if (!sent) debugPrint('[CALL] answer NEVER sent — WS never connected');
    } catch (e) {
      debugPrint('[CALL] acceptCall failed: $e');
    }
  }

  /// Getting the microphone failed while it rang: ask now. A video call is
  /// answered with voice only if just the camera is missing.
  Future<bool> _startMediaForAnswer(CallSession call) async {
    if (await ensureMediaAccess?.call(video: false) == false) return false;
    for (final video in [if (call.isVideo) true, false]) {
      if (_currentCall?.callId != call.callId) return false; // they hung up
      try {
        await _startLocalStream(isVideo: video);
        return true;
      } catch (e) {
        debugPrint('[CALL] media for answer failed (video=$video): $e');
      }
    }
    return false;
  }

  Future<void> declineCall() async {
    final call = _currentCall;
    if (call == null) return;

    await _sendSignal(call.remotePubkey, {'__type': 'call_declined', 'callId': call.callId});
    await _endCallLocally(reason: 'declined');
  }

  // ── Handle signals from remote ───────────────────────────────────────────

  /// Everything about calls that arrives from the server.
  Future<void> handleSignal(Map<String, dynamic> payload) {
    return _receiving = _receiving.then((_) async {
      try {
        final opened = await _open(payload);
        if (opened != null) _handleOpened(opened);
      } catch (e) {
        debugPrint('[CALL] ignored a call message: $e');
      }
    });
  }

  void _handleOpened(Map<String, dynamic> payload) {
    final type = (payload['__type'] ?? payload['type']) as String? ?? '';
    final callId = payload['callId'] as String? ?? '';
    final sdp = payload['sdp'] as String? ?? '';
    switch (type) {
      case 'call_offer':
        handleIncomingOffer(
          callId: callId,
          callerPubkey: payload['senderPubkey'] as String? ?? '',
          callerName: payload['callerName'] as String?,
          sdp: sdp,
          sdpType: payload['sdpType'] as String? ?? 'offer',
          isVideo: payload['isVideo'] as bool? ?? false,
        );
      case 'call_answer':
        handleCallAnswer(
          callId: callId,
          sdp: sdp,
          sdpType: payload['sdpType'] as String? ?? 'answer',
        );
      case 'call_restart':
        handleRestart(
          callId: callId,
          attempt: payload['attempt'] as int? ?? 0,
          sdp: sdp,
          sdpType: payload['sdpType'] as String? ?? '',
        );
      case 'call_ice':
        handleIceCandidate(
          callId: callId,
          candidate: payload['candidate'] as String? ?? '',
          sdpMid: payload['sdpMid'] as String? ?? '',
          sdpMLineIndex: payload['sdpMLineIndex'] as int? ?? 0,
        );
      case 'call_ended':
        handleCallEnded(callId);
      case 'call_declined':
        handleCallDeclined(callId);
      case 'call_busy':
        handleCallBusy(callId);
    }
  }

  Future<void> handleCallAnswer({
    required String callId,
    required String sdp,
    required String sdpType,
  }) async {
    final call = _currentCall;
    if (call == null || call.callId != callId) return;

    final pc = _peerConnection;
    if (pc == null) return;

    debugPrint('[CALL] answer received for ${call.callId}, setting remote description');
    await pc.setRemoteDescription(
      RTCSessionDescription(sdp, sdpType),
    );

    debugPrint('[CALL] flushing ${_pendingCandidates.length} queued candidates');
    for (final candidate in _pendingCandidates) {
      try {
        await pc.addCandidate(candidate);
      } catch (e) {
        debugPrint('[CALL] flush addCandidate failed: $e');
      }
    }
    _pendingCandidates.clear();

    // Receiver answered from a killed app: candidates we sent during ringing
    // never reached them (WS was down; server replays only the offer).
    // Re-send them all — duplicates are harmless to WebRTC.
    debugPrint('[CALL] re-sending ${_sentLocalCandidates.length} local candidates');
    for (final payload in List<Map<String, dynamic>>.of(_sentLocalCandidates)) {
      await _sendSignal(call.remotePubkey, payload);
    }

    call.state = CallState.connected;
    _waitForConnection(call);
    _notifyState();
  }

  Future<void> handleIceCandidate({
    required String callId,
    required String candidate,
    required String sdpMid,
    required int sdpMLineIndex,
  }) async {
    // Drop candidates that don't belong to the current call — late stragglers
    // from an ended call must never be queued, or they get flushed into the
    // NEXT call's peer connection and poison its ICE negotiation.
    if (_currentCall == null || _currentCall!.callId != callId) {
      debugPrint('[CALL] ice: dropped candidate for stale call $callId');
      return;
    }
    final iceCandidate = RTCIceCandidate(candidate, sdpMid, sdpMLineIndex);
    if (_peerConnection != null &&
        await _peerConnection!.getRemoteDescription() != null) {
      try {
        await _peerConnection!.addCandidate(iceCandidate);
      } catch (e) {
        debugPrint('[CALL] ice: addCandidate failed: $e');
      }
    } else {
      // Queue until remote description is set
      _pendingCandidates.add(iceCandidate);
      debugPrint('[CALL] ice: queued candidate (remote description not set yet)');
    }
  }

  Future<void> handleCallEnded(String callId) async {
    final call = _currentCall;
    if (call?.callId == callId) {
      // The phone that answered first also gives up first.
      final never =
          call!.state == CallState.connected && call.connectedAt == null;
      await _endCallLocally(reason: never ? 'not_connected' : 'remote_ended');
    }
  }

  Future<void> handleCallDeclined(String callId) async {
    if (_currentCall?.callId == callId) {
      await _endCallLocally(reason: 'declined');
    }
  }

  Future<void> handleCallBusy(String callId) async {
    if (_currentCall?.callId == callId) {
      await _endCallLocally(reason: 'busy');
    }
  }

  // ── Active call controls ─────────────────────────────────────────────────

  Future<void> endCall() async {
    final call = _currentCall;
    if (call == null) return;

    await _sendSignal(call.remotePubkey, {'__type': 'call_ended', 'callId': call.callId});
    await _endCallLocally(reason: 'local_ended');
  }

  void toggleMute() {
    _isMuted = !_isMuted;
    _localStream?.getAudioTracks().forEach((track) {
      track.enabled = !_isMuted;
    });
    _notifyState();
  }

  void toggleSpeaker() {
    _isSpeakerOn = !_isSpeakerOn;
    MediaStreamTrack? audioTrack =
        _remoteStream?.getAudioTracks().isNotEmpty == true
            ? _remoteStream!.getAudioTracks().first
            : null;
    if (audioTrack != null) {
      Helper.setSpeakerphoneOn(_isSpeakerOn);
    }
    _notifyState();
  }

  // ── Internal ─────────────────────────────────────────────────────────────

  Future<void> _setupPeerConnection() async {
    _sentLocalCandidates.clear();
    final started = _currentCall;
    await refreshRelay().timeout(_relayWait, onTimeout: () {});
    if (!identical(_currentCall, started) || started?.state == CallState.ended) {
      return; // hung up meanwhile
    }
    final pc = await newConnection({'iceServers': iceServers});
    _peerConnection = pc;

    pc.onIceCandidate = (candidate) async {
      final call = _currentCall;
      if (call == null) return;
      final payload = {
        '__type': 'call_ice',
        'callId': call.callId,
        'candidate': candidate.candidate,
        'sdpMid': candidate.sdpMid,
        'sdpMLineIndex': candidate.sdpMLineIndex,
      };
      // Cache for re-send: if the receiver's app was killed, candidates sent
      // now are lost (server replays only the offer). They're re-sent when
      // the answer arrives — see handleCallAnswer.
      _sentLocalCandidates.add(payload);
      await _sendSignal(call.remotePubkey, payload);
    };

    pc.onTrack = (event) {
      if (event.streams.isNotEmpty) {
        _remoteStream = event.streams[0];
        _remoteStreamController.add(_remoteStream);
      }
    };

    _peerConnection!.onConnectionState = (state) {
      debugPrint('[CALL] connection state: $state');
      final call = _currentCall;
      if (call == null || !identical(pc, _peerConnection)) return;
      switch (state) {
        case RTCPeerConnectionState.RTCPeerConnectionStateConnected:
          _connectionBack(call);
        case RTCPeerConnectionState.RTCPeerConnectionStateFailed:
        case RTCPeerConnectionState.RTCPeerConnectionStateDisconnected:
          _connectionLost(call);
        default:
      }
    };
  }

  // ── Dropped connection ───────────────────────────────────────────────────

  /// How long a dropped call may take to come back.
  static const reconnectFor = Duration(seconds: 45);

  /// A new try cancels the one before, so each gets time to succeed. On a slow
  /// phone or network, the answer alone can take several seconds.
  static const _tryFor = Duration(seconds: 10);
  Timer? _giveUpTimer;
  Timer? _restartTimer;
  int _restarts = 0;

  void _connectionLost(CallSession call) {
    if (call.state != CallState.connected || call.reconnecting) return;
    call.reconnecting = true;
    _notifyState();
    if (call.connectedAt != null) _giveUpLater(call);
    // Short drops heal by themselves. After a change of network they can't:
    // the two phones have to tell each other their new addresses. Only the
    // caller starts that, so that they don't both do it at once.
    if (call.direction != CallDirection.outgoing) return;
    _restartTimer = Timer(const Duration(seconds: 2), () => _tryRestart(call));
  }

  /// It was answered, but the phones may not find a way to each other.
  void _waitForConnection(CallSession call) {
    if (call.connectedAt == null) _giveUpLater(call);
  }

  void _giveUpLater(CallSession call) {
    _giveUpTimer?.cancel();
    _giveUpTimer = Timer(reconnectFor, () async {
      await _sendSignal(call.remotePubkey,
          {'__type': 'call_ended', 'callId': call.callId});
      await _endCallLocally(
          reason: call.connectedAt == null ? 'not_connected' : 'connection_failed');
    });
  }

  /// Caller only: starts a try now, and the next one if this doesn't help.
  void _tryRestart(CallSession call) {
    _restartTimer?.cancel();
    if (call.reconnecting) {
      _restartTimer = Timer(
          _signalingService.isConnected ? _tryFor : const Duration(seconds: 2),
          () => _tryRestart(call));
    }
    _restartConnection(call);
  }

  /// The line to the server is back. Tries made while it was gone never
  /// arrived, so don't wait for the next one.
  void serverBack() {
    final call = _currentCall;
    if (call == null || !call.reconnecting) return;
    if (call.direction == CallDirection.outgoing) {
      _tryRestart(call);
    } else {
      _sendSignal(call.remotePubkey, {
        '__type': 'call_restart',
        'callId': call.callId,
        'attempt': 0,
        'sdp': '',
        'sdpType': 'ready', // the caller can try again now
      });
    }
  }

  void _connectionBack(CallSession call) {
    _stopReconnecting();
    if (call.connectedAt != null && !call.reconnecting) return;
    call.connectedAt ??= clock.now();
    call.reconnecting = false;
    _notifyState();
  }

  void _stopReconnecting() {
    _giveUpTimer?.cancel();
    _restartTimer?.cancel();
  }

  Future<void> _restartConnection(CallSession call) async {
    final pc = _peerConnection;
    if (pc == null || !_signalingService.isConnected) return;
    try {
      final attempt = ++_restarts;
      final constraints = _sdpConstraints(video: call.isVideo);
      (constraints['mandatory'] as Map)['IceRestart'] = true;
      final offer = await pc.createOffer(constraints);
      await pc.setLocalDescription(offer);
      await _sendSignal(call.remotePubkey, {
        '__type': 'call_restart',
        'callId': call.callId,
        'attempt': attempt,
        'sdp': offer.sdp,
        'sdpType': offer.type,
      });
    } catch (e) {
      debugPrint('[CALL] restart failed: $e');
    }
  }

  /// The caller's new addresses, or the answer to mine.
  Future<void> handleRestart({
    required String callId,
    required int attempt,
    required String sdp,
    required String sdpType,
  }) async {
    final call = _currentCall;
    final pc = _peerConnection;
    if (call == null ||
        pc == null ||
        call.callId != callId ||
        call.state != CallState.connected) {
      return;
    }
    if (sdpType == 'ready') {
      if (call.direction == CallDirection.outgoing) _tryRestart(call);
      return;
    }
    final isOffer = sdpType == 'offer';
    if (isOffer == (call.direction == CallDirection.outgoing)) return;
    if (!isOffer && attempt != _restarts) return; // to an earlier try
    try {
      await pc.setRemoteDescription(RTCSessionDescription(sdp, sdpType));
      if (!isOffer) return;
      final answer = await pc.createAnswer(_sdpConstraints(video: call.isVideo));
      await pc.setLocalDescription(answer);
      await _sendSignal(call.remotePubkey, {
        '__type': 'call_restart',
        'callId': callId,
        'attempt': attempt,
        'sdp': answer.sdp,
        'sdpType': answer.type,
      });
    } catch (e) {
      debugPrint('[CALL] restart failed: $e');
    }
  }

  Future<void> _startLocalStream({bool isVideo = false}) async {
    _localStream = await getMedia({
      'audio': true,
      'video': isVideo
          ? {'facingMode': 'user', 'width': {'ideal': 640}, 'height': {'ideal': 480}}
          : false,
    });

    final pc = _peerConnection;
    final stream = _localStream;
    if (pc == null || stream == null) return;

    for (final track in stream.getTracks()) {
      await pc.addTrack(track, stream);
    }
  }

  void toggleCamera() {
    if (_currentCall?.isVideo != true) return;
    _isCameraOff = !_isCameraOff;
    _localStream?.getVideoTracks().forEach((t) => t.enabled = !_isCameraOff);
    _notifyState();
  }

  Future<void> switchCamera() async {
    final videoTrack = _localStream?.getVideoTracks().firstOrNull;
    if (videoTrack != null) {
      await Helper.switchCamera(videoTrack);
    }
  }

  Future<void> _endCallLocally({required String reason}) async {
    final call = _currentCall;
    if (call?.state == CallState.ended) return; // already on its way out
    _stopReconnecting();
    _restarts = 0;

    // Log the call before clearing state
    if (call != null && reason != 'disposed') {
      final status = _resolveStatus(call, reason);
      final duration = call.connectedAt != null
          ? clock.now().difference(call.connectedAt!).inSeconds
          : 0;
      onCallLogged?.call(CallLog(
        id: call.callId,
        remotePubkey: call.remotePubkey,
        remoteName: call.remoteName,
        direction: call.direction == CallDirection.incoming ? 'incoming' : 'outgoing',
        status: status,
        startedAt: call.startedAt.millisecondsSinceEpoch ~/ 1000,
        duration: duration,
      ));
    }

    call
      ?..endReason = reason
      ..reconnecting = false
      ..state = CallState.ended;
    _notifyState();

    // Stale candidate queues must not leak into the next call's connection.
    _pendingCandidates.clear();
    _sentLocalCandidates.clear();

    await _peerConnection?.close();
    _peerConnection = null;

    _localStream?.getTracks().forEach((t) => t.stop());
    _localStream?.dispose();
    _localStream = null;

    _remoteStream?.dispose();
    _remoteStream = null;
    _remoteStreamController.add(null);

    _pendingCandidates.clear();
    _isMuted = false;
    _isSpeakerOn = false;
    _isCameraOff = false;
    // Clear rate limit so a re-dial works immediately after a call ends
    if (call != null) _lastCallOfferTime.remove(call.remotePubkey);

    // Small delay so UI can show ended state, then clear
    await Future.delayed(const Duration(milliseconds: 500));
    if (!identical(_currentCall, call)) return; // the next call has begun
    _currentCall = null;
    _notifyState();
  }

  String _resolveStatus(CallSession call, String reason) {
    if (call.state == CallState.connected && call.connectedAt == null) {
      return 'failed'; // answered, but nobody heard anything
    }
    if (call.state == CallState.connected || reason == 'local_ended' || reason == 'remote_ended') {
      return 'answered';
    }
    if (reason == 'declined') return 'declined';
    if (reason == 'no_answer') return 'no_answer';
    if (call.direction == CallDirection.incoming) return 'missed';
    return 'no_answer';
  }

  void _notifyState() => _callStateController.add(_currentCall);

  Future<void> dispose() async {
    await _endCallLocally(reason: 'disposed');
    await _callStateController.close();
    await _remoteStreamController.close();
  }
}
