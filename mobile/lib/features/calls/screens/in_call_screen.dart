import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:bitchat_messenger/features/calls/screens/call_look.dart';
import 'package:bitchat_messenger/features/calls/services/call_service.dart';

class InCallScreen extends StatefulWidget {
  final CallService callService;

  const InCallScreen({super.key, required this.callService});

  @override
  State<InCallScreen> createState() => _InCallScreenState();
}

class _InCallScreenState extends State<InCallScreen> {
  StreamSubscription? _callSub;
  StreamSubscription? _remoteStreamSub;
  Timer? _durationTimer;
  Duration _elapsed = Duration.zero;

  final RTCVideoRenderer _localRenderer = RTCVideoRenderer();
  final RTCVideoRenderer _remoteRenderer = RTCVideoRenderer();
  bool _renderersInit = false;

  @override
  void initState() {
    super.initState();

    _callSub = widget.callService.callStateStream.listen((session) {
      if (!mounted) return;
      if (session == null || session.state == CallState.ended) {
        final why = session == null ? null : callEndText(session);
        if (why != null) {
          ScaffoldMessenger.of(context)
              .showSnackBar(SnackBar(content: Text(why)));
        }
        Navigator.of(context).pop();
        return;
      }
      setState(() {});
    });

    _durationTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;
      final call = widget.callService.currentCall;
      if (call?.connectedAt != null) {
        setState(() {
          _elapsed = DateTime.now().difference(call!.connectedAt!);
        });
      }
    });

    final call = widget.callService.currentCall;
    if (call?.isVideo == true) {
      _initRenderers();
    }
  }

  Future<void> _initRenderers() async {
    await _localRenderer.initialize();
    await _remoteRenderer.initialize();
    _renderersInit = true;

    _localRenderer.srcObject = widget.callService.localStream;

    // If remote stream is already available
    final remote = widget.callService.remoteStream;
    if (remote != null) {
      _remoteRenderer.srcObject = remote;
    }

    // Listen for remote stream arriving after init
    _remoteStreamSub = widget.callService.remoteStreamStream.listen((stream) {
      if (!mounted) return;
      _remoteRenderer.srcObject = stream;
      setState(() {});
    });

    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _callSub?.cancel();
    _remoteStreamSub?.cancel();
    _durationTimer?.cancel();
    if (_renderersInit) {
      _localRenderer.dispose();
      _remoteRenderer.dispose();
    }
    super.dispose();
  }

  String _status(CallSession call) => switch (call.state) {
        CallState.connected when call.connectedAt == null => 'Connecting…',
        _ when call.reconnecting => 'Reconnecting…',
        CallState.connected => '${callTime(_elapsed)} · Internet',
        _ when call.direction == CallDirection.outgoing => 'Calling…',
        _ => 'Connecting…',
      };

  @override
  Widget build(BuildContext context) {
    final call = widget.callService.currentCall;
    if (call == null) return const Scaffold(backgroundColor: Color(0xFF071D3A));

    // Their picture isn't here yet: show who it is, not a black screen.
    if (call.isVideo && _remoteRenderer.srcObject != null) {
      return _buildVideoCall(call);
    }
    return CallPage(
      call: call,
      status: _status(call),
      note: call.state != CallState.connected || call.connectedAt == null
          ? null
          : call.reconnecting
              ? 'The internet dropped. Stay on the call, Reach is trying to '
                  'get it back.'
              : 'If the internet drops, Reach will say so\nand try to '
                  'reconnect.',
      buttons: call.isVideo ? _videoButtons() : _voiceButtons(),
    );
  }

  Widget _muteButton() {
    final muted = widget.callService.isMuted;
    return CallButton(
      icon: muted ? Icons.mic_off : Icons.mic,
      label: muted ? 'Unmute' : 'Mute',
      on: muted,
      onTap: () {
        widget.callService.toggleMute();
        setState(() {});
      },
    );
  }

  List<Widget> _voiceButtons() => [
        _muteButton(),
        CallButton(
          icon: Icons.volume_up,
          label: 'Speaker',
          on: widget.callService.isSpeakerOn,
          onTap: () {
            widget.callService.toggleSpeaker();
            setState(() {});
          },
        ),
        CallButton.end(onTap: widget.callService.endCall),
      ];

  List<Widget> _videoButtons() {
    final cameraOff = widget.callService.isCameraOff;
    return [
      _muteButton(),
      CallButton(
        icon: cameraOff ? Icons.videocam_off : Icons.videocam,
        label: cameraOff ? 'Show me' : 'Hide me',
        on: cameraOff,
        onTap: () {
          widget.callService.toggleCamera();
          setState(() {});
        },
      ),
      CallButton(
        icon: Icons.flip_camera_ios,
        label: 'Flip',
        onTap: widget.callService.switchCamera,
      ),
      CallButton.end(onTap: widget.callService.endCall),
    ];
  }

  Widget _buildVideoCall(CallSession call) {
    return Scaffold(
      backgroundColor: Colors.black,
      body: Stack(
        fit: StackFit.expand,
        children: [
          RTCVideoView(
            _remoteRenderer,
            objectFit: RTCVideoViewObjectFit.RTCVideoViewObjectFitCover,
          ),
          // So that the text and buttons can be read on any picture.
          const DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                stops: [0, 0.25, 0.7, 1],
                colors: [
                  Color(0xB3071D3A),
                  Colors.transparent,
                  Colors.transparent,
                  Color(0xCC071D3A),
                ],
              ),
            ),
          ),
          SafeArea(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 28),
              child: Column(
                children: [
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(callName(call),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                    color: Colors.white,
                                    fontSize: 20,
                                    fontWeight: FontWeight.w800)),
                            const SizedBox(height: 2),
                            Text(_status(call),
                                style: const TextStyle(
                                    color: Colors.white, fontSize: 14)),
                            const SizedBox(height: 8),
                            const CallPill(),
                          ],
                        ),
                      ),
                      if (!widget.callService.isCameraOff)
                        ClipRRect(
                          borderRadius: BorderRadius.circular(16),
                          child: SizedBox(
                            width: 100,
                            height: 140,
                            child: RTCVideoView(
                              _localRenderer,
                              mirror: true,
                              objectFit: RTCVideoViewObjectFit
                                  .RTCVideoViewObjectFitCover,
                            ),
                          ),
                        ),
                    ],
                  ),
                  const Spacer(),
                  CallButtons(_videoButtons()),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
