import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:bitchat_messenger/features/chat/models/message.dart';
import 'package:bitchat_messenger/features/mesh/services/ble_service.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  final messenger = binding.defaultBinaryMessenger;
  const methods = MethodChannel('com.bitchat/ble_gatt');
  const events = EventChannel('com.bitchat/ble_gatt_events');
  final peer = 'ab' * 32;

  late List<bool> advertised;
  late List<Map<String, dynamic>> broadcast;
  late MockStreamHandlerEventSink phone;

  setUp(() {
    advertised = [];
    broadcast = [];
    messenger.setMockMethodCallHandler(methods, (call) async {
      if (call.method == 'start') {
        advertised.add(call.arguments['advertise'] as bool);
      }
      if (call.method == 'packetSize') return 512;
      if (call.method == 'sendToAll') {
        broadcast.add(jsonDecode(
            utf8.decode((call.arguments['data'] as List).cast<int>())));
      }
      return true;
    });
    messenger.setMockMethodCallHandler(
        const MethodChannel('flutter_blue_plus/methods'), (_) async => true);
    messenger.setMockStreamHandler(
        events, MockStreamHandler.inline(onListen: (_, sink) => phone = sink));
  });

  Future<void> settle() => Future<void>.delayed(const Duration(milliseconds: 50));

  test('while hidden, a phone neither advertises nor says its name', () async {
    final ble = BleService();
    await ble.start('me', username: 'Ravi', shortId: '12345678');
    await ble.setDiscoverable(false);
    expect(broadcast.single,
        {'type': 'handshake', 'pubkey': 'me', 'hidden': true});
    await ble.stop();
    await ble.start('me', username: 'Ravi', shortId: '12345678');
    expect(advertised, [true, false]);

    await ble.setDiscoverable(true);
    expect(broadcast.last['username'], 'Ravi');
    expect(broadcast.last.containsKey('hidden'), isFalse);
    await ble.stop();
  });

  test('a repeated message goes up again only if it is for me', () async {
    final ble = BleService();
    await ble.start('me');
    await settle();
    final got = <String>[];
    final sub = ble.messageStream.listen((m) => got.add(m.id));
    Future<void> arrive(String id, String to) async {
      phone.success({
        'type': 'message',
        'address': 'AA',
        'data': utf8.encode(jsonEncode(Message(
                id: id,
                senderPubkey: peer,
                receiverPubkey: to,
                content: 'x',
                timestamp: 1)
            .toMap())),
      });
      await settle();
    }

    for (var i = 0; i < 2; i++) {
      await arrive('mine', 'me');
      await arrive('other', 'someone');
    }
    expect(got, ['mine', 'mine']);
    expect(broadcast.where((m) => m['id'] == 'other'), hasLength(1));
    await sub.cancel();
    await ble.stop();
  });

  test('someone who hides disappears, but stays reachable', () async {
    final ble = BleService();
    await ble.start('me');
    await settle();
    Future<void> handshake(Map<String, dynamic> extra) async {
      phone.success({
        'type': 'message',
        'address': 'AA',
        'data': utf8
            .encode(jsonEncode({'type': 'handshake', 'pubkey': peer, ...extra})),
      });
      await settle();
    }

    await handshake({'username': 'Asha'});
    expect(ble.nearbyPubkeys, {peer});
    expect(ble.hiddenPubkeys, isEmpty);

    await handshake({'hidden': true});
    expect(ble.nearbyPubkeys, isEmpty);
    expect(ble.hiddenPubkeys, {peer});
    expect(ble.deviceNames, isEmpty);

    await handshake({'username': 'Asha'});
    expect(ble.nearbyPubkeys, {peer});
    await ble.stop();
    expect(ble.hiddenPubkeys, isEmpty);
  });
}
