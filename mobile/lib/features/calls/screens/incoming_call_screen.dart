import 'dart:async';
import 'package:flutter/material.dart';
import 'package:bitchat_messenger/core/theme.dart';
import 'package:bitchat_messenger/features/calls/services/call_service.dart';
import 'package:bitchat_messenger/features/calls/screens/call_look.dart';
import 'package:bitchat_messenger/features/calls/screens/in_call_screen.dart';

class IncomingCallScreen extends StatefulWidget {
  final CallSession session;
  final CallService callService;

  const IncomingCallScreen({
    super.key,
    required this.session,
    required this.callService,
  });

  @override
  State<IncomingCallScreen> createState() => _IncomingCallScreenState();
}

class _IncomingCallScreenState extends State<IncomingCallScreen>
    with SingleTickerProviderStateMixin {
  late AnimationController _pulseController;
  late Animation<double> _pulseAnimation;
  StreamSubscription? _callSub;
  Timer? _autoDeclineTimer;
  bool _opened = false;

  @override
  void initState() {
    super.initState();
    _pulseController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1200),
    )..repeat(reverse: true);
    _pulseAnimation = Tween<double>(begin: 1.0, end: 1.08).animate(
      CurvedAnimation(parent: _pulseController, curve: Curves.easeInOut),
    );

    // Listen for call state — if caller hangs up while ringing, dismiss
    _callSub = widget.callService.callStateStream.listen((session) {
      if (session == null || session.state == CallState.ended) {
        if (mounted) Navigator.of(context).pop();
      } else if (session.state == CallState.connected) {
        _openCall(); // also when answered on the phone's own ringing screen
      }
    });

    // Handle race: caller may have already hung up before this screen mounted
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final current = widget.callService.currentCall;
      if (current == null || current.state == CallState.ended) {
        Navigator.of(context).pop();
        return;
      }
      // Auto-decline after 45 seconds if user takes no action
      _autoDeclineTimer = Timer(const Duration(seconds: 45), () {
        if (mounted) _decline();
      });
    });
  }

  @override
  void dispose() {
    _pulseController.dispose();
    _callSub?.cancel();
    _autoDeclineTimer?.cancel();
    super.dispose();
  }

  Future<void> _accept() async {
    // If it isn't answered (microphone blocked) this screen stays, so it can
    // be tried again.
    await widget.callService.acceptCall();
  }

  void _openCall() {
    if (!mounted || _opened) return;
    _opened = true;
    Navigator.of(context).pushReplacement(
      MaterialPageRoute(
        builder: (_) => InCallScreen(callService: widget.callService),
      ),
    );
  }

  Future<void> _decline() async {
    await widget.callService.declineCall();
    if (mounted) Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) => CallPage(
        call: widget.session,
        status: widget.session.isVideo
            ? 'Incoming video call'
            : 'Incoming voice call',
        pulse: _pulseAnimation,
        buttons: [
          CallButton.end(label: 'Decline', onTap: _decline),
          const SizedBox(),
          CallButton(
            icon: widget.session.isVideo ? Icons.videocam : Icons.call,
            label: 'Accept',
            color: AppColors.unread,
            onTap: _accept,
          ),
        ],
      );
}
