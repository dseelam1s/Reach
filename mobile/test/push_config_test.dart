import 'package:firebase_core/firebase_core.dart' show FirebaseOptions;
import 'package:flutter_test/flutter_test.dart';

import 'package:bitchat_messenger/core/push_config.dart';

void main() {
  final goodKey = 'A${'b' * 38}'; // right shape, not a real key

  FirebaseOptions options({
    String? apiKey,
    String appId = '1:123456789012:ios:0a1b2c3d4e5f',
    String sender = '123456789012',
    String project = 'some-project',
  }) =>
      FirebaseOptions(
        apiKey: apiKey ?? goodKey,
        appId: appId,
        messagingSenderId: sender,
        projectId: project,
      );

  test('a well-formed config turns push on', () {
    expect(isRealFirebaseConfig(options()), isTrue);
  });

  test('the placeholder from the test build never reaches Firebase', () {
    expect(
      isRealFirebaseConfig(const FirebaseOptions(
        apiKey: 'dummy-api-key',
        appId: '1:000000000000:ios:0000000000000000000000',
        messagingSenderId: '000000000000',
        projectId: 'reach-dummy-test',
      )),
      isFalse,
    );
  });

  test('each missing or malformed value turns push off', () {
    for (final bad in [
      options(apiKey: ''),
      options(apiKey: 'dummy-api-key'),
      options(apiKey: 'B${'b' * 38}'),
      options(apiKey: 'A${'b' * 37}!'),
      options(appId: ''),
      options(appId: 'not-an-app-id'),
      options(appId: '1:123456789012:ios:000000'),
      options(sender: ''),
      options(sender: '000000000000'),
      options(project: ''),
    ]) {
      expect(isRealFirebaseConfig(bad), isFalse, reason: '${bad.asMap}');
    }
  });
}
