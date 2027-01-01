import 'dart:convert';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:nostr_tools/nostr_tools.dart' show KeyApi;

import 'package:bitchat_messenger/core/photo_cipher.dart';

void main() {
  final keys = KeyApi();
  final alice = keys.generatePrivateKey(), bob = keys.generatePrivateKey();
  final alicePub = keys.getPublicKey(alice), bobPub = keys.getPublicKey(bob);
  final cipher = PhotoCipher();
  final random = Random(1);
  // The largest photo that is sent over Bluetooth.
  final photo = List.generate(150 * 1024, (_) => random.nextInt(256));
  late String sealed;

  setUpAll(() async => sealed = await cipher.encrypt(
      privateKey: alice, recipient: bobPub, messageId: 'm1', photo: photo));

  Future<List<int>> open(String data, {String id = 'm1'}) => cipher.decrypt(
      privateKey: bob, me: bobPub, sender: alicePub, messageId: id, data: data);

  test('the recipient gets the photo, hardly bigger than before', () async {
    expect(await open(sealed), photo);
    expect(sealed.length, lessThan(base64Encode(photo).length + 1000));
  });

  test('changed, mixed or reused photos are refused', () async {
    final other = await cipher.encrypt(
        privateKey: alice, recipient: bobPub, messageId: 'm1', photo: [1]);
    final bytes = base64Decode(sealed.split('.')[1])..[500] ^= 1;
    await expectLater(open('${sealed.split('.')[0]}.${base64Encode(bytes)}'),
        throwsA(anything));
    await expectLater(open('${other.split('.')[0]}.${sealed.split('.')[1]}'),
        throwsA(anything));
    await expectLater(open(sealed, id: 'm2'), throwsA(anything));
    await expectLater(open(base64Encode(photo)), throwsA(anything));
  });

  test('a photo cannot be sent back to its sender as the other person\'s',
      () async {
    await expectLater(
        cipher.decrypt(
            privateKey: alice,
            me: alicePub,
            sender: bobPub,
            messageId: 'm1',
            data: sealed),
        throwsA(anything));
  });
}
