import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:bitchat_messenger/core/server_service.dart';

/// "Visible to others": whether strangers can find me on the radar and by
/// search. Kept on the phone, so it holds offline and after a restart, and on
/// the server, which runs the search.
class VisibilityService extends ChangeNotifier {
  static const _key = 'visible_to_others';
  static const _unsyncedKey = 'visible_to_others_unsynced';

  bool _visible = true;
  bool _synced = true;
  bool _disposed = false;

  bool get visible => _visible;

  /// False while the server, and so the search, still has the old choice.
  bool get synced => _synced;

  Future<void> load() async {
    final prefs = await SharedPreferences.getInstance();
    _visible = prefs.getBool(_key) ?? true;
    _synced = !(prefs.getBool(_unsyncedKey) ?? false);
    _notify();
  }

  Future<void> setVisible(bool visible) async {
    await _store(visible, synced: false);
    await sync();
  }

  /// Sends my choice to the server or, if there is nothing to send, takes the
  /// server's (e.g. after restoring the account on a new phone).
  Future<void> sync() async {
    try {
      if (!_synced) {
        final sent = _visible;
        final ok = await ServerService()
            .updateProfile(isPublic: sent, isDiscoverableNearby: sent);
        if (ok && sent == _visible) await _store(sent, synced: true);
        return;
      }
      final profile = await ServerService().getMyProfile();
      final remote = profile?['is_public'] as bool?;
      // _synced again: it may have been changed while we were asking.
      if (remote != null && remote != _visible && _synced) {
        await _store(remote, synced: true);
      }
    } catch (e) {
      debugPrint('[visibility] sync failed: $e');
    }
  }

  Future<void> _store(bool visible, {required bool synced}) async {
    _visible = visible;
    _synced = synced;
    _notify();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_key, visible);
    await prefs.setBool(_unsyncedKey, !synced);
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}

/// What the visibility switch means right now.
String visibilityText({required bool visible, required bool synced}) {
  final radar = visible
      ? 'People can find you on the radar'
      : 'You\'re hidden from the radar';
  if (!synced) return '$radar. Search changes once you\'re online.';
  return visible
      ? '$radar and by search.'
      : '$radar and search. People you chat with can still reach you.';
}
