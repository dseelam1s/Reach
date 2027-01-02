import 'package:audioplayers/audioplayers.dart' as ap;
import 'package:flutter/material.dart';
import 'package:bitchat_messenger/core/media_store.dart';
import 'package:bitchat_messenger/core/theme.dart';

/// Inline voice-note player (play/pause + progress). Shared by DM, group
/// and campfire bubbles. [source] is the message's content, see [MediaStore].
class VoicePlayer extends StatefulWidget {
  final String source;
  final String secsLabel;
  const VoicePlayer({
    super.key,
    required this.source,
    required this.secsLabel,
  });

  @override
  State<VoicePlayer> createState() => _VoicePlayerState();
}

class _VoicePlayerState extends State<VoicePlayer> {
  final _player = ap.AudioPlayer();
  bool _playing = false;
  bool _loading = false;
  Duration _pos = Duration.zero;
  Duration _total = Duration.zero;

  @override
  void initState() {
    super.initState();
    _player.onPositionChanged.listen((d) {
      if (mounted) setState(() => _pos = d);
    });
    _player.onDurationChanged.listen((d) {
      if (mounted) setState(() => _total = d);
    });
    _player.onPlayerComplete.listen((_) {
      if (mounted) {
        setState(() {
          _playing = false;
          _pos = Duration.zero;
        });
      }
    });
  }

  @override
  void dispose() {
    _player.dispose();
    super.dispose();
  }

  Future<void> _toggle() async {
    if (_playing) {
      await _player.pause();
      setState(() => _playing = false);
      return;
    }
    if (_loading) return;
    _loading = true;
    try {
      final source = widget.source;
      await _player.play(
          source.startsWith('local:') || MediaStore.isEncrypted(source)
              ? ap.DeviceFileSource((await MediaStore().open(source)).path)
              // Sent by a version that didn't encrypt voice notes yet.
              : ap.UrlSource(source));
      if (mounted) setState(() => _playing = true);
    } catch (e) {
      debugPrint('[MEDIA] could not play a voice note: $e');
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('Couldn\'t play the voice note — check your connection')));
    } finally {
      _loading = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final fg = isDark ? const Color(0xFF60A5FA) : AppColors.primary;
    final track = fg.withAlpha(60);
    final totalSecs = _total.inSeconds > 0
        ? _total.inSeconds
        : int.tryParse(widget.secsLabel) ?? 0;
    final progress =
        totalSecs > 0 ? (_pos.inSeconds / totalSecs).clamp(0.0, 1.0) : 0.0;
    final label = _playing || _pos > Duration.zero
        ? '${(_pos.inSeconds ~/ 60)}:${(_pos.inSeconds % 60).toString().padLeft(2, '0')}'
        : '${(totalSecs ~/ 60)}:${(totalSecs % 60).toString().padLeft(2, '0')}';

    return SizedBox(
      width: 210,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          GestureDetector(
            onTap: _toggle,
            child: Icon(
              _playing ? Icons.pause_circle_filled : Icons.play_circle_fill,
              size: 38,
              color: fg,
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                ClipRRect(
                  borderRadius: BorderRadius.circular(4),
                  child: LinearProgressIndicator(
                    value: progress,
                    minHeight: 5,
                    backgroundColor: track,
                    valueColor: AlwaysStoppedAnimation(fg),
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  '🎤 $label',
                  style: TextStyle(
                    fontSize: 11,
                    color: isDark
                        ? AppColors.darkTextMuted
                        : AppColors.textSecondary,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
