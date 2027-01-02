import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:cryptography/dart.dart';
import 'package:flutter/foundation.dart' show debugPrint;
import 'package:sensors_plus/sensors_plus.dart';
import 'package:bitchat_messenger/core/database_service.dart';
import 'package:bitchat_messenger/features/chat/models/message.dart';
import 'package:bitchat_messenger/features/chat/services/message_service.dart';
import 'package:bitchat_messenger/features/contacts/models/contact.dart';

/// Someone I saved after comparing the codes.
class ClinkMatch {
  final String pubkey;
  final String name;
  final bool wasAlreadyContact;
  ClinkMatch(this.pubkey, this.name, this.wasAlreadyContact);
}

/// Someone I tapped phones with, before either of us has saved the other.
class ClinkPairing {
  ClinkPairing._(this.pubkey, this.name, this._commit);
  final String pubkey;
  final String name;
  final String _commit;
  bool _revealed = false;

  /// The same six digits on both phones. Null while they are worked out.
  String? get code => _code;
  String? _code;
}

/// Tap-two-phones contact swap ("Clink").
///
/// Both phones must have the Clink screen open (armed). The tap is felt as an
/// accelerometer jolt and finds the person: each side sends a small `clink`
/// packet to every phone in range (ttl 1, never relayed or stored), and a
/// `hello` within [_window] of our own jolt is the match. Both phones then
/// show a code, and each saves the other once its owner says they're the same.
///
/// The packets are readable and anyone near can send them, so someone could try
/// to pass for the other person. Each phone therefore first commits to a secret
/// number (sends its hash) and only tells it once it has the other's hash.
/// Nobody can then pick numbers that give both phones the same code.
/// Works with zero internet.
class ClinkService {
  final MessageService messageService;
  final DatabaseService dbService;

  StreamSubscription<AccelerometerEvent>? _accelSub;
  DateTime? _lastJoltAt;
  bool _armed = false;

  /// m/s² of gravity-removed acceleration that counts as a tap.
  /// Tuned on real hardware — a firm phone-to-phone tap spikes well past
  /// this; walking/handling stays below it.
  static const joltThreshold = 3.2;
  static const _window = Duration(milliseconds: 900);
  static const _codeTimeout = Duration(seconds: 6);
  static const _joltDebounce = Duration(milliseconds: 700);

  final _matchController = StreamController<ClinkMatch>.broadcast();
  Stream<ClinkMatch> get matches => _matchController.stream;

  final _pairingController = StreamController<ClinkPairing?>.broadcast();

  /// The person found, again when their code is there, null if it failed.
  Stream<ClinkPairing?> get pairings => _pairingController.stream;

  ClinkPairing? _pairing;
  Timer? _timeout;
  String? _secret; // mine, told to one person at most

  ClinkService({required this.messageService, required this.dbService});

  /// Start listening for taps + peer packets. Call when the screen opens.
  void arm() {
    if (_armed) return;
    _armed = true;
    debugPrint('[clink] armed');
    messageService.onClinkSignal = _onSignal;
    // RAW accelerometer, not the user (gravity-removed) one: that virtual
    // sensor needs a gyroscope and simply doesn't exist on budget phones
    // (Realme: PlatformException NO_SENSOR). The tap shows up as a sharp
    // deviation of |acceleration| from gravity. 50Hz (gameInterval) —
    // fastestInterval registered no OS-level sensor listener at all on
    // the test devices.
    _accelSub = accelerometerEventStream(
      samplingPeriod: SensorInterval.gameInterval,
    ).listen(_onAccel,
        onError: (e) => debugPrint('[clink] accel error: $e'));
  }

  /// Stop everything. Call when the screen closes.
  void disarm() {
    _armed = false;
    if (messageService.onClinkSignal == _onSignal) {
      messageService.onClinkSignal = null;
    }
    _accelSub?.cancel();
    _accelSub = null;
    cancel();
  }

  /// Testing/accessibility hook — behaves exactly like a physical tap.
  void simulateJolt() => _jolt();

  int _evtCount = 0;
  double _maxDev = 0;
  DateTime _lastHeartbeat = DateTime.now();

  void _onAccel(AccelerometerEvent e) {
    // Deviation from resting gravity (9.81) — a tap is a sharp spike.
    final dev =
        (sqrt(e.x * e.x + e.y * e.y + e.z * e.z) - 9.81).abs();
    _evtCount++;
    if (dev > _maxDev) _maxDev = dev;
    final now = DateTime.now();
    if (now.difference(_lastHeartbeat).inSeconds >= 3) {
      debugPrint(
          '[clink] hb events=$_evtCount maxDev=${_maxDev.toStringAsFixed(2)}');
      _evtCount = 0;
      _maxDev = 0;
      _lastHeartbeat = now;
    }
    if (dev >= joltThreshold) {
      debugPrint('[clink] JOLT dev=${dev.toStringAsFixed(2)}');
      _jolt();
    }
  }

  void _jolt() {
    if (!_armed || _pairing != null) return;
    final now = DateTime.now();
    if (_lastJoltAt != null && now.difference(_lastJoltAt!) < _joltDebounce) {
      return;
    }
    _lastJoltAt = now;
    _send('hello', {'commit': _myCommit});
  }

  void _send(String phase, Map<String, String> more, {String? to}) =>
      messageService.sendBleSignal(
        'clink',
        jsonEncode({'phase': phase, 'name': _myName, ...more}),
        toPubkeys: to == null ? null : [to],
      );

  String get _myName => (messageService.username ?? '').trim();

  String get _myCommit => _hash(_secret ??= _newSecret());

  static String _newSecret() {
    final random = Random.secure();
    return base64Encode(List.generate(16, (_) => random.nextInt(256)));
  }

  static String _hash(String text) =>
      base64Encode(const DartSha256().hashSync(utf8.encode(text)).bytes);

  void _onSignal(Message msg) {
    if (!_armed) return;
    try {
      final payload = jsonDecode(msg.content) as Map<String, dynamic>;
      final from = msg.senderPubkey;
      final name = (payload['name'] as String? ?? '').trim();
      switch (payload['phase']) {
        case 'hello':
          // Their tap reached us: a match only if WE also felt one just now.
          final jolt = _lastJoltAt;
          if (_pairing == null &&
              (jolt == null || DateTime.now().difference(jolt) > _window)) {
            return;
          }
          final commit = payload['commit'] as String;
          if (!_pairWith(from, name, commit)) return;
          _send('match', {'commit': _myCommit, 'yours': commit}, to: from);
        case 'match':
          // They have my hash and sent theirs.
          if (_secret == null || payload['yours'] != _myCommit) return;
          if (!_pairWith(from, name, payload['commit'] as String)) return;
          _reveal(from);
        case 'reveal':
          final pairing = _pairing;
          final secret = payload['secret'] as String;
          if (pairing == null ||
              pairing.pubkey != from ||
              pairing._code != null ||
              _hash(secret) != pairing._commit) {
            return;
          }
          _reveal(from);
          pairing._code = _codeFor(pairing, secret);
          _timeout?.cancel();
          _pairingController.add(pairing);
      }
    } catch (e) {
      debugPrint('[clink] ignored a packet: $e');
    }
  }

  /// False if I'm busy with someone else, or with another try of theirs.
  bool _pairWith(String pubkey, String name, String commit) {
    final current = _pairing;
    if (current != null) {
      return current.pubkey == pubkey && current._commit == commit;
    }
    _pairing = ClinkPairing._(pubkey, _displayName(pubkey, name), commit);
    _timeout = Timer(_codeTimeout, cancel);
    _pairingController.add(_pairing);
    return true;
  }

  void _reveal(String to) {
    final pairing = _pairing!;
    if (pairing._revealed) return;
    pairing._revealed = true;
    _send('reveal', {'secret': _secret!}, to: to);
  }

  String _codeFor(ClinkPairing pairing, String theirSecret) {
    final sides = [
      '${messageService.publicKey}:$_secret',
      '${pairing.pubkey}:$theirSecret',
    ]..sort(); // the same order on both phones
    final bytes =
        const DartSha256().hashSync(utf8.encode(sides.join('|'))).bytes;
    var n = 0;
    for (final b in bytes.take(6)) {
      n = n * 256 + b;
    }
    return (n % 1000000).toString().padLeft(6, '0');
  }

  /// Forget the person found; the next tap starts afresh.
  void cancel() {
    _timeout?.cancel();
    if (_pairing == null) return;
    _pairing = null;
    _secret = null;
    _lastJoltAt = null;
    if (!_pairingController.isClosed) _pairingController.add(null);
  }

  /// The codes are the same: save them.
  Future<void> confirm() async {
    final pairing = _pairing;
    if (pairing?.code == null) return;
    await _complete(pairing!.pubkey, pairing.name);
  }

  String _displayName(String pubkey, String name) {
    if (name.isNotEmpty) return name;
    final bleName = messageService.nearbyDeviceNames[pubkey]
        ?.replaceAll(RegExp(r'\s*#\d+$'), '')
        .trim();
    return bleName?.isNotEmpty == true
        ? bleName!
        : '#${Contact.shortIdFor(pubkey)}';
  }

  Future<void> _complete(String pubkey, String display) async {
    final existing = await dbService.getAllContacts();
    final already = existing.any((c) => c.pubkey == pubkey);
    if (!already) {
      await dbService.insertContact(
          Contact(pubkey: pubkey, name: display.startsWith('#') ? null : display));
      messageService.triggerContactsBackup();
    }
    _matchController.add(ClinkMatch(pubkey, display, already));
  }

  void dispose() {
    disarm();
    _matchController.close();
    _pairingController.close();
  }
}
