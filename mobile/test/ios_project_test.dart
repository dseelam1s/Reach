import 'dart:convert';
import 'dart:io';
import 'dart:ui' show instantiateImageCodec;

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

  test('the app is called Reach', () {
    final plist = read('ios/Runner/Info.plist');
    for (final key in ['CFBundleDisplayName', 'CFBundleName']) {
      expect(plist,
          matches(RegExp('<key>$key</key>\\s*<string>Reach</string>')));
    }
  });

  test('every icon is the Reach one: right size, no transparency', () async {
    const dir = 'ios/Runner/Assets.xcassets/AppIcon.appiconset';
    final images = (jsonDecode(read('$dir/Contents.json')) as Map)['images'];
    for (final image in images as List) {
      final name = image['filename'] as String;
      final size = (double.parse((image['size'] as String).split('x').first) *
              int.parse((image['scale'] as String)[0]))
          .round();
      final bytes = File('$dir/$name').readAsBytesSync();
      expect(bytes[25], 2, reason: '$name must be RGB without alpha');

      final codec = await instantiateImageCodec(bytes);
      final picture = (await codec.getNextFrame()).image;
      expect((picture.width, picture.height), (size, size), reason: name);
      // Reach blue in the corner; the Flutter default is white there.
      final pixels = (await picture.toByteData())!;
      expect(pixels.getUint8(0), lessThan(80), reason: name);
      expect(pixels.getUint8(2), greaterThan(200), reason: name);
    }
  });
}
