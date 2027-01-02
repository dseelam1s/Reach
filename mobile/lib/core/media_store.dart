import 'dart:convert';
import 'dart:io';

import 'package:cryptography/cryptography.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';

import 'package:bitchat_messenger/core/app_files.dart';
import 'package:bitchat_messenger/core/server_service.dart';

/// Photos and voice notes that travel through the server.
///
/// Each file is encrypted on the phone with a key of its own. What is stored
/// online can't be opened by anyone without that key. It is kept in the part
/// of the address after the '#', which is never sent to a web server, and the
/// address itself only travels inside encrypted messages.
class MediaStore {
  static final MediaStore _instance = MediaStore._();
  factory MediaStore() => _instance;
  MediaStore._();

  static const _keyMark = '#k=';
  static final _cipher = Xchacha20.poly1305Aead();

  final _opening = <String, Future<File>>{};

  static bool isEncrypted(String source) => source.contains(_keyMark);

  /// Encrypts and uploads [file]. Returns the address to send.
  Future<String> upload(File file) async {
    final plain = await file.readAsBytes();
    final key = await _cipher.newSecretKey();
    final box = await _cipher.encrypt(plain, secretKey: key);
    final url = await ServerService().uploadMedia(box.concatenation());
    final source =
        '$url$_keyMark${base64Url.encode(await key.extractBytes())}';
    try {
      // So the sender doesn't have to download it again.
      await _save(await _cached(source), plain);
    } catch (e) {
      debugPrint('[MEDIA] could not keep a copy: $e');
    }
    return source;
  }

  /// The decrypted file behind a message's content: `local:<path>` or an
  /// address from [upload]. Throws if it can't be downloaded or was changed.
  Future<File> open(String source) {
    if (AppFiles.isLocal(source)) {
      return Future.value(AppFiles.fromContent(source));
    }
    return _opening[source] ??= _open(source).whenComplete(() {
      // Not `=>`: that would return this future, and wait for it, forever.
      _opening.remove(source);
    });
  }

  Future<File> _open(String source) async {
    final file = await _cached(source);
    if (await file.exists()) return file;

    final mark = source.indexOf(_keyMark);
    final key = base64Url.decode(source.substring(mark + _keyMark.length));
    final response = await http
        .get(Uri.parse(source.substring(0, mark)))
        .timeout(const Duration(seconds: 45));
    if (response.statusCode != 200) {
      throw HttpException('Download failed (${response.statusCode})');
    }
    final plain = await _cipher.decrypt(
      SecretBox.fromConcatenation(response.bodyBytes,
          nonceLength: _cipher.nonceLength,
          macLength: _cipher.macAlgorithm.macLength),
      secretKey: SecretKey(key),
    );
    await _save(file, plain);
    return file;
  }

  /// In the cache folder: the system may clear it, and then the file is
  /// downloaded again.
  Future<File> _cached(String source) async {
    final dir = Directory('${(await getTemporaryDirectory()).path}/media');
    await dir.create(recursive: true);
    final hash = await Sha256().hash(utf8.encode(source));
    final name = hash.bytes.map((b) => b.toRadixString(16).padLeft(2, '0'));
    // iPhones only play recordings that have a matching ending; for photos it
    // makes no difference.
    return File('${dir.path}/${name.join()}.m4a');
  }

  /// Under another name first, so a half-written file is never used.
  Future<void> _save(File file, List<int> bytes) async {
    final part = File('${file.path}.part');
    await part.writeAsBytes(bytes, flush: true);
    await part.rename(file.path);
  }
}
