import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart' show debugPrint, visibleForTesting;

import 'package:nostr_tools/nostr_tools.dart' show KeyApi;

import 'package:bitchat_messenger/core/app_files.dart';
import 'package:bitchat_messenger/core/database_service.dart';
import 'package:bitchat_messenger/core/key_manager.dart';
import 'package:bitchat_messenger/core/media_store.dart';
import 'package:bitchat_messenger/core/message_cipher.dart';
import 'package:bitchat_messenger/core/nip44.dart';
import 'package:bitchat_messenger/core/server_service.dart';
import 'package:bitchat_messenger/core/signaling_service.dart';
import 'package:bitchat_messenger/features/chat/models/message.dart';

/// Groups with blind-mode support.
///
/// Each group has its own keypair. The admin creates it, registers members
/// on the server, and hands each member the group PRIVATE key over an
/// existing end-to-end DM (encrypted to that member). Group messages are
/// encrypted with the group key — the server relays ciphertext and, in blind
/// groups, rewrites the sender label to 'Member N' so members never learn
/// each other's identities.
class GroupService {
  final DatabaseService _db;
  final KeyManager _keyManager;
  final _keyApi = KeyApi();
  final _nip44 = Nip44();
  final _messageCipher = MessageCipher();
  SignalingService? _signaling;

  final _controller = StreamController<String>.broadcast();

  /// A group was opened and read — wired to MessageNotifier in main.dart.
  void Function(String groupId)? onGroupRead;

  Future<void> markRead(String groupId) async {
    await _db.markGroupMessagesRead(groupId, _keyManager.publicKey ?? '');
    onGroupRead?.call(groupId);
  }

  /// Emits a groupId whenever that group has new content (for UI refresh).
  Stream<String> get groupUpdates => _controller.stream;

  GroupService({required DatabaseService db, required KeyManager keyManager})
      : _db = db,
        _keyManager = keyManager;

  void setSignaling(SignalingService s) => _signaling = s;

  /// Admin: create a group, register on server, distribute the group key to
  /// each member via E2E DM. [members] = list of their pubkeys.
  Future<String?> createGroup({
    required String name,
    required bool membersVisible,
    bool membersCanMessage = true,
    required List<String> members,
  }) async {
    final myPriv = _keyManager.privateKey;
    final myPub = _keyManager.publicKey;
    if (myPriv == null || myPub == null) return null;

    final groupPriv = _keyApi.generatePrivateKey();
    final groupPub = _keyApi.getPublicKey(groupPriv);
    final groupId = 'g_${groupPub.substring(0, 32)}';

    final result = await ServerService().createGroup(
      groupId: groupId,
      name: name,
      membersVisible: membersVisible,
      membersCanMessage: membersCanMessage,
      memberPubkeys: members,
    );
    if (result == null) return null;

    await _db.upsertGroup({
      'groupId': groupId,
      'name': name,
      'groupPrivkey': groupPriv,
      'groupPubkey': groupPub,
      'adminPubkey': myPub,
      'membersVisible': membersVisible ? 1 : 0,
      'membersCanMessage': membersCanMessage ? 1 : 0,
      'isAdmin': 1,
      'memberCount': members.length + 1,
      'createdAt': DateTime.now().millisecondsSinceEpoch ~/ 1000,
    });

    // Hand each member the group key over their E2E DM.
    for (final memberPub in members) {
      final invite = jsonEncode({
        '__type': 'group_invite',
        'groupId': groupId,
        'name': name,
        'groupPrivkey': groupPriv,
        'groupPubkey': groupPub,
        'adminPubkey': myPub,
        'membersVisible': membersVisible,
        'membersCanMessage': membersCanMessage,
      });
      try {
        await _sendDm(memberPub, invite);
      } catch (_) {}
    }
    return groupId;
  }

  /// Member: received a group invite over DM — store the group locally.
  Future<void> handleInvite(Map<String, dynamic> invite) async {
    final groupId = invite['groupId'] as String?;
    if (groupId == null) return;
    if (await _db.getGroup(groupId) != null) return; // already joined
    await _db.upsertGroup({
      'groupId': groupId,
      'name': invite['name'] as String? ?? 'Group',
      'groupPrivkey': invite['groupPrivkey'] as String?,
      'groupPubkey': invite['groupPubkey'] as String?,
      'adminPubkey': invite['adminPubkey'] as String? ?? '',
      'membersVisible': (invite['membersVisible'] == true) ? 1 : 0,
      // Missing key (invites from older builds) defaults to true.
      'membersCanMessage': (invite['membersCanMessage'] == false) ? 0 : 1,
      'isAdmin': 0,
      'memberCount': 0,
      'createdAt': DateTime.now().millisecondsSinceEpoch ~/ 1000,
    });
    _controller.add(groupId);
  }

  /// Send a text message to a group (encrypted with the group key).
  Future<void> sendGroupMessage(String groupId, String body) =>
      _queue(groupId, type: 'text', content: body);

  /// Send a photo: uploads it encrypted, then shares URL and key inside
  /// the group-key-encrypted wrapper (same pattern as DM images).
  Future<void> sendGroupImage(String groupId, File image) =>
      _queue(groupId, type: 'image', file: image);

  /// Send a voice note (uploaded, URL shared encrypted; secs ride along).
  Future<void> sendGroupVoice(String groupId, File audio, int secs) =>
      _queue(groupId, type: 'voice_note', file: audio, snippet: '$secs');

  /// Saves the message as waiting and tries to send it. It stays 'pending',
  /// also across restarts, until the server confirms it.
  Future<void> _queue(
    String groupId, {
    required String type,
    String content = '',
    File? file,
    String? snippet,
  }) async {
    final group = await _db.getGroup(groupId);
    final myPub = _keyManager.publicKey;
    if (group == null || myPub == null) return;
    // Announcement mode: composer is hidden for members, but guard anyway —
    // the server refuses non-admin messages in these groups.
    if (group['membersCanMessage'] == 0 && group['isAdmin'] != 1) return;

    final id = _keyManager.generateMessageId();
    if (file != null) {
      // The picker and recorder only leave a temporary file.
      final folder = await AppFiles.folder();
      final ext = type == 'image' ? 'jpg' : 'm4a';
      final copy = await file.copy('$folder/group_out_$id.$ext');
      content = AppFiles.localContent(copy.path);
    }
    await _db.insertMessage(Message(
      id: id,
      senderPubkey: myPub,
      receiverPubkey: groupId,
      content: content,
      type: type,
      timestamp: DateTime.now().millisecondsSinceEpoch ~/ 1000,
      senderName: _keyManager.username,
      senderLabel: 'You',
      replySnippet: snippet,
      groupId: groupId,
    ));
    _controller.add(groupId);
    await _trySend(id);
  }

  /// How long the server gets to confirm a message before we send it again.
  @visibleForTesting
  static Duration ackTimeout = const Duration(seconds: 8);

  /// Failed uploads (retried about every 30 seconds) before giving up.
  static const _maxUploads = 4;

  final _acks = <String, Completer<void>>{};
  final _inFlight = <String>{};
  final _failedUploads = <String, int>{};
  bool _retrying = false;

  bool get isConnected => _signaling?.isConnected ?? false;

  /// Sends everything still waiting, oldest first.
  Future<void> retryPending() async {
    final myPub = _keyManager.publicKey;
    if (myPub == null || _retrying) return;
    _retrying = true;
    try {
      for (final m in await _db.getPendingGroupMessages(myPub)) {
        if (!await _trySend(m.id)) return;
      }
    } finally {
      _retrying = false;
    }
  }

  /// User tapped retry on a failed message.
  Future<void> retryMessage(String id) async {
    final message = await _db.getMessage(id);
    if (message?.status != 'failed') return;
    _failedUploads.remove(id);
    await _setStatus(message!, 'pending');
    await _trySend(id);
  }

  /// The server's answer to a message of mine. Also counts when it's late.
  Future<void> handleAck(String id, bool accepted) async {
    final message = await _db.getMessage(id);
    if (message != null) {
      if (accepted) {
        await _setStatus(message, 'sent');
      } else if (message.status == 'pending') {
        await _setStatus(message, 'failed');
      }
    }
    _acks.remove(id)?.complete();
  }

  Future<void> _setStatus(Message message, String status) async {
    if (message.status == status) return;
    await _db.updateMessageStatus(message.id, status);
    if (!_controller.isClosed) _controller.add(message.groupId!);
  }

  /// One attempt at a waiting message. False if the connection doesn't work,
  /// so there is no point in trying others now.
  Future<bool> _trySend(String id) async {
    if (!_inFlight.add(id)) return true;
    try {
      // Read again: it may have been sent or deleted since it was listed.
      var message = await _db.getMessage(id);
      if (message == null || message.status != 'pending') return true;
      final groupId = message.groupId!;
      final socket = _signaling;
      if (socket == null || !socket.isConnected) {
        socket?.ensureConnecting();
        return false;
      }

      final group = await _db.getGroup(groupId);
      final groupPriv = group?['groupPrivkey'] as String?;
      final groupPub = group?['groupPubkey'] as String?;
      if (groupPriv == null || groupPub == null) {
        await _setStatus(message, 'failed');
        return true;
      }

      if (message.type != 'text' && AppFiles.isLocal(message.content)) {
        final url = await _upload(message);
        if (url == null) return true;
        await _db.updateMessageContent(id, url);
        message = message.copyWith(content: url);
      }

      // Encrypt the wire body with the GROUP key (self-encrypt: priv+own pub).
      final ct = await _nip44.encrypt(groupPriv, groupPub, _wireBody(message));
      final ack = _acks[id] = Completer<void>();
      try {
        if (!socket.send({
          'type': 'group_dm',
          'groupId': groupId,
          'messageId': id,
          'encryptedContent': ct,
          'timestamp': message.timestamp,
          'senderName': _keyManager.username ?? '',
        })) {
          return false;
        }
        await ack.future.timeout(ackTimeout);
        return true;
      } on TimeoutException {
        return false; // stays waiting; members ignore a second copy
      } finally {
        _acks.remove(id);
      }
    } catch (e) {
      debugPrint('[GROUP] send failed: $e');
      return true;
    } finally {
      _inFlight.remove(id);
    }
  }

  /// Uploads a message's photo or recording. Null if that didn't work.
  Future<String?> _upload(Message message) async {
    final file = AppFiles.fromContent(message.content);
    if (!await file.exists()) {
      await _setStatus(message, 'failed');
      return null;
    }
    try {
      final url = await MediaStore().upload(file);
      _failedUploads.remove(message.id);
      return url;
    } catch (e) {
      debugPrint('[GROUP] upload failed: $e');
      final failures = (_failedUploads[message.id] ?? 0) + 1;
      _failedUploads[message.id] = failures;
      if (failures >= _maxUploads) await _setStatus(message, 'failed');
      return null;
    }
  }

  static String _wireBody(Message m) => switch (m.type) {
        'image' => jsonEncode({'__k': 'img', 'u': m.content}),
        'voice_note' => jsonEncode({
            '__k': 'voice',
            'u': m.content,
            's': int.tryParse(m.replySnippet ?? '') ?? 0,
          }),
        _ => m.content,
      };

  /// Incoming group message from the WS (or pending-fetch). The wrapper is
  /// plaintext (label only); the body is group-key encrypted.
  /// Returns true if consumed (stored or known duplicate) — false means
  /// "can't process yet" (e.g. invite not received), so the pending row
  /// must NOT be acked and will be retried on a later fetch.
  Future<bool> handleIncomingGroupMessage(Map<String, dynamic> payload) async {
    final groupId = payload['groupId'] as String?;
    final messageId = payload['messageId'] as String?;
    final ct = payload['encryptedContent'] as String? ?? payload['ct'] as String?;
    if (groupId == null || messageId == null || ct == null) return true;

    final group = await _db.getGroup(groupId);
    if (group == null) return false; // not a member (yet) — retry later
    if (await _db.hasSeenMessage(messageId)) return true;

    final groupPriv = group['groupPrivkey'] as String?;
    final groupPub = group['groupPubkey'] as String?;
    if (groupPriv == null || groupPub == null) return false;

    String body;
    try {
      body = await _nip44.decrypt(groupPriv, groupPub, ct);
    } catch (_) {
      return false;
    }

    final senderPubkey = payload['senderPubkey'] as String? ?? '';
    final senderLabel = payload['senderLabel'] as String? ?? 'Member';

    // Media wrapper: {'__k':'img'|'voice','u':url,'s':secs}. Plain text
    // bodies (incl. old builds) fall through unchanged.
    var type = 'text';
    var content = body;
    String? snippet;
    try {
      final k = jsonDecode(body);
      if (k is Map && k['__k'] != null) {
        if (k['__k'] == 'img') {
          type = 'image';
          content = k['u'] as String? ?? '';
        } else if (k['__k'] == 'voice') {
          type = 'voice_note';
          content = k['u'] as String? ?? '';
          snippet = ((k['s'] as num?)?.toInt() ?? 0).toString();
        }
      }
    } catch (_) {}

    await _db.insertMessage(Message(
      id: messageId,
      senderPubkey: senderPubkey.isEmpty ? groupId : senderPubkey,
      receiverPubkey: groupId,
      content: content,
      type: type,
      timestamp: payload['timestamp'] as int? ??
          DateTime.now().millisecondsSinceEpoch ~/ 1000,
      status: 'delivered',
      senderLabel: senderLabel,
      replySnippet: snippet,
      groupId: groupId,
    ));
    _controller.add(groupId);
    return true;
  }

  Future<void> _sendDm(String recipientPubkey, String content) async {
    final privateKey = _keyManager.privateKey;
    if (privateKey == null) return;
    Future<String> seal(String id) => _messageCipher.seal(
        privateKey: privateKey,
        recipient: recipientPubkey,
        messageId: id,
        type: 'dm',
        content: content);
    final messageId = _keyManager.generateMessageId();
    final ts = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    _signaling?.send({
      'type': 'dm',
      'recipientPubkey': recipientPubkey,
      'messageId': messageId,
      'encryptedContent': await seal(messageId),
      'timestamp': ts,
      'senderName': _keyManager.username ?? '',
    });
    // Invites carry the group key — too important to ride only a possibly
    // dead WebSocket. Also store-and-forward via REST (idempotent server
    // side; the receiver's handleInvite ignores duplicates).
    final myPub = _keyManager.publicKey;
    if (myPub != null) {
      final copyId = '$messageId:r';
      ServerService().relayMeshMessage(
        messageId: copyId,
        senderPubkey: myPub,
        receiverPubkey: recipientPubkey,
        encryptedContent: await seal(copyId),
        timestamp: ts,
        senderName: _keyManager.username ?? '',
      );
    }
  }

  void dispose() => _controller.close();
}
