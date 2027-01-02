import 'dart:convert';

import 'package:cryptography/cryptography.dart';

import 'package:bitchat_messenger/core/nip44.dart';

/// Encrypts photos sent over Bluetooth. They are too big for [Nip44], so each
/// gets a key of its own, and that key travels inside a [Nip44] envelope.
/// Opening it proves who sent the photo, as for texts.
///
/// Result: `<envelope>.<nonce + encrypted photo + mac>`, both base64.
class PhotoCipher {
  final _nip44 = Nip44();
  final _cipher = Xchacha20.poly1305Aead();

  Future<String> encrypt({
    required String privateKey,
    required String recipient,
    required String messageId,
    required List<int> photo,
    Map<String, dynamic> info = const {},
  }) async {
    final key = await _cipher.newSecretKey();
    final box = await _cipher.encrypt(photo, secretKey: key);
    final envelope = await _nip44.encrypt(
        privateKey,
        recipient,
        jsonEncode({
          // Both people share one key: without these, someone could send the
          // photo back to its sender, or again as a different message.
          'id': messageId,
          'to': recipient,
          'key': base64Encode(await key.extractBytes()),
          if (info.isNotEmpty) 'info': info,
        }));
    return '$envelope.${base64Encode(box.concatenation())}';
  }

  /// Throws if [sender] didn't encrypt exactly this, for [me] and [messageId].
  Future<List<int>> decrypt({
    required String privateKey,
    required String me,
    required String sender,
    required String messageId,
    required String data,
  }) async =>
      (await open(
              privateKey: privateKey,
              me: me,
              sender: sender,
              messageId: messageId,
              data: data))
          .photo;

  /// Like [decrypt], with the `info` that was encrypted along with the photo.
  Future<({List<int> photo, Map<String, dynamic> info})> open({
    required String privateKey,
    required String me,
    required String sender,
    required String messageId,
    required String data,
  }) async {
    final parts = data.split('.');
    if (parts.length != 2) throw const FormatException('Not encrypted');
    final envelope = jsonDecode(
        await _nip44.decrypt(privateKey, sender, parts[0])) as Map;
    if (envelope['id'] != messageId || envelope['to'] != me) {
      throw const FormatException('Meant for another message');
    }
    final photo = await _cipher.decrypt(
      SecretBox.fromConcatenation(base64Decode(parts[1]),
          nonceLength: _cipher.nonceLength,
          macLength: _cipher.macAlgorithm.macLength),
      secretKey: SecretKey(base64Decode(envelope['key'] as String)),
    );
    return (
      photo: photo,
      info: (envelope['info'] as Map?)?.cast<String, dynamic>() ?? const {},
    );
  }
}
