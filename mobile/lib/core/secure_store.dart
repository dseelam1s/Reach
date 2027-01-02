import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// The phone's protected storage, which holds the account key. Everything in
/// the app has to use this one.
///
/// By default the library deletes everything it holds when Android can't read
/// it once. That would be the end of an account without a backup, so reading
/// fails instead and can be tried again.
const secureStore = FlutterSecureStorage(
  aOptions: AndroidOptions(resetOnError: false),
);

/// Empties the storage even if it can't be read any more.
Future<void> eraseSecureStore() => secureStore.deleteAll(
    aOptions: const AndroidOptions(resetOnError: true));
