import 'dart:convert';
import 'dart:io' show gzip;

import 'package:cryptography/cryptography.dart';

import 'package:bitchat_messenger/core/nip44.dart';

/// Encrypts a backup of any size so that only its owner can read it.
///
/// [Nip44] stops at 64 KB, so the backup gets a key of its own, and that key
/// is encrypted with [Nip44] to the owner.
///
/// Result: `v2.<encrypted key>.<nonce + encrypted gzip + mac>`, in base64.
class BackupCipher {
  static const _version = 'v2.';
  final _nip44 = Nip44();
  final _cipher = Xchacha20.poly1305Aead();

  Future<String> encrypt(
      String privateKey, String publicKey, String text) async {
    final key = await _cipher.newSecretKey();
    final box =
        await _cipher.encrypt(gzip.encode(utf8.encode(text)), secretKey: key);
    final lockedKey = await _nip44.encrypt(
        privateKey, publicKey, base64Encode(await key.extractBytes()));
    return '$_version$lockedKey.${base64Encode(box.concatenation())}';
  }

  /// Also reads backups from before this class, which were plain [Nip44].
  /// Throws if the backup was changed or belongs to someone else.
  Future<String> decrypt(
      String privateKey, String publicKey, String data) async {
    if (!data.startsWith(_version)) {
      return _nip44.decrypt(privateKey, publicKey, data);
    }
    final parts = data.split('.');
    if (parts.length != 3) throw const FormatException('Not a backup');
    final key = await _nip44.decrypt(privateKey, publicKey, parts[1]);
    final zipped = await _cipher.decrypt(
      SecretBox.fromConcatenation(base64Decode(parts[2]),
          nonceLength: _cipher.nonceLength,
          macLength: _cipher.macAlgorithm.macLength),
      secretKey: SecretKey(base64Decode(key)),
    );
    return utf8.decode(gzip.decode(zipped));
  }
}
