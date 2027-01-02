import 'package:flutter/foundation.dart';

import 'package:bitchat_messenger/core/database_service.dart';
import 'package:bitchat_messenger/core/server_service.dart';

/// Who I blocked and muted.
///
/// Kept in memory for instant checks, in the local DB so it works offline,
/// and on the server so it also covers push notifications and a new phone.
class PeerSettingsService extends ChangeNotifier {
  PeerSettingsService(this._db);

  /// "Always" — far enough away, and a plain number on every platform.
  static const mutedForever = 4102444800; // 2100-01-01

  final DatabaseService _db;
  final _blocked = <String>{};
  final _mutedUntil = <String, int>{};
  Future<void> _lastSync = Future.value();
  int _changes = 0;
  bool _disposed = false;

  static int get _now => DateTime.now().millisecondsSinceEpoch ~/ 1000;

  bool isBlocked(String pubkey) => _blocked.contains(pubkey);
  bool isMuted(String pubkey) => (_mutedUntil[pubkey] ?? 0) > _now;
  List<String> get blocked => _blocked.toList();

  /// People and groups.
  List<String> get muted =>
      [for (final e in _mutedUntil.entries) if (e.value > _now) e.key];
  int muteEnd(String pubkey) => _mutedUntil[pubkey] ?? 0;

  /// Read the saved settings. Must finish before messages are processed.
  Future<void> load() async {
    List<Map<String, dynamic>> rows;
    int seen;
    do {
      seen = _changes;
      rows = await _db.getPeerSettings();
    } while (seen != _changes); // changed while reading — read again
    // No await from here on: a gap would let a blocked person through.
    _blocked.clear();
    _mutedUntil.clear();
    for (final row in rows) {
      final pubkey = row['pubkey'] as String;
      if (row['blocked'] == 1) _blocked.add(pubkey);
      _mutedUntil[pubkey] = row['mutedUntil'] as int;
    }
    if (!_disposed) notifyListeners();
  }

  Future<void> setBlocked(String pubkey, bool blocked) async {
    blocked ? _blocked.add(pubkey) : _blocked.remove(pubkey);
    await _save(pubkey);
  }

  /// [until] in Unix seconds; 0 unmutes.
  Future<void> setMutedUntil(String pubkey, int until) async {
    _mutedUntil[pubkey] = until;
    await _save(pubkey);
  }

  Future<void> _save(String pubkey) async {
    _changes++;
    if (!_disposed) notifyListeners();
    await _db.savePeerSetting(pubkey,
        blocked: isBlocked(pubkey),
        mutedUntil: _mutedUntil[pubkey] ?? 0,
        synced: false);
    _changes++;
    sync(); // in the background; repeated on the next login if it fails
  }

  /// Push local changes, then pull the server's copy (e.g. after reinstall).
  /// Runs one at a time so an older change can't overwrite a newer one.
  Future<void> sync() => _lastSync = _lastSync.then((_) => _sync());

  Future<void> _sync() async {
    try {
      for (final row in await _db.getPeerSettings(unsyncedOnly: true)) {
        final ok = await ServerService().savePeerSetting(
          row['pubkey'] as String,
          blocked: row['blocked'] == 1,
          mutedUntil: row['mutedUntil'] as int,
        );
        if (!ok) return;
        await _db.markPeerSettingSynced(row);
      }
      final remote = await ServerService().fetchPeerSettings();
      if (remote == null || _disposed) return;
      for (final r in remote) {
        await _db.savePeerSettingFromServer(
          r['pubkey'] as String,
          blocked: r['blocked'] as bool,
          mutedUntil: r['muted_until'] as int,
        );
      }
      if (remote.isNotEmpty) await load();
    } catch (e) {
      debugPrint('[peers] sync failed: $e');
    }
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}
