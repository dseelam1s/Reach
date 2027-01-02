import 'package:flutter/material.dart';

import 'package:bitchat_messenger/core/read_receipts.dart';
import 'package:bitchat_messenger/core/theme.dart';

// Small pieces the screens of design/wireframes.html have in common.

const _personColors = [
  Color(0xFF7C3AED), Color(0xFF0E7490), Color(0xFFDB2777), //
  Color(0xFFC2410C), Color(0xFF15803D), Color(0xFF475569),
  Color(0xFF2563EB), Color(0xFFA16207), Color(0xFFBE123C),
  Color(0xFF4338CA),
];

/// The colour of a person or group. The same one on every screen.
Color personColor(String id) {
  var hash = 0;
  for (final unit in id.codeUnits) {
    hash = (hash * 31 + unit) & 0x7FFFFFFF;
  }
  return _personColors[hash % _personColors.length];
}

/// A [personColor] for names on a dark bubble, where it would be too dim.
Color personTextColor(String id, {required bool isDark}) {
  final color = personColor(id);
  return isDark ? Color.lerp(color, Colors.white, 0.55)! : color;
}

/// What a pill or banner is about: blue for Bluetooth and information, green
/// for done, amber for waiting and warnings, grey for remarks.
enum Tone {
  blue(
    Color(0xFFDBEAFE),
    Color(0xFF0A4FC0),
    Color(0xFF12305E),
    Color(0xFFBFDBFE),
  ),
  green(
    Color(0xFFDCFCE7),
    Color(0xFF166534),
    Color(0xFF052E16),
    Color(0xFFBBF7D0),
  ),
  amber(
    Color(0xFFFEF3C7),
    Color(0xFF7C4A03),
    Color(0xFF451A03),
    Color(0xFFFDE68A),
  ),
  grey(
    Color(0xFFE5EAF2),
    Color(0xFF52637A),
    Color(0xFF1B3158),
    Color(0xFFBCCBE2),
  );

  const Tone(this._ground, this._text, this._darkGround, this._darkText);
  final Color _ground, _text, _darkGround, _darkText;

  static bool _isDark(BuildContext context) =>
      Theme.of(context).brightness == Brightness.dark;
  Color ground(BuildContext context) =>
      _isDark(context) ? _darkGround : _ground;
  Color text(BuildContext context) => _isDark(context) ? _darkText : _text;
}

class Pill extends StatelessWidget {
  const Pill(this.text, {super.key, this.tone = Tone.grey, this.icon});

  final String text;
  final Tone tone;
  final IconData? icon;

  @override
  Widget build(BuildContext context) {
    final color = tone.text(context);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
      decoration: BoxDecoration(
        color: tone.ground(context),
        borderRadius: BorderRadius.circular(999),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[
            Icon(icon, size: 12, color: color),
            const SizedBox(width: 4),
          ],
          Flexible(
            child: Text(
              text,
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 11,
                height: 1.25,
                fontWeight: FontWeight.w700,
                color: color,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// How far a message I sent has come. Each step is only shown once it has
/// really happened.
class MessageTicks extends StatelessWidget {
  const MessageTicks(this.status, {super.key, this.size = 15});

  /// pending, sent, delivered, read or failed.
  final String status;
  final double size;

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final grey = isDark ? AppColors.darkTextMuted : AppColors.textMuted;
    return ValueListenableBuilder(
      valueListenable: ReadReceipts.enabled,
      builder: (_, receipts, __) {
        final (icon, color, label) = switch (status) {
          'sent' => (Icons.done, grey, 'Sent'),
          'read' when receipts => (
            Icons.done_all,
            isDark ? const Color(0xFF60A5FA) : AppColors.primary,
            'Read',
          ),
          'delivered' || 'read' => (Icons.done_all, grey, 'Delivered'),
          'failed' => (Icons.error_outline, AppColors.error, 'Not sent'),
          _ => (
            Icons.schedule,
            isDark ? const Color(0xFFFBBF24) : AppColors.fire,
            'Not sent yet',
          ),
        };
        return Icon(icon, size: size, color: color, semanticLabel: label);
      },
    );
  }
}
