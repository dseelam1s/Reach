import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nearby_connections/nearby_connections.dart';

import 'package:bitchat_messenger/core/database_service.dart';
import 'package:bitchat_messenger/features/mesh/services/bitchat_service.dart';

class _Db implements DatabaseService {
  @override
  Future<List<String>> getRelayMessagesFor(String pubkey) async => [];
  @override
  dynamic noSuchMethod(Invocation i) => Future<int>.value(0);
}

/// Android's Nearby Connections, with someone in range.
class _Nearby implements Nearby {
  late OnEndpointFound found;
  late OnConnectionInitiated initiated;
  late OnConnectionResult result;
  late OnPayloadReceived received;
  final sent = <Map<String, dynamic>>[];
  var requests = 0;
  var fails = false;

  @override
  Future<bool> startAdvertising(String name, Strategy strategy,
      {required OnConnectionInitiated onConnectionInitiated,
      required OnConnectionResult onConnectionResult,
      required OnDisconnected onDisconnected,
      String serviceId = ''}) async {
    initiated = onConnectionInitiated;
    result = onConnectionResult;
    return true;
  }

  @override
  Future<bool> startDiscovery(String name, Strategy strategy,
      {required OnEndpointFound onEndpointFound,
      required OnEndpointLost onEndpointLost,
      String serviceId = ''}) async {
    found = onEndpointFound;
    return true;
  }

  @override
  Future<bool> requestConnection(String name, String endpointId,
      {required OnConnectionInitiated onConnectionInitiated,
      required OnConnectionResult onConnectionResult,
      required OnDisconnected onDisconnected}) async {
    requests++;
    if (fails) throw PlatformException(code: 'Failure', message: '8012');
    return true;
  }

  @override
  Future<bool> acceptConnection(String endpointId,
      {required OnPayloadReceived onPayLoadRecieved,
      OnPayloadTransferUpdate? onPayloadTransferUpdate}) async {
    received = onPayLoadRecieved;
    return true;
  }

  @override
  Future<void> sendBytesPayload(String endpointId, Uint8List bytes) async =>
      sent.add(jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>);

  void connect(String id, String name) {
    initiated(id, ConnectionInfo(name, '', true));
    result(id, Status.CONNECTED);
  }

  void hear(String id, Object what) => received(
      id,
      Payload(
          id: 1,
          type: PayloadType.BYTES,
          bytes: Uint8List.fromList(utf8.encode(jsonEncode(what)))));

  @override
  dynamic noSuchMethod(Invocation i) => Future<void>.value();
}

void main() {
  final messenger = TestWidgetsFlutterBinding.ensureInitialized()
      .defaultBinaryMessenger;
  final me = 'aa' * 32, ravi = 'bb' * 32;
  late _Nearby nearby;
  late BitChatService service;

  setUp(() async {
    for (final name in ['com.bitchat/ble_gatt', 'flutter_blue_plus/methods']) {
      messenger.setMockMethodCallHandler(MethodChannel(name),
          (call) async => call.method == 'packetSize' ? 0 : true);
    }
    messenger.setMockStreamHandler(
        const EventChannel('com.bitchat/ble_gatt_events'),
        MockStreamHandler.inline(onListen: (_, __) {}));
    nearby = _Nearby();
    service = BitChatService(dbService: _Db(), nearby: nearby);
    await service.start(me, username: 'Asha');
  });
  tearDown(() => service.dispose());

  test('both phones tell their name when they connect', () async {
    nearby.connect('e1', ravi);
    await pumpEventQueue();
    expect(nearby.sent, contains(equals({'type': 'name', 'name': 'Asha'})));
    expect(service.nearbyDeviceNames, isEmpty);

    final changed = service.nearbyChangedStream.first;
    nearby.hear('e1', {'type': 'name', 'name': ' Ravi '});
    expect(await changed, {ravi});
    expect(service.nearbyDeviceNames, {ravi: 'Ravi'});
  });

  test('a changed name is used from then on', () async {
    service.setMyName('Asha K');
    nearby.connect('e1', ravi);
    await pumpEventQueue();
    expect(nearby.sent, contains(equals({'type': 'name', 'name': 'Asha K'})));
  });

  test('a phone that is hidden does not say its name', () async {
    await service.setDiscoverable(false);
    nearby.connect('e1', ravi);
    await pumpEventQueue();
    expect(nearby.sent.where((m) => m['type'] == 'name'), isEmpty);
  });

  test('nobody can name someone else, or send nonsense', () async {
    nearby.connect('e1', ravi);
    nearby.hear('e2', {'type': 'name', 'name': 'Troll'});
    nearby.hear('e1', {'type': 'name', 'name': 'x' * 500});
    nearby.hear('e1', {'type': 'name', 'name': 7});
    await pumpEventQueue();
    expect(service.nearbyDeviceNames, isEmpty);
  });

  test('a connection that fails is not an unhandled error', () async {
    nearby.fails = true;
    nearby.found('e1', ravi, 'com.bitchat.mesh');
    await pumpEventQueue(); // would fail the test
    expect(nearby.requests, 1);
  });
}
