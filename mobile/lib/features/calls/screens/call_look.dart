import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:bitchat_messenger/core/theme.dart';
import 'package:bitchat_messenger/core/widgets/look.dart';
import 'package:bitchat_messenger/core/widgets/peer_avatar.dart';
import 'package:bitchat_messenger/features/calls/services/call_service.dart';
import 'package:bitchat_messenger/features/contacts/models/contact.dart';

// What the call screens share.

const callGround = LinearGradient(
  begin: Alignment.topCenter,
  end: Alignment.bottomCenter,
  colors: [Color(0xFF0A3D84), Color(0xFF071D3A)],
);

String callName(CallSession call) {
  final name = call.remoteName?.trim() ?? '';
  return name.isNotEmpty ? name : '#${Contact.shortIdFor(call.remotePubkey)}';
}

/// "04:32", or "1:04:32" after an hour.
String callTime(Duration d) {
  String two(int n) => n.toString().padLeft(2, '0');
  final rest = '${two(d.inMinutes.remainder(60))}:'
      '${two(d.inSeconds.remainder(60))}';
  return d.inHours > 0 ? '${d.inHours}:$rest' : rest;
}

/// Why a call ended, if that isn't obvious.
String? callEndText(CallSession call) => switch (call.endReason) {
      'connection_failed' => 'Call ended: the connection was lost',
      'no_answer' => 'No answer',
      'busy' => '${callName(call)} is on another call',
      'declined' when call.direction == CallDirection.outgoing =>
        'Call declined',
      _ => null,
    };

/// A person in the middle and round buttons at the bottom, on dark blue.
class CallPage extends StatelessWidget {
  const CallPage({
    super.key,
    required this.call,
    required this.status,
    required this.buttons,
    this.note,
    this.pulse,
  });

  final CallSession call;
  final String status;
  final String? note;
  final List<Widget> buttons;
  final Animation<double>? pulse; // while it rings

  @override
  Widget build(BuildContext context) {
    final name = callName(call);
    Widget avatar = PeerAvatar(
      name: name,
      size: 100,
      bgColor: personColor(call.remotePubkey),
      border: Border.all(color: const Color(0x59FFFFFF), width: 4),
    );
    if (pulse != null && !MediaQuery.disableAnimationsOf(context)) {
      avatar = ScaleTransition(scale: pulse!, child: avatar);
    }
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle.light,
      child: Scaffold(
        backgroundColor: const Color(0xFF071D3A),
        body: DecoratedBox(
          decoration: const BoxDecoration(gradient: callGround),
          child: FillOrScroll(
            padding: const EdgeInsets.fromLTRB(20, 30, 20, 28),
            children: [
              const Center(child: CallPill()),
              const SizedBox(height: 30),
              Center(child: avatar),
              const SizedBox(height: 18),
              Text(name,
                  textAlign: TextAlign.center,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                      fontSize: 27,
                      fontWeight: FontWeight.w800,
                      color: Colors.white)),
              const SizedBox(height: 4),
              Text(status,
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                      fontSize: 15,
                      fontFeatures: [FontFeature.tabularFigures()],
                      color: Color(0xD9FFFFFF))),
              if (note != null) ...[
                const SizedBox(height: 14),
                Text(note!,
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                        fontSize: 12.5,
                        height: 1.5,
                        color: Color(0xB3FFFFFF))),
              ],
              const Spacer(),
              const SizedBox(height: 24),
              CallButtons(buttons),
            ],
          ),
        ),
      ),
    );
  }
}

class CallPill extends StatelessWidget {
  const CallPill({super.key});

  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        decoration: BoxDecoration(
          color: const Color(0x29FFFFFF),
          borderRadius: BorderRadius.circular(999),
        ),
        child: const Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.lock_outline, size: 13, color: Colors.white),
            SizedBox(width: 5),
            // Not "end-to-end": the call setup still passes through the
            // server unsealed.
            Flexible(
              child: Text('Encrypted call',
                  style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                      color: Colors.white)),
            ),
          ],
        ),
      );
}

class CallButtons extends StatelessWidget {
  const CallButtons(this.buttons, {super.key});
  final List<Widget> buttons;

  @override
  Widget build(BuildContext context) => Row(
        mainAxisAlignment: MainAxisAlignment.center,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (final b in buttons)
            Flexible(child: SizedBox(width: 88, child: b)),
        ],
      );
}

class CallButton extends StatelessWidget {
  const CallButton({
    super.key,
    required this.icon,
    required this.label,
    required this.onTap,
    this.color,
    this.on = false,
  });

  const CallButton.end({super.key, required this.onTap, this.label = 'End'})
      : icon = Icons.call_end,
        color = AppColors.error,
        on = false;

  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final Color? color;
  final bool on; // switched on: white, as on the phone's own call screen

  @override
  Widget build(BuildContext context) => Semantics(
        button: true,
        toggled: color == null ? on : null,
        label: label,
        excludeSemantics: true,
        onTap: onTap,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Material(
              color: on ? Colors.white : color ?? const Color(0x33FFFFFF),
              shape: const CircleBorder(),
              clipBehavior: Clip.antiAlias,
              child: InkWell(
                onTap: onTap,
                child: SizedBox.square(
                  dimension: 62,
                  child: Icon(icon,
                      size: 27,
                      color: on ? const Color(0xFF0A3D84) : Colors.white),
                ),
              ),
            ),
            const SizedBox(height: 7),
            Text(label,
                textAlign: TextAlign.center,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 12, color: Colors.white)),
          ],
        ),
      );
}
