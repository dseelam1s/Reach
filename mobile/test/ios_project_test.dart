import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// The iPhone project can't be built on Windows; this catches the slips that
/// only show up on a Mac.
void main() {
  String read(String path) => File(path).readAsStringSync();
  final project = read('ios/Runner.xcodeproj/project.pbxproj');

  test('every Swift file is part of the app', () {
    for (final f in Directory('ios/Runner').listSync().whereType<File>()) {
      final name = f.uri.pathSegments.last;
      if (name.endsWith('.swift')) {
        expect(project, contains('/* $name in Sources */,'), reason: name);
      }
    }
  });

  test('push stays off until the Apple account exists', () {
    for (final c in ['Debug', 'Release']) {
      expect(read('ios/Flutter/$c.xcconfig'), contains('#include? "Push.xcconfig"'));
    }
    expect(project, isNot(contains('CODE_SIGN_ENTITLEMENTS')));
    expect(read('ios/Flutter/Push.xcconfig.example'),
        contains('CODE_SIGN_ENTITLEMENTS = Runner/Runner.entitlements'));
    expect(read('ios/Runner/Runner.entitlements'), contains('aps-environment'));
    expect(read('ios/Runner/Info.plist'), contains('<string>voip</string>'));
  });
}
