import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_animate/flutter_animate.dart';
import 'package:bitchat_messenger/core/labels.dart';
import 'package:bitchat_messenger/core/theme.dart';
import 'package:bitchat_messenger/core/widgets/permission_ui.dart';
import 'package:bitchat_messenger/features/contacts/models/contact.dart';
import 'package:bitchat_messenger/features/chat/models/message.dart';
import 'package:bitchat_messenger/features/calls/services/call_service.dart';
import 'package:bitchat_messenger/core/database_service.dart';
import 'package:bitchat_messenger/core/server_service.dart';
import 'package:bitchat_messenger/features/chat/services/message_service.dart';
import 'package:bitchat_messenger/features/profile/services/profile_sync_service.dart';
import 'package:bitchat_messenger/features/chat/screens/chat_screen.dart';
import 'package:bitchat_messenger/features/contacts/screens/contacts_screen.dart';
import 'package:bitchat_messenger/features/contacts/screens/people_search_sheet.dart';
import 'package:bitchat_messenger/features/profile/screens/backup_form.dart';
import 'package:bitchat_messenger/features/groups/services/group_service.dart';
import 'package:bitchat_messenger/features/groups/screens/create_group_screen.dart';
import 'package:bitchat_messenger/features/groups/screens/group_chat_screen.dart';
import 'package:bitchat_messenger/features/profile/services/profile_picture_cache_service.dart';
import 'package:bitchat_messenger/core/widgets/look.dart';
import 'package:bitchat_messenger/core/widgets/peer_avatar.dart';

/// One line in the list: a person or a group.
class _ChatItem {
  final Contact? contact; // null for a group
  final Map<String, dynamic>? group;
  final String name;
  final Message? last; // null: no conversation yet
  final int timestamp;
  final int unread;
  final bool isNearby;
  _ChatItem({
    this.contact,
    this.group,
    required this.name,
    required this.last,
    required this.timestamp,
    required this.unread,
    this.isNearby = false,
  });

  String get id => contact?.pubkey ?? group!['groupId'] as String;

  bool matches(String query) {
    final shortId = contact?.shortId ?? '';
    final digits = query.startsWith('#') ? query.substring(1) : query;
    return name.toLowerCase().contains(query) ||
        (digits.isNotEmpty && shortId.startsWith(digits));
  }
}

class ChatsScreen extends StatefulWidget {
  final DatabaseService dbService;
  final MessageService messageService;
  final CallService? callService;
  final GroupService? groupService;

  const ChatsScreen({
    super.key,
    required this.dbService,
    required this.messageService,
    this.callService,
    this.groupService,
  });

  @override
  State<ChatsScreen> createState() => _ChatsScreenState();
}

class _ChatsScreenState extends State<ChatsScreen> {
  List<Contact> _contacts = [];
  Map<String, Message> _lastMessages = {};
  Map<String, int> _unreadCounts = {};
  StreamSubscription? _nearbySub;
  StreamSubscription? _messageSub;
  Timer? _reloadDebounce;
  String? _myPicPath;
  List<Map<String, dynamic>> _groups = [];
  StreamSubscription? _groupSub;
  Map<String, Map<String, dynamic>> _statusByPubkey = {};
  Map<String, Message> _groupLastMsgs = {};
  Map<String, int> _groupUnread = {};
  final _search = TextEditingController();
  final _searchFocus = FocusNode();

  @override
  void initState() {
    super.initState();
    _loadAll();
    _loadMyPicture();
    _loadGroups();
    _groupSub = widget.groupService?.groupUpdates.listen((_) {
      if (mounted) _loadGroups();
    });
    _batchSyncProfiles();
    _nearbySub = widget.messageService.nearbyChangedStream.listen((_) {
      if (mounted) setState(() {});
    });
    _messageSub = widget.messageService.messageStream.listen((_) {
      if (!mounted) return;
      _reloadDebounce?.cancel();
      _reloadDebounce = Timer(const Duration(milliseconds: 300), () {
        if (mounted) _loadAll();
      });
    });
  }

  Future<void> _loadMyPicture() async {
    final pubkey = widget.messageService.publicKey;
    if (pubkey == null) return;
    final path = await ProfilePictureCacheService().localPath(pubkey);
    if (path != null && mounted) setState(() => _myPicPath = path);
  }

  Future<void> _loadGroups() async {
    final groups = await widget.dbService.getGroups();
    final lastMsgs = await widget.dbService.getGroupLastMessages();
    final myPub = widget.messageService.publicKey;
    final unread = myPub == null
        ? <String, int>{}
        : await widget.dbService.getGroupUnreadCounts(myPub);
    if (mounted) {
      setState(() {
        _groups = groups;
        _groupLastMsgs = lastMsgs;
        _groupUnread = unread;
      });
    }
  }

  void _openGroup(String groupId) {
    if (widget.groupService == null) return;
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => GroupChatScreen(
          groupId: groupId,
          dbService: widget.dbService,
          groupService: widget.groupService!,
          myPubkey: widget.messageService.publicKey ?? '',
          peerSettings: widget.messageService.peerSettings,
        ),
      ),
    ).then((_) => _loadGroups());
  }

  void _newGroup() async {
    if (widget.groupService == null) return;
    final gid = await Navigator.push<String>(
      context,
      MaterialPageRoute(
        builder: (_) => CreateGroupScreen(
          dbService: widget.dbService,
          groupService: widget.groupService!,
        ),
      ),
    );
    await _loadGroups();
    if (gid != null) _openGroup(gid);
  }

  void _batchSyncProfiles() {
    () async {
      await Future.delayed(const Duration(seconds: 2));
      final contacts = await widget.dbService.getContacts();
      final pubkeys = contacts.where((c) => !c.isPending).map((c) => c.pubkey).toList();
      if (pubkeys.isEmpty) return;
      await ProfileSyncService().syncAll(pubkeys, widget.dbService, onContactUpdated: (_) {
        if (mounted) _loadAll();
      });
    }();
  }

  @override
  void dispose() {
    _reloadDebounce?.cancel();
    _nearbySub?.cancel();
    _messageSub?.cancel();
    _groupSub?.cancel();
    _search.dispose();
    _searchFocus.dispose();
    super.dispose();
  }

  Future<void> _loadAll() async {
    final contacts = await widget.dbService.getContacts();
    final lastMessages = await widget.messageService.getLastMessages();
    final unreadCounts = await widget.messageService.getUnreadCounts();
    if (!mounted) return;
    setState(() {
      _contacts = contacts;
      _lastMessages = lastMessages;
      _unreadCounts = unreadCounts;
    });
    _loadStatuses(contacts);
  }

  Future<void> _loadStatuses(List<Contact> contacts) async {
    final myPub = widget.messageService.publicKey;
    final pubkeys = [
      if (myPub != null) myPub,
      ...contacts.where((c) => !c.isPending).map((c) => c.pubkey),
    ];
    if (pubkeys.isEmpty) return;
    final rows = await ServerService().fetchStatuses(pubkeys);
    if (!mounted) return;
    setState(() {
      _statusByPubkey = {for (final r in rows) r['pubkey'] as String: r};
    });
  }

  void _openDm(Contact contact, {String? resolvedName}) {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => ChatScreen(
          contactPubkey: contact.pubkey,
          contactName: resolvedName ?? contact.name,
          contactProfilePictureUrl: contact.profilePictureUrl,
          contactProfilePictureLocalPath: contact.profilePictureLocalPath,
          messageService: widget.messageService,
          callService: widget.callService,
        ),
      ),
    ).then((_) => _loadAll());
  }

  /// People and groups together, the latest on top.
  List<_ChatItem> _buildList() {
    final nearby = widget.messageService.nearbyUsers;
    final items = <_ChatItem>[];
    final saved = {for (final c in _contacts) c.pubkey};
    for (final contact in [
      // Contacts without a conversation are included too — a saved person is
      // just a chat that hasn't started yet (they sort below real chats).
      ..._contacts,
      for (final pubkey in _lastMessages.keys)
        if (!saved.contains(pubkey))
          Contact(pubkey: pubkey, name: _nameHeard(pubkey)),
    ]) {
      final last = _lastMessages[contact.pubkey];
      // Only trust senderName from INCOMING messages — on outgoing ones it's
      // OUR name (bug: chats titled with your own name after you sent last).
      final senderName =
          last?.senderPubkey == contact.pubkey ? last?.senderName : null;
      items.add(_ChatItem(
        contact: contact,
        name: [contact.name, senderName]
                .where((n) => n != null && n.isNotEmpty)
                .firstOrNull ??
            '#${contact.shortId}',
        last: last,
        timestamp: last?.timestamp ?? 0,
        unread: _unreadCounts[contact.pubkey] ?? 0,
        isNearby: nearby.contains(contact.pubkey),
      ));
    }
    for (final group in _groups) {
      final id = group['groupId'] as String;
      final last = _groupLastMsgs[id];
      items.add(_ChatItem(
        group: group,
        name: group['name'] as String? ?? 'Group',
        last: last,
        timestamp: last?.timestamp ?? (group['createdAt'] as int? ?? 0),
        unread: _groupUnread[id] ?? 0,
      ));
    }
    items.sort((a, b) => b.timestamp.compareTo(a.timestamp));
    return items;
  }

  /// The name someone goes by who isn't in my contacts.
  String? _nameHeard(String pubkey) {
    final name = widget.messageService.nearbyDeviceNames[pubkey]
        ?.replaceAll(RegExp(r'\s*#\d+$'), '')
        .trim();
    return name?.isNotEmpty == true ? name : null;
  }

  @override
  Widget build(BuildContext context) {
    final items = _buildList();
    final query = _search.text.trim().toLowerCase();
    final shown =
        query.isEmpty ? items : items.where((i) => i.matches(query)).toList();
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final someStatus = _statusByPubkey.isNotEmpty;

    return Scaffold(
      appBar: AppBar(
        title: const Text('Reach'),
        actions: [
          IconButton(
            icon: const Icon(Icons.search),
            tooltip: 'Search',
            onPressed: _searchFocus.requestFocus,
          ),
          PopupMenuButton<VoidCallback>(
            icon: const Icon(Icons.more_vert),
            onSelected: (open) => open(),
            itemBuilder: (_) => [
              PopupMenuItem(value: _newGroup, child: const Text('New group')),
              PopupMenuItem(value: _openCalls, child: const Text('Calls')),
              PopupMenuItem(
                  value: _showSetStatusSheet, child: const Text('My status')),
            ],
          ),
        ],
      ),
      floatingActionButton: FloatingActionButton(
        tooltip: 'New chat',
        onPressed: () => _openCalls(contacts: true),
        child: const Icon(Icons.add_comment_outlined),
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 12, 14, 4),
            child: TextField(
              controller: _search,
              focusNode: _searchFocus,
              onChanged: (_) => setState(() {}),
              textInputAction: TextInputAction.search,
              decoration: InputDecoration(
                isDense: true,
                hintText: 'Search chats and people',
                prefixIcon: const Icon(Icons.search, size: 20),
                suffixIcon: query.isEmpty
                    ? null
                    : IconButton(
                        icon: const Icon(Icons.close, size: 18),
                        tooltip: 'Clear',
                        onPressed: () {
                          _search.clear();
                          _searchFocus.unfocus();
                          setState(() {});
                        },
                      ),
                contentPadding: const EdgeInsets.symmetric(vertical: 11),
              ),
            ),
          ),
          if (query.isEmpty) ...[
            if (someStatus) _buildTodayStrip(isDark),
            const NotificationsNotice(),
            BackupReminder(account: () {
              final ms = widget.messageService;
              final privateKey = ms.privateKey, publicKey = ms.publicKey;
              if (privateKey == null || publicKey == null) return null;
              return (
                privateKey: privateKey,
                publicKey: publicKey,
                name: ms.username ?? '',
              );
            }),
          ],
          Expanded(
            child: items.isEmpty && query.isEmpty
                ? _buildEmpty()
                : ListView.builder(
                    padding: const EdgeInsets.fromLTRB(14, 0, 14, 90),
                    itemCount: shown.length + (query.isEmpty ? 0 : 1),
                    itemBuilder: (_, i) => i < shown.length
                        ? _buildRow(shown[i], isDark)
                        : _buildFindPeople(),
                  ),
          ),
        ],
      ),
    );
  }

  /// Under the search results: look for someone I don't have yet.
  Widget _buildFindPeople() => ListTile(
        contentPadding: const EdgeInsets.symmetric(horizontal: 2),
        leading: const CircleAvatar(
          radius: 24,
          backgroundColor: AppColors.primary,
          child: Icon(Icons.person_search_outlined, color: Colors.white),
        ),
        title: Text('Find “${_search.text.trim()}” on Reach'),
        subtitle: const Text('By name or 8-digit ID'),
        onTap: () => showModalBottomSheet<void>(
          context: context,
          isScrollControlled: true,
          builder: (ctx) => PeopleSearchSheet(
            query: _search.text.trim(),
            isContact: (pubkey) => _contacts.any((c) => c.pubkey == pubkey),
            onOpen: (pubkey, name) {
              Navigator.pop(ctx);
              _openDm(
                  _contacts.where((c) => c.pubkey == pubkey).firstOrNull ??
                      Contact(pubkey: pubkey, name: name));
            },
            onSave: (pubkey, name) async {
              await widget.dbService.insertContact(Contact(
                  pubkey: pubkey, name: name.startsWith('#') ? null : name));
              widget.messageService.triggerContactsBackup();
              await _loadAll();
            },
          ),
        ),
      );

  void _openCalls({bool contacts = false}) {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => ContactsScreen(
          dbService: widget.dbService,
          messageService: widget.messageService,
          callService: widget.callService,
          showContacts: contacts,
        ),
      ),
    ).then((_) => _loadAll());
  }

  // ── Today strip (status-lite) ─────────────────────────────────────────────

  Widget _buildTodayStrip(bool isDark) {
    final myPub = widget.messageService.publicKey ?? '';
    final myStatus = _statusByPubkey[myPub];
    final withStatus = _contacts
        .where((c) => c.pubkey != myPub && _statusByPubkey.containsKey(c.pubkey))
        .toList();

    return SizedBox(
      height: 88,
      child: ListView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
        children: [
          _statusChip(
            name: 'Your status',
            avatar: PeerAvatar(
              name: widget.messageService.username ?? '•',
              localPath: _myPicPath,
              picUrl: widget.messageService.profilePictureUrl,
              size: 48,
              bgColor: AppColors.primary,
            ),
            emoji: myStatus?['emoji'] as String? ?? '',
            isAdd: myStatus == null,
            onTap: _showSetStatusSheet,
            isDark: isDark,
          ),
          for (final c in withStatus)
            _statusChip(
              name: (c.name ?? '#${c.shortId}').split(' ').first,
              avatar: PeerAvatar(
                name: c.name ?? '#${c.shortId}',
                localPath: c.profilePictureLocalPath,
                picUrl: c.profilePictureUrl,
                size: 52,
                bgColor: personColor(c.pubkey),
              ),
              emoji: _statusByPubkey[c.pubkey]?['emoji'] as String? ?? '',
              isAdd: false,
              onTap: () => _showContactStatusSheet(c),
              isDark: isDark,
            ),
        ],
      ),
    );
  }

  Widget _statusChip({
    required String name,
    required Widget avatar,
    required String emoji,
    required bool isAdd,
    required VoidCallback onTap,
    required bool isDark,
  }) {
    return GestureDetector(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 6),
        child: Column(
          children: [
            SizedBox(
              width: 54,
              height: 54,
              child: Stack(
                children: [
                  Positioned(top: 0, left: 0, child: avatar),
                  Positioned(
                    right: 0,
                    bottom: 0,
                    child: Container(
                      width: 21,
                      height: 21,
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        color: isAdd
                            ? AppColors.primary
                            : (isDark ? AppColors.darkSurface : Colors.white),
                        shape: BoxShape.circle,
                        border: Border.all(
                            color:
                                isDark ? AppColors.darkSurface : Colors.white,
                            width: 1.5),
                      ),
                      child: isAdd
                          ? const Icon(Icons.add, size: 14, color: Colors.white)
                          : Text(emoji.isEmpty ? '💬' : emoji,
                              style: const TextStyle(fontSize: 12)),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 4),
            Text(name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                    fontSize: 11,
                    height: 1.2,
                    color: isDark
                        ? AppColors.darkTextMuted
                        : AppColors.textMuted)),
          ],
        ),
      ),
    );
  }

  void _showSetStatusSheet() {
    final myPub = widget.messageService.publicKey ?? '';
    final existing = _statusByPubkey[myPub];
    final textController =
        TextEditingController(text: existing?['text'] as String? ?? '');
    String selectedEmoji = existing?['emoji'] as String? ?? '';
    const moods = ['😊', '🔥', '😴', '☕', '🎧', '💼', '🎉', '😌'];

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) => Padding(
          padding: EdgeInsets.only(
              left: 20,
              right: 20,
              top: 20,
              // viewPadding keeps Clear/Share above the system nav bar
              bottom: MediaQuery.of(ctx).viewInsets.bottom +
                  MediaQuery.of(ctx).viewPadding.bottom +
                  20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text("Today's status",
                  style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
              const SizedBox(height: 4),
              const Text('Visible to your contacts for 24 hours',
                  style: TextStyle(fontSize: 12, color: AppColors.textMuted)),
              const SizedBox(height: 16),
              Wrap(
                spacing: 8,
                children: [
                  for (final m in moods)
                    GestureDetector(
                      onTap: () => setLocal(
                          () => selectedEmoji = selectedEmoji == m ? '' : m),
                      child: Container(
                        padding: const EdgeInsets.all(8),
                        decoration: BoxDecoration(
                          color: selectedEmoji == m
                              ? AppColors.primary.withAlpha(40)
                              : Colors.transparent,
                          borderRadius: BorderRadius.circular(10),
                          border: selectedEmoji == m
                              ? Border.all(color: AppColors.primary)
                              : Border.all(color: Colors.transparent),
                        ),
                        child: Text(m, style: const TextStyle(fontSize: 22)),
                      ),
                    ),
                ],
              ),
              const SizedBox(height: 12),
              TextField(
                controller: textController,
                maxLength: 140,
                decoration: const InputDecoration(
                  hintText: "What's up today?",
                ),
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  if (existing != null)
                    TextButton(
                      onPressed: () async {
                        Navigator.pop(ctx);
                        if (mounted) {
                          setState(() => _statusByPubkey.remove(myPub));
                        }
                        await ServerService().setStatus(emoji: '', text: '');
                        _loadStatuses(_contacts);
                      },
                      child: const Text('Clear',
                          style: TextStyle(color: AppColors.error)),
                    ),
                  const Spacer(),
                  FilledButton(
                    onPressed: () async {
                      final text = textController.text.trim();
                      if (selectedEmoji.isEmpty && text.isEmpty) return;
                      Navigator.pop(ctx);
                      final ok = await ServerService()
                          .setStatus(emoji: selectedEmoji, text: text);
                      if (!ok && mounted) {
                        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
                            content:
                                Text('Could not share status — try again')));
                      }
                      // Optimistic: show my chip immediately — the server
                      // write can land after the refetch below and leave
                      // the chip stale until the next _loadAll otherwise.
                      if (ok && mounted) {
                        setState(() {
                          _statusByPubkey[myPub] = {
                            'pubkey': myPub,
                            'emoji': selectedEmoji,
                            'text': text,
                            'updated_at':
                                DateTime.now().millisecondsSinceEpoch ~/ 1000,
                          };
                        });
                      }
                      _loadStatuses(_contacts);
                    },
                    child: const Text('Share'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  void _showContactStatusSheet(Contact c) {
    final s = _statusByPubkey[c.pubkey];
    if (s == null) return;
    final updatedAt = s['updated_at'] as int? ?? 0;
    final age = DateTime.now()
        .difference(DateTime.fromMillisecondsSinceEpoch(updatedAt * 1000));
    final ago = age.inHours > 0 ? '${age.inHours}h ago' : '${age.inMinutes}m ago';

    showModalBottomSheet(
      context: context,
      builder: (ctx) => Padding(
        padding: EdgeInsets.fromLTRB(
            24, 24, 24, 24 + MediaQuery.of(ctx).viewPadding.bottom),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            PeerAvatar(
              name: c.name ?? '#${c.shortId}',
              localPath: c.profilePictureLocalPath,
              picUrl: c.profilePictureUrl,
              size: 56,
              bgColor: personColor(c.pubkey),
            ),
            const SizedBox(height: 10),
            Text(c.name ?? '#${c.shortId}',
                style:
                    const TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
            Text(ago,
                style:
                    const TextStyle(fontSize: 12, color: AppColors.textMuted)),
            const SizedBox(height: 16),
            if ((s['emoji'] as String? ?? '').isNotEmpty)
              Text(s['emoji'] as String, style: const TextStyle(fontSize: 40)),
            if ((s['text'] as String? ?? '').isNotEmpty) ...[
              const SizedBox(height: 8),
              Text(s['text'] as String,
                  textAlign: TextAlign.center,
                  style: const TextStyle(fontSize: 16, height: 1.4)),
            ],
            const SizedBox(height: 16),
            OutlinedButton.icon(
              onPressed: () {
                Navigator.pop(ctx);
                _openDm(c);
              },
              icon: const Icon(Icons.chat_bubble_outline, size: 18),
              label: const Text('Reply in chat'),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildRow(_ChatItem item, bool isDark) {
    final last = item.last;
    final group = item.group;
    final me = widget.messageService.publicKey;
    final isMine = last != null && me != null && last.senderPubkey == me;
    final hasUnread = item.unread > 0;
    final muted = isDark ? AppColors.darkTextMuted : AppColors.textMuted;
    final settings = widget.messageService.peerSettings;

    final String preview;
    if (last == null) {
      preview = group != null
          ? 'No messages yet — say hi 👋'
          : item.contact!.isPending
              ? 'Waiting to be found…'
              : 'No messages yet — say hi';
    } else if (isMine && last.status == 'pending') {
      final canSend = item.isNearby || widget.messageService.hasInternet;
      preview = canSend ? last.preview : 'Waiting to send…';
    } else if (isMine && last.status == 'failed') {
      preview = 'Not sent · ${last.preview}';
    } else if (group != null && !isMine) {
      final who = last.senderLabel;
      preview = '${who?.isNotEmpty == true ? who : 'Member'}: ${last.preview}';
    } else {
      preview = last.preview;
    }

    Widget small(IconData icon) => Padding(
        padding: const EdgeInsets.only(left: 6),
        child: Icon(icon, size: 15, color: muted));

    return InkWell(
      onTap: () => group != null
          ? _openGroup(item.id)
          : _openDm(item.contact!, resolvedName: item.name),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 10),
        decoration: BoxDecoration(
          border: Border(
              bottom: BorderSide(
                  color: isDark ? AppColors.darkDivider : AppColors.divider)),
        ),
        child: Row(
          children: [
            PeerAvatar(
              name: item.name,
              localPath: item.contact?.profilePictureLocalPath,
              picUrl: item.contact?.profilePictureUrl,
              size: 48,
              bgColor: personColor(item.id),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Flexible(
                        child: Text(
                          item.name,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                              fontSize: 16, fontWeight: FontWeight.w700),
                        ),
                      ),
                      if (item.isNearby) ...[
                        const SizedBox(width: 6),
                        const Pill('Bluetooth', tone: Tone.blue),
                      ],
                      if (group?['membersVisible'] == 0)
                        small(Icons.visibility_off_outlined),
                      if (group?['membersCanMessage'] == 0)
                        small(Icons.campaign_outlined),
                      if (settings.isBlocked(item.id))
                        small(Icons.block)
                      else if (settings.isMuted(item.id))
                        small(Icons.notifications_off_outlined),
                    ],
                  ),
                  const SizedBox(height: 2),
                  Row(
                    children: [
                      if (isMine && last.content != Message.deletedText) ...[
                        MessageTicks(last.status),
                        const SizedBox(width: 4),
                      ],
                      Expanded(
                        child: Text(
                          preview,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 13.5,
                            color: muted,
                            fontWeight:
                                hasUnread ? FontWeight.w600 : FontWeight.w500,
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            const SizedBox(width: 10),
            Column(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Text(
                  last == null ? '' : _formatTime(last.timestamp),
                  style: TextStyle(
                    fontSize: 11.5,
                    color: hasUnread
                        ? (isDark ? AppColors.online : AppColors.unread)
                        : muted,
                    fontWeight: hasUnread ? FontWeight.w800 : FontWeight.w500,
                  ),
                ),
                const SizedBox(height: 5),
                if (hasUnread)
                  _UnreadBadge(count: item.unread)
                else
                  const SizedBox(height: 20),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildEmpty() {
    final pubkey = widget.messageService.publicKey ?? '';
    final shortId = pubkey.isNotEmpty ? Contact.shortIdFor(pubkey) : '';

    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 40),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Container(
              width: 96,
              height: 96,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                gradient: LinearGradient(
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                  colors: [
                    AppColors.primary.withValues(alpha: 0.16),
                    AppColors.primary.withValues(alpha: 0.06),
                  ],
                ),
              ),
              child: const Icon(Icons.chat_bubble_outline_rounded,
                  size: 40, color: AppColors.primary),
            )
                .animate(onPlay: (c) => c.repeat(reverse: true))
                .scale(
                    duration: 2600.ms,
                    begin: const Offset(1, 1),
                    end: const Offset(1.05, 1.05),
                    curve: Curves.easeInOut),
            const SizedBox(height: 22),
            const Text(
              'No messages yet',
              style: TextStyle(
                  fontSize: 21,
                  fontWeight: FontWeight.w800,
                  letterSpacing: -0.5),
            ),
            const SizedBox(height: 8),
            Text(
              'Open the Radar to see who\'s around you, or share your ID so friends can find you.',
              style: TextStyle(fontSize: 14, color: AppColors.textMuted, height: 1.5),
              textAlign: TextAlign.center,
            ),
            if (shortId.isNotEmpty) ...[
              const SizedBox(height: 24),
              _ShortIdChip(shortId: shortId),
            ],
          ],
        ),
      ),
    );
  }

  String _formatTime(int ts) => listTimeLabel(
      context, DateTime.fromMillisecondsSinceEpoch(ts * 1000));
}

// ── Unread badge ──────────────────────────────────────────────────────────────

class _UnreadBadge extends StatelessWidget {
  final int count;
  const _UnreadBadge({required this.count});

  @override
  Widget build(BuildContext context) {
    final label = count > 99 ? '99+' : '$count';
    return Container(
      constraints: const BoxConstraints(minWidth: 20),
      height: 20,
      alignment: Alignment.center,
      padding: const EdgeInsets.symmetric(horizontal: 6),
      decoration: BoxDecoration(
        color: AppColors.unread,
        borderRadius: BorderRadius.circular(999),
      ),
      child: Text(
        label,
        style: const TextStyle(
            fontSize: 11,
            height: 1.2,
            fontWeight: FontWeight.w800,
            color: Colors.white),
      ),
    );
  }
}

// ── Short ID chip (empty state) ───────────────────────────────────────────────

class _ShortIdChip extends StatefulWidget {
  final String shortId;
  const _ShortIdChip({required this.shortId});

  @override
  State<_ShortIdChip> createState() => _ShortIdChipState();
}

class _ShortIdChipState extends State<_ShortIdChip> {
  bool _copied = false;

  void _copy() async {
    await Clipboard.setData(ClipboardData(text: '#${widget.shortId}'));
    setState(() => _copied = true);
    await Future.delayed(const Duration(seconds: 2));
    if (mounted) setState(() => _copied = false);
  }

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: _copy,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 200),
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
        decoration: BoxDecoration(
          color: _copied ? AppColors.primary.withAlpha(20) : AppColors.primary.withAlpha(8),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: AppColors.primary.withAlpha(_copied ? 80 : 30)),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              '#${widget.shortId}',
              style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700, letterSpacing: 1),
            ),
            const SizedBox(width: 8),
            Icon(_copied ? Icons.check : Icons.copy_outlined, size: 14, color: AppColors.primary),
          ],
        ),
      ),
    );
  }
}
