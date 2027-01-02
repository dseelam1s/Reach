import 'dart:convert';

import 'package:bitchat_messenger/core/nip44.dart';

/// Encrypts one-to-one messages.
///
/// [Nip44] alone proves only that one of the two people wrote something: both
/// share one key. So the message's id, type and recipient go inside the
/// encryption too. Otherwise anyone who captures a message could deliver it
/// again under another id, or back to its sender as the other person's.
class MessageCipher {
  final _nip44 = Nip44();

  Future<String> seal({
    required String privateKey,
    required String recipient,
    required String messageId,
    required String type,
    required String content,
  }) =>
      _nip44.encrypt(
          privateKey,
          recipient,
          jsonEncode({
            'id': messageId,
            'to': recipient,
            'type': type,
            'content': content,
          }));

  /// Throws if [sender] didn't write exactly this, for [me] and [messageId].
  Future<({String type, String content})> open({
    required String privateKey,
    required String me,
    required String sender,
    required String messageId,
    required String data,
  }) async {
    final sealed = jsonDecode(await _nip44.decrypt(privateKey, sender, data));
    if (sealed is! Map || sealed['id'] != messageId || sealed['to'] != me) {
      throw const FormatException('Meant for another message');
    }
    return (
      type: sealed['type'] as String,
      content: sealed['content'] as String,
    );
  }
}
