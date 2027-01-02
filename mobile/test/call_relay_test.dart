import 'dart:convert';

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

  test('calls use the relay the server hands out, asked once an hour', () async {
    var asked = 0;
    final calls = service()
      ..fetchIceServers = () async {
        asked++;
        return relay;
      };
    await calls.refreshIceServers();
    await calls.refreshIceServers();
    expect(calls.iceServers, relay);
    expect(asked, 1);
  });

  test('without an answer the previous relay stays, and it asks again', () async {
    final calls = service();
    final answers = [
      () async => throw Exception('offline'),
      () async => null,
      () async => relay,
    ];
    calls.fetchIceServers = () => answers.removeAt(0)();
    await calls.refreshIceServers();
    await calls.refreshIceServers();
    expect(calls.iceServers, CallService.builtInIceServers);
    await calls.refreshIceServers();
    expect(calls.iceServers, relay);
  });

  test('a server without a relay leaves the built-in one', () async {
    final calls = service()..fetchIceServers = () async => [];
    await calls.refreshIceServers();
    expect(calls.iceServers, CallService.builtInIceServers);
  });

  test('the server is asked with the sign-in', () async {
    String b64(Object o) =>
        base64Url.encode(utf8.encode(jsonEncode(o))).replaceAll('=', '');
    final token = '${b64({})}.${b64({'exp': 4102444800})}.x';
    FlutterSecureStorage.setMockInitialValues(
        {'server_access_token': token, 'server_refresh_token': 'r'});
    final servers = await http.runWithClient(
        () => ServerService().getIceServers(),
        () => MockClient((req) async {
              expect(req.url.path, endsWith('/calls/ice/'));
              expect(req.headers['Authorization'], 'Bearer $token');
              return http.Response(jsonEncode({'ice_servers': relay}), 200);
            }));
    expect(servers, relay);
  });
}
