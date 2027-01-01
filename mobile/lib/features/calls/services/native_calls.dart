import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_callkit_incoming/entities/entities.dart';
import 'package:flutter_callkit_incoming/flutter_callkit_incoming.dart';
import 'package:uuid/uuid.dart';

import 'package:bitchat_messenger/core/server_service.dart';
import 'package:bitchat_messenger/features/calls/services/call_service.dart';

/// How the phone's own call screen shows a call. Keep the iPhone part in step
/// with CallPush.swift, which shows calls while the app isn't running.
CallKitParams callKitParams(
    {String? callId, String? callerName, bool isVideo = false}) {
  final name = callerName?.trim() ?? '';
  return CallKitParams(
    // The call's own id, so a call that arrives twice rings once.
    id: callId != null && Uuid.isValidUUID(fromString: callId)
        ? callId
        : const Uuid().v4(),
    nameCaller: name.isEmpty ? 'Someone' : name,
    appName: 'Reach',
    handle: 'Reach call',
    type: isVideo ? 1 : 0,
    duration: 45000, // matches server-side PendingCallOffer expiry window
    missedCallNotification: const NotificationParams(showNotification: false),
    android: const AndroidParams(
      isCustomNotification: false,
      isShowLogo: false,
      isShowFullLockedScreen: true,
      ringtonePath: 'system_ringtone_default',
      backgroundColor: '#2544FF',
      actionColor: '#34C759',
      textAccept: 'Answer',
      textDecline: 'Decline',
      incomingCallNotificationChannelName: 'Incoming Calls',
    ),
    ios: const IOSParams(
      iconName: '',
      supportsDTMF: false,
      supportsHolding: false,
      supportsGrouping: false,
      supportsUngrouping: false,
      maximumCallGroups: 1,
      audioSessionMode: 'voiceChat',
    ),
  );
}

/// Shows the phone's own ringing screen for a call push.
Future<void> ringForPush(Map<String, dynamic> data) =>
    FlutterCallkitIncoming.showCallkitIncoming(callKitParams(
      callId: data['callId'] as String?,
      callerName: data['senderName'] as String?,
      isVideo: data['isVideo'] == 'true',
    ));

/// Connects the phone's own call screen with [CallService].
///
/// Android shows it when a push arrives while Reach is closed. An iPhone with
/// call pushes set up uses it for every incoming call, as Apple requires, and
/// for as long as the call lasts.
class NativeCalls {
  NativeCalls(this._calls);
  final CallService _calls;

  StreamSubscription? _events;
  StreamSubscription? _state;
  String _voipToken = '';
  String? _answered;
  String? _ringing;

  static bool get _isIPhone => defaultTargetPlatform == TargetPlatform.iOS;

  Future<void> start() async {
    _events = FlutterCallkitIncoming.onEvent.listen(_onEvent, onError: (_) {});
    _state = _calls.callStateStream.listen(_onCallState);
    try {
      await _readVoipToken();
      // Answered before we were listening: the app was started by it.
      for (final call in await FlutterCallkitIncoming.activeCalls()) {
        if (call.isAccepted) _answer(call.id);
      }
    } catch (e) {
      debugPrint('[CALL] native call screen unavailable: $e');
    }
  }

  Future<void> _readVoipToken() async {
    if (!_isIPhone) return;
    _voipToken = await FlutterCallkitIncoming.getDevicePushTokenVoIP() ?? '';
    _calls.usesCallKit = _voipToken.isNotEmpty;
  }

  /// Tells the server how to reach this iPhone. Call after signing in.
  Future<void> uploadToken() async {
    if (_voipToken.isEmpty) return;
    await ServerService().registerApnsToken(_voipToken);
  }

  CallSession? _current(String id) {
    final call = _calls.currentCall;
    return call?.callId.toLowerCase() == id.toLowerCase() ? call : null;
  }

  Future<void> _onEvent(CallEvent? event) async {
    switch (event) {
      case CallEventActionDidUpdateDevicePushTokenVoip():
        await _readVoipToken();
        await uploadToken();
      case CallEventActionCallAccept():
        _answer(event.callKitParams.id);
      case CallEventActionCallDecline():
        _decline(event.callKitParams.id);
      case CallEventActionCallTimeout():
        _decline(event.id);
      case CallEventActionCallEnded():
        // Hung up on the iPhone's call screen. Android's goes away as soon as
        // the call is answered, so there this says nothing about the call.
        final call = _current(event.callKitParams.id);
        if (_calls.usesCallKit && call?.state == CallState.connected) {
          await _calls.endCall();
        }
      case CallEventActionCallToggleMute():
        if (_current(event.id) != null && event.isMuted != _calls.isMuted) {
          _calls.toggleMute();
        }
      default:
        break;
    }
  }

  void _answer(String id) {
    _answered = id.toLowerCase();
    _calls.answerWhenReady(id);
  }

  void _decline(String id) {
    // The plugin also reports this when we close the screen ourselves.
    if (_answered == id.toLowerCase()) return;
    final call = _current(id);
    if (call == null) {
      _calls.declineWhenReady(id);
    } else if (call.state == CallState.ringing) {
      _calls.declineCall();
    }
  }

  void _onCallState(CallSession? call) {
    if (call == null) {
      _ringing = null;
      FlutterCallkitIncoming.endAllCalls();
      return;
    }
    if (call.direction != CallDirection.incoming) return;
    if (_calls.usesCallKit) {
      // If a push got here first this does nothing: same call, same id.
      if (call.state == CallState.ringing &&
          _ringing != call.callId &&
          _answered != call.callId.toLowerCase()) {
        _ringing = call.callId;
        FlutterCallkitIncoming.showCallkitIncoming(callKitParams(
          callId: call.callId,
          callerName: call.remoteName,
          isVideo: call.isVideo,
        ));
      }
    } else if (call.state == CallState.connected && _ringing != call.callId) {
      // Answered inside the app while Android was ringing too.
      _ringing = call.callId;
      FlutterCallkitIncoming.endAllCalls();
    }
  }

  void dispose() {
    _events?.cancel();
    _state?.cancel();
  }
}
