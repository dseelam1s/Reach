import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:bitchat_messenger/core/app_files.dart';
import 'package:bitchat_messenger/core/media_store.dart';
import 'package:bitchat_messenger/features/contacts/models/contact.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory tmp;
  late String docs;

  /// The app was updated: the same files, in a new folder.
  Future<void> moveFolder(String to) async {
    final next = '${tmp.path}/$to/Documents';
    await Directory('${tmp.path}/$to').create();
    await Directory(docs).rename(next);
    docs = next;
    await AppFiles.folder();
  }

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('reach_files_test');
    docs = '${tmp.path}/A/Documents';
    await Directory('$docs/avatars').create(recursive: true);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
            const MethodChannel('plugins.flutter.io/path_provider'),
            (_) async => docs);
    await AppFiles.folder();
  });
  tearDown(() => tmp.delete(recursive: true));

  test('an unsent photo still opens after an app update', () async {
    final file = await File('$docs/img_out_1.jpg').writeAsBytes([1, 2]);
    final content = AppFiles.localContent(file.path);
    expect(content, 'local:img_out_1.jpg');
    await moveFolder('B');
    expect(await (await MediaStore().open(content)).readAsBytes(), [1, 2]);
  });

  test('so does one saved with its full path by an older version', () async {
    await File('$docs/img_ble_1.jpg').writeAsBytes([3]);
    final old = 'local:$docs/img_ble_1.jpg';
    expect(await AppFiles.fromContent(old).readAsBytes(), [3]);
    await moveFolder('B');
    expect(await AppFiles.fromContent(old).readAsBytes(), [3]);
  });

  test('and a contact\'s picture', () async {
    final file = await File('$docs/avatars/ab.jpg').writeAsBytes([4]);
    final row =
        Contact(pubkey: 'ab', profilePictureLocalPath: file.path).toMap();
    expect(row['profilePictureLocalPath'], 'avatars/ab.jpg');
    await moveFolder('B');
    final path = Contact.fromMap(row).profilePictureLocalPath!;
    expect(await File(path).readAsBytes(), [4]);
    expect(Contact(pubkey: 'x').toMap()['profilePictureLocalPath'], isNull);
  });

  test('a file outside the folder keeps its path', () {
    final other = '${tmp.path}/picked.jpg';
    expect(AppFiles.fromContent(AppFiles.localContent(other)).path, other);
  });
}
