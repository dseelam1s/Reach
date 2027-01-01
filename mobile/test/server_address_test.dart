import 'package:flutter_test/flutter_test.dart';

import 'package:bitchat_messenger/core/constants.dart';

void main() {
  test('REST and signaling use the same server, both encrypted', () {
    final rest = Uri.parse(AppConstants.serverBaseUrl);
    final socket = Uri.parse(AppConstants.signalingUrl);
    expect(rest.scheme, 'https');
    expect(socket.scheme, 'wss');
    expect(socket.host, rest.host);
    expect(rest.path, isEmpty); // paths are appended starting with "/"
    expect(socket.path, '/ws/signal/');
  });
}
