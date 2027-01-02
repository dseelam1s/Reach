import 'dart:convert';
import 'dart:math';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:bitchat_messenger/features/chat/models/message.dart';
import 'package:bitchat_messenger/features/mesh/services/ble_packets.dart';
import 'package:bitchat_messenger/features/mesh/services/ble_service.dart';

void main() {
  Uint8List json(int length) =>
      Uint8List.fromList(utf8.encode('{${'x' * (length - 2)}}'));

  test('what fits is sent as it is, so older versions understand it', () {
    final data = json(182);
    expect(splitForBle(data, 182, 1), [data]);
    expect(BlePackets().add('A', data), data);
  });

  test('a long message arrives whole, whatever the phones can take', () {
    for (final size in [20, 182, 244, 509, 512]) {
      for (final length in [size + 1, 700, 5000]) {
        final data = json(length);
        final packets = splitForBle(data, size, 70000);
        expect(packets.every((p) => p.length <= size), isTrue);
        packets.shuffle(Random(1));
        final join = BlePackets();
        final got = [for (final p in packets) join.add('A', p)];
        expect(got.last, data);
        expect(got.where((g) => g != null), hasLength(1));
      }
    }
  });

  test('messages and phones are not mixed up', () {
    final join = BlePackets();
    final one = json(300), two = json(310);
    final a = splitForBle(one, 182, 1), b = splitForBle(two, 182, 2);
    expect(join.add('A', a[0]), isNull);
    expect(join.add('A', b[0]), isNull);
    expect(join.add('B', a[1]), isNull); // another phone
    expect(join.add('A', a[0]), isNull); // twice
    expect(join.add('A', b[1]), two);
    expect(join.add('A', a[1]), one);
  });

  test('nonsense and lost packets do no harm', () {
    final join = BlePackets();
    for (final bytes in [
      [1],
      [1, 0, 0, 0, 0, 0, 0],
      [1, 0, 0, 0, 5, 0, 5, 9],
    ]) {
      expect(join.add('A', Uint8List.fromList(bytes)), isNull);
    }
    for (var i = 0; i < 50; i++) {
      join.add('A', splitForBle(json(400), 182, i).first);
    }
    final data = json(400);
    final packets = splitForBle(data, 182, 99);
    expect([for (final p in packets) join.add('A', p)].last, data);
  });

  test('a real message goes between an iPhone and an Android phone', () async {
    final messenger = TestWidgetsFlutterBinding.ensureInitialized()
        .defaultBinaryMessenger;
    final sent = <Uint8List>[];
    late MockStreamHandlerEventSink radio;
    messenger.setMockMethodCallHandler(
        const MethodChannel('com.bitchat/ble_gatt'), (call) async {
      if (call.method == 'packetSize') return 182; // many iPhones
      if (call.method == 'sendToAll') {
        sent.add(Uint8List.fromList((call.arguments['data'] as List).cast()));
      }
      return true;
    });
    messenger.setMockMethodCallHandler(
        const MethodChannel('flutter_blue_plus/methods'), (_) async => true);
    messenger.setMockStreamHandler(
        const EventChannel('com.bitchat/ble_gatt_events'),
        MockStreamHandler.inline(onListen: (_, sink) => radio = sink));
    final ravi = 'bb' * 32;
    final message = Message(
        id: 'm1',
        senderPubkey: 'aa' * 32,
        receiverPubkey: ravi,
        content: 'encrypted ' * 30,
        timestamp: 1);

    final sender = BleService();
    await sender.start('aa' * 32);
    await sender.sendMessage(message);
    expect(sent.length, greaterThan(2));
    expect(sent.every((p) => p.length <= 182), isTrue);

    // The sender has seen it already, so a phone that hasn't must receive it.
    await sender.stop();
    final receiver = BleService();
    await receiver.start(ravi);
    await Future<void>.delayed(const Duration(milliseconds: 50));
    final got = receiver.messageStream.first;
    for (final packet in sent) {
      radio.success({'type': 'message', 'address': 'AA', 'data': packet});
    }
    final arrived = await got.timeout(const Duration(seconds: 2));
    expect((arrived.id, arrived.content), ('m1', message.content));
    await receiver.stop();
  });
}
