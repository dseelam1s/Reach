import 'dart:io';

import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:bitchat_messenger/core/database_service.dart';

/// Erases everything Reach keeps on this phone, after the account was deleted
/// on the server.
class AccountWipe {
  AccountWipe._();

  static const _pendingKey = 'account_wipe_pending';

  /// True if a wipe was started but the app was closed before it finished.
  static Future<bool> isPending() async =>
      (await SharedPreferences.getInstance()).getBool(_pendingKey) ?? false;

  static Future<void> markPending() async =>
      (await SharedPreferences.getInstance()).setBool(_pendingKey, true);

  /// Safe to run again. The keys go first, so the old account can't sign
  /// itself back in; the pending mark goes last, with the preferences.
  ///
  /// [documents] and [cache] are for tests. Everything in the cache is
  /// deleted, so by default that only happens on a phone, where the folder
  /// belongs to this app alone; on a computer it is shared by all programs.
  static Future<void> run(DatabaseService db,
      {Directory? documents, Directory? cache}) async {
    await markPending();
    await const FlutterSecureStorage().deleteAll();
    await db.deleteEverything();
    await _deleteFiles(
      documents ?? await getApplicationDocumentsDirectory(),
      cache ??
          (Platform.isAndroid || Platform.isIOS
              ? await getTemporaryDirectory()
              : null),
    );
    try {
      await FirebaseMessaging.instance.deleteToken();
    } catch (_) {} // Firebase not set up, or offline: the server forgot it
    await (await SharedPreferences.getInstance()).clear();
  }

  static Future<void> _deleteFiles(Directory docs, Directory? cache) async {
    // Only what we wrote ourselves: on iOS the database lives here too.
    await _deleteIn(docs, (name) =>
        RegExp(r'^(img_out_|img_ble_|voice_out_|group_out_|ember_)').hasMatch(name));
    await _deleteIn(Directory('${docs.path}/avatars'), (_) => true);
    // Recordings and cached pictures. The OS may clear this at any time.
    if (cache != null) await _deleteIn(cache, (_) => true);
  }

  static Future<void> _deleteIn(
      Directory dir, bool Function(String name) matches) async {
    if (!await dir.exists()) return;
    await for (final entry in dir.list()) {
      if (!matches(entry.uri.pathSegments.lastWhere((s) => s.isNotEmpty))) {
        continue;
      }
      try {
        await entry.delete(recursive: true);
      } catch (e) {
        debugPrint('[wipe] could not delete a file: $e');
      }
    }
  }
}
