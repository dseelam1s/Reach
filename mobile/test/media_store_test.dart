import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:bitchat_messenger/core/media_store.dart';
import 'package:bitchat_messenger/core/widgets/chat_photo.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const url = 'https://cdn.test/media.bin';
  // A 1x1 picture.
  final photo = base64Decode(
      'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==');

  late Directory tmp;
  late Uint8List stored; // what the internet has
  late List<Uri> downloads;
  late bool online;

  T withServer<T>(T Function() body) => http.runWithClient(
      body,
      () => MockClient((req) async {
            if (req.url.path.endsWith('media/upload/')) {
              final raw = req.bodyBytes;
              // The one part of the form: between its headers and the end mark.
              final text = latin1.decode(raw);
              final start = text.indexOf('\r\n\r\n') + 4;
              stored = raw.sublist(start, text.lastIndexOf('\r\n--'));
              return http.Response(jsonEncode({'url': url}), 200);
            }
            if (req.url.host == 'cdn.test') {
              downloads.add(req.url);
              if (!online) throw const SocketException('offline');
              return http.Response.bytes(stored, 200);
            }
            return http.Response('{}', 200);
          }));

  setUpAll(() async {
    String b64(Object o) =>
        base64Url.encode(utf8.encode(jsonEncode(o))).replaceAll('=', '');
    FlutterSecureStorage.setMockInitialValues({
      'server_access_token': '${b64({})}.${b64({'exp': 4102444800})}.x',
      'server_refresh_token': 'refresh',
    });
    SharedPreferences.setMockInitialValues({});
  });

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('reach_media_test');
    downloads = [];
    online = true;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
            const MethodChannel('plugins.flutter.io/path_provider'),
            (_) async => tmp.path);
  });
  tearDown(() => tmp.delete(recursive: true));

  Future<String> send() async => MediaStore()
      .upload(await File('${tmp.path}/p.jpg').writeAsBytes(photo));

  void forget() => Directory('${tmp.path}/media').deleteSync(recursive: true);

  test('only scrambled data is uploaded, and the key never leaves', () async {
    await withServer(() async {
      final source = await send();
      expect(latin1.decode(stored), isNot(contains('IHDR')));
      await MediaStore().open(source);
      expect(downloads, isEmpty); // the sender has it already

      forget(); // the other phone
      final files = await Future.wait(
          [MediaStore().open(source), MediaStore().open(source)]);
      expect(await files.first.readAsBytes(), photo);
      await MediaStore().open(source);
      expect(downloads, [Uri.parse(url)]); // once, and without the key
    });
  });

  test('a changed file is refused', () async {
    await withServer(() async {
      final source = await send();
      forget();
      stored[40] ^= 1;
      await expectLater(MediaStore().open(source), throwsA(anything));
      stored[40] ^= 1;
      expect(await (await MediaStore().open(source)).readAsBytes(), photo);
    });
  });

  testWidgets('a photo that did not load can be tried again', (tester) async {
    // Real files and encryption need real time.
    Future<void> settle() async {
      for (var i = 0; i < 5; i++) {
        await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 40)));
        await tester.pump();
      }
    }

    await withServer(() async {
      final source = (await tester.runAsync(send))!;
      forget();
      online = false;
      await tester.runAsync(() => tester.pumpWidget(MaterialApp(
          home: ChatPhoto(source: source, width: 100, height: 100))));
      await settle();
      expect(find.byType(Image), findsNothing);
      online = true;
      await tester.runAsync(
          () => tester.tap(find.textContaining('Tap to retry')));
      await settle();
      expect(find.byType(Image), findsOneWidget);
    });
  });
}
