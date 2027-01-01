import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:bitchat_messenger/core/backup_cipher.dart';
import 'package:bitchat_messenger/core/database_service.dart';
import 'package:bitchat_messenger/core/server_service.dart';
import 'package:bitchat_messenger/features/chat/models/message.dart';

/// Backs up and restores message history via the server.
///
/// Privacy: the export is encrypted to the user's own key before
/// upload — the server stores ciphertext only and can never read messages.
///
/// Backup runs at most once per 24h (on app start) plus whenever [backupNow]
/// is called. A phone first fetches the backup that is already there: until
/// that has worked it uploads nothing, as that would replace the full history
/// with the little a new phone has.
class MessageBackupService {
  static final MessageBackupService _instance =
      MessageBackupService._internal();
  factory MessageBackupService() => _instance;
  MessageBackupService._internal();

  static const _lastBackupKey = 'last_message_backup_at';
  static const _restoredKey = 'message_backup_restored';
  static const _maxMessages = 2000;

  /// The server refuses more than 3 000 000 characters.
  @visibleForTesting
  static int maxLength = 2900000;

  final _cipher = BackupCipher();
  Future<int?>? _restoring;

  /// When this phone last backed up its messages, if ever.
  Future<DateTime?> lastBackup() async {
    final at = (await SharedPreferences.getInstance()).getInt(_lastBackupKey);
    return at == null ? null : DateTime.fromMillisecondsSinceEpoch(at);
  }

  /// Back up if the last successful backup is older than 24h.
  /// Fire-and-forget — never throws.
  Future<void> backupIfDue({
    required DatabaseService dbService,
    required String privateKey,
    required String publicKey,
  }) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final last = prefs.getInt(_lastBackupKey) ?? 0;
      final now = DateTime.now().millisecondsSinceEpoch;
      if (now - last < const Duration(hours: 24).inMilliseconds) return;
      await backupNow(
          dbService: dbService, privateKey: privateKey, publicKey: publicKey);
    } catch (_) {}
  }

  /// Encrypt the most recent messages and upload. Returns true on success.
  Future<bool> backupNow({
    required DatabaseService dbService,
    required String privateKey,
    required String publicKey,
  }) async {
    try {
      if (!ServerService().isAuthenticated) return false;
      final restored = await restoreOnce(
          dbService: dbService, privateKey: privateKey, publicKey: publicKey);
      if (restored == null) return false;

      var messages =
          await dbService.getRecentMessagesForBackup(limit: _maxMessages);
      if (messages.isEmpty) return false;

      Future<String> pack() => _cipher.encrypt(privateKey, publicKey,
          jsonEncode(messages.map((m) => m.toMap()).toList()));
      var encrypted = await pack();
      while (encrypted.length > maxLength && messages.length > 1) {
        // Newest first: better to lose the oldest than to have no backup.
        messages = messages.sublist(0, messages.length ~/ 2);
        encrypted = await pack();
      }
      final ok = await ServerService().saveMessagesBackup(encrypted);
      if (ok) {
        final prefs = await SharedPreferences.getInstance();
        await prefs.setInt(
            _lastBackupKey, DateTime.now().millisecondsSinceEpoch);
      }
      return ok;
    } catch (e) {
      debugPrint('[BACKUP] messages not backed up: $e');
      return false;
    }
  }

  /// Merges the backup on the server into the local DB, once per phone.
  /// Nothing local is ever overwritten. Returns the number of messages in it,
  /// or null if the server couldn't be asked: then it is tried again next time.
  Future<int?> restoreOnce({
    required DatabaseService dbService,
    required String privateKey,
    required String publicKey,
  }) {
    return _restoring ??= _restore(dbService, privateKey, publicKey)
        .whenComplete(() {
      _restoring = null;
    });
  }

  Future<int?> _restore(
      DatabaseService dbService, String privateKey, String publicKey) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      // A phone that has made a backup before has nothing to fetch.
      if (prefs.getBool(_restoredKey) == true ||
          prefs.containsKey(_lastBackupKey)) {
        return 0;
      }
      final encrypted = await ServerService().fetchMessagesBackup();
      if (encrypted == null) return null;

      var list = const <dynamic>[];
      if (encrypted.isNotEmpty) {
        try {
          list = jsonDecode(
                  await _cipher.decrypt(privateKey, publicKey, encrypted))
              as List<dynamic>;
        } catch (e) {
          // It can't be read now or later, so it must not block new backups.
          debugPrint('[BACKUP] unreadable: $e');
        }
      }
      for (final item in list) {
        await dbService.insertMessageIfAbsent(
            Message.fromMap(Map<String, dynamic>.from(item as Map)));
      }
      await prefs.setBool(_restoredKey, true);
      return list.length;
    } catch (e) {
      debugPrint('[BACKUP] messages not restored: $e');
      return null;
    }
  }
}
