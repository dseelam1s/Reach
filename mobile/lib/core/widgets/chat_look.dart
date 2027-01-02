import 'dart:async';
import 'dart:io';
import 'dart:ui' show PathMetric;

import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';
import 'package:record/record.dart';

import 'package:bitchat_messenger/core/labels.dart';
import 'package:bitchat_messenger/core/theme.dart';
import 'package:bitchat_messenger/core/widgets/look.dart';
import 'package:bitchat_messenger/core/widgets/permission_ui.dart';
import 'package:bitchat_messenger/features/chat/models/message.dart';

// What one-to-one chats, groups and campfires have in common.

bool _isDark(BuildContext context) =>
    Theme.of(context).brightness == Brightness.dark;

/// The dotted ground behind the messages.
class ChatGround extends StatelessWidget {
  const ChatGround({super.key, required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final isDark = _isDark(context);
    return ColoredBox(
      color: isDark ? AppColors.darkBg : AppColors.surface,
      child: CustomPaint(
        painter: _Dots(
          isDark ? const Color(0xFF15253F) : const Color(0xFFCFDEF2),
        ),
        child: child,
      ),
    );
  }
}

class _Dots extends CustomPainter {
  const _Dots(this.color);
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()..color = color;
    for (var y = 9.0; y < size.height; y += 18) {
      for (var x = 9.0; x < size.width; x += 18) {
        canvas.drawCircle(Offset(x, y), 1.1, paint);
      }
    }
  }

  @override
  bool shouldRepaint(_Dots old) => old.color != color;
}

/// The ground of a message. Waiting ones have a dashed edge: they haven't
/// left this phone.
class ChatBubble extends StatelessWidget {
  const ChatBubble({
    super.key,
    required this.isMe,
    required this.child,
    this.footer,
    this.waiting = false,
    this.isPhoto = false,
  });

  final bool isMe;
  final bool waiting;
  final bool isPhoto;
  final Widget child;
  final Widget? footer;

  @override
  Widget build(BuildContext context) {
    final isDark = _isDark(context);
    const round = Radius.circular(16), tail = Radius.circular(5);
    final shape = BorderRadius.only(
      topLeft: round,
      topRight: round,
      bottomLeft: isMe ? round : tail,
      bottomRight: isMe ? tail : round,
    );
    final color = waiting
        ? (isDark ? AppColors.darkSurface : AppColors.cardHover)
        : isMe
        ? (isDark ? const Color(0xFF1D4378) : const Color(0xFFC9E2FF))
        : (isDark ? AppColors.darkCard : Colors.white);
    final body = Padding(
      padding: isPhoto
          ? const EdgeInsets.fromLTRB(5, 5, 5, 6)
          : const EdgeInsets.fromLTRB(11, 9, 11, 6),
      child: IntrinsicWidth(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            child,
            if (footer != null)
              Padding(
                padding: EdgeInsets.only(
                  top: 3,
                  left: isPhoto ? 5 : 0,
                  right: isPhoto ? 5 : 0,
                ),
                child: Align(alignment: Alignment.centerRight, child: footer),
              ),
          ],
        ),
      ),
    );
    return ConstrainedBox(
      constraints: BoxConstraints(
        maxWidth: MediaQuery.sizeOf(context).width * (isPhoto ? 0.72 : 0.8),
      ),
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: color,
          borderRadius: shape,
          boxShadow: waiting || isDark
              ? null
              : const [
                  BoxShadow(
                    color: Color(0x1F0A2550),
                    blurRadius: 2,
                    offset: Offset(0, 1),
                  ),
                ],
        ),
        child: waiting
            ? CustomPaint(
                foregroundPainter: _DashedEdge(
                  shape,
                  isDark ? const Color(0xFF4A6A99) : const Color(0xFF9DB9DD),
                ),
                child: body,
              )
            : body,
      ),
    );
  }
}

class _DashedEdge extends CustomPainter {
  const _DashedEdge(this.shape, this.color);
  final BorderRadius shape;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.5
      ..color = color;
    final edge = Path()
      ..addRRect(shape.toRRect((Offset.zero & size).deflate(0.75)));
    for (final PathMetric line in edge.computeMetrics()) {
      for (var at = 0.0; at < line.length; at += 8) {
        canvas.drawPath(line.extractPath(at, at + 4.5), paint);
      }
    }
  }

  @override
  bool shouldRepaint(_DashedEdge old) =>
      old.color != color || old.shape != shape;
}

/// Under the text: when, how far it got, and whether it went by Bluetooth.
class BubbleFooter extends StatelessWidget {
  const BubbleFooter({
    super.key,
    required this.timestamp,
    this.status,
    this.viaBluetooth = false,
    this.waitingFor,
  });

  final int timestamp;
  final String? status; // null: not my message
  final bool viaBluetooth;

  /// Set while it can't be sent: "Waiting to send".
  final String? waitingFor;

  @override
  Widget build(BuildContext context) {
    final isDark = _isDark(context);
    final grey = TextStyle(
      fontSize: 10.5,
      height: 1.3,
      fontWeight: FontWeight.w500,
      color: isDark ? AppColors.darkTextMuted : AppColors.textSecondary,
    );
    final waiting = waitingFor;
    final time = clockLabel(
      context,
      DateTime.fromMillisecondsSinceEpoch(timestamp * 1000),
    );
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: waiting != null
          ? [
              const MessageTicks('pending', size: 13),
              const SizedBox(width: 4),
              Flexible(
                child: Text(
                  waiting,
                  style: grey.copyWith(
                    fontWeight: FontWeight.w700,
                    color: isDark ? const Color(0xFFFBBF24) : AppColors.fire,
                  ),
                ),
              ),
            ]
          : [
              Text(
                viaBluetooth && status == null ? '$time · via Bluetooth' : time,
                style: grey,
              ),
              if (status != null) ...[
                const SizedBox(width: 4),
                MessageTicks(status!),
                if (viaBluetooth) ...[
                  const SizedBox(width: 4),
                  Text('via Bluetooth', style: grey),
                ],
              ],
            ],
    );
  }
}

/// The message someone answers, inside the answer.
class QuotedMessage extends StatelessWidget {
  const QuotedMessage(this.text, {super.key, this.author, this.authorColor});

  final String text;
  final String? author;
  final Color? authorColor;

  @override
  Widget build(BuildContext context) {
    final isDark = _isDark(context);
    return Container(
      margin: const EdgeInsets.only(bottom: 5),
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
      decoration: BoxDecoration(
        color: isDark ? AppColors.darkSurface : AppColors.cardHover,
        borderRadius: BorderRadius.circular(9),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (author != null)
            Text(
              author!,
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w800,
                color: authorColor ?? Theme.of(context).primaryColor,
              ),
            ),
          Text(
            text,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 12,
              color: isDark
                  ? AppColors.darkTextSecondary
                  : AppColors.textSecondary,
            ),
          ),
        ],
      ),
    );
  }
}

/// A day, or a remark, in the middle of the conversation.
class DayPill extends StatelessWidget {
  const DayPill(this.timestamp, {super.key});
  final int timestamp;

  /// Whether [next] is on another day than [previous].
  static bool between(Message? previous, Message next) {
    if (previous == null) return true;
    DateTime at(Message m) =>
        DateTime.fromMillisecondsSinceEpoch(m.timestamp * 1000);
    return !DateUtils.isSameDay(at(previous), at(next));
  }

  @override
  Widget build(BuildContext context) {
    final isDark = _isDark(context);
    return Center(
      child: Container(
        margin: const EdgeInsets.symmetric(vertical: 8),
        padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 4),
        decoration: BoxDecoration(
          color: isDark ? AppColors.darkCard : Colors.white,
          borderRadius: BorderRadius.circular(999),
          boxShadow: isDark
              ? null
              : const [BoxShadow(color: Color(0x14000000), blurRadius: 3)],
        ),
        child: Text(
          dayLabel(DateTime.fromMillisecondsSinceEpoch(timestamp * 1000)),
          style: TextStyle(
            fontSize: 11,
            fontWeight: FontWeight.w700,
            color: isDark ? AppColors.darkTextMuted : AppColors.textMuted,
          ),
        ),
      ),
    );
  }
}

/// A [Pill] in the middle of the conversation.
class ChatRemark extends StatelessWidget {
  const ChatRemark(this.text, {super.key, this.tone = Tone.grey, this.icon});
  final String text;
  final Tone tone;
  final IconData? icon;

  @override
  Widget build(BuildContext context) => Center(
    child: Padding(
      padding: const EdgeInsets.symmetric(vertical: 5),
      child: Pill(text, tone: tone, icon: icon),
    ),
  );
}

/// A notice across the top of a screen.
class NoticeBanner extends StatelessWidget {
  const NoticeBanner({
    super.key,
    required this.icon,
    required this.text,
    this.title,
    this.tone = Tone.blue,
    this.margin = const EdgeInsets.fromLTRB(12, 10, 12, 0),
  });

  final IconData icon;
  final String? title;
  final String text;
  final Tone tone;
  final EdgeInsets margin;

  @override
  Widget build(BuildContext context) {
    final color = tone.text(context);
    return Container(
      margin: margin,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: tone.ground(context),
        borderRadius: BorderRadius.circular(13),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 19, color: color),
          const SizedBox(width: 9),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (title != null)
                  Text(
                    title!,
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w800,
                      color: color,
                    ),
                  ),
                Text(
                  text,
                  style: TextStyle(fontSize: 12.5, height: 1.4, color: color),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// Where messages are written: photo, text, and one button that records while
/// there is no text and sends when there is.
class MessageComposer extends StatefulWidget {
  const MessageComposer({
    super.key,
    required this.controller,
    required this.onSend,
    this.hint = 'Message',
    this.onPhoto,
    this.sendingPhoto = false,
    this.onVoice,
    this.color = AppColors.primary,
    this.extra,
  });

  final TextEditingController controller;
  final VoidCallback onSend;
  final String hint;
  final VoidCallback? onPhoto;
  final bool sendingPhoto;

  /// A finished recording and its length in seconds. Null: no voice notes.
  final void Function(File recording, int seconds)? onVoice;
  final Color color;
  final Widget? extra; // another button inside the field

  @override
  State<MessageComposer> createState() => _MessageComposerState();
}

class _MessageComposerState extends State<MessageComposer> {
  late final _recorder = AudioRecorder();
  bool _usedRecorder = false;
  bool _recording = false;
  int _seconds = 0;
  Timer? _timer;

  @override
  void dispose() {
    _timer?.cancel();
    if (_usedRecorder) _recorder.dispose();
    super.dispose();
  }

  Future<void> _record() async {
    if (!await ensureMicrophone(context) || !mounted) return;
    final dir = await getTemporaryDirectory();
    _usedRecorder = true;
    await _recorder.start(
      const RecordConfig(encoder: AudioEncoder.aacLc),
      path: '${dir.path}/rec_${DateTime.now().millisecondsSinceEpoch}.m4a',
    );
    if (!mounted) return;
    _timer?.cancel();
    setState(() {
      _recording = true;
      _seconds = 0;
    });
    _timer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() => _seconds++);
    });
  }

  Future<void> _stop({required bool send}) async {
    _timer?.cancel();
    final path = await _recorder.stop();
    final seconds = _seconds;
    if (mounted) setState(() => _recording = false);
    if (send && path != null && seconds >= 1) {
      widget.onVoice?.call(File(path), seconds);
    }
  }

  Widget _round(IconData icon, String tooltip, VoidCallback? onTap) => Tooltip(
    message: tooltip,
    child: Material(
      color: onTap == null ? widget.color.withAlpha(110) : widget.color,
      shape: const CircleBorder(),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: SizedBox.square(
          dimension: 46,
          child: Icon(icon, color: Colors.white, size: 22),
        ),
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final isDark = _isDark(context);
    final muted = isDark ? AppColors.darkTextMuted : AppColors.textMuted;
    final field = BoxDecoration(
      color: isDark ? AppColors.darkCard : Colors.white,
      borderRadius: BorderRadius.circular(24),
      boxShadow: isDark
          ? null
          : const [
              BoxShadow(
                color: Color(0x1F0A2550),
                blurRadius: 4,
                offset: Offset(0, 1),
              ),
            ],
    );
    return SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 8, 12, 10),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: _recording
              ? [
                  Expanded(
                    child: Container(
                      height: 46,
                      padding: const EdgeInsets.only(left: 16),
                      decoration: field,
                      child: Row(
                        children: [
                          const Icon(
                            Icons.circle,
                            size: 12,
                            color: AppColors.error,
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Text(
                              'Recording  ${_seconds ~/ 60}:${(_seconds % 60).toString().padLeft(2, '0')}',
                              style: const TextStyle(
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                          IconButton(
                            tooltip: 'Delete recording',
                            icon: const Icon(
                              Icons.delete_outline,
                              color: AppColors.error,
                            ),
                            onPressed: () => _stop(send: false),
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  _round(Icons.send_rounded, 'Send', () => _stop(send: true)),
                ]
              : [
                  Expanded(
                    child: Container(
                      constraints: const BoxConstraints(minHeight: 46),
                      decoration: field,
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.end,
                        children: [
                          if (widget.onPhoto != null)
                            IconButton(
                              tooltip: 'Send a photo',
                              onPressed: widget.sendingPhoto
                                  ? null
                                  : widget.onPhoto,
                              icon: widget.sendingPhoto
                                  ? const SizedBox.square(
                                      dimension: 20,
                                      child: CircularProgressIndicator(
                                        strokeWidth: 2,
                                      ),
                                    )
                                  : Icon(Icons.image_outlined, color: muted),
                            )
                          else
                            const SizedBox(width: 15),
                          if (widget.extra != null) widget.extra!,
                          Expanded(
                            child: TextField(
                              controller: widget.controller,
                              minLines: 1,
                              maxLines: 5,
                              textCapitalization: TextCapitalization.sentences,
                              style: const TextStyle(fontSize: 15),
                              decoration: InputDecoration(
                                hintText: widget.hint,
                                filled: false,
                                isDense: true,
                                border: InputBorder.none,
                                enabledBorder: InputBorder.none,
                                focusedBorder: InputBorder.none,
                                contentPadding: const EdgeInsets.fromLTRB(
                                  0,
                                  13,
                                  14,
                                  13,
                                ),
                              ),
                              onSubmitted: (_) => widget.onSend(),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  ValueListenableBuilder(
                    valueListenable: widget.controller,
                    builder: (_, text, __) {
                      final empty = text.text.trim().isEmpty;
                      return empty && widget.onVoice != null
                          ? _round(
                              Icons.mic_none,
                              'Record a voice note',
                              _record,
                            )
                          : _round(
                              Icons.send_rounded,
                              'Send',
                              empty ? null : widget.onSend,
                            );
                    },
                  ),
                ],
        ),
      ),
    );
  }
}
