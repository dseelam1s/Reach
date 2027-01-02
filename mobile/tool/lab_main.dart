// A test build of Reach for phones in a lab, where nobody can tap or look.
// It starts the real app, finds the other phones running this build, and goes
// through the same steps with each of them. Every result is one log line:
//   LAB|<me>|<other>|<what>|PASS|<detail>
//
//   flutter build apk --debug -t tool/lab_main.dart --dart-define=LAB_RUN=Lab1
//
// Never ship it: it answers every call by itself.
import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:path_provider/path_provider.dart';
import 'package:record/record.dart';

import 'package:bitchat_messenger/core/constants.dart';
import 'package:bitchat_messenger/core/key_manager.dart';
import 'package:bitchat_messenger/core/media_store.dart';
import 'package:bitchat_messenger/core/server_service.dart';
import 'package:bitchat_messenger/features/calls/services/call_service.dart';
import 'package:bitchat_messenger/features/campfire/services/campfire_service.dart';
import 'package:bitchat_messenger/features/chat/models/message.dart';
import 'package:bitchat_messenger/features/chat/services/message_service.dart';
import 'package:bitchat_messenger/features/contacts/models/contact.dart';
import 'package:bitchat_messenger/main.dart' as app;

/// Phones only work with others of the same run.
const run = String.fromEnvironment('LAB_RUN', defaultValue: 'Lab1');

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final keys = KeyManager();
  if (!await keys.loadExistingKeys()) {
    await keys.generateKeyPair();
    final id = Contact.shortIdFor(keys.publicKey!);
    await keys.setUsername(
        '$run ${Platform.isIOS ? 'iPhone' : 'Android'} ${id.substring(0, 4)}');
  }
  app.onServicesReady = (messages, calls) => Lab(messages, calls, keys).start();
  app.main();
}

class Lab {
  Lab(this.messages, this.calls, this.keys);
  final MessageService messages;
  final CallService calls;
  final KeyManager keys;

  final _peers = <String, String>{}; // pubkey -> name, found on the server
  final _seen = <String>{}; // pubkeys that showed they are running now
  final _passed = <String>{};
  final _acked = <String>{}; // "peer what" the other phone confirmed
  final _sent = <String, (String, String)>{}; // message id -> peer, what
  final _pcs = <RTCPeerConnection>[];
  final lines = ValueNotifier<List<String>>([]);
  CampfireService? _fire;

  String get me => keys.publicKey!;
  String id(String pubkey) => Contact.shortIdFor(pubkey);

  void log(String line) {
    // ignore: avoid_print
    print('LAB|${id(me)}|$line');
    lines.value = [line, ...lines.value.take(60)];
  }

  void pass(String peer, String what, String detail) {
    _seen.add(peer);
    if (_passed.add('$peer $what')) log('${id(peer)}|$what|PASS|$detail');
  }

  void start() {
    log('-|start|INFO|${keys.username} ${Platform.operatingSystemVersion}');
    WidgetsBinding.instance.addPostFrameCallback((_) => app
        .navigatorKey.currentState
        ?.push(MaterialPageRoute(builder: (_) => LabScreen(this))));

    messages.messageStream.listen(_heard);
    final connect = calls.newConnection;
    calls.newConnection = (config) async {
      final pc = await connect(config);
      _pcs.add(pc);
      return pc;
    };
    calls.callStateStream.listen((call) async {
      if (call?.state != CallState.ringing) return;
      pass(call!.remotePubkey, 'rings', '');
      await Future<void>.delayed(const Duration(milliseconds: 700));
      if (calls.currentCall?.state == CallState.ringing) {
        await calls.acceptCall();
      }
    });
    Timer.periodic(const Duration(seconds: 2), (_) => _watch());
    Timer.periodic(const Duration(seconds: 15), (_) => _search());
    _search();
    _rounds();
  }

  Future<void> _search() async {
    final found = await ServerService().searchProfiles('$run ') ?? [];
    for (final p in found) {
      final key = p['pubkey'] as String;
      if (key != me && !_peers.containsKey(key)) {
        _peers[key] = p['display_name'] as String? ?? '';
        log('${id(key)}|on the server|INFO|${_peers[key]}');
      }
    }
  }

  /// Things that don't announce themselves.
  Future<void> _watch() async {
    for (final key in messages.nearbyUsers) {
      pass(key, 'discovered', 'Bluetooth or direct Wi-Fi');
      final name = messages.nearbyDeviceNames[key] ?? '';
      if (name.contains(run)) pass(key, 'name', name);
    }
    final call = calls.currentCall;
    if (call != null && _pcs.isNotEmpty) {
      try {
        for (final r in await _pcs.last.getStats()) {
          if (r.type != 'inbound-rtp') continue;
          final bytes = int.tryParse('${r.values['bytesReceived']}') ?? 0;
          if (bytes > 2000) {
            pass(call.remotePubkey, 'call',
                'sound arriving, $bytes bytes, ${call.direction.name}');
          }
        }
      } catch (_) {} // just closed
    }
  }

  Future<void> _heard(Message m) async {
    final sent = _sent[m.id];
    if (sent != null) {
      if (m.status == 'delivered' || m.status == 'read') {
        if (_acked.add('${sent.$1} ${sent.$2}')) {
          log('${id(sent.$1)}|confirmed ${sent.$2}|INFO|');
        }
      }
      return;
    }
    if (m.senderPubkey.isEmpty || m.senderPubkey == me) return;
    final from = m.senderPubkey;
    final late =
        '${DateTime.now().millisecondsSinceEpoch ~/ 1000 - m.timestamp} s';
    if (m.type == 'text' && m.content.startsWith('lab ')) {
      final what = m.content.substring(4);
      if (what == 'bluetooth text' && m.transport != 'bitchat') return;
      pass(from, what, '$late via ${m.transport}');
    }
    if (m.type == 'image' || m.type == 'voice_note') {
      final what = m.type == 'image' ? 'photo' : 'voice note';
      try {
        final size = await (await MediaStore().open(m.content)).length();
        if (size > 100) pass(from, what, '$late, $size bytes, ${m.transport}');
      } catch (e) {
        log('${id(from)}|$what|FAIL|could not open: $e');
      }
    }
  }

  // ── The steps, by the clock, so that all phones do the same at once ──────

  static const _round = 360;
  int get _now => DateTime.now().millisecondsSinceEpoch ~/ 1000;

  /// Waits until [second] of this round. False if that has passed.
  Future<bool> _at(int round, int second) async {
    final wait = round * _round + second - _now;
    if (wait < -8) return false;
    if (wait > 0) await Future<void>.delayed(Duration(seconds: wait));
    return true;
  }

  Future<void> _rounds() async {
    for (var round = _now ~/ _round;; round++) {
      for (final (name, second, step) in [
        ('bluetooth', 2, _bluetooth),
        ('internet', 62, _internet),
        ('campfire', 150, _campfire),
        ('calls', 240, _calls),
      ]) {
        if (!await _at(round, second)) continue;
        log('-|step|INFO|$name, near: ${messages.nearbyUsers.map(id).join(' ')}'
            ', online: ${messages.isSignalingConnected}');
        try {
          await step(round);
        } catch (e) {
          log('-|$name|FAIL|$e');
        }
      }
      await _at(round + 1, 0);
    }
  }

  Iterable<String> get _everyone => {..._peers.keys, ..._seen};

  Future<void> _send(String peer, String what, Future<String?> sending) async {
    final messageId = await sending;
    if (messageId != null) _sent[messageId] = (peer, what);
  }

  Future<void> _bluetooth(int round) async {
    messages.setMode(AppConstants.modeOffline);
    // Every round: a confirmation may be for one that went by internet later.
    for (final key in _everyone) {
      await _send(key, 'bluetooth text',
          messages.sendMessage(key, 'lab bluetooth text'));
    }
    await _at(round, 58);
    messages.setMode(AppConstants.modeAuto);
  }

  Future<void> _internet(int round) async {
    final photo = await _picture();
    final voice = await _record();
    await Future.wait(_everyone.toList().map((key) async {
      if (!_acked.contains('$key text')) {
        await _send(key, 'text', messages.sendMessage(key, 'lab text'));
      }
      if (!_acked.contains('$key photo')) {
        await _send(key, 'photo', messages.sendImageMessage(photo, key));
      }
      if (voice != null && !_acked.contains('$key voice note')) {
        await _send(
            key, 'voice note', messages.sendVoiceMessage(voice, 2, key));
      }
    }));
  }

  /// One phone lights a fire, the others join, and everybody says something.
  Future<void> _campfire(int round) async {
    _fire?.dispose();
    final fire = _fire = CampfireService(
        messageService: messages, dbService: messages.dbService, keyManager: keys);
    messages.onFireSignal = fire.handleSignal;
    final around = [me, ...messages.nearbyUsers]..sort();
    if (around.length > 1 && around[round % around.length] == me) {
      await _at(round, 154);
      log('-|campfire|INFO|lit: ${await fire.light() ?? 'ok'}');
    }
    while (_now < round * _round + 190) {
      if (!fire.inFire && fire.nearbyFires.isNotEmpty) {
        final flame = fire.nearbyFires.first;
        final ok = await fire.join(flame.fireId);
        log('${id(flame.viaPubkey)}|campfire join|INFO|$ok');
      }
      await Future<void>.delayed(const Duration(seconds: 2));
    }
    for (final second in [192, 204, 216]) {
      await _at(round, second);
      await fire.sendMoment('hello');
      if (second == 204) await fire.sendPhoto(await _picture());
    }
    await _at(round, 234);
    for (final m in fire.moments) {
      if (m.senderPubkey.isEmpty || m.senderPubkey == me) continue;
      pass(m.senderPubkey,
          m.kind == 'photo' ? 'campfire photo' : 'campfire message', '');
    }
  }

  /// Everybody calls everybody, two calls at a time (a round-robin table).
  Future<void> _calls(int round) async {
    final all = <String>[me, ..._seen]..sort();
    if (all.length.isOdd) all.add(''); // sits out
    final n = all.length;
    for (var slot = 0; slot < 5; slot++) {
      if (!await _at(round, 241 + slot * 23)) continue;
      if (slot >= n - 1) continue;
      final others = all.sublist(1);
      final table = [
        all[0],
        for (var i = 0; i < n - 1; i++) others[(i + slot) % (n - 1)]
      ];
      final mine = table.indexOf(me);
      final peer = table[n - 1 - mine];
      final iCall = (me.compareTo(peer) < 0) == round.isEven;
      if (peer.isNotEmpty && iCall) {
        final error = await calls.startCall(peer, remoteName: _peers[peer]);
        log('${id(peer)}|calling|INFO|${error ?? 'ok'}');
      }
      await _at(round, 241 + slot * 23 + 18);
      final call = calls.currentCall;
      if (call != null) {
        log('${id(call.remotePubkey)}|call ends|INFO|${call.state.name}');
        await calls.endCall();
      }
    }
  }

  Future<File> _picture() async {
    final recorder = ui.PictureRecorder();
    Canvas(recorder)
      ..drawColor(Colors.teal, BlendMode.src)
      ..drawCircle(const Offset(60, 60), 40, Paint()..color = Colors.orange);
    final image = await recorder.endRecording().toImage(120, 120);
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    final file = File('${(await getTemporaryDirectory()).path}/lab.jpg');
    return file.writeAsBytes(data!.buffer.asUint8List());
  }

  Future<File?> _record() async {
    final recorder = AudioRecorder();
    try {
      final path = '${(await getTemporaryDirectory()).path}/lab.m4a';
      await recorder.start(const RecordConfig(encoder: AudioEncoder.aacLc),
          path: path);
      await Future<void>.delayed(const Duration(seconds: 2));
      await recorder.stop();
      return File(path);
    } catch (e) {
      log('-|recording|FAIL|$e');
      return null;
    } finally {
      await recorder.dispose();
    }
  }
}

/// Covers the app, so that the lab's robot can't tap anything that matters.
class LabScreen extends StatefulWidget {
  const LabScreen(this.lab, {super.key});
  final Lab lab;
  @override
  State<LabScreen> createState() => _LabScreenState();
}

class _LabScreenState extends State<LabScreen> {
  var _taps = 0;

  @override
  Widget build(BuildContext context) => PopScope(
        canPop: false,
        child: Scaffold(
          appBar: AppBar(
              automaticallyImplyLeading: false,
              title: Text(widget.lab.keys.username ?? '')),
          body: Column(children: [
            FilledButton(
                onPressed: () => setState(() => _taps++),
                child: Text('Tapped $_taps')),
            Expanded(
              child: ValueListenableBuilder(
                valueListenable: widget.lab.lines,
                builder: (_, lines, _) => ListView(
                    children: [for (final l in lines) Text(l)]),
              ),
            ),
          ]),
        ),
      );
}
