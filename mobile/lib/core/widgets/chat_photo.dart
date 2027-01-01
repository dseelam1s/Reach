import 'dart:io';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';

import 'package:bitchat_messenger/core/media_store.dart';

/// A photo in a chat bubble. [source] is the message's content.
class ChatPhoto extends StatefulWidget {
  const ChatPhoto({
    super.key,
    required this.source,
    required this.width,
    this.height,
  });

  final String source;
  final double width;
  final double? height;

  @override
  State<ChatPhoto> createState() => _ChatPhotoState();
}

class _ChatPhotoState extends State<ChatPhoto> {
  File? _file;
  bool _failed = false;

  bool get _isFile =>
      widget.source.startsWith('local:') ||
      MediaStore.isEncrypted(widget.source);

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(ChatPhoto old) {
    super.didUpdateWidget(old);
    // Uploaded just now: what is shown stays until the new copy is ready.
    if (old.source != widget.source) _load();
  }

  Future<void> _load() async {
    final source = widget.source;
    if (!_isFile) return;
    File? file;
    try {
      file = await MediaStore().open(source);
    } catch (e) {
      debugPrint('[MEDIA] could not open a photo: $e');
    }
    if (!mounted || source != widget.source) return;
    setState(() {
      _file = file ?? _file;
      _failed = file == null;
    });
  }

  void _retry() {
    setState(() => _failed = false);
    _load();
  }

  Widget _box(Widget child) => SizedBox(
        width: widget.width,
        height: widget.height ?? 140,
        child: Center(child: child),
      );

  Widget _unavailable() => _box(const Text('📷 Photo unavailable',
      style: TextStyle(fontSize: 12)));

  @override
  Widget build(BuildContext context) {
    final waiting = _box(const CircularProgressIndicator(strokeWidth: 2));
    final file = _file;
    if (file != null && _isFile) {
      return Image.file(
        file,
        width: widget.width,
        height: widget.height,
        fit: BoxFit.cover,
        gaplessPlayback: true,
        errorBuilder: (_, __, ___) => _unavailable(),
      );
    }
    if (_failed) {
      return GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: _retry,
        child: _box(const Text('📷 Couldn\'t load · Tap to retry',
            style: TextStyle(fontSize: 12))),
      );
    }
    // Sent by a version that didn't encrypt photos yet.
    if (widget.source.startsWith('http') && !_isFile) {
      return CachedNetworkImage(
        imageUrl: widget.source,
        width: widget.width,
        height: widget.height,
        fit: BoxFit.cover,
        placeholder: (_, __) => waiting,
        errorWidget: (_, __, ___) => _unavailable(),
      );
    }
    return waiting;
  }
}
