import 'dart:io';

import 'package:path_provider/path_provider.dart';

/// Photos, recordings and avatars kept in the app's own folder.
///
/// An iPhone moves that folder when the app is updated. So only the part after
/// it is saved ("img_out_1.jpg", "avatars/ab.jpg") and the rest is added when
/// the file is opened.
class AppFiles {
  AppFiles._();

  static const _local = 'local:';
  static String? _folder;

  /// Finds the folder. Called at startup and before saving a file.
  static Future<String> folder() async =>
      _folder = (await getApplicationDocumentsDirectory()).path;

  /// What to save for a file in the app's folder.
  static String toStored(String path) {
    final folder = _folder;
    return folder != null && path.startsWith('$folder/')
        ? path.substring(folder.length + 1)
        : path;
  }

  /// The file behind a saved name. Also finds files saved with a full path by
  /// an older version, after the folder has moved.
  static File resolve(String stored) {
    final folder = _folder;
    if (folder == null) return File(stored);
    final isFull = stored.startsWith('/') || File(stored).isAbsolute;
    if (!isFull) return File('$folder/$stored');
    const mark = '/Documents/';
    final at = stored.lastIndexOf(mark);
    if (at < 0 || File(stored).existsSync()) return File(stored);
    return File('$folder/${stored.substring(at + mark.length)}');
  }

  /// A message's content for a file that hasn't been uploaded.
  static String localContent(String path) => '$_local${toStored(path)}';

  static bool isLocal(String content) => content.startsWith(_local);

  /// The file behind [localContent].
  static File fromContent(String content) =>
      resolve(content.substring(_local.length));
}
