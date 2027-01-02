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

/// A column that fills the screen, and scrolls where it doesn't fit.
class FillOrScroll extends StatelessWidget {
  const FillOrScroll({
    super.key,
    required this.children,
    this.padding = const EdgeInsets.all(20),
  });

  final List<Widget> children; // a Spacer takes the room that is left
  final EdgeInsets padding;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) => SingleChildScrollView(
      child: ConstrainedBox(
        constraints: BoxConstraints(minHeight: box.maxHeight),
        child: IntrinsicHeight(
          child: SafeArea(
            child: Padding(
              padding: padding,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: children,
              ),
            ),
          ),
        ),
      ),
    ),
  );
}

/// One setting: a coloured icon, what it is, how it is set now.
class SettingRow extends StatelessWidget {
  const SettingRow({
    super.key,
    required this.icon,
    required this.color,
    required this.title,
    this.detail,
    this.trailing,
    required this.onTap,
  }) : value = null,
       onChanged = null;

  const SettingRow.toggle({
    super.key,
    required this.icon,
    required this.color,
    required this.title,
    this.detail,
    required bool this.value,
    required ValueChanged<bool> this.onChanged,
  }) : trailing = null,
       onTap = null;

  final IconData icon;
  final Color color;
  final String title;
  final String? detail;
  final Widget? trailing; // instead of the arrow
  final VoidCallback? onTap;
  final bool? value;
  final ValueChanged<bool>? onChanged;

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final grey = isDark ? AppColors.darkTextMuted : AppColors.textMuted;
    final on = value;
    final row = Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      child: Row(
        children: [
          Container(
            width: 38,
            height: 38,
            decoration: BoxDecoration(
              color: color,
              borderRadius: BorderRadius.circular(12),
            ),
            child: Icon(icon, size: 20, color: Colors.white),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: const TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                if (detail != null)
                  Text(
                    detail!,
                    style: TextStyle(fontSize: 12.5, height: 1.35, color: grey),
                  ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          if (on != null)
            Switch(
              value: on,
              onChanged: onChanged,
              activeTrackColor: AppColors.unread,
            )
          else
            trailing ?? Icon(Icons.chevron_right, size: 22, color: grey),
        ],
      ),
    );
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Material(
        color: isDark ? AppColors.darkCard : Colors.white,
        elevation: isDark ? 0 : 1,
        shadowColor: const Color(0x330A2550),
        borderRadius: BorderRadius.circular(15),
        clipBehavior: Clip.antiAlias,
        // Read out as one thing: what it is and whether it is on.
        child: MergeSemantics(
          child: InkWell(
            onTap: on == null ? onTap : () => onChanged!(!on),
            child: row,
          ),
        ),
      ),
    );
  }
}

/// A person in a list: Radar, Clink and blocked people.
class PersonCard extends StatelessWidget {
  const PersonCard({
    super.key,
    required this.avatar,
    required this.name,
    this.detail,
    this.action,
    this.onTap,
  });

  final Widget avatar;
  final String name;
  final String? detail;
  final Widget? action;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Material(
        color: isDark ? AppColors.darkCard : Colors.white,
        elevation: isDark ? 0 : 1,
        shadowColor: const Color(0x330A2550),
        borderRadius: BorderRadius.circular(16),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            child: Row(
              children: [
                avatar,
                const SizedBox(width: 11),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                              fontSize: 15, fontWeight: FontWeight.w700)),
                      if (detail != null)
                        Text(detail!,
                            style: TextStyle(
                                fontSize: 12.5,
                                color: isDark
                                    ? AppColors.darkTextMuted
                                    : AppColors.textMuted)),
                    ],
                  ),
                ),
                if (action != null) ...[const SizedBox(width: 8), action!],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// The small round-ended button on a [PersonCard].
class PillButton extends StatelessWidget {
  const PillButton(this.label,
      {super.key, required this.onPressed, this.soft = false});

  final String label;
  final VoidCallback? onPressed;
  final bool soft; // pale: not the main thing to do

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return FilledButton(
      style: FilledButton.styleFrom(
        minimumSize: const Size(0, 38),
        padding: const EdgeInsets.symmetric(horizontal: 16),
        shape: const StadiumBorder(),
        backgroundColor: soft ? Tone.blue.ground(context) : theme.primaryColor,
        foregroundColor: soft ? Tone.blue.text(context) : Colors.white,
        textStyle: theme.textTheme.labelLarge!
            .copyWith(fontSize: 13, fontWeight: FontWeight.w800),
      ),
      onPressed: onPressed,
      child: Text(label),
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
