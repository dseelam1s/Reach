import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// The read receipts switch. Off means others aren't told when I read their
/// messages, and I don't see when they read mine.
class ReadReceipts {
  ReadReceipts._();

  static const _key = 'read_receipts';
  static final enabled = ValueNotifier<bool>(true);

  static Future<void> load() async {
    final prefs = await SharedPreferences.getInstance();
    enabled.value = prefs.getBool(_key) ?? true;
  }

  static Future<void> set(bool on) async {
    enabled.value = on;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_key, on);
  }
}
