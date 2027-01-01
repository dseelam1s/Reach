import 'dart:convert';
import 'dart:isolate';

import 'package:cryptography/cryptography.dart';
import 'package:cryptography/dart.dart';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:bitchat_messenger/core/server_service.dart';
import 'package:bitchat_messenger/features/contacts/models/contact.dart';

/// Backs up the private key on the server, locked with a password.
///
/// The password is stretched once (PBKDF2-SHA256, salted with the short ID)
/// into a master key, from which two independent keys are made:
///  * one encrypts the private key (AES-256-GCM) and never leaves the phone;
///  * one is the "proof" the server asks for before handing the backup out.
/// So the server can't read the backup, and a stranger can't even fetch it.
///
/// Blob format (base64): [12B nonce][16B MAC][ciphertext]
class BackupService {
  static final BackupService _instance = BackupService._internal();
  factory BackupService() => _instance;
  BackupService._internal();

  // Backups from before the proof existed used 'backup_active'. They can't
  // be restored any more, so they don't count and the user is asked again.
  static const _prefKey = 'backup_active_v2';
  static const _oldPrefKey = 'backup_active';

  /// Changing this makes existing backups unreadable.
  @visibleForTesting
  static int iterations = 600000;

  final _aesGcm = AesGcm.with256bits();

  // ── Status ───────────────────────────────────────────────────────────────

  Future<bool> isBackupActive() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getBool(_prefKey) ?? false;
  }

  /// True if the only backup is an old one that has to be made again.
  Future<bool> needsNewBackup() async {
    final prefs = await SharedPreferences.getInstance();
    return !await isBackupActive() && (prefs.getBool(_oldPrefKey) ?? false);
  }

  Future<void> _setBackupActive() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_prefKey, true);
    await prefs.remove(_oldPrefKey);
  }

  static const _snoozeKey = 'backup_reminder_after';

  /// Whether to remind the user that a lost phone means a lost account.
  Future<bool> shouldRemind() async {
    if (await isBackupActive()) return false;
    final prefs = await SharedPreferences.getInstance();
    return DateTime.now().millisecondsSinceEpoch >=
        (prefs.getInt(_snoozeKey) ?? 0);
  }

  Future<void> snoozeReminder(Duration time) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt(
        _snoozeKey, DateTime.now().add(time).millisecondsSinceEpoch);
  }

  // ── Keys ─────────────────────────────────────────────────────────────────

  static Future<({SecretKey key, String proof})> _derive(
      String password, String shortId) async {
    final rounds = iterations;
    // Takes seconds on a phone, so it runs off the UI thread.
    final master = await Isolate.run(() async {
      final pbkdf2 = DartPbkdf2(
        macAlgorithm: Hmac.sha256(),
        iterations: rounds,
        bits: 256,
        pauseFrequency: 0,
      );
      final key = await pbkdf2.deriveKey(
        secretKey: SecretKey(utf8.encode(password)),
        nonce: utf8.encode('reach-backup-v2:$shortId'),
      );
      return key.extractBytes();
    });
    Future<List<int>> expand(String use) async => (await Hmac.sha256()
            .calculateMac(utf8.encode(use), secretKey: SecretKey(master)))
        .bytes;
    final proof = await expand('proof');
    return (
      key: SecretKey(await expand('encryption')),
      proof: proof.map((b) => b.toRadixString(16).padLeft(2, '0')).join(),
    );
  }

  // ── Backup ───────────────────────────────────────────────────────────────

  /// Encrypts the private key and uploads it. True only once the server has
  /// confirmed it. Signs in and registers first if needed, because onboarding
  /// gets here before the app has connected.
  Future<bool> createBackup({
    required String privateKey,
    required String publicKey,
    required String displayName,
    required String password,
  }) async {
    final shortId = Contact.shortIdFor(publicKey);
    final keys = await _derive(password, shortId);
    final box = await _aesGcm.encrypt(utf8.encode(privateKey),
        secretKey: keys.key);
    final blob =
        base64Encode([...box.nonce, ...box.mac.bytes, ...box.cipherText]);
    final server = ServerService();
    Future<bool> upload() => server.backupEncryptedKey(blob, keys.proof);
    Future<bool> connect() async =>
        await server.wakeup() &&
        await server.authenticate(privateKey, publicKey) != null &&
        await server.registerShortId(shortId, displayName) != null;

    final success = (server.isAuthenticated && await upload()) ||
        (await connect() && await upload());
    if (success) await _setBackupActive();
    return success;
  }

  // ── Restore ──────────────────────────────────────────────────────────────

  /// Returns the private key, or a message for the user.
  Future<({String? privateKey, String? error})> restoreFromServer(
      String shortId, String password) async {
    final keys = await _derive(password, shortId);
    final res = await ServerService().restoreEncryptedKey(shortId, keys.proof);
    final error = switch (res.status) {
      200 => null,
      403 => 'Wrong ID or password, or there is no backup for #$shortId.',
      409 => 'This backup was made with an old version of Reach. Open Reach '
          'on your old phone and back up your key again.',
      429 => 'Too many wrong tries. Wait a while, then try again.',
      _ => 'Can\'t reach the server. Check your connection and try again.',
    };
    if (error != null) return (privateKey: null, error: error);
    try {
      final bytes = base64Decode(res.blob!);
      final plain = await _aesGcm.decrypt(
        SecretBox(bytes.sublist(28),
            nonce: bytes.sublist(0, 12), mac: Mac(bytes.sublist(12, 28))),
        secretKey: keys.key,
      );
      await _setBackupActive();
      return (privateKey: utf8.decode(plain), error: null);
    } catch (_) {
      return (privateKey: null, error: 'This backup is damaged.');
    }
  }
}
