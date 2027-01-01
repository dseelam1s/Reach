import 'package:firebase_core/firebase_core.dart' show FirebaseOptions;

/// Whether [o] looks like a real Firebase setup, not a placeholder.
///
/// Must be checked before Firebase starts: on iOS a malformed key raises a
/// native exception that Dart can't catch, and the app closes at launch.
bool isRealFirebaseConfig(FirebaseOptions o) {
  // The same key format the iOS Firebase library insists on.
  final key = RegExp(r'^A[A-Za-z0-9_-]{38}$');
  final appId = RegExp(r'^\d+:(\d+):(ios|android|web):([0-9a-f]+)$');
  final onlyZeros = RegExp(r'^0*$');

  final app = appId.firstMatch(o.appId);
  return key.hasMatch(o.apiKey) &&
      app != null &&
      !onlyZeros.hasMatch(app[1]!) &&
      !onlyZeros.hasMatch(app[3]!) &&
      !onlyZeros.hasMatch(o.messagingSenderId) &&
      o.projectId.isNotEmpty;
}
