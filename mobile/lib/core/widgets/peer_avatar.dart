import 'dart:io';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:bitchat_messenger/core/labels.dart';

/// One avatar for the whole app — profile picture when available
/// (local cache first, then network), initial letter otherwise.
/// Used by chats, radar, calls, nearby strip, and peer cards so a person
/// looks the same everywhere.
class PeerAvatar extends StatelessWidget {
  final String name;
  final String? localPath;
  final String? picUrl;
  final double size;
  final Color bgColor;
  final Border? border;
  final List<BoxShadow>? boxShadow;

  const PeerAvatar({
    super.key,
    required this.name,
    this.localPath,
    this.picUrl,
    required this.size,
    required this.bgColor,
    this.border,
    this.boxShadow,
  });

  @override
  Widget build(BuildContext context) {
    Widget fallback = Center(
      child: Text(
        nameInitial(name),
        style: TextStyle(
          color: Colors.white,
          fontWeight: FontWeight.w700,
          fontSize: size * 0.38,
        ),
      ),
    );

    Widget content;
    if (localPath != null && File(localPath!).existsSync()) {
      content = Image.file(File(localPath!), fit: BoxFit.cover,
          errorBuilder: (_, __, ___) => fallback);
    } else if (picUrl != null && picUrl!.isNotEmpty) {
      content = CachedNetworkImage(
        imageUrl: picUrl!,
        fit: BoxFit.cover,
        errorWidget: (_, __, ___) => fallback,
        placeholder: (_, __) => fallback,
      );
    } else {
      content = fallback;
    }

    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: bgColor,
        border: border,
        boxShadow: boxShadow,
      ),
      clipBehavior: Clip.antiAlias,
      child: content,
    );
  }
}
