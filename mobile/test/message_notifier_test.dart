import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart'
    hide Message;
import 'package:flutter_test/flutter_test.dart';

import 'package:bitchat_messenger/core/message_notifier.dart';
import 'package:bitchat_messenger/features/chat/models/message.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  final peer = 'ab' * 32;
  final calls = <MethodCall>[];
  final notifier = MessageNotifier(FlutterLocalNotificationsPlugin());

  setUp(() {
    calls.clear();
    AndroidFlutterLocalNotificationsPlugin.registerWith();
    binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('dexterous.com/flutter/local_notifications'),
      (call) async {
        calls.add(call);
        return null;
      },
    );
  });

  void go(List<AppLifecycleState> states) =>
      states.forEach(binding.handleAppLifecycleStateChanged);

  Message from(String? name) => Message(
        id: 'm',
        senderPubkey: peer,
        receiverPubkey: 'me',
        content: 'secret',
        timestamp: 1,
        status: 'delivered',
        transport: 'bitchat',
        senderName: name,
      );

  test('only in the background, one per chat, cleared when read', () async {
    go([AppLifecycleState.resumed]);
    await notifier.messageArrived(from('Ravi'));
    expect(calls, isEmpty);

    go([
      AppLifecycleState.inactive, AppLifecycleState.hidden, //
      AppLifecycleState.paused,
    ]);
    await notifier.messageArrived(from('Ravi'), senderName: 'Brother');
    await notifier.messageArrived(from('Ravi'), senderName: '');
    await notifier.messageArrived(from(null));
    await notifier.chatRead(peer);

    expect(calls.map((c) => c.method), ['show', 'show', 'show', 'cancel']);
    expect(calls.take(3).map((c) => c.arguments['body']), [
      'Brother sent you a message',
      'Ravi sent you a message',
      'Someone sent you a message',
    ]);
    final shown = calls.first.arguments as Map;
    expect(shown.toString(), isNot(contains('secret')));
    expect(shown['payload'], 'message|$peer');
    // The server's push uses the same tag, and Android gives it id 0.
    expect(shown['id'], 0);
    expect(shown['platformSpecifics']['tag'], 'chat_$peer');
    expect(calls.last.arguments['id'], 0);
    expect(calls.last.arguments['tag'], 'chat_$peer');
  });

  test('on iPhone the id matches the one the server gives its push', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    IOSFlutterLocalNotificationsPlugin.registerWith();
    await notifier.chatRead('a' * 64);
    await notifier.chatRead('g_${'a' * 32}');
    debugDefaultTargetPlatformOverride = null;
    // test_push.py checks the same number.
    expect(calls.map((c) => c.method), ['cancel', 'cancel']);
    expect(calls.map((c) => c.arguments), [178956970, 178956970]);
  });
}
