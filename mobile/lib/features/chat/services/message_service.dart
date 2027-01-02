import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:cryptography/cryptography.dart' show Sha256;
import 'package:flutter/foundation.dart' show debugPrint, visibleForTesting;

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:bitchat_messenger/core/bounded_set.dart';
import 'package:bitchat_messenger/core/app_files.dart';
import 'package:bitchat_messenger/core/constants.dart';
import 'package:bitchat_messenger/core/key_manager.dart';
import 'package:bitchat_messenger/core/media_store.dart';
import 'package:bitchat_messenger/core/read_receipts.dart';
import 'package:bitchat_messenger/core/message_cipher.dart';
import 'package:bitchat_messenger/core/photo_cipher.dart';
import 'package:bitchat_messenger/core/peer_settings_service.dart';
import 'package:bitchat_messenger/core/visibility_service.dart';
import 'package:bitchat_messenger/features/contacts/models/contact.dart';
import 'package:bitchat_messenger/features/chat/models/message.dart';
import 'package:bitchat_messenger/core/database_service.dart';
import 'package:bitchat_messenger/core/nostr_service.dart';
import 'package:bitchat_messenger/features/mesh/services/bitchat_service.dart';
import 'package:bitchat_messenger/core/server_service.dart';
import 'package:bitchat_messenger/core/signaling_service.dart';
import 'package:bitchat_messenger/features/profile/services/profile_picture_cache_service.dart';
import 'package:bitchat_messenger/features/contacts/services/contacts_backup_service.dart';

class MessageService {
  final NostrService _nostrService;
  final BitChatService _bitchatService;
  final DatabaseService _dbService;
  final KeyManager _keyManager;
  final Connectivity _connectivity = Connectivity();
  final _messageCipher = MessageCipher();
  final _photoCipher = PhotoCipher();

  final _messageController = StreamController<Message>.broadcast();
  String _mode = AppConstants.modeAuto;
  int _ttl = AppConstants.defaultTTL;
  bool _hasInternet = false;
  String? _profilePictureUrl;
  // In-memory dedup set — guards against the race condition where server and
  // BLE deliver the same message simultaneously before either DB write commits.
  final _processingIds = BoundedSet<String>(2000);
  SignalingService? _signalingService;
  StreamSubscription? _bitchatSub;
  StreamSubscription? _nearbySub;
  StreamSubscription? _connectivitySub;
  StreamSubscription? _meshRelayServerSub;
  StreamSubscription? _repeatedSub;
  Timer? _retryTimer;
  // Messages being sent right now — stops the retry timer from uploading or
  // sending the same message a second time while the first attempt is running.
  final _inFlight = <String>{};
  Set<String> _prevNearbyPubkeys = {};

  MessageService({
    required NostrService nostrService,
    required BitChatService bitchatService,
    required DatabaseService dbService,
    required KeyManager keyManager,
  })  : _nostrService = nostrService,
        _bitchatService = bitchatService,
        _dbService = dbService,
        _keyManager = keyManager;

  /// People I blocked or muted.
  late final peerSettings = PeerSettingsService(_dbService);
  final visibility = VisibilityService();

  /// Called when the username changes — wired to CallService.setMyName in main.dart.
  void Function(String? username)? onUsernameChanged;



  /// Triggers an immediate pending-contact resolution attempt — wired to
  /// ContactResolverService.resolveNow in main.dart. Screens call this right
  /// after saving a pending contact so it resolves without an app restart.
  Future<void> Function()? resolvePendingContacts;

  /// Called when a group invite DM (with the group key) is received —
  /// wired to GroupService.handleInvite in main.dart.
  void Function(Map<String, dynamic> invite)? onGroupInviteData;

  /// A message for me arrived over Bluetooth, from someone who isn't muted.
  /// Wired to MessageNotifier in main.dart, as is [onChatRead].
  void Function(Message message)? onMeshMessage;
  void Function(String contactPubkey)? onChatRead;

  /// Call signal callbacks — wired to CallService in main.dart
  void Function(String callId, String callerPubkey, String? callerName, String sdp, String sdpType, bool isVideo)? onCallOffer;
  void Function(String callId, String sdp, String sdpType)? onCallAnswer;
  void Function(String callId, String candidate, String sdpMid, int sdpMLineIndex)? onCallIce;
  void Function(String callId)? onCallEnded;
  void Function(String callId)? onCallDeclined;
  void Function(String callId)? onCallBusy;

  Stream<Message> get messageStream => _messageController.stream;

  final _contactResolvedController = StreamController<String>.broadcast();

  /// Emits the real pubkey when a contact saved by Short ID is resolved, so an
  /// open chat can switch over from the placeholder address.
  Stream<String> get contactResolvedStream => _contactResolvedController.stream;

  /// Called once a pending contact is resolved: refresh the UI and send
  /// whatever was written to them in the meantime.
  void notifyContactResolved(String pubkey) {
    _contactResolvedController.add(pubkey);
    notifyMessagesChanged();
    _retryPendingMessages();
  }

  /// Poke stream listeners to reload from the DB without a real message —
  /// used after a bulk change like a message-history restore.
  void notifyMessagesChanged() {
    _messageController.add(Message(
      id: 'refresh_${DateTime.now().millisecondsSinceEpoch}',
      senderPubkey: '',
      receiverPubkey: '',
      content: '',
      type: 'refresh',
      timestamp: DateTime.now().millisecondsSinceEpoch ~/ 1000,
    ));
  }
  /// Emits the senderPubkey whenever a typing indicator arrives for us.
  Stream<Map<String, dynamic>> get typingStream => _bitchatService.typingStream
      .where((e) => !peerSettings.isBlocked(e['senderPubkey'] as String? ?? ''));
  String get mode => _mode;
  String? get publicKey => _keyManager.publicKey;
  String? get privateKey => _keyManager.privateKey;
  String? get username => _keyManager.username;
  DatabaseService get dbService => _dbService;
  /// People in Bluetooth range, without the ones I blocked.
  Set<String> get nearbyUsers => _withoutBlocked(_bitchatService.nearbyPubkeys);
  Stream<Set<String>> get nearbyChangedStream =>
      _bitchatService.nearbyChangedStream.map(_withoutBlocked);
  Set<String> _withoutBlocked(Set<String> pubkeys) =>
      pubkeys.where((p) => !peerSettings.isBlocked(p)).toSet();
  bool get hasInternet => _hasInternet;
  bool get isSignalingConnected => _signalingService?.isConnected == true;
  Map<String, String> get nearbyDeviceNames => _bitchatService.nearbyDeviceNames;
  Map<String, String> get nearbyDeviceProfilePictures => _bitchatService.nearbyDeviceProfilePictures;
  String? get profilePictureUrl => _profilePictureUrl;

  /// Send a typing indicator to the current chat contact (throttled by caller).
  Future<void> sendTypingIndicator(String receiverPubkey) async {
    await _bitchatService.sendTypingIndicator(receiverPubkey);
  }

  Future<void> setProfilePictureUrl(String? url) async {
    _profilePictureUrl = url;
    final prefs = await SharedPreferences.getInstance();
    if (url != null && url.isNotEmpty) {
      await prefs.setString('my_profile_picture_url', url);
    } else {
      await prefs.remove('my_profile_picture_url');
    }
    // Update handshake so newly connected nearby devices get the new picture
    await _bitchatService.updateProfilePictureUrl(url);
  }

  /// Stream that emits true/false whenever internet connectivity changes.
  /// Cached so all callers share the same stream instance.
  late final Stream<bool> internetStream = _connectivity.onConnectivityChanged
      .map((results) => results.any(
            (r) => r != ConnectivityResult.none && r != ConnectivityResult.bluetooth,
          ))
      .asBroadcastStream();

  /// Publicly trigger a retry of pending messages (e.g. after a contact resolves).
  void retryPendingMessages() => _retryPendingMessages();

  /// Re-fetch messages from the server after a late authentication.
  ///
  /// Called from main.dart after [ServerService.connectAndRegister] completes
  /// on a cold-start delay — by that point [initialize] has already run with
  /// no auth token so the initial fetches returned empty. This re-runs them.
  Future<void> fetchMissedServerMessages() async {
    if (!_hasInternet) return;
    await _fetchPendingFromServer();
    await _fetchOnlineMessages();
  }

  /// Publicly trigger a contact list backup (e.g. after manually adding a contact).
  void triggerContactsBackup() => _triggerContactsBackup();

  /// Wire up the WebSocket signaling service for real-time message delivery.
  void setSignalingService(SignalingService service) {
    _signalingService = service;
  }

  /// Handle a real-time payload that arrived via WebSocket.
  /// Called from main.dart via signalingService.onMessageReceived.
  /// Wired to GroupService.handleIncomingGroupMessage in main.dart.
  /// Returns true if the payload was consumed (used to ack pending rows).
  Future<bool> Function(Map<String, dynamic> payload)? onGroupMessage;

  /// The server accepted (or refused) one of my group messages.
  Future<void> Function(String messageId, bool accepted)? onGroupAck;

  /// Time to try unsent group messages again.
  void Function()? onRetryGroupMessages;

  /// Clink handshake packets (tap-phones contact swap) — BLE only, never stored.
  void Function(Message message)? onClinkSignal;

  /// Campfire packets (fire_beacon / fire_join / fire_key / fire_msg) —
  /// BLE only, never stored. Wired to CampfireService in main.dart.
  void Function(Message message)? onFireSignal;

  /// Chunk a large payload over BLE to every connected peer — used for
  /// campfire photos ('fire_photo'). Receivers reassemble and route it to
  /// CampfireService; nothing is persisted.
  Future<bool> sendBleMediaBroadcast({
    required String id,
    required String mediaType,
    required String data,
  }) async {
    final myPub = _keyManager.publicKey;
    if (myPub == null) return false;
    return _bitchatService.sendMediaChunked(
      message: Message(
        id: id,
        senderPubkey: myPub,
        receiverPubkey: '*',
        content: '',
        timestamp: DateTime.now().millisecondsSinceEpoch ~/ 1000,
        ttl: 1,
        status: 'sent',
        transport: 'bitchat',
      ),
      mediaType: mediaType,
      base64Data: data,
    );
  }

  /// Send a small plaintext signal over BLE to specific nearby peers
  /// (ttl 1 — delivered only, never relayed, never persisted).
  /// Used by Clink and Campfire. [toPubkeys] defaults to everyone in range.
  Future<void> sendBleSignal(String type, String content,
      {List<String>? toPubkeys}) async {
    final myPub = _keyManager.publicKey;
    if (myPub == null) return;
    final targets = toPubkeys ?? nearbyUsers.toList();
    for (final peer in targets) {
      await _bitchatService.sendMessage(Message(
        id: _keyManager.generateMessageId(),
        senderPubkey: myPub,
        receiverPubkey: peer,
        content: content,
        type: type,
        timestamp: DateTime.now().millisecondsSinceEpoch ~/ 1000,
        ttl: 1,
        status: 'sent',
        transport: 'bitchat',
      ));
    }
  }

  Future<void> handleWebSocketPayload(Map<String, dynamic> payload) async {
    final type = payload['type'] as String? ?? '';

    // ── Group message (blind-group-aware fan-out from server) ────────────────
    if (type == 'group_dm') {
      await onGroupMessage?.call(payload);
      return;
    }

    if (peerSettings.isBlocked(payload['senderPubkey'] as String? ?? '')) return;

    // ── Ack: server confirms message stored + forwarded ──────────────────────
    if (type == 'message_ack') {
      final messageId = payload['messageId'] as String?;
      if (messageId != null && messageId.isNotEmpty) {
        // Use updateMessageStatusIfHigher — if message is already 'delivered'
        // or 'read', the ack must not regress it back to 'sent'.
        final message = await _dbService.getMessage(messageId);
        if (message?.groupId != null) {
          await onGroupAck?.call(messageId, payload['status'] != 'failed');
          return;
        }
        if (message != null) await _setStatus(message, 'sent');
        _acks.remove(messageId)?.complete();
      }
      return;
    }

    // ── Incoming DM ──────────────────────────────────────────────────────────
    // Older app versions send reactions with their own envelope type.
    if (type == 'dm' || type == 'reaction') {
      final messageId      = payload['messageId'] as String?;
      final senderPubkey   = payload['senderPubkey'] as String?;
      final encryptedContent = payload['encryptedContent'] as String?;
      final timestamp      = payload['timestamp'] as int?;
      if (messageId == null || senderPubkey == null ||
          encryptedContent == null || timestamp == null) return;

      final msg = Message(
        id:             messageId,
        senderPubkey:   senderPubkey,
        receiverPubkey: _keyManager.publicKey ?? '',
        content:        encryptedContent,
        timestamp:      timestamp,
        type:           payload['messageType'] as String? ?? type,
        senderName:     payload['senderName'] as String? ?? '',
        meshEncrypted:  true,
        transport:      'websocket',
      );
      if (!await _onMessageReceived(msg)) return;

      // Instantly send delivery receipt back via WebSocket
      _signalingService?.send({
        'type':           'delivery_receipt',
        'recipientPubkey': senderPubkey,
        'messageId':      messageId,
      });
      return;
    }

    // ── Delivery receipt ──────────────────────────────────────────────────────
    if (type == 'delivery_receipt') {
      final messageId    = payload['messageId'] as String?;
      final senderPubkey = payload['senderPubkey'] as String?;
      if (messageId != null) {
        await _onDeliveryReceipt({
          'messageId':      messageId,
          'receiverPubkey': senderPubkey ?? '',
        });
      }
      return;
    }

    // ── Read receipt ──────────────────────────────────────────────────────────
    if (type == 'read_receipt') {
      final messageId    = payload['messageId'] as String?;
      final senderPubkey = payload['senderPubkey'] as String? ?? '';
      if (messageId != null) {
        await _onReadReceipt(messageId, senderPubkey);
      }
      return;
    }
  }

  Future<void> setUsername(String? name) async {
    await _keyManager.setUsername(name);
    _bitchatService.setMyName(name);
    onUsernameChanged?.call(name);
    await syncUsername(); // repeated after the next sign-in if it fails
  }

  /// Makes the server show my current name: registering only sets it once.
  /// After a restore this phone doesn't know the name, so it is fetched.
  Future<void> syncUsername() async {
    final mine = _keyManager.username ?? '';
    if (mine.isNotEmpty) {
      await ServerService().updateProfile(displayName: mine);
      return;
    }
    final saved =
        (await ServerService().getMyProfile())?['display_name'] as String?;
    // A name may have been chosen in the meantime.
    if ((saved ?? '').isEmpty || (_keyManager.username ?? '').isNotEmpty) return;
    await _keyManager.setUsername(saved);
    _bitchatService.setMyName(saved);
    onUsernameChanged?.call(saved);
  }

  Future<void> initialize() async {
    // Cancel any existing subscriptions before re-subscribing (guards against
    // initialize() being called more than once, which would leak listeners).
    _bitchatSub?.cancel();
    _nearbySub?.cancel();
    _connectivitySub?.cancel();
    _meshRelayServerSub?.cancel();
    _repeatedSub?.cancel();
    _retryTimer?.cancel();

    await peerSettings.load(); // before anything can arrive
    await visibility.load(); // before Bluetooth starts
    visibility.removeListener(_applyVisibility);
    visibility.addListener(_applyVisibility);
    _applyVisibility();

    _bitchatSub = _bitchatService.messageStream.listen((message) async {
      await _onMessageReceived(message);
      await _confirmMeshMessage(message);
    });
    _repeatedSub =
        _bitchatService.repeatedStream.listen((message) async {
      // A fake sent first under the same id was dropped; this may be the real
      // one. Signals that aren't encrypted are never repeated on purpose.
      if ((message.meshEncrypted || message.type == 'image') &&
          await _dbService.getMessage(message.id) == null) {
        await _onMessageReceived(message);
      }
      await _confirmMeshMessage(message);
    });
    _nearbySub = _bitchatService.nearbyChangedStream.listen(_onNearbyChanged);
    _meshRelayServerSub = _bitchatService.relayToNostrStream.listen(_onMeshRelayToServer);

    _connectivitySub = _connectivity.onConnectivityChanged.listen(_onConnectivityChanged);
    await _checkConnectivity();

    // Load locally cached profile picture URL for BLE handshakes
    final prefs = await SharedPreferences.getInstance();
    _profilePictureUrl = prefs.getString('my_profile_picture_url');

    // ── From here on everything is fire-and-forget ──────────────────────────
    // BLE/mesh startup — can take 500ms–1s on Android.
    // Not needed before the HomeScreen is shown.

    if (_hasInternet) {
      _fetchPendingFromServer();
      _fetchOnlineMessages();
    }

    if (_keyManager.publicKey != null) {
      _bitchatService.start( // no await — BLE starts in background
        _keyManager.publicKey!,
        username: _keyManager.username,
        shortId: Contact.shortIdFor(_keyManager.publicKey!),
        profilePictureUrl: _profilePictureUrl,
      );
    }

    // Retry pending messages every 30 seconds
    _retryTimer?.cancel();
    _retryTimer = Timer.periodic(const Duration(seconds: 30), (_) {
      _retryPendingMessages();
    });

    // Initial retry
    _retryPendingMessages();
  }

  Future<void> _checkConnectivity() async {
    final result = await _connectivity.checkConnectivity();
    _hasInternet = result.any((r) =>
        r == ConnectivityResult.wifi ||
        r == ConnectivityResult.mobile ||
        r == ConnectivityResult.ethernet);
  }

  void _onConnectivityChanged(List<ConnectivityResult> results) {
    final hadInternet = _hasInternet;
    _hasInternet = results.any((r) =>
        r == ConnectivityResult.wifi ||
        r == ConnectivityResult.mobile ||
        r == ConnectivityResult.ethernet);

    // Just came online — retry pending messages and fetch from server
    if (!hadInternet && _hasInternet) {
      _retryPendingMessages();
      _fetchPendingFromServer();
      _fetchOnlineMessages();
      // If the app launched offline, the whole auth + WebSocket sequence
      // bailed at startup — restart it now that a network exists.
      onInternetRegained?.call();
    }
  }

  /// Wired in main.dart to re-run server auth + WebSocket connect when
  /// connectivity appears after an offline launch.
  void Function()? onInternetRegained;

  /// Erases this phone and restarts at the welcome screen. Wired in main.dart.
  Future<void> Function()? onAccountDeleted;

  /// Fetch messages that were relayed to the server on our behalf while we
  /// were offline (A sent → C had internet → C posted to server → we fetch now).
  Future<void> _fetchPendingFromServer() async {
    try {
      final pending = await ServerService().fetchPendingMessages();
      // The server keeps rows until we ack them (post-insert), so a crash
      // mid-loop re-delivers instead of losing messages. Only rows that were
      // actually processed get acked; the rest are retried next fetch.
      final processedIds = <String>[];
      for (final raw in pending) {
        try {
          final id = raw['message_id'] as String;
          if ((raw['message_type'] as String?) == 'group_dm') {
            if (await _routePendingGroupRow(raw)) processedIds.add(id);
            continue;
          }
          // Anyone can hand the server a message "from" someone else. Only
          // what the sender encrypted is trusted, and this type isn't.
          if (raw['message_type'] == 'read_receipt') {
            processedIds.add(id);
            continue;
          }
          final msg = Message(
            id: id,
            senderPubkey: raw['sender_pubkey'] as String,
            receiverPubkey: raw['receiver_pubkey'] as String,
            content: raw['encrypted_content'] as String,
            timestamp: raw['timestamp'] as int,
            type: raw['message_type'] as String? ?? 'dm',
            meshEncrypted: true,
            transport: 'server',
          );
          await _onMessageReceived(msg);
          processedIds.add(id);
        } catch (_) {}
      }
      if (processedIds.isNotEmpty) {
        ServerService().ackPendingMessages(processedIds);
      }
    } catch (_) {}
  }

  void _applyVisibility() =>
      _bitchatService.setDiscoverable(visibility.visible);

  void _onNearbyChanged(Set<String> nearbyPubkeys) {
    // Persist any newly-seen BLE devices to history so they remain visible
    // in the Discovery tab even after disconnecting.
    final added = nearbyPubkeys.difference(_prevNearbyPubkeys);
    _prevNearbyPubkeys = Set.of(nearbyPubkeys);
    if (added.isNotEmpty) {
      final names = _bitchatService.nearbyDeviceNames;
      final now = DateTime.now().millisecondsSinceEpoch;
      for (final pubkey in added) {
        _dbService.upsertBleHistory(pubkey, names[pubkey], now);
      }
    }

    final reachable = _bitchatService.reachablePubkeys;
    if (reachable.isEmpty) return;
    _deliverPendingToNearby(reachable);
    _syncNearbyProfilePictures(nearbyPubkeys);
  }

  /// Persist profile picture URLs received via BLE handshake into the contacts DB.
  /// This ensures the cached image is available even after the peer goes out of range.
  Future<void> _syncNearbyProfilePictures(Set<String> nearbyPubkeys) async {
    final pictures = _bitchatService.nearbyDeviceProfilePictures;
    for (final pubkey in nearbyPubkeys) {
      final url = pictures[pubkey];
      if (url == null || url.isEmpty) continue;
      // Update the contact's profilePictureUrl if not already set or different
      final existing = await _dbService.getContactByPubkey(pubkey);
      if (existing?.profilePictureUrl != url) {
        await _dbService.updateContactProfilePicture(pubkey, url);
        // Download locally so photo shows when offline
        final localPath = await ProfilePictureCacheService().download(pubkey, url);
        if (localPath != null) {
          await _dbService.updateContactLocalProfilePicture(pubkey, localPath);
        }
      }
    }
  }

  /// A BLE mesh message arrived that's not for us — relay it to the server
  /// so the intended receiver can fetch it (with push notification).
  Future<void> _onMeshRelayToServer(Message message) async {
    if (!_hasInternet) return;
    if (!message.meshEncrypted) return;
    if (message.type == 'delivery_receipt' || message.type == 'typing_indicator') return;

    final senderName =
        (await _dbService.getContactByPubkey(message.senderPubkey))?.name ??
            'Someone';
    ServerService().relayMeshMessage(
      messageId: message.id,
      senderPubkey: message.senderPubkey,
      receiverPubkey: message.receiverPubkey,
      encryptedContent: message.content,
      timestamp: message.timestamp,
      messageType: message.type,
      senderName: senderName,
    );
  }

  Future<void> _deliverPendingToNearby(Set<String> nearbyPubkeys) async {
    final myPubkey = _keyManager.publicKey;
    if (myPubkey == null) return;
    final pending = await _dbService.getPendingMessages(myPubkey);
    for (final message in pending) {
      if (nearbyPubkeys.contains(message.receiverPubkey)) {
        await _retryMessage(message.id);
      }
    }
  }

  void setMode(String mode) {
    _mode = mode;
  }

  int get ttl => _ttl;
  void setTTL(int ttl) {
    _ttl = ttl;
  }

  /// Send an image message. Routes to the online (Cloudinary) or offline (BLE chunks) path.
  /// Always stores a pending bubble immediately — sends when connectivity is available,
  /// or queues for the retry timer if offline.
  /// Returns the message ID (always, unless key is missing).
  Future<String?> sendImageMessage(File imageFile, String receiverPubkey) async {
    if (_keyManager.publicKey == null) return null;

    final messageId = _keyManager.generateMessageId();
    final timestamp = DateTime.now().millisecondsSinceEpoch ~/ 1000;

    // Copy to stable path immediately — ImagePicker temp cache may be cleared
    // before connectivity returns if the message stays pending offline.
    final folder = await AppFiles.folder();
    final stablePath = '$folder/img_out_$messageId.jpg';
    await imageFile.copy(stablePath);
    final stableFile = File(stablePath);

    final optimistic = Message(
      id: messageId,
      senderPubkey: _keyManager.publicKey!,
      receiverPubkey: receiverPubkey,
      content: AppFiles.localContent(stablePath),
      type: 'image',
      timestamp: timestamp,
      senderName: _keyManager.username,
      status: 'pending',
    );
    _inFlight.add(messageId);
    try {
      await _dbService.insertMessage(optimistic);
      _messageController.add(optimistic);

      final canOnline = _hasInternet &&
          ServerService().isAuthenticated &&
          _keyManager.privateKey != null;
      final canBle = _canReachNearby(receiverPubkey);

      if (!canOnline && !canBle) return messageId; // queued, retry timer will send

      if (canOnline) {
        return await _sendImageOnline(stableFile, receiverPubkey, messageId, timestamp, optimistic);
      }

      // BLE only — skip if too large, keep pending until internet is available
      final sizeBytes = await stableFile.length();
      if (sizeBytes > 150 * 1024) return messageId;

      return await _sendImageViaBle(stableFile, receiverPubkey, messageId, timestamp, optimistic);
    } finally {
      _inFlight.remove(messageId);
    }
  }

  /// Online path: encrypt → upload → send URL and key in an encrypted message.
  Future<String?> _sendImageOnline(
    File imageFile,
    String receiverPubkey,
    String messageId,
    int timestamp,
    Message optimistic,
  ) async {
    try {
      final url = await MediaStore().upload(imageFile);

      // Store plaintext URL so the bubble renders after reload (both sender and receiver)
      await _dbService.updateMessageContent(messageId, url);
      _messageController.add(optimistic.copyWith(content: url));

      final encryptedUrl = await _messageCipher.seal(
        privateKey: _keyManager.privateKey!,
        recipient: receiverPubkey,
        messageId: messageId,
        type: 'image',
        content: url,
      );

      bool sent = await _sendOverSocket({
        'type': 'dm',
        'recipientPubkey': receiverPubkey,
        'messageId': messageId,
        'encryptedContent': encryptedUrl,
        'timestamp': timestamp,
        'senderName': _keyManager.username ?? '',
        'messageType': 'image',
      });

      if (!sent) {
        sent = await ServerService().sendOnlineMessage(
          messageId: messageId,
          receiverPubkey: receiverPubkey,
          encryptedContent: encryptedUrl,
          timestamp: timestamp,
          messageType: 'image',
          senderName: _keyManager.username ?? '',
        );
      }

      await _setStatus(optimistic, sent ? 'sent' : 'failed');
      return messageId;
    } catch (_) {
      // Upload/send failed — keep as pending, retry timer will retry
      return null;
    }
  }

  /// BLE offline path: read bytes → validate size → copy to stable path →
  /// encrypt → send as 180-byte chunks.
  Future<String?> _sendImageViaBle(
    File imageFile,
    String receiverPubkey,
    String messageId,
    int timestamp,
    Message optimistic,
  ) async {
    // Sending takes a minute or more: give the confirmation time to come.
    final last = _handedOver[messageId];
    if (last != null && DateTime.now().difference(last).inMinutes < 2) {
      return null;
    }
    try {
      final bytes = await imageFile.readAsBytes();

      // Hard reject: >150 KB raw is ~200 KB base64 → ~1100 chunks → unreliable over BLE.
      // Keep as pending instead of failing — will retry via internet when available.
      if (bytes.lengthInBytes > 150 * 1024) return null;

      // Copy image to app documents directory so the bubble keeps showing
      // if ImagePicker's temp cache is cleared before the user reopens the chat.
      final folder = await AppFiles.folder();
      final stablePath = '$folder/img_out_$messageId.jpg';
      await imageFile.copy(stablePath);
      await _dbService.updateMessageContent(messageId, AppFiles.localContent(stablePath));
      _messageController.add(optimistic.copyWith(content: AppFiles.localContent(stablePath)));

      final encrypted = await _photoCipher.encrypt(
        privateKey: _keyManager.privateKey!,
        recipient: receiverPubkey,
        messageId: messageId,
        photo: bytes,
      );

      // Message object carries the sender/receiver/timestamp metadata for chunk headers
      final msg = Message(
        id: messageId,
        senderPubkey: _keyManager.publicKey!,
        receiverPubkey: receiverPubkey,
        content: '',
        type: 'image',
        timestamp: timestamp,
        senderName: _keyManager.username,
        transport: 'bitchat',
      );

      final sent = await _bitchatService.sendMediaChunked(
        message: msg,
        mediaType: 'image',
        base64Data: encrypted,
      );

      if (!sent) {
        await _setStatus(optimistic, 'failed');
        return null;
      }
      _handedOver[messageId] = DateTime.now();
      return messageId; // waits for the other phone to confirm it
    } catch (_) {
      await _setStatus(optimistic, 'failed');
      return null;
    }
  }

  Future<String?> sendMessage(String receiverPubkey, String content,
      {String? replyToId, String? replySnippet}) async {
    if (_keyManager.publicKey == null) return null;
    final message = Message(
      id: _keyManager.generateMessageId(),
      senderPubkey: _keyManager.publicKey!,
      receiverPubkey: receiverPubkey,
      content: content,
      timestamp: DateTime.now().millisecondsSinceEpoch ~/ 1000,
      ttl: _ttl,
      senderName: _keyManager.username,
      replyToId: replyToId,
      replySnippet: replySnippet,
    );

    _inFlight.add(message.id);
    try {
      // Save to local DB first (plain body; reply metadata in columns)
      await _dbService.insertMessage(message);
      _messageController.add(message);

      // On the wire, reply metadata travels INSIDE the encrypted payload.
      final wire = _toWire(message);

      // Try both transports independently — if sender has internet AND receiver is
      // nearby without internet, BLE must still fire even though server succeeded.
      // The receiver's dedup set (BoundedSet) prevents showing the message twice
      // if both paths happen to reach them.
      if (await _sendBothWays(wire)) await _setStatus(message, 'sent');
      // On first failure keep status as 'pending' — retry timer will escalate
      // to 'failed' after 2 minutes if connectivity is available but send keeps failing.

      return message.id;
    } finally {
      _inFlight.remove(message.id);
    }
  }

  /// At the same time, so a slow server doesn't hold up Bluetooth. True if the
  /// server has it. Over Bluetooth a message counts only once the other phone
  /// confirms it (see [_onMeshReceipt]); until then it stays queued, so it is
  /// sent again and also goes through the server when there is internet.
  Future<bool> _sendBothWays(Message wire) async {
    final results = await Future.wait([
      if (_shouldUseOnline()) _trySendServer(wire),
      // Read receipts only count when they come through the server.
      if (_shouldUseOffline() && wire.type != 'read_receipt')
        _trySendBitChat(wire),
    ]);
    return results.contains(true);
  }

  /// Record-and-send voice note. Online-only for v1 (BLE voice would be
  /// minutes per clip at 180-byte chunks). Offline: stays pending.
  Future<String?> sendVoiceMessage(
      File audioFile, int seconds, String receiverPubkey) async {
    if (_keyManager.publicKey == null) return null;
    final messageId = _keyManager.generateMessageId();
    final timestamp = DateTime.now().millisecondsSinceEpoch ~/ 1000;

    final folder = await AppFiles.folder();
    final stablePath = '$folder/voice_out_$messageId.m4a';
    await audioFile.copy(stablePath);

    final optimistic = Message(
      id: messageId,
      senderPubkey: _keyManager.publicKey!,
      receiverPubkey: receiverPubkey,
      content: AppFiles.localContent(stablePath),
      type: 'voice_note',
      timestamp: timestamp,
      senderName: _keyManager.username,
      status: 'pending',
      replySnippet: seconds.toString(), // duration rides here (see voice_v2)
    );
    _inFlight.add(messageId);
    try {
      await _dbService.insertMessage(optimistic);
      _messageController.add(optimistic);

      if (!_canUpload) return messageId; // queued, retry timer will send

      await _sendVoiceOnline(optimistic);
      return messageId;
    } finally {
      _inFlight.remove(messageId);
    }
  }

  /// Upload the clip if it only exists on this device, then send its URL.
  /// Used for both the first attempt and retries, so a local file path can
  /// never reach the wire. On failure the message stays queued.
  Future<bool> _sendVoiceOnline(Message message) async {
    var current = message;
    try {
      if (_isLocalMedia(current)) {
        final url = await MediaStore().upload(
            AppFiles.fromContent(current.content));
        await _dbService.updateMessageContent(current.id, url);
        current = current.copyWith(content: url);
        _messageController.add(current);
      }
    } catch (_) {
      return false;
    }
    if (!await _trySendServer(_toWire(current))) return false;
    await _setStatus(current, 'sent');
    return true;
  }

  /// React to a message with an emoji. Stored locally as a 'reaction' row
  /// pointing at the target via replyToId; sent as a wrapped payload.
  Future<void> sendReaction(
      String receiverPubkey, String targetId, String emoji) async {
    if (_keyManager.publicKey == null) return;
    final row = Message(
      id: _keyManager.generateMessageId(),
      senderPubkey: _keyManager.publicKey!,
      receiverPubkey: receiverPubkey,
      content: emoji,
      type: 'reaction',
      timestamp: DateTime.now().millisecondsSinceEpoch ~/ 1000,
      replyToId: targetId,
    );
    await _dbService.insertMessage(row);
    _messageController.add(row);
    await _retryMessage(row.id); // stays queued if there is no connection
  }

  /// Delete for everyone: tombstone locally and tell the peer to do the same.
  /// The request is queued like a message, so it also works offline.
  Future<void> deleteMessageForEveryone(
      String receiverPubkey, String targetId) async {
    if (_keyManager.publicKey == null) return;
    if (!await _dbService.tombstoneMessage(targetId, _keyManager.publicKey!)) {
      return; // not my message
    }
    _messageController.add(Message(
      id: targetId,
      senderPubkey: '',
      receiverPubkey: '',
      content: '',
      type: 'status_update',
      timestamp: DateTime.now().millisecondsSinceEpoch ~/ 1000,
      status: 'read',
    ));
    final request = Message(
      id: _keyManager.generateMessageId(),
      senderPubkey: _keyManager.publicKey!,
      receiverPubkey: receiverPubkey,
      content: '',
      type: 'delete',
      timestamp: DateTime.now().millisecondsSinceEpoch ~/ 1000,
      replyToId: targetId,
    );
    await _dbService.insertMessage(request);
    await _retryMessage(request.id);
  }

  /// Delete just from this device.
  Future<void> deleteMessageForMe(String messageId) async {
    await _dbService.deleteMessage(messageId);
  }

  // Messages handed to the socket, waiting for the server to confirm them.
  final _acks = <String, Completer<void>>{};
  DateTime? _socketSilentUntil;

  /// How long the server gets to confirm a message before we use HTTP.
  @visibleForTesting
  static Duration ackTimeout = const Duration(seconds: 8);

  /// Sends a 'dm' over the socket. True only once the server has confirmed it:
  /// a dead connection accepts data for a while before anyone notices.
  Future<bool> _sendOverSocket(Map<String, dynamic> dm) async {
    final socket = _signalingService;
    final silentUntil = _socketSilentUntil;
    if (socket == null ||
        !socket.isConnected ||
        (silentUntil != null && DateTime.now().isBefore(silentUntil))) {
      return false;
    }
    final id = dm['messageId'] as String;
    final ack = _acks[id] = Completer<void>();
    try {
      if (!socket.send(dm)) return false;
      await ack.future.timeout(ackTimeout);
      return true;
    } on TimeoutException {
      // Don't make every queued message wait for the same dead socket.
      _socketSilentUntil = DateTime.now().add(const Duration(seconds: 30));
      return false;
    } finally {
      _acks.remove(id);
    }
  }

  bool _shouldUseOnline() {
    return (_mode == AppConstants.modeOnline || _mode == AppConstants.modeAuto) &&
        _hasInternet;
  }

  bool _shouldUseOffline() {
    return (_mode == AppConstants.modeOffline || _mode == AppConstants.modeAuto) &&
        _bitchatService.isActive;
  }

  /// Send via server (WhatsApp-style). Encrypts with NIP-44 before sending.
  /// Tries WebSocket first (real-time), falls back to REST POST.
  Future<bool> _trySendServer(Message message) async {
    if (!_hasInternet || _keyManager.privateKey == null) return false;
    if (!ServerService().isAuthenticated) return false; // tokens not ready yet — retry later
    try {
      // Encrypt content with NIP-44 before sending to server
      final encrypted = await _encryptForMesh(message);
      if (encrypted == null) return false;

      // ── Try WebSocket first (sub-100ms real-time delivery) ────────────────
      if (_signalingService?.isConnected == true) {
        // Chat messages travel in a 'dm' envelope with the real type in
        // messageType: the server drops an unknown 'text' type and doesn't
        // store 'reaction', so it would be lost if the peer is offline.
        final isDm = const {'text', 'image', 'voice_note', 'reaction', 'delete'}
            .contains(message.type);
        final payload = {
          'type': isDm ? 'dm' : message.type,
          'recipientPubkey':  message.receiverPubkey,
          // A receipt must name the message that was read, not itself.
          'messageId': message.type == 'read_receipt'
              ? jsonDecode(message.content)['originalMessageId']
              : message.id,
          'encryptedContent': encrypted.content,
          'timestamp':        message.timestamp,
          'senderName':       _keyManager.username ?? '',
          'messageType':      message.type,
        };
        // The server confirms messages only, not receipts.
        if (isDm
            ? await _sendOverSocket(payload)
            : _signalingService!.send(payload)) {
          return true;
        }
      }

      // ── Fallback to REST POST (store-and-forward) ─────────────────────────
      return await ServerService().sendOnlineMessage(
        messageId:        message.id,
        receiverPubkey:   message.receiverPubkey,
        encryptedContent: encrypted.content,
        timestamp:        message.timestamp,
        messageType:      message.type,
        senderName:       _keyManager.username ?? '',
      );
    } catch (_) {
      return false;
    }
  }

  /// A stored group message row: encrypted_content is a plaintext JSON
  /// wrapper (label metadata only) whose 'ct' field is the group-key
  /// encrypted body. Forward it to GroupService instead of the DM path.
  /// Returns true only if GroupService actually consumed the row (member of
  /// the group, decrypt OK, or a known duplicate) — the caller acks on true.
  /// False (e.g. the invite carrying the group key hasn't arrived yet) leaves
  /// the row on the server for a later retry.
  Future<bool> _routePendingGroupRow(Map<String, dynamic> raw) async {
    final wrapper =
        jsonDecode(raw['encrypted_content'] as String) as Map<String, dynamic>;
    wrapper['timestamp'] ??= raw['timestamp'];
    return await onGroupMessage?.call(wrapper) ?? false;
  }

  /// Fetch messages delivered via server while we were offline or in background.
  Future<void> _fetchOnlineMessages() async {
    try {
      final messages = await ServerService().fetchOnlineMessages();
      for (final raw in messages) {
        try {
          if ((raw['message_type'] as String?) == 'group_dm') {
            await _routePendingGroupRow(raw);
            ServerService().sendReceipt(raw['message_id'] as String, 'delivered');
            continue;
          }
          final msg = Message(
            id:             raw['message_id'] as String,
            senderPubkey:   raw['sender_pubkey'] as String,
            receiverPubkey: raw['receiver_pubkey'] as String,
            content:        raw['encrypted_content'] as String,
            timestamp:      raw['timestamp'] as int,
            type:           raw['message_type'] as String? ?? 'dm',
            senderName:     raw['sender_name'] as String? ?? '',
            meshEncrypted:  true,
            transport:      'server',
          );
          if (!await _onMessageReceived(msg)) continue;

          // Send read receipt when chat is open — for now mark delivered
          ServerService().sendReceipt(msg.id, 'delivered');
        } catch (_) {}
      }

      // Sync tick marks for messages we sent
      _syncMessageStatuses();
    } catch (_) {}
  }

  /// Sync delivery/read status of sent messages from server (tick marks).
  /// Uses updateMessageStatusIfHigher so a server 'sent' can never downgrade
  /// a message that's already at 'delivered' or 'read' locally.
  Future<void> _syncMessageStatuses() async {
    try {
      final statuses = await ServerService().fetchMessageStatuses();
      for (final s in statuses) {
        final id     = s['message_id'] as String?;
        final status = s['status'] as String?;
        if (id != null && status != null) {
          await _dbService.updateMessageStatusIfHigher(id, status);
          _messageController.add(Message(
            id: id, senderPubkey: '', receiverPubkey: '',
            content: '', timestamp: 0, type: 'status_update',
            status: status,
          ));
        }
      }
    } catch (_) {}
  }

  /// In direct Bluetooth or Wi-Fi range right now.
  bool _canReachNearby(String pubkey) =>
      _shouldUseOffline() && _bitchatService.reachablePubkeys.contains(pubkey);

  // When a message was last given to other phones to carry.
  final _handedOver = <String, DateTime>{};

  /// If the recipient isn't in direct range, phones around us may carry it.
  /// Always false: sending says nothing about arriving.
  Future<bool> _trySendBitChat(Message message) async {
    if (!_bitchatService.isActive) return false;
    // Keep as pending if we have no connections at all.
    // Use hasAnyBleConnection (not nearbyPubkeys) because the bidirectional
    // handshake may not have completed yet — we still have a write path.
    if (_bitchatService.reachablePubkeys.isEmpty &&
        !_bitchatService.hasAnyBleConnection) return false;
    final inRange = _canReachNearby(message.receiverPubkey);
    if (!inRange) {
      final now = DateTime.now();
      final last = _handedOver[message.id];
      if (last != null && now.difference(last).inMinutes < 5) return false;
      _handedOver[message.id] = now;
    }
    try {
      final encrypted = await _encryptForMesh(message);
      if (encrypted == null) return false; // encryption failed — don't send plaintext
      await _bitchatService.sendMessage(encrypted);
    } catch (_) {}
    return false;
  }

  // Encrypt message content for its recipient, see MessageCipher.
  // Returns null if encryption fails — caller must not send plaintext over mesh
  Future<Message?> _encryptForMesh(Message message) async {
    if (_keyManager.privateKey == null) return null;
    // Don't encrypt receipts, status updates, or ephemeral types.
    if (message.type == 'delivery_receipt' ||
        message.type == 'read_receipt' ||
        message.type == 'status_update' ||
        message.type == AppConstants.typeTypingIndicator) {
      return message;
    }
    try {
      final encrypted = await _messageCipher.seal(
        privateKey: _keyManager.privateKey!,
        recipient: message.receiverPubkey,
        messageId: message.id,
        type: message.type,
        content: message.content,
      );
      return message.copyWith(content: encrypted, meshEncrypted: true);
    } catch (_) {
      return null; // encryption failed — don't leak plaintext
    }
  }

  // Comes back still marked as encrypted if it can't be trusted.
  Future<Message> _decryptFromMesh(Message message) async {
    final me = _keyManager.publicKey;
    if (_keyManager.privateKey == null || me == null) return message;
    if (!message.meshEncrypted) return message;
    if (message.type == 'delivery_receipt' || message.type == 'status_update') {
      return message;
    }
    try {
      final opened = await _messageCipher.open(
        privateKey: _keyManager.privateKey!,
        me: me,
        sender: message.senderPubkey,
        messageId: message.id,
        data: message.content,
      );
      return message.copyWith(
          type: opened.type, content: opened.content, meshEncrypted: false);
    } catch (_) {
      return message;
    }
  }

  /// False if it isn't what its sender wrote, or is encrypted in a way this
  /// version can't read. It must not be confirmed as delivered then.
  Future<bool> _onMessageReceived(Message message) async {
    // The server already holds back blocked senders; this covers Bluetooth
    // and anything that was on its way when they were blocked.
    if (peerSettings.isBlocked(message.senderPubkey)) return true;

    // ── Step 1: Drop ephemeral types that must never be stored ────────────────
    // Typing indicators are handled by BitChatService via typingStream.
    // If one leaks through here (e.g. old BLE path), drop it silently.
    if (message.type == AppConstants.typeTypingIndicator) return true;

    // ── Clink / Campfire BLE signals — routed to their services, never stored
    if (message.type == 'clink') {
      onClinkSignal?.call(message);
      return true;
    }
    if (message.type.startsWith('fire_')) {
      onFireSignal?.call(message);
      return true;
    }

    // ── Step 2: Delivery receipts — never encrypted, handle immediately ───────
    // BLE delivery receipts are unreliable (sender may no longer be in range),
    // so only WebSocket receipts update tick status. The WS handler intercepts
    // delivery_receipt before calling _onMessageReceived, so anything reaching
    // here with that type came via BLE — drop it.
    if (message.type == 'delivery_receipt') return true;

    // ── Step 3: Decrypt before ALL other type-specific handling ───────────────
    // Read receipts, group invites, and call signals all need plaintext content.
    final decrypted = message.meshEncrypted ? await _decryptFromMesh(message) : message;

    // ── Step 4: Bluetooth photo — decrypt, save to disk, store the path ───────
    // Every phone nearby receives the pieces, but only the recipient may act.
    final viaMesh = message.transport == 'bitchat';
    if (viaMesh &&
        message.type == 'image' &&
        message.content.startsWith('base64img:')) {
      if (message.receiverPubkey == _keyManager.publicKey) {
        await _handleBleReceivedImage(message);
      }
      return true;
    }

    // Being able to decrypt it is what proves who sent it. Without that, anyone
    // nearby could write in someone else's name. Exception: read receipts from
    // the server, which checks the sender.
    if (decrypted.meshEncrypted
        ? viaMesh || message.type != 'read_receipt'
        : viaMesh && !message.meshEncrypted) {
      return false;
    }

    if (decrypted.type == 'mesh_receipt') {
      if (message.meshEncrypted) await _onMeshReceipt(decrypted);
      return true;
    }

    // ── Step 5: JSON-wrapped sub-types (read receipts, invites, call signals) ─
    try {
      final parsed = jsonDecode(decrypted.content);
      if (parsed is Map) {
        if (parsed['type'] == 'read_receipt') {
          // Only server-delivered read receipts update tick status.
          // BLE-originated messages always have transport == 'bitchat'; drop those
          // so blue ticks only appear when the server confirms the read.
          if (message.transport != 'bitchat') {
            final originalMessageId = parsed['originalMessageId'] as String?;
            if (originalMessageId != null && originalMessageId.isNotEmpty) {
              await _onReadReceipt(originalMessageId, decrypted.senderPubkey);
            }
          }
          return true;
        }
        if (parsed['__type'] == 'group_invite') {
          // New groups system: full invite payload with the group key.
          onGroupInviteData?.call(Map<String, dynamic>.from(parsed));
          return true;
        }
        // ── WebRTC call signals ──
        final callType = parsed['__type'] as String? ?? '';
        if (callType.startsWith('call_')) {
          final callId = parsed['callId'] as String? ?? '';
          switch (callType) {
            case 'call_offer':
              onCallOffer?.call(
                callId,
                decrypted.senderPubkey,
                parsed['callerName'] as String?,
                parsed['sdp'] as String? ?? '',
                parsed['sdpType'] as String? ?? 'offer',
                parsed['isVideo'] as bool? ?? false,
              );
            case 'call_answer':
              onCallAnswer?.call(
                callId,
                parsed['sdp'] as String? ?? '',
                parsed['sdpType'] as String? ?? 'answer',
              );
            case 'call_ice':
              onCallIce?.call(
                callId,
                parsed['candidate'] as String? ?? '',
                parsed['sdpMid'] as String? ?? '',
                (parsed['sdpMLineIndex'] as int?) ?? 0,
              );
            case 'call_ended':
              onCallEnded?.call(callId);
            case 'call_declined':
              onCallDeclined?.call(callId);
            case 'call_busy':
              onCallBusy?.call(callId);
          }
          return true; // never store call signals as chat messages
        }
      }
    } catch (_) {
      // Not JSON — regular text/voice/image message, continue to storage
    }

    // ── Step 5b: v2 wrapped payloads (reply metadata, reactions, deletes) ────
    var toStore = decrypted;
    try {
      final parsed = jsonDecode(decrypted.content);
      if (parsed is Map) {
        switch (parsed['__type']) {
          case 'text_v2':
            toStore = Message(
              id: decrypted.id,
              senderPubkey: decrypted.senderPubkey,
              receiverPubkey: decrypted.receiverPubkey,
              content: parsed['body'] as String? ?? '',
              type: 'text',
              timestamp: decrypted.timestamp,
              status: decrypted.status,
              transport: decrypted.transport,
              senderName: decrypted.senderName,
              replyToId: parsed['replyToId'] as String?,
              replySnippet: parsed['replySnippet'] as String?,
            );
          case 'voice_v2':
            toStore = Message(
              id: decrypted.id,
              senderPubkey: decrypted.senderPubkey,
              receiverPubkey: decrypted.receiverPubkey,
              content: parsed['url'] as String? ?? '',
              type: 'voice_note',
              timestamp: decrypted.timestamp,
              status: decrypted.status,
              transport: decrypted.transport,
              senderName: decrypted.senderName,
              // duration in seconds rides in replySnippet — not worth a
              // dedicated column/migration for one integer.
              replySnippet: (parsed['secs'] as num?)?.toString(),
            );
          case 'reaction':
            final targetId = parsed['targetId'] as String? ?? '';
            final emoji = parsed['emoji'] as String? ?? '';
            if (targetId.isEmpty || emoji.isEmpty) return true;
            if (await _dbService.hasSeenMessage(decrypted.id)) return true;
            final reactionRow = Message(
              id: decrypted.id,
              senderPubkey: decrypted.senderPubkey,
              receiverPubkey: decrypted.receiverPubkey,
              content: emoji,
              type: 'reaction',
              timestamp: decrypted.timestamp,
              status: 'read',
              transport: decrypted.transport,
              replyToId: targetId,
            );
            await _dbService.insertMessage(reactionRow);
            _messageController.add(reactionRow);
            return true;
          case 'delete':
            final targetId = parsed['targetId'] as String? ?? '';
            if (targetId.isEmpty) return true;
            if (await _dbService.hasSeenMessage(decrypted.id)) return true;
            // Remembered, in case the message itself is still on its way.
            await _dbService.insertMessage(Message(
              id: decrypted.id,
              senderPubkey: decrypted.senderPubkey,
              receiverPubkey: decrypted.receiverPubkey,
              content: '',
              type: 'delete',
              timestamp: decrypted.timestamp,
              status: 'read',
              transport: decrypted.transport,
              replyToId: targetId,
            ));
            if (!await _dbService.tombstoneMessage(
                targetId, decrypted.senderPubkey)) {
              return true;
            }
            _messageController.add(Message(
              id: targetId,
              senderPubkey: decrypted.senderPubkey,
              receiverPubkey: '',
              content: '',
              type: 'status_update',
              timestamp: decrypted.timestamp,
              status: 'read',
            ));
            return true;
        }
      }
    } catch (_) {}
    final storedMessage = await _dbService.wasDeletedBySender(
            toStore.id, toStore.senderPubkey)
        ? toStore.copyWith(content: Message.deletedText)
        : toStore;

    // ── Step 6: Regular text / image (URL) / voice_note messages ────────────
    // In-memory guard prevents duplicate emit when Nostr + BLE deliver
    // the same message concurrently before either DB write commits.
    if (_processingIds.contains(storedMessage.id)) return true;
    _processingIds.add(storedMessage.id);

    final seen = await _dbService.hasSeenMessage(storedMessage.id);
    if (seen) return true;

    await _dbService.insertMessage(storedMessage);
    _messageController.add(storedMessage);
    _announceMeshMessage(storedMessage);

    // If this message carries the sender's display name and our DB entry for them
    // has no name yet, persist it now so the chats list and chat header show it
    // immediately without waiting for a server profile fetch.
    if (decrypted.senderName?.isNotEmpty == true) {
      await _dbService.updateContactNameIfEmpty(decrypted.senderPubkey, decrypted.senderName!);
    }

    // Do NOT auto-add sender to contacts — user must do this explicitly.
    // If sender has no name/photo yet and we have internet, silently fetch
    // their profile from server so they show with a name instead of a raw pubkey.
    _resolveUnknownSender(decrypted.senderPubkey);
    return true;
  }

  void _announceMeshMessage(Message m) {
    if (m.transport != 'bitchat' ||
        m.receiverPubkey != _keyManager.publicKey ||
        m.senderPubkey == _keyManager.publicKey ||
        m.meshEncrypted || // couldn't be decrypted
        m.content == Message.deletedText ||
        !const {'text', 'image', 'voice_note'}.contains(m.type) ||
        peerSettings.isMuted(m.senderPubkey)) {
      return;
    }
    onMeshMessage?.call(m);
  }

  /// Decrypt a BLE-received image (base64img: prefix), save bytes to disk, and
  /// store the message with a local file path so the bubble can render it.
  Future<void> _handleBleReceivedImage(Message message) async {
    final List<int> bytes;
    try {
      bytes = await _photoCipher.decrypt(
        privateKey: _keyManager.privateKey!,
        me: _keyManager.publicKey!,
        sender: message.senderPubkey,
        messageId: message.id,
        data: message.content.substring('base64img:'.length),
      );
    } catch (_) {
      return; // damaged, or not from who it says
    }

    // In-memory dedup: guards against the race where the same chunks arrive
    // twice (e.g. via two connected peers relaying the same transfer).
    if (_processingIds.contains(message.id)) return;
    _processingIds.add(message.id);

    // DB dedup: handles app-restart scenarios where the message already landed
    final seen = await _dbService.hasSeenMessage(message.id);
    if (seen) return;
    if (await _dbService.wasDeletedBySender(message.id, message.senderPubkey)) {
      return;
    }

    try {
      final folder = await AppFiles.folder();
      // The id comes from the other phone: keep it from naming another folder.
      final name = message.id.replaceAll(RegExp(r'[^\w-]'), '_');
      final path = '$folder/img_ble_$name.jpg';
      await File(path).writeAsBytes(bytes, flush: true);

      final stored = message.copyWith(content: AppFiles.localContent(path), meshEncrypted: false);
      await _dbService.insertMessage(stored);
      _messageController.add(stored);
      _announceMeshMessage(stored);
      if (stored.senderName?.isNotEmpty == true) {
        await _dbService.updateContactNameIfEmpty(stored.senderPubkey, stored.senderName!);
      }
      _resolveUnknownSender(stored.senderPubkey);
    } catch (_) {
      // Disk full or IO error — remove from processing set so
      // a clean re-delivery (if sender retransmits) can be processed correctly.
      _processingIds.remove(message.id);
    }
  }

  /// Whether [id] is a message I sent to [pubkey].
  Future<bool> _isMineTo(String id, String? pubkey) async {
    final message = await _dbService.getMessage(id);
    return message != null &&
        message.senderPubkey == _keyManager.publicKey &&
        message.receiverPubkey == pubkey;
  }

  // When a Bluetooth message was last confirmed. It can arrive several times at
  // once, over different connections.
  final _confirmedAt = <String, DateTime>{};

  /// Tells the sender that a Bluetooth message arrived. Encrypted for them, so
  /// nobody else can write one, and about what was saved here: if someone sent
  /// something else under the same id, it won't match what the sender wrote.
  Future<void> _confirmMeshMessage(Message message) async {
    final me = _keyManager.publicKey;
    final peer = message.senderPubkey;
    if (me == null || message.receiverPubkey != me || peer == me) return;
    if (peerSettings.isBlocked(peer)) return;
    try {
      final saved = await _dbService.getMessage(message.id);
      if (saved == null || saved.senderPubkey != peer) return;
      final now = DateTime.now();
      final last = _confirmedAt[message.id];
      if (last != null && now.difference(last).inSeconds < 5) return;
      if (_confirmedAt.length > 500) _confirmedAt.clear();
      _confirmedAt[message.id] = now;

      final hash = await _fingerprint(saved);
      if (hash == null) return;
      final receipt = await _encryptForMesh(Message(
        id: _keyManager.generateMessageId(),
        senderPubkey: me,
        receiverPubkey: peer,
        content: jsonEncode({'id': message.id, 'hash': hash}),
        type: 'mesh_receipt',
        timestamp: now.millisecondsSinceEpoch ~/ 1000,
        ttl: _ttl,
        status: 'sent',
        transport: 'bitchat',
      ));
      if (receipt != null) await _bitchatService.sendMessage(receipt);
    } catch (e) {
      debugPrint('[MESH] could not confirm a message: $e');
    }
  }

  Future<void> _onMeshReceipt(Message receipt) async {
    try {
      final data = jsonDecode(receipt.content) as Map<String, dynamic>;
      final id = data['id'] as String;
      if (!await _isMineTo(id, receipt.senderPubkey)) return;
      final mine = await _dbService.getMessage(id);
      if (mine == null || await _fingerprint(mine) != data['hash']) return;
      // Confirmed before the server had it: it went by Bluetooth.
      final onlyMesh = mine.status == 'pending' || mine.status == 'failed';
      if (onlyMesh) await _dbService.updateMessageTransport(id, 'bitchat');
      await _onDeliveryReceipt(
          {'messageId': id, 'receiverPubkey': receipt.senderPubkey},
          transport: onlyMesh ? 'bitchat' : 'server');
    } catch (_) {
      // malformed
    }
  }

  /// The same on both phones for the same message.
  Future<String?> _fingerprint(Message message) async {
    final List<int> data;
    if (_isLocalMedia(message)) {
      final file = AppFiles.fromContent(message.content);
      if (!await file.exists()) return null;
      data = await file.readAsBytes();
    } else {
      data = utf8.encode(_toWire(message).content);
    }
    return base64Encode((await Sha256().hash(data)).bytes);
  }

  Future<void> _onDeliveryReceipt(Map<String, String> receipt,
      {String transport = 'server'}) async {
    final messageId = receipt['messageId'];
    if (messageId == null ||
        !await _isMineTo(messageId, receipt['receiverPubkey'])) {
      return;
    }

    // Use updateMessageStatusIfHigher — a late delivery receipt must not
    // downgrade a message that's already at 'read'.
    await _dbService.updateMessageStatusIfHigher(messageId, 'delivered');

    // Notify UI by emitting a synthetic status update
    try {
      _messageController.add(Message(
        id: messageId,
        senderPubkey: _keyManager.publicKey ?? '',
        receiverPubkey: receipt['receiverPubkey'] ?? '',
        content: '',
        type: 'status_update',
        timestamp: DateTime.now().millisecondsSinceEpoch ~/ 1000,
        status: 'delivered',
        transport: transport,
      ));
    } catch (_) {}
  }

  Future<void> _onReadReceipt(String messageId, String readerPubkey) async {
    if (!await _isMineTo(messageId, readerPubkey)) return;
    await _dbService.updateMessageStatus(messageId, 'read');

    // Notify UI so it shows 'read' status (eye icon)
    _messageController.add(Message(
      id: messageId,
      senderPubkey: _keyManager.publicKey ?? '',
      receiverPubkey: readerPubkey,
      content: '',
      type: 'status_update',
      timestamp: DateTime.now().millisecondsSinceEpoch ~/ 1000,
      status: 'read',
    ));
  }

  /// Trigger a contact list backup — fire-and-forget, never blocks UI.
  void _triggerContactsBackup() {
    if (_keyManager.privateKey == null || _keyManager.publicKey == null) return;
    ContactsBackupService().backup(
      dbService: _dbService,
      privateKey: _keyManager.privateKey!,
      publicKey: _keyManager.publicKey!,
    );
  }

  /// Silently fetch server profile for a sender who has no name/photo yet.
  /// Fire-and-forget — never blocks message delivery.
  void _resolveUnknownSender(String senderPubkey) {
    if (!_hasInternet || senderPubkey.isEmpty) return;
    // Run async without awaiting so it never delays message processing
    () async {
      try {
        final contact = await _dbService.getContactByPubkey(senderPubkey);
        // Skip if we already have both name and photo
        if (contact != null &&
            contact.name != null && contact.name!.isNotEmpty &&
            contact.profilePictureLocalPath != null) return;

        final result = await ServerService().getProfile(senderPubkey);
        if (result == null) return;

        final name = result['display_name'] as String?;
        final picUrl = result['profile_picture_url'] as String?;

        if (name != null && name.isNotEmpty) {
          await _dbService.updateContactName(senderPubkey, name);
        }
        if (picUrl != null && picUrl.isNotEmpty &&
            picUrl != contact?.profilePictureUrl) {
          await _dbService.updateContactProfilePicture(senderPubkey, picUrl);
          final localPath = await ProfilePictureCacheService().download(senderPubkey, picUrl);
          if (localPath != null) {
            await _dbService.updateContactLocalProfilePicture(senderPubkey, localPath);
          }
        }
      } catch (_) {}
    }();
  }

  Future<void> _retryPendingMessages() async {
    final myPubkey = _keyManager.publicKey;
    if (myPubkey == null) return;
    final pending = await _dbService.getPendingMessages(myPubkey);
    onRetryGroupMessages?.call();
    // Catches messages written in the moment the contact was being resolved,
    // and ones stranded by app versions that never moved them.
    if (pending.any((m) => Contact.isPlaceholder(m.receiverPubkey))) {
      await _dbService.movePlaceholderMessages();
    }
    for (final message in pending) {
      await _retryMessage(message.id);
    }
  }

  /// User tapped retry on a failed message. Sends it now, or puts it back in
  /// the queue when there is no connection.
  Future<void> retryMessage(String messageId) async {
    final message = await _dbService.getMessage(messageId);
    if (message == null ||
        message.senderPubkey != _keyManager.publicKey ||
        message.status != 'failed') {
      return;
    }
    await _setStatus(message, 'pending');
    await _retryMessage(messageId);

    // Online but still unsent: show the failure again instead of leaving the
    // bubble on "Sending…". The retry timer keeps trying either way.
    if (!_hasInternet ||
        _inFlight.contains(messageId) ||
        Contact.isPlaceholder(message.receiverPubkey)) {
      return;
    }
    final after = await _dbService.getMessage(messageId);
    if (after?.status == 'pending') await _setStatus(after!, 'failed');
  }

  /// One send attempt for a queued message. Re-reads the row first, because
  /// it may have been sent, edited or deleted since the queue was listed.
  Future<void> _retryMessage(String messageId) async {
    if (!_inFlight.add(messageId)) return;
    try {
      final message = await _dbService.getMessage(messageId);
      if (message == null ||
          message.senderPubkey != _keyManager.publicKey ||
          (message.status != 'pending' && message.status != 'failed') ||
          message.content == Message.deletedText) {
        return;
      }
      // No key to encrypt to yet — stays queued until the contact resolves.
      if (Contact.isPlaceholder(message.receiverPubkey)) return;
      if (peerSettings.isBlocked(message.receiverPubkey)) return;

      // Local media has to be uploaded/chunked — never send the path itself.
      if (message.type == 'image' && _isLocalMedia(message)) {
        await _retryPendingImage(message);
        return;
      }

      bool sent = false;
      if (message.type == 'voice_note') {
        if (_isLocalMedia(message) &&
            !await AppFiles.fromContent(message.content).exists()) {
          await _setStatus(message, 'failed');
          return;
        }
        if (!_canUpload) return; // voice is online-only — keep it queued
        sent = await _sendVoiceOnline(message);
      } else {
        sent = await _sendBothWays(_toWire(message));
        if (sent) await _setStatus(message, 'sent');
      }

      // Reachable but still failing — escalate to 'failed' after 2 minutes.
      // With them out of range and no internet it is just queued, not failed.
      final reachable =
          _shouldUseOnline() || _canReachNearby(message.receiverPubkey);
      if (!sent && reachable && message.status == 'pending') {
        final ageSeconds =
            DateTime.now().millisecondsSinceEpoch ~/ 1000 - message.timestamp;
        if (ageSeconds >= 120) await _setStatus(message, 'failed');
      }
    } finally {
      _inFlight.remove(messageId);
    }
  }

  /// Persist a status change and tell open chats about it.
  Future<void> _setStatus(Message message, String status) async {
    if (status == 'sent') {
      // A receipt may already have moved it to delivered/read.
      await _dbService.updateMessageStatusIfHigher(message.id, status);
      status = (await _dbService.getMessage(message.id))?.status ?? status;
    } else {
      if (message.status == status) return;
      // It may have been confirmed while we were busy giving up on it.
      final now = (await _dbService.getMessage(message.id))?.status;
      if (now != 'pending' && now != 'failed') return;
      await _dbService.updateMessageStatus(message.id, status);
    }
    _messageController.add(Message(
      id: message.id,
      senderPubkey: message.senderPubkey,
      receiverPubkey: message.receiverPubkey,
      content: '',
      type: 'status_update',
      timestamp: message.timestamp,
      status: status,
    ));
  }

  bool get _canUpload =>
      _hasInternet &&
      ServerService().isAuthenticated &&
      _keyManager.privateKey != null;

  static bool _isLocalMedia(Message message) =>
      (message.type == 'image' || message.type == 'voice_note') &&
      AppFiles.isLocal(message.content);

  /// The stored row → what the peer expects inside the encrypted payload.
  /// Reply metadata and voice duration live in columns locally, so every
  /// send path (first attempt and retry) must go through here to keep them.
  Message _toWire(Message message) {
    if (message.type == 'text' && message.replyToId != null) {
      return message.copyWith(
        content: jsonEncode({
          '__type': 'text_v2',
          'body': message.content,
          'replyToId': message.replyToId,
          if (message.replySnippet != null)
            'replySnippet': message.replySnippet,
        }),
      );
    }
    if (message.type == 'delete') {
      return message.copyWith(
        content:
            jsonEncode({'__type': 'delete', 'targetId': message.replyToId}),
      );
    }
    if (message.type == 'reaction') {
      return message.copyWith(
        content: jsonEncode({
          '__type': 'reaction',
          'targetId': message.replyToId,
          'emoji': message.content,
        }),
      );
    }
    if (message.type == 'voice_note') {
      return message.copyWith(
        content: jsonEncode({
          '__type': 'voice_v2',
          'url': message.content,
          'secs': int.tryParse(message.replySnippet ?? '') ?? 0,
        }),
      );
    }
    return message;
  }

  Future<void> _retryPendingImage(Message message) async {
    final file = AppFiles.fromContent(message.content);

    if (!await file.exists()) {
      await _dbService.updateMessageStatus(message.id, 'failed');
      _messageController.add(Message(
        id: message.id,
        senderPubkey: message.senderPubkey,
        receiverPubkey: message.receiverPubkey,
        content: '',
        type: 'status_update',
        timestamp: message.timestamp,
        status: 'failed',
      ));
      return;
    }

    final canOnline = _hasInternet &&
        ServerService().isAuthenticated &&
        _keyManager.privateKey != null;
    final canBle = _canReachNearby(message.receiverPubkey);

    if (!canOnline && !canBle) return; // still no path, keep pending

    if (canOnline) {
      await _sendImageOnline(
          file, message.receiverPubkey, message.id, message.timestamp, message);
    } else {
      // BLE only — skip if too large, keep pending until internet is available
      final sizeBytes = await file.length();
      if (sizeBytes > 150 * 1024) return;
      await _sendImageViaBle(
          file, message.receiverPubkey, message.id, message.timestamp, message);
    }
  }

  Future<List<Message>> getChatMessages(String contactPubkey,
      {int limit = 50, int offset = 0}) async {
    if (_keyManager.publicKey == null) return [];
    return _dbService.getMessages(_keyManager.publicKey!, contactPubkey,
        limit: limit, offset: offset);
  }

  Future<void> updateMessageContent(String id, String content) =>
      _dbService.updateMessageContent(id, content);

  Future<void> deleteConversation(String contactPubkey) async {
    if (_keyManager.publicKey == null) return;
    // Mark as read first so unread badge drops to 0 before delete
    await _dbService.markMessagesAsRead(_keyManager.publicKey!, contactPubkey);
    await _dbService.deleteMessagesForContact(_keyManager.publicKey!, contactPubkey);
    // Emit to stream so badge listeners (HomeScreen) recalculate unread count
    _messageController.add(Message(
      id: '',
      senderPubkey: contactPubkey,
      receiverPubkey: _keyManager.publicKey!,
      content: '',
      timestamp: DateTime.now().millisecondsSinceEpoch ~/ 1000,
      status: 'deleted',
    ));
  }

  Future<void> markAsRead(String contactPubkey) async {
    onChatRead?.call(contactPubkey);
    if (_keyManager.publicKey == null) return;
    // Get unread messages received FROM this contact before marking them read
    final unread = await _dbService.getUnreadMessagesFrom(contactPubkey, _keyManager.publicKey!);
    await _dbService.markMessagesAsRead(_keyManager.publicKey!, contactPubkey);
    if (!ReadReceipts.enabled.value) return;
    // Send a read receipt for each received message
    for (final msg in unread) {
      await _sendReadReceipt(msg.id, contactPubkey);
    }
  }

  Future<void> _sendReadReceipt(String messageId, String senderPubkey) async {
    if (_keyManager.publicKey == null) return;
    if (peerSettings.isBlocked(senderPubkey)) return;

    final receipt = Message(
      id: _keyManager.generateMessageId(),
      senderPubkey: _keyManager.publicKey!,
      receiverPubkey: senderPubkey,
      content: jsonEncode({
        'type': 'read_receipt',
        'originalMessageId': messageId,
      }),
      type: 'read_receipt',
      timestamp: DateTime.now().millisecondsSinceEpoch ~/ 1000,
      ttl: 3,
    );

    // Always persist first — ensures retry timer can recover from silent WS failures
    await _dbService.insertMessage(receipt);

    bool sent = false;

    // Try WebSocket first (fastest path)
    if (_shouldUseOnline() && _signalingService?.isConnected == true) {
      final wsSent = _signalingService!.send({
        'type':            'read_receipt',
        'recipientPubkey': senderPubkey,
        'messageId':       messageId,
      });
      if (wsSent) sent = true;
    }

    if (!sent && _shouldUseOnline()) {
      if (await _trySendServer(receipt)) sent = true;
    }
    if (sent) {
      await _dbService.updateMessageStatus(receipt.id, 'sent');
    }
    // If not sent, stays as 'pending' — _retryPendingMessages picks it up
  }

  Future<Map<String, Message>> getLastMessages() async {
    if (_keyManager.publicKey == null) return {};
    return _dbService.getLastMessages(_keyManager.publicKey!);
  }

  Future<Map<String, int>> getUnreadCounts() async {
    if (_keyManager.publicKey == null) return {};
    return _dbService.getUnreadCounts(_keyManager.publicKey!);
  }

  void dispose() {
    _bitchatSub?.cancel();
    _nearbySub?.cancel();
    _connectivitySub?.cancel();
    _meshRelayServerSub?.cancel();
    _repeatedSub?.cancel();
    _retryTimer?.cancel();
    _bitchatService.dispose();
    _messageController.close();
    peerSettings.dispose();
    visibility.dispose();
    _contactResolvedController.close();
  }
}
