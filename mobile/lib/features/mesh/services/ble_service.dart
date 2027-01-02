import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';
import 'package:flutter/services.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';
import 'package:bitchat_messenger/features/mesh/services/ble_packets.dart';
import 'package:bitchat_messenger/core/bounded_set.dart';
import 'package:bitchat_messenger/features/chat/models/message.dart';

class BleService {
  static const _methodChannel = MethodChannel('com.bitchat/ble_gatt');
  static const _eventChannel = EventChannel('com.bitchat/ble_gatt_events');
  static const _serviceUuid    = '6e400001-b5a3-f393-e0a9-e50e24dcca9e';
  static const _writeCharUuid  = '6e400002-b5a3-f393-e0a9-e50e24dcca9e';
  static const _notifyCharUuid = '6e400003-b5a3-f393-e0a9-e50e24dcca9e';

  final _messageController = StreamController<Message>.broadcast();
  final _nearbyChangedController = StreamController<Set<String>>.broadcast();
  final _seenMessageIds = BoundedSet<String>(5000);

  // BLE address -> pubkey mapping
  final Map<String, String> _connectedDevices = {};
  // address -> BluetoothDevice (for sending)
  final Map<String, BluetoothDevice> _pubkeyToDevice = {};
  // address -> cached write characteristic
  final Map<String, BluetoothCharacteristic> _writeCharCache = {};
  // pubkey -> display name (from handshake)
  final Map<String, String> _deviceNames = {};
  // address -> stream subscriptions (so we can cancel on disconnect)
  final Map<String, List<StreamSubscription>> _deviceSubs = {};
  // tracks addresses we already sent OUR handshake to (prevents infinite ping-pong)
  final Set<String> _sentHandshakeTo = {};
  // tracks addresses currently being connected to (prevents concurrent duplicate attempts)
  final Set<String> _connectingDevices = {};

  // Chunk reassembly buffer: originalMessageId → chunkIndex → base64 chunk data
  final Map<String, Map<int, String>> _chunkBuffer = {};
  // Chunk metadata: originalMessageId → {total, mediaType, senderPubkey, receiverPubkey, timestamp, senderName}
  final Map<String, Map<String, dynamic>> _chunkMeta = {};
  // When the latest chunk of each transfer arrived (for timeout cleanup).
  // Not the first: a large photo takes longer than the timeout.
  final Map<String, DateTime> _lastChunkTimes = {};
  Timer? _chunkCleanupTimer;

  StreamSubscription? _eventSub;
  StreamSubscription? _scanSub;
  Timer? _scanTimer;
  bool _isRunning = false;

  /// When off we don't advertise, and ask phones we connect to not to show us.
  bool _discoverable = true;
  final Set<String> _hiddenAddresses = {}; // phones that asked us the same
  String? _myPubkey;
  String? _myUsername;
  String? _myShortId;
  String? _myProfilePictureUrl;
  // pubkey -> short ID received via handshake
  final Map<String, String> _deviceShortIds = {};
  // pubkey -> profile picture URL received via handshake
  final Map<String, String> _deviceProfilePictures = {};

  Stream<Message> get messageStream => _messageController.stream;
  Stream<Set<String>> get nearbyChangedStream => _nearbyChangedController.stream;
  bool get isActive => _isRunning;
  /// People in range who may be shown. Excludes [hiddenPubkeys].
  Set<String> get nearbyPubkeys => {
        for (final e in _connectedDevices.entries)
          if (!_hiddenAddresses.contains(e.key)) e.value
      };

  /// People in range who chose not to be shown. Only for delivering messages.
  Set<String> get hiddenPubkeys =>
      _connectedDevices.values.toSet().difference(nearbyPubkeys);
  void setMyName(String? name) => _myUsername = name;

  Map<String, String> get deviceNames => Map.unmodifiable(_deviceNames);
  // pubkey -> short ID (8-digit) received via BLE handshake
  Map<String, String> get deviceShortIds => Map.unmodifiable(_deviceShortIds);
  // pubkey -> profile picture URL received via BLE handshake
  Map<String, String> get deviceProfilePictures => Map.unmodifiable(_deviceProfilePictures);
  // True if we have any BLE connection in either direction — used to unblock sending
  // even before the bidirectional handshake completes
  bool get hasAnyConnection => _connectedDevices.isNotEmpty || _writeCharCache.isNotEmpty;

  Future<bool> start(String myPubkey, {String? username, String? shortId, String? profilePictureUrl}) async {
    _myPubkey = myPubkey;
    _myUsername = username;
    _myShortId = shortId;
    _myProfilePictureUrl = profilePictureUrl;

    // Start GATT server (native side)
    try {
      final success = await _methodChannel.invokeMethod<bool>(
              'start', {'advertise': _discoverable}) ?? false;
      if (!success) return false;
    } catch (e) {
      return false;
    }

    _isRunning = true;

    // Cancel old listeners/timers if start() called again
    _eventSub?.cancel();
    _scanSub?.cancel();
    _scanTimer?.cancel();
    _chunkCleanupTimer?.cancel();

    // Listen for GATT server events (incoming connections + messages)
    _eventSub = _eventChannel.receiveBroadcastStream().listen(_handleGattEvent);

    // Start BLE scanning for other BitChat devices
    _startScanning();

    // Periodic scan restart
    _scanTimer = Timer.periodic(const Duration(seconds: 20), (_) {
      _startScanning();
    });

    // Periodic cleanup of stale incomplete chunk transfers
    _chunkCleanupTimer = Timer.periodic(const Duration(seconds: 30), (_) {
      _cleanupStaleChunks();
    });

    return true;
  }

  void _startScanning() {
    if (!_isRunning) return;

    // Stop any in-progress scan before starting a new one — required by
    // FlutterBluePlus; calling startScan() while scanning is a no-op on some
    // platforms and throws on others.
    FlutterBluePlus.stopScan().catchError((_) {});

    _scanSub?.cancel();

    try {
      FlutterBluePlus.startScan(
        withServices: [Guid(_serviceUuid)],
        timeout: const Duration(seconds: 15),
      ).catchError((_) {}); // e.g. Bluetooth is off; the timer tries again

      _scanSub = FlutterBluePlus.scanResults.listen((results) {
        for (final result in results) {
          _onDeviceDiscovered(result.device);
        }
      });
    } catch (e) {
      // Scan failed — will retry on next timer tick
    }
  }

  Future<void> _onDeviceDiscovered(BluetoothDevice device) async {
    final address = device.remoteId.str;

    // Atomic check-and-add: skip if already connected or connecting
    if (_connectedDevices.containsKey(address)) return;
    if (!_connectingDevices.add(address)) return; // add() returns false if already present

    // Clean up any stale subscriptions from a previous connection attempt
    final oldSubs = _deviceSubs.remove(address);
    if (oldSubs != null) {
      for (final s in oldSubs) {
        s.cancel();
      }
    }

    try {
      // Connect to the device
      await device.connect(license: License.free, autoConnect: false, timeout: const Duration(seconds: 10));

      // Request larger MTU — Android negotiates up to 512 bytes which eliminates
      // fragmentation for almost all text messages. iOS auto-negotiates; this call
      // is silently ignored on iOS.
      try { await device.requestMtu(512); } catch (_) {}

      // Discover services
      final services = await device.discoverServices();

      for (final service in services) {
        if (service.uuid.str.toLowerCase() == _serviceUuid) {
          for (final char in service.characteristics) {
            // Subscribe to notifications from this device
            if (char.uuid.str.toLowerCase() == _notifyCharUuid) {
              await char.setNotifyValue(true);
              final sub = char.onValueReceived.listen((value) {
                _handleIncomingData(Uint8List.fromList(value), address);
              });
              _deviceSubs.putIfAbsent(address, () => []).add(sub);
            }
          }

          // Send our pubkey + username as handshake and cache write characteristic
          for (final char in service.characteristics) {
            if (char.uuid.str.toLowerCase() == _writeCharUuid) {
              _writeCharCache[address] = char;
              _sentHandshakeTo.add(address); // mark before writing to prevent echo loop
              await _write(char, _handshake());
            }
          }

          _pubkeyToDevice[address] = device;
          break;
        }
      }

      // Listen for disconnection and cancel all subs for this device
      final disconnectSub = device.connectionState.listen((state) {
        if (state == BluetoothConnectionState.disconnected) {
          _cleanupDevice(address);
        }
      });
      _deviceSubs.putIfAbsent(address, () => []).add(disconnectSub);
    } catch (e) {
      // Connection failed — clean up any partial state
      _writeCharCache.remove(address);
      _sentHandshakeTo.remove(address);
      final partialSubs = _deviceSubs.remove(address);
      if (partialSubs != null) {
        for (final s in partialSubs) s.cancel();
      }
      try { await device.disconnect(); } catch (_) {}
    } finally {
      _connectingDevices.remove(address);
    }
  }

  void _cleanupDevice(String address) {
    // Cancel all stream subscriptions for this device
    final subs = _deviceSubs.remove(address);
    if (subs != null) {
      for (final sub in subs) {
        sub.cancel();
      }
    }
    _packets.forget(address);
    final pubkey = _connectedDevices.remove(address);
    _hiddenAddresses.remove(address);
    _pubkeyToDevice.remove(address);
    _writeCharCache.remove(address);
    _sentHandshakeTo.remove(address);
    if (pubkey != null) {
      _deviceNames.remove(pubkey);
      _deviceShortIds.remove(pubkey);
      _deviceProfilePictures.remove(pubkey);

    }
    _nearbyChangedController.add(nearbyPubkeys);

    // Rescan immediately so a nearby device that briefly dropped reconnects
    // within seconds instead of waiting up to 20s for the periodic timer.
    if (_isRunning) _startScanning();
  }

  void _handleGattEvent(dynamic event) {
    if (event is! Map) return;
    final type = event['type'] as String?;

    switch (type) {
      case 'message':
        final data = event['data'] as List?;
        final address = event['address'] as String?;
        if (data != null && address != null) {
          _handleIncomingData(Uint8List.fromList(data.cast<int>()), address);
        }
        break;
      case 'connected':
        // Device connected to our GATT server — wait for handshake
        break;
      case 'disconnected':
        final address = event['address'] as String?;
        if (address != null) {
          _cleanupDevice(address);
        }
        break;
    }
  }

  /// Bidirectional handshake: if we haven't sent our pubkey to this address
  /// yet, send it back so the other side knows who we are too.
  Future<void> _answerHandshake(String address) async {
    if (_sentHandshakeTo.add(address)) await _sendHandshake(address);
  }

  final _packets = BlePackets();
  int _messageNumber = Random().nextInt(0x10000);

  /// To a phone we connected to. It confirms each packet.
  Future<void> _write(BluetoothCharacteristic char, List<int> bytes) async {
    final size = (char.device.mtuNow - 3).clamp(20, 512);
    for (final packet
        in splitForBle(Uint8List.fromList(bytes), size, _messageNumber++)) {
      await char.write(packet);
    }
  }

  /// To all phones that connected to us.
  Future<void> _notifyAll(List<int> bytes) async {
    // What the one with the smallest packets can take; 0 if nobody is there.
    final size = await _methodChannel.invokeMethod<int>('packetSize') ?? 0;
    if (size < 20) return;
    for (final packet
        in splitForBle(Uint8List.fromList(bytes), size, _messageNumber++)) {
      await _methodChannel.invokeMethod('sendToAll', {'data': packet.toList()});
    }
  }

  Future<void> _handleIncomingData(Uint8List packet, String address) async {
    final data = _packets.add(address, packet);
    if (data == null) return; // more to come
    try {
      final decoded = jsonDecode(utf8.decode(data));

      // Handle handshake
      if (decoded is Map && decoded['type'] == 'handshake') {
        final pubkey = decoded['pubkey'] as String?;
        if (pubkey == null || pubkey.isEmpty) return; // malformed handshake
        _connectedDevices[address] = pubkey;
        if (decoded['hidden'] == true) {
          _hiddenAddresses.add(address);
          _deviceNames.remove(pubkey);
          _deviceShortIds.remove(pubkey);
          _deviceProfilePictures.remove(pubkey);
          _nearbyChangedController.add(nearbyPubkeys);
          await _answerHandshake(address);
          return;
        }
        _hiddenAddresses.remove(address);
        final username = decoded['username'] as String?;
        final shortId = decoded['shortId'] as String?;
        final profilePictureUrl = decoded['profilePictureUrl'] as String?;

        // Store short ID if received
        if (shortId != null && shortId.isNotEmpty) {
          _deviceShortIds[pubkey] = shortId;
        }

        // Store profile picture URL if received
        if (profilePictureUrl != null && profilePictureUrl.isNotEmpty) {
          _deviceProfilePictures[pubkey] = profilePictureUrl;
        }

        // Build display name: "username #shortId" or just "#shortId" or pubkey prefix
        final hasUsername = username != null && username.isNotEmpty;
        final hasShortId = shortId != null && shortId.isNotEmpty;
        final String displayName;
        if (hasUsername && hasShortId) {
          displayName = '$username #$shortId';
        } else if (hasUsername) {
          displayName = username;
        } else if (hasShortId) {
          displayName = '#$shortId';
        } else {
          displayName = pubkey.length >= 8 ? pubkey.substring(0, 8) : pubkey;
        }
        _deviceNames[pubkey] = displayName;
        _nearbyChangedController.add(nearbyPubkeys);

        await _answerHandshake(address);
        return;
      }

      // Handle media chunks — reassemble before passing up
      if (decoded is Map && decoded['type'] == 'media_chunk') {
        await _handleMediaChunk(decoded as Map<String, dynamic>);
        return;
      }

      // Handle message (including delivery receipts — pass through to BitChatService)
      final message = Message.fromMap(decoded);

      // Drop malformed messages with missing required fields
      if (message.senderPubkey.isEmpty || message.receiverPubkey.isEmpty) return;

      if (_seenMessageIds.contains(message.id)) {
        // Sent again, so our receipt got lost: BitChatService asks for another.
        if (message.receiverPubkey == _myPubkey &&
            message.type != 'delivery_receipt') {
          _messageController.add(message.copyWith(transport: 'bitchat'));
        }
        return;
      }
      _seenMessageIds.add(message.id);

      // Channel messages — always deliver up and relay
      if (message.receiverPubkey.startsWith('channel:')) {
        _messageController.add(message.copyWith(transport: 'bitchat'));
        // ttl > 1: relay with decremented TTL. ttl == 1 means last hop — deliver only.
        if (message.ttl > 1) {
          _relayMessage(message.copyWith(ttl: message.ttl - 1));
        }
        return;
      }

      if (message.receiverPubkey == _myPubkey) {
        // Message or receipt addressed to us — deliver up
        _messageController.add(message.copyWith(
          status: message.type == 'delivery_receipt' ? message.status : 'delivered',
          transport: 'bitchat',
        ));
      } else if (message.type == 'delivery_receipt' && message.receiverPubkey != _myPubkey) {
        // Receipt for someone else — relay it, don't emit locally
        if (message.ttl > 1) {
          _relayMessage(message.copyWith(ttl: message.ttl - 1));
        }
      } else if (message.ttl > 1) {
        // Regular message not for us — relay
        _relayMessage(message.copyWith(ttl: message.ttl - 1));
      }
    } catch (e) {
      // Skip malformed data
    }
  }

  /// Who we are, for the phone on the other end. While hidden that is only the
  /// key it needs to deliver messages, and the request not to show us.
  List<int> _handshake() => utf8.encode(jsonEncode({
        'type': 'handshake',
        'pubkey': _myPubkey,
        if (!_discoverable)
          'hidden': true
        else ...{
          if (_myUsername?.isNotEmpty == true) 'username': _myUsername,
          if (_myShortId?.isNotEmpty == true) 'shortId': _myShortId,
          if (_myProfilePictureUrl?.isNotEmpty == true)
            'profilePictureUrl': _myProfilePictureUrl,
        },
      }));

  /// Takes effect for advertising on the next [start]; connected phones are
  /// told right away.
  Future<void> setDiscoverable(bool on) async {
    _discoverable = on;
    if (!_isRunning || _myPubkey == null) return;
    final bytes = _handshake();
    for (final char in _writeCharCache.values.toList()) {
      try {
        await _write(char, bytes);
      } catch (_) {}
    }
    try {
      await _notifyAll(bytes);
    } catch (_) {}
  }

  /// Send our pubkey/username to a specific device as a handshake response.
  /// Tries the direct write path first (if we connected to them as central),
  /// then falls back to notifying all subscribed centrals.
  Future<void> _sendHandshake(String address) async {
    if (_myPubkey == null) return;
    final bytes = _handshake();

    // Try writing directly if we have a cached write char for this address
    final writeChar = _writeCharCache[address];
    if (writeChar != null) {
      try {
        await _write(writeChar, bytes);
        return;
      } catch (_) {}
    }

    // Otherwise broadcast via GATT server notify (reaches all subscribed centrals)
    try {
      await _notifyAll(bytes);
    } catch (_) {}
  }

  /// Update profile picture URL — included in all future handshakes.
  void updateProfilePictureUrl(String? url) {
    _myProfilePictureUrl = url?.isNotEmpty == true ? url : null;
  }

  /// Cleans up chunk buffers for transfers that stopped for more than 60 seconds.
  void _cleanupStaleChunks() {
    final now = DateTime.now();
    final staleIds = _lastChunkTimes.entries
        .where((e) => now.difference(e.value).inSeconds > 60)
        .map((e) => e.key)
        .toList();
    for (final cid in staleIds) {
      _chunkBuffer.remove(cid);
      _chunkMeta.remove(cid);
      _lastChunkTimes.remove(cid);
    }
  }

  /// Reassemble an incoming media chunk. Emits the full message once all chunks arrive.
  Future<void> _handleMediaChunk(Map<String, dynamic> data) async {
    final cid = data['cid'] as String?;
    final total = data['total'] as int?;
    final idx = data['idx'] as int?;
    final chunkData = data['d'] as String?;
    if (cid == null || total == null || idx == null || chunkData == null) return;
    if (total <= 0 || idx < 0 || idx >= total) return;

    _lastChunkTimes[cid] = DateTime.now();

    // Store metadata from first chunk received
    _chunkMeta.putIfAbsent(cid, () => {
      'mediaType': data['mtype'] as String? ?? 'voice_note',
      'senderPubkey': data['sp'] as String? ?? '',
      'receiverPubkey': data['rp'] as String? ?? '',
      'timestamp': data['ts'] as int? ?? 0,
      'senderName': data['sn'] as String?,
      'total': total,
    });

    _chunkBuffer.putIfAbsent(cid, () => {})[idx] = chunkData;

    final received = _chunkBuffer[cid]!;
    if (received.length < total) return; // not yet complete

    // Validate all indices 0..total-1 are present (count match alone isn't enough —
    // duplicate indices could give the right count with gaps in the sequence).
    for (int i = 0; i < total; i++) {
      if (!received.containsKey(i)) return; // gap — wait for missing chunk
    }

    // All chunks received — reassemble in order
    final parts = List.generate(total, (i) => received[i]!);
    final fullBase64 = parts.join();

    // Clean up start time tracking
    _lastChunkTimes.remove(cid);
    final meta = _chunkMeta[cid]!;
    _chunkBuffer.remove(cid);
    _chunkMeta.remove(cid);

    // Emit as a synthetic message. Images carry their base64 in content with a
    // 'base64img:' prefix so MessageService can decode → save → display.
    // Campfire photos ('fire_photo') carry their JSON envelope verbatim —
    // routed to CampfireService and never persisted.
    // Voice notes keep empty content for now (handled separately in a future phase).
    final mediaType = meta['mediaType'] as String;
    final syntheticMap = {
      'id': cid,
      'senderPubkey': meta['senderPubkey'],
      'receiverPubkey': meta['receiverPubkey'],
      'content': mediaType == 'image'
          ? 'base64img:$fullBase64'
          : mediaType == 'fire_photo'
              ? fullBase64
              : '',
      'type': mediaType,
      'timestamp': meta['timestamp'],
      'ttl': 1,
      'status': 'pending',
      'transport': 'bitchat',
      'meshEncrypted': 0,
      'senderName': meta['senderName'],
      'duration': 0,
      if (mediaType == 'voice_note') 'voiceData': fullBase64,
    };

    // A photo sent again goes up too, see _handleIncomingData.
    if (_seenMessageIds.contains(cid) &&
        meta['receiverPubkey'] != _myPubkey) {
      return;
    }
    _seenMessageIds.add(cid);
    _messageController.add(Message.fromMap(syntheticMap));
  }

  /// Send a large media payload (voice note or image) over BLE by splitting into
  /// 400-byte base64 chunks. Each chunk is sent as a separate BLE message.
  /// [mediaType] is 'voice_note' or 'image'.
  /// [base64Data] is the full base64-encoded payload.
  Future<bool> sendMediaChunked({
    required Message message,
    required String mediaType,
    required String base64Data,
  }) async {
    if (_writeCharCache.isEmpty) return false;

    const chunkSize = 180; // bytes of base64 per chunk
    final total = (base64Data.length / chunkSize).ceil();

    for (int i = 0; i < total; i++) {
      final start = i * chunkSize;
      final end = (start + chunkSize).clamp(0, base64Data.length);
      final piece = base64Data.substring(start, end);

      final chunkMap = {
        'type': 'media_chunk',
        'cid': message.id,
        'total': total,
        'idx': i,
        'mtype': mediaType,
        'sp': message.senderPubkey,
        'rp': message.receiverPubkey,
        'ts': message.timestamp,
        'sn': message.senderName,
        'd': piece,
      };
      final bytes = Uint8List.fromList(utf8.encode(jsonEncode(chunkMap)));

      // Send to all nearby devices, retrying each up to 3 times on failure.
      // In a mesh, succeeding with at least one device is enough — the mesh
      // propagates from there. If every device fails after retries, abort.
      bool anySent = false;
      for (final entry in _writeCharCache.entries.toList()) {
        for (int attempt = 0; attempt < 3; attempt++) {
          try {
            await _write(entry.value, bytes);
            anySent = true;
            break;
          } catch (_) {
            if (attempt < 2) {
              // Back off before retrying: 50ms, then 100ms
              await Future.delayed(Duration(milliseconds: 50 * (attempt + 1)));
            }
          }
        }
      }

      if (!anySent) return false;

      // Small delay between chunks to avoid flooding the BLE connection
      if (i < total - 1) {
        await Future.delayed(const Duration(milliseconds: 30));
      }
    }

    return true;
  }

  Future<void> sendMessage(Message message) async {
    _seenMessageIds.add(message.id);
    final bytes = Uint8List.fromList(utf8.encode(jsonEncode(message.toMap())));

    // Phones that connected to us.
    try {
      await _notifyAll(bytes);
    } catch (_) {}

    // Phones we connected to.
    for (final entry in _writeCharCache.entries.toList()) {
      try {
        await _write(entry.value, bytes);
      } catch (_) {}
    }
  }

  Future<void> _relayMessage(Message message) async {
    final bytes = Uint8List.fromList(utf8.encode(jsonEncode(message.toMap())));
    try {
      await _notifyAll(bytes);
    } catch (_) {}
    for (final entry in _writeCharCache.entries.toList()) {
      try {
        await _write(entry.value, bytes);
      } catch (_) {}
    }
  }

  Future<void> stop() async {
    _isRunning = false;
    _scanTimer?.cancel();
    _scanSub?.cancel();
    _eventSub?.cancel();
    _chunkCleanupTimer?.cancel();

    FlutterBluePlus.stopScan().catchError((_) {});

    // Disconnect all connected devices
    for (final device in _pubkeyToDevice.values) {
      try { device.disconnect(); } catch (_) {}
    }

    try {
      await _methodChannel.invokeMethod('stop');
    } catch (_) {}

    // Cancel all device subscriptions
    for (final subs in _deviceSubs.values) {
      for (final sub in subs) {
        sub.cancel();
      }
    }
    _deviceSubs.clear();
    _connectedDevices.clear();
    _hiddenAddresses.clear();
    _pubkeyToDevice.clear();
    _writeCharCache.clear();
    _sentHandshakeTo.clear();
    _connectingDevices.clear();
    _deviceShortIds.clear();
    _deviceProfilePictures.clear();
    _chunkBuffer.clear();
    _chunkMeta.clear();
    _lastChunkTimes.clear();
    _packets.clear();
    _nearbyChangedController.add(nearbyPubkeys);
  }

  Future<void> dispose() async {
    try {
      await stop();
    } catch (_) {}
    _messageController.close();
    _nearbyChangedController.close();
  }
}
