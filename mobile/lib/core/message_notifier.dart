import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart'
    hide Message;

import 'package:bitchat_messenger/features/chat/models/message.dart';

/// True while the user can't see the app: another app is open or the screen
/// is off.
bool get appIsInBackground => switch (WidgetsBinding.instance.lifecycleState) {
      AppLifecycleState.hidden ||
      AppLifecycleState.paused ||
      AppLifecycleState.detached =>
        true,
      _ => false,
    };

/// Tells the user about messages that arrive over Bluetooth while the app is
/// in the background. Messages that come through the server are announced by
/// its push instead.
class MessageNotifier {
  MessageNotifier(this._plugin);
  final FlutterLocalNotificationsPlugin _plugin;

  static const channel = AndroidNotificationChannel(
    'bitchat_messages',
    'Reach Notifications',
    description: 'Messages and incoming calls',
    importance: Importance.high,
    playSound: true,
  );

  /// One notification per chat. Android replaces a notification that has the
  /// same tag and id, and the server's pushes use this tag and id 0 too. So a
  /// message that arrives both ways isn't listed twice.
  static String _tag(String pubkey) => 'chat_$pubkey';

  /// iOS has no tags, so there the id tells chats apart.
  static int _id(String chatId) {
    final hex = chatId.startsWith('g_') ? chatId.substring(2) : chatId;
    return defaultTargetPlatform == TargetPlatform.android || hex.length < 7
        ? 0
        : int.tryParse(hex.substring(0, 7), radix: 16) ?? 0;
  }

  Future<void> messageArrived(Message message, {String? senderName}) async {
    if (!appIsInBackground) return;
    final name = [senderName, message.senderName]
        .map((n) => n?.trim() ?? '')
        .firstWhere((n) => n.isNotEmpty, orElse: () => 'Someone');
    final pubkey = message.senderPubkey;
    try {
      await _plugin.show(
        _id(pubkey),
        'New Message',
        // Same words as the server's push: the text stays off the lock screen.
        '$name sent you a message',
        NotificationDetails(
          android: AndroidNotificationDetails(
            channel.id,
            channel.name,
            channelDescription: channel.description,
            importance: Importance.high,
            priority: Priority.high,
            category: AndroidNotificationCategory.message,
            icon: '@mipmap/ic_launcher',
            tag: _tag(pubkey),
          ),
          iOS: const DarwinNotificationDetails(),
        ),
        payload: 'message|$pubkey',
      );
    } catch (e) {
      debugPrint('[NOTIFY] could not show a notification: $e');
    }
  }

  /// The chat was read: its notification is no longer news. [chatId] is a
  /// person's pubkey or a group id.
  Future<void> chatRead(String chatId) async {
    try {
      await _plugin.cancel(_id(chatId), tag: _tag(chatId));
    } catch (_) {}
  }
}
