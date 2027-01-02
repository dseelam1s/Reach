import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:nostr_tools/nostr_tools.dart' show KeyApi;

import 'package:bitchat_messenger/core/database_service.dart';
import 'package:bitchat_messenger/core/key_manager.dart';
import 'package:bitchat_messenger/features/campfire/services/campfire_service.dart';
import 'package:bitchat_messenger/features/chat/models/message.dart';
import 'package:bitchat_messenger/features/chat/services/message_service.dart';

class _Keys implements KeyManager {
  _Keys(this.username);
  static int _ids = 0;
  @override
  final String username;
  @override
  final String privateKey = KeyApi().generatePrivateKey();
  @override
  late final String publicKey = KeyApi().getPublicKey(privateKey);
  @override
  String generateMessageId() => 'm${_ids++}';
  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

class _Db implements DatabaseService {
  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

/// One phone. Signals reach the others at once; photos are only recorded.
class _Phone implements MessageService {
  _Phone(String name, this.air) : keys = _Keys(name) {
    air.add(this);
  }
  final List<_Phone> air;
  final _Keys keys;
  final photos = <Message>[];
  Message? lastSignal;
  late final fire =
      CampfireService(messageService: this, dbService: _Db(), keyManager: keys);

  Message _message(String id, String type, String content) => Message(
      id: id,
      senderPubkey: keys.publicKey,
      receiverPubkey: '*',
      content: content,
      type: type,
      timestamp: 0);

  @override
  Set<String> get nearbyUsers =>
      {for (final p in air) if (p != this) p.keys.publicKey};

  @override
  Future<void> sendBleSignal(String type, String content,
      {List<String>? toPubkeys}) async {
    lastSignal = _message('signal', type, content);
    for (final p in air.toList()) {
      if (p == this) continue;
      if (toPubkeys?.contains(p.keys.publicKey) == false) continue;
      await p.fire.handleSignal(_message('signal', type, content));
    }
  }

  @override
  Future<bool> sendBleMediaBroadcast(
      {required String id,
      required String mediaType,
      required String data}) async {
    photos.add(_message(id, mediaType, data));
    return true;
  }

  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

void main() {
  final picture = List.generate(5000, (i) => i * 7 % 256);
  late Directory tmp;
  late File file;
  late _Phone asha, ravi, outsider;

  List<FireMoment> photosOf(_Phone p) =>
      p.fire.moments.where((m) => m.kind == 'photo').toList();

  Message copy(Message m, {String? id, String? from, String? content}) =>
      Message(
          id: id ?? m.id,
          senderPubkey: from ?? m.senderPubkey,
          receiverPubkey: '*',
          content: content ?? m.content,
          type: m.type,
          timestamp: 0);

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('campfire');
    file = File('${tmp.path}/p.jpg')..writeAsBytesSync(picture);
    final air = <_Phone>[];
    asha = _Phone('Asha', air);
    ravi = _Phone('Ravi', air);
    outsider = _Phone('Outsider', air);
    expect(await asha.fire.light(), isNull);
    await pumpEventQueue();
    expect(await ravi.fire.join(asha.fire.fireId!), isTrue);
  });

  tearDown(() async {
    for (final p in [asha, ravi, outsider]) {
      p.fire.dispose();
    }
    await tmp.delete(recursive: true);
  });

  Future<Message> send({bool burnOnly = false}) async {
    expect(await asha.fire.sendPhoto(file, burnOnly: burnOnly), isTrue);
    return asha.photos.last;
  }

  test('people at the fire see it, with its sender and burn mark', () async {
    await ravi.fire.handleSignal(await send(burnOnly: true));
    final got = photosOf(ravi).single;
    expect(got.photoBytes, picture);
    expect(got.senderName, 'Asha');
    expect(got.senderPubkey, asha.keys.publicKey);
    expect(got.burnOnly, isTrue);

    await ravi.fire.handleSignal(await send());
    expect(photosOf(ravi).last.burnOnly, isFalse);
  });

  test('nothing readable goes over the air', () async {
    final sent = await send(burnOnly: true);
    expect((jsonDecode(sent.content) as Map).keys, {'f', 'ct'});
    expect(sent.content, isNot(contains('Asha')));
    expect(sent.content,
        isNot(contains(base64Encode(picture.sublist(0, 300)))));
  });

  test('someone at another fire cannot open it', () async {
    expect(await outsider.fire.light(), isNull);
    final sent = await send();
    final forTheirs = jsonDecode(sent.content) as Map
      ..['f'] = outsider.fire.fireId;
    await outsider.fire
        .handleSignal(copy(sent, content: jsonEncode(forTheirs)));
    expect(photosOf(outsider), isEmpty);
  });

  test('unencrypted, changed, renamed or reused photos are dropped', () async {
    final sent = await send();
    final ct = (jsonDecode(sent.content) as Map)['ct'] as String;
    final sealed = base64Decode(ct.split('.')[1])..[100] ^= 1;
    String wrap(Map<String, dynamic> m) =>
        jsonEncode({'f': asha.fire.fireId, ...m});
    for (final fake in [
      copy(sent, content: wrap({'n': 'Asha', 'd': base64Encode(picture)})),
      copy(sent, content: wrap({'ct': base64Encode(picture)})),
      copy(sent,
          content: wrap({'ct': '${ct.split('.')[0]}.${base64Encode(sealed)}'})),
      copy(sent, from: outsider.keys.publicKey),
      copy(sent, id: 'another'),
    ]) {
      await ravi.fire.handleSignal(fake);
      expect(photosOf(ravi), isEmpty);
    }
    // None of that keeps the real one out.
    await ravi.fire.handleSignal(sent);
    expect(photosOf(ravi), hasLength(1));
  });

  test('a text cannot be passed on as someone else\'s', () async {
    List<FireMoment> texts() => ravi.fire.moments
        .where((m) => m.kind == 'text' && !m.system)
        .toList();
    asha.air.remove(ravi); // out of range: only the outsider hears it
    await asha.fire.sendMoment('hello');
    final heard = asha.lastSignal!;
    await ravi.fire.handleSignal(copy(heard, from: outsider.keys.publicKey));
    expect(texts(), isEmpty);
    await ravi.fire.handleSignal(heard);
    expect(texts().single.senderPubkey, asha.keys.publicKey);
    expect(texts().single.body, 'hello');
  });

  test('two copies arriving together show once', () async {
    final sent = await send();
    await Future.wait(
        [ravi.fire.handleSignal(sent), ravi.fire.handleSignal(sent)]);
    expect(photosOf(ravi), hasLength(1));
  });
}
