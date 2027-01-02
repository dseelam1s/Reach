import 'dart:convert';
import 'dart:io';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:bitchat_messenger/core/nostr_service.dart';
import 'package:bitchat_messenger/core/server_service.dart';
import 'package:bitchat_messenger/core/signaling_service.dart';
import 'package:bitchat_messenger/features/calls/services/call_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const relay = [
    {'urls': 'turn:t.test:443', 'username': 'u', 'credential': 'c'}
  ];
  CallService service() => CallService(
      nostrService: NostrService(), signalingService: SignalingService());

  CallRelay lasting(Duration time) => CallRelay(relay, time);
  const day = Duration(hours: 24);

  test('the relay is kept, and renewed before its login expires', () {
    fakeAsync((time) {
      var asked = 0;
      final calls = service()
        ..fetchRelay = () async {
          asked++;
          return lasting(day);
        };
      calls.refreshRelay();
      calls.refreshRelay(); // while the first is on its way
      time.flushMicrotasks();
      calls.refreshRelay();
      time.flushMicrotasks();
      expect(calls.iceServers, relay);
      expect(asked, 1);
      time.elapse(const Duration(hours: 23, minutes: 1));
      calls.refreshRelay();
      time.flushMicrotasks();
      expect(asked, 2);
    });
  });

  test('an expired login is never used', () {
    fakeAsync((time) {
      final calls = service()..fetchRelay = () async => lasting(day);
      calls.refreshRelay();
      time.flushMicrotasks();
      calls.fetchRelay = () async => throw Exception('offline');
      time.elapse(const Duration(hours: 23, minutes: 30));
      calls.refreshRelay();
      time.flushMicrotasks();
      expect(calls.iceServers, relay); // still good for half an hour
      time.elapse(const Duration(minutes: 31));
      expect(calls.iceServers, CallService.stunOnly);
    });
  });

  test('without an answer calls use STUN only, and it asks again', () async {
    final calls = service();
    expect(calls.iceServers, CallService.stunOnly);
    final answers = [
      () async => throw Exception('offline'),
      () async => null,
      () async => lasting(day),
    ];
    calls.fetchRelay = () => answers.removeAt(0)();
    await calls.refreshRelay();
    await calls.refreshRelay();
    expect(calls.iceServers, CallService.stunOnly);
    await calls.refreshRelay();
    expect(calls.iceServers, relay);
  });

  test('the app itself contains no login for a relay', () {
    expect(jsonEncode(CallService.stunOnly),
        allOf(isNot(contains('turn')), isNot(contains('credential'))));
    for (final file in Directory('lib').listSync(recursive: true)) {
      if (file is! File || !file.path.endsWith('.dart')) continue;
      expect(file.readAsStringSync(), isNot(matches(RegExp(r"turns?:[a-z]"))),
          reason: file.path);
    }
  });

  test('the server is asked with the sign-in', () async {
    String b64(Object o) =>
        base64Url.encode(utf8.encode(jsonEncode(o))).replaceAll('=', '');
    final token = '${b64({})}.${b64({'exp': 4102444800})}.x';
    FlutterSecureStorage.setMockInitialValues(
        {'server_access_token': token, 'server_refresh_token': 'r'});
    late http.Response answer; // the client is kept between requests
    Future<CallRelay?> ask(Map<String, dynamic> body, [int status = 200]) {
      answer = http.Response(jsonEncode(body), status);
      return http.runWithClient(
        () => ServerService().getCallRelay(),
        () => MockClient((req) async {
              expect(req.url.path, endsWith('/calls/ice/'));
              expect(req.headers['Authorization'], 'Bearer $token');
              return answer;
            }));
    }

    final got = await ask({'ice_servers': relay, 'expires_in': 7200});
    expect(got!.servers, relay);
    expect(got.lasts(const Duration(minutes: 119)), isTrue);
    expect(got.lasts(const Duration(minutes: 121)), isFalse);
    // Metered is down, or the server is.
    expect(await ask({'ice_servers': [], 'expires_in': null}), isNull);
    expect(await ask({}, 503), isNull);
  });
}
