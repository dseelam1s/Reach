import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:bitchat_messenger/core/backup_cipher.dart';
import 'package:bitchat_messenger/features/contacts/models/contact.dart';
import 'package:bitchat_messenger/core/database_service.dart';
import 'package:bitchat_messenger/features/profile/services/profile_picture_cache_service.dart';
import 'package:bitchat_messenger/core/server_service.dart';

/// Backs up and restores the user's contact list via the server.
///
/// Privacy: contacts are encrypted with the user's own private key
/// before upload — the server stores ciphertext only and cannot read names
/// or pubkeys.
///
/// Backup format (before encryption):
///   [{"pubkey": "...", "name": "...", "isNameCustomized": true/false}, ...]
///
/// Backup is triggered:
///   - After any contact is added/updated/deleted
///   - On every start, for changes made while offline
///
/// A phone first fetches the backup that is already there: until that has
/// worked it uploads nothing, as that would replace the full list with the
/// few contacts a new phone has.
class ContactsBackupService {
  static final ContactsBackupService _instance = ContactsBackupService._internal();
  factory ContactsBackupService() => _instance;
  ContactsBackupService._internal();

  static const _restoredKey = 'contacts_backup_restored';

  final _cipher = BackupCipher();
  Future<int?>? _restoring;
  Future<void> _lastBackup = Future.value();

  // ── Upload ──────────────────────────────────────────────────────────────

  /// Encrypt all real (non-pending) contacts and upload to server.
  /// Never throws: if it fails, it is done again on the next change or start.
  Future<void> backup({
    required DatabaseService dbService,
    required String privateKey,
    required String publicKey,
  }) {
    // One at a time, so an older list can't arrive after a newer one.
    return _lastBackup =
        _lastBackup.then((_) => _backup(dbService, privateKey, publicKey));
  }

  Future<void> _backup(
      DatabaseService dbService, String privateKey, String publicKey) async {
    try {
      if (!ServerService().isAuthenticated) return;
      final restored = await restoreOnce(
          dbService: dbService, privateKey: privateKey, publicKey: publicKey);
      if (restored == null) return;

      final contacts = await dbService.getAllContacts();
      // Only back up real contacts — skip pending (unresolved short IDs)
      final payload = [
        for (final c in contacts)
          if (!c.isPending)
            {
              'pubkey': c.pubkey,
              'name': c.name ?? '',
              'isNameCustomized': c.isNameCustomized,
            }
      ];
      await ServerService().saveContactsBackup(
          await _cipher.encrypt(privateKey, publicKey, jsonEncode(payload)));
    } catch (e) {
      debugPrint('[BACKUP] contacts not backed up: $e');
    }
  }

  // ── Restore ─────────────────────────────────────────────────────────────

  /// Merges the list on the server into the local DB, once per phone. Returns
  /// the number of contacts added, or null if the server couldn't be asked:
  /// then it is tried again next time.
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
      if (prefs.getBool(_restoredKey) == true) return 0;
      final encrypted = await ServerService().fetchContactsBackup();
      if (encrypted == null) return null;

      var list = const <dynamic>[];
      if (encrypted.isNotEmpty) {
        try {
          list = jsonDecode(
                  await _cipher.decrypt(privateKey, publicKey, encrypted))
              as List<dynamic>;
        } catch (e) {
          // It can't be read now or later, so it must not block new backups.
          debugPrint('[BACKUP] contacts unreadable: $e');
        }
      }

      var added = 0;
      for (final item in list.whereType<Map>()) {
        final pubkey = item['pubkey'];
        if (pubkey is! String || pubkey.isEmpty) continue;
        final saved = item['name'];
        final name = saved is String && saved.isNotEmpty ? saved : null;
        final chosen = name != null && item['isNameCustomized'] == true;

        final local = await dbService.getContactByPubkey(pubkey);
        if (local == null) {
          await dbService.insertContact(Contact(
              pubkey: pubkey, name: name, isNameCustomized: chosen));
          _fetchAndCacheProfile(dbService, pubkey);
          added++;
        } else if (chosen && !local.isNameCustomized) {
          // Added again on this phone: keep the name they were given before.
          await dbService.insertContact(
              local.copyWith(name: name, isNameCustomized: true));
        }
      }
      await prefs.setBool(_restoredKey, true);
      return added;
    } catch (e) {
      debugPrint('[BACKUP] contacts not restored: $e');
      return null;
    }
  }

  // ── Helpers ─────────────────────────────────────────────────────────────

  void _fetchAndCacheProfile(DatabaseService dbService, String pubkey) {
    () async {
      try {
        final result = await ServerService().getProfile(pubkey);
        if (result == null) return;

        final picUrl = result['profile_picture_url'] as String?;
        final name = result['display_name'] as String?;

        if (name != null && name.isNotEmpty) {
          await dbService.updateContactName(pubkey, name);
        }
        if (picUrl != null && picUrl.isNotEmpty) {
          await dbService.updateContactProfilePicture(pubkey, picUrl);
          final localPath = await ProfilePictureCacheService().download(pubkey, picUrl);
          if (localPath != null) {
            await dbService.updateContactLocalProfilePicture(pubkey, localPath);
          }
        }
      } catch (_) {}
    }();
  }
}
