import 'dart:async';

import 'package:flutter/material.dart';

import 'package:bitchat_messenger/core/database_service.dart';
import 'package:bitchat_messenger/core/device_permissions.dart';
import 'package:bitchat_messenger/core/peer_settings_service.dart';
import 'package:bitchat_messenger/core/visibility_service.dart';
import 'package:bitchat_messenger/features/chat/models/message.dart';
import 'package:bitchat_messenger/features/chat/services/message_service.dart';
import 'package:bitchat_messenger/features/contacts/models/contact.dart';
import 'package:bitchat_messenger/features/groups/services/group_service.dart';

// A pretend phone for the screen tests: fill in the fields, show the screen.

const me = '00ff00ff00ff00ff00ff00ff00ff00ff00ff00ff00ff00ff00ff00ff00ff00ff';

/// A public key that belongs to [name], and only to them.
String keyOf(String name) => name.codeUnits
    .map((u) => u.toRadixString(16).padLeft(2, '0'))
    .join()
    .padRight(64, '7')
    .substring(0, 64);

class FakePhone extends DevicePermissions {
  @override
  Stream<void> get radioChanges => const Stream.empty();
  @override
  Future<NearbyProblem?> nearbyProblem() async => null;
  @override
  Future<bool> notificationsBlocked() async => false;
  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

class FakeDb implements DatabaseService {
  List<Contact> contacts = [];
  List<Map<String, dynamic>> groups = [];
  Map<String, Message> groupLast = {};
  Map<String, int> groupUnread = {};
  List<Message> groupMessages = [];
  List<Map<String, dynamic>> bleHistory = [];

  @override
  Future<List<Contact>> getContacts() async => contacts;
  @override
  Future<List<Contact>> getAllContacts() async => contacts;
  @override
  Future<List<Map<String, dynamic>>> getGroups() async => groups;
  @override
  Future<Map<String, dynamic>?> getGroup(String id) async =>
      groups.where((g) => g['groupId'] == id).firstOrNull;
  @override
  Future<List<Message>> getGroupMessages(String id,
          {int limit = 50, int offset = 0}) async =>
      groupMessages;
  @override
  Future<Map<String, Message>> getGroupLastMessages() async => groupLast;
  @override
  Future<List<Map<String, dynamic>>> getBleHistory() async => bleHistory;
  @override
  Future<Map<String, int>> getGroupUnreadCounts(String me) async => groupUnread;
  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

class FakePeers extends ChangeNotifier implements PeerSettingsService {
  final blockedKeys = <String>{};
  final mutedKeys = <String>{};

  @override
  bool isBlocked(String pubkey) => blockedKeys.contains(pubkey);
  @override
  bool isMuted(String pubkey) => mutedKeys.contains(pubkey);
  @override
  List<String> get blocked => blockedKeys.toList();
  @override
  List<String> get muted => mutedKeys.toList();
  @override
  int muteEnd(String pubkey) =>
      isMuted(pubkey) ? PeerSettingsService.mutedForever : 0;
  @override
  Future<void> setBlocked(String pubkey, bool blocked) async {
    blocked ? blockedKeys.add(pubkey) : blockedKeys.remove(pubkey);
    notifyListeners();
  }

  @override
  Future<void> setMutedUntil(String pubkey, int until) async {
    until > 0 ? mutedKeys.add(pubkey) : mutedKeys.remove(pubkey);
    notifyListeners();
  }

  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

class FakeMessages implements MessageService {
  final db = FakeDb();
  final peers = FakePeers();
  Map<String, Message> last = {};
  Map<String, int> unread = {};
  List<Message> chat = [];

  @override
  Set<String> nearbyUsers = {};
  @override
  Map<String, String> nearbyDeviceNames = {};
  @override
  bool hasInternet = true;
  @override
  void Function(Message)? onClinkSignal;

  @override
  DatabaseService get dbService => db;
  @override
  PeerSettingsService get peerSettings => peers;
  @override
  final VisibilityService visibility = VisibilityService();
  @override
  String? get publicKey => me;
  @override
  String? get privateKey => null;
  @override
  String? get username => 'Aarav';
  @override
  String? get profilePictureUrl => null;
  @override
  Stream<Message> get messageStream => const Stream.empty();
  @override
  Stream<Set<String>> get nearbyChangedStream => const Stream.empty();
  @override
  Stream<String> get contactResolvedStream => const Stream.empty();
  @override
  Stream<bool> get internetStream => const Stream.empty();
  @override
  Stream<Map<String, dynamic>> get typingStream => const Stream.empty();
  @override
  Future<Map<String, int>> getUnreadCounts() async => unread;
  @override
  Future<Map<String, Message>> getLastMessages() async => last;
  @override
  Future<List<Message>> getChatMessages(String contactPubkey,
          {int limit = 50, int offset = 0}) async =>
      offset == 0 ? chat : [];
  @override
  Future<void> markAsRead(String contactPubkey) async {}
  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

class FakeGroups implements GroupService {
  final updates = StreamController<String>.broadcast();
  @override
  Stream<String> get groupUpdates => updates.stream;
  @override
  bool isConnected = true;
  @override
  Future<void> markRead(String groupId) async {}
  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

int _nextId = 0;

/// A message between me and [who] (or [group]), [ago] before now.
Message say(String text, String who,
    {bool mine = false,
    String status = 'read',
    String type = 'text',
    String transport = 'server',
    Duration ago = Duration.zero,
    String? group,
    String? secs,
    String? replyTo}) {
  final key = keyOf(who);
  return Message(
    id: 'm${_nextId++}',
    senderPubkey: mine ? me : key,
    receiverPubkey: group ?? (mine ? key : me),
    content: text,
    type: type,
    status: status,
    transport: transport,
    timestamp:
        DateTime.now().subtract(ago).millisecondsSinceEpoch ~/ 1000,
    senderName: mine ? null : who,
    senderLabel: group == null || mine ? null : who,
    groupId: group,
    replyToId: replyTo == null ? null : 'x',
    replySnippet: secs ?? replyTo,
  );
}
