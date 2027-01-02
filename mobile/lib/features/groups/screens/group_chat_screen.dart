import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:bitchat_messenger/core/message_notifier.dart';
import 'package:bitchat_messenger/core/peer_settings_service.dart';
import 'package:bitchat_messenger/core/server_service.dart';
import 'package:bitchat_messenger/core/theme.dart';
import 'package:bitchat_messenger/core/widgets/permission_ui.dart';
import 'package:bitchat_messenger/core/database_service.dart';
import 'package:bitchat_messenger/core/widgets/chat_look.dart';
import 'package:bitchat_messenger/core/widgets/chat_photo.dart';
import 'package:bitchat_messenger/core/widgets/look.dart';
import 'package:bitchat_messenger/core/widgets/peer_avatar.dart';
import 'package:bitchat_messenger/core/widgets/voice_player.dart';
import 'package:bitchat_messenger/features/chat/models/message.dart';
import 'package:bitchat_messenger/features/contacts/models/contact.dart';
import 'package:bitchat_messenger/features/groups/services/group_service.dart';
import 'package:bitchat_messenger/features/safety/safety_ui.dart';

/// Group conversation. In blind groups, incoming messages carry a
/// 'Member N' senderLabel from the server, so members never see each
/// other's identities — only the admin does.
class GroupChatScreen extends StatefulWidget {
  final String groupId;
  final DatabaseService dbService;
  final GroupService groupService;
  final String myPubkey;
  final PeerSettingsService peerSettings; // groups are muted like people

  const GroupChatScreen({
    super.key,
    required this.groupId,
    required this.dbService,
    required this.groupService,
    required this.myPubkey,
    required this.peerSettings,
  });

  static final _open = <_GroupChatScreenState>[];

  /// Whether the most recently opened group is this one.
  static bool isOpen(String groupId) =>
      _open.isNotEmpty && _open.last.widget.groupId == groupId;

  @override
  State<GroupChatScreen> createState() => _GroupChatScreenState();
}

class _GroupChatScreenState extends State<GroupChatScreen> {
  final _textController = TextEditingController();
  final _scrollController = ScrollController();
  Map<String, dynamic>? _group;
  List<Message> _messages = [];
  static const _pageSize = 50;
  int _limit = _pageSize; // grows as older messages are opened
  StreamSubscription? _sub;
  late final AppLifecycleListener _lifecycle;
  List<Map<String, dynamic>>? _serverMembers;

  @override
  void initState() {
    super.initState();
    GroupChatScreen._open.add(this);
    _lifecycle = AppLifecycleListener(onResume: _markRead);
    _load();
    _syncFromServer();
    _scrollController.addListener(() {
      // Reversed list: the end is the oldest message.
      if (_scrollController.position.extentAfter <= 80 &&
          _messages.length >= _limit) {
        _limit += _pageSize;
        _load();
      }
    });
    _sub = widget.groupService.groupUpdates.listen((gid) {
      if (gid == widget.groupId) _load();
    });
  }

  /// Pull fresh group metadata (member count, name, toggles) — joiners
  /// otherwise only know what the invite carried (memberCount 0).
  Future<void> _syncFromServer() async {
    final info = await ServerService().getGroupInfo(widget.groupId);
    if (info == null) return;
    await widget.dbService.updateGroupInfo(
      widget.groupId,
      name: info['name'] as String?,
      memberCount: (info['member_count'] as num?)?.toInt(),
      membersVisible: info['members_visible'] as bool?,
      membersCanMessage: info['members_can_message'] as bool?,
    );
    _serverMembers = (info['members'] as List?)
        ?.map((m) => Map<String, dynamic>.from(m as Map))
        .toList();
    if (mounted) _load();
  }

  @override
  void dispose() {
    GroupChatScreen._open.remove(this);
    _lifecycle.dispose();
    _sub?.cancel();
    _textController.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  Future<void> _pickAndSendImage() async {
    final picked = await pickImage(
      context,
      source: ImageSource.gallery,
      quality: 70,
      maxSize: 1280,
    );
    debugPrint('[group-media] picker returned: ${picked?.path}');
    if (picked == null || !mounted) return;
    _scrollToNewest();
    await widget.groupService
        .sendGroupImage(widget.groupId, File(picked.path));
  }

  Future<void> _sendVoice(File recording, int seconds) async {
    _scrollToNewest();
    await widget.groupService.sendGroupVoice(widget.groupId, recording, seconds);
  }

  /// Being in the room means you've seen it: clears the unread badge and the
  /// notification. Not while another app is open; that waits for the return.
  Future<void> _markRead() async {
    if (!appIsInBackground) await widget.groupService.markRead(widget.groupId);
  }

  Future<void> _load() async {
    final group = await widget.dbService.getGroup(widget.groupId);
    final msgs = await widget.dbService.getGroupMessages(
        widget.groupId,
        limit: _limit);
    await _markRead();
    if (!mounted) return;
    setState(() {
      _group = group;
      _messages = msgs;
    });
  }

  /// After sending; otherwise nobody is pulled away from older messages.
  void _scrollToNewest() {
    if (_scrollController.hasClients) _scrollController.jumpTo(0);
  }

  void _send() {
    final text = _textController.text.trim();
    if (text.isEmpty) return;
    _textController.clear();
    _scrollToNewest();
    widget.groupService.sendGroupMessage(widget.groupId, text);
  }

  Future<void> _showGroupInfo() async {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final g = _group;
    if (g == null) return;
    final blind = (g['membersVisible'] as int? ?? 1) == 0;
    final announcement = (g['membersCanMessage'] as int? ?? 1) == 0;
    final isAdmin = (g['isAdmin'] as int? ?? 0) == 1;
    final count = g['memberCount'] as int? ?? 0;
    final members = _serverMembers;
    final contacts = await widget.dbService.getAllContacts();
    final nameFor = {for (final c in contacts) c.pubkey: c.name};
    if (!mounted) return;

    showModalBottomSheet(
      context: context,
      backgroundColor: isDark ? AppColors.darkCard : Colors.white,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) => Padding(
        padding: EdgeInsets.fromLTRB(
            24, 22, 24, 22 + MediaQuery.of(ctx).viewPadding.bottom),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(children: [
              PeerAvatar(
                  name: g['name'] as String? ?? 'Group',
                  size: 44,
                  bgColor: personColor(widget.groupId)),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(g['name'] as String? ?? 'Group',
                          style: const TextStyle(
                              fontSize: 18, fontWeight: FontWeight.w800)),
                      Text('$count ${count == 1 ? 'member' : 'members'}',
                          style: TextStyle(
                              fontSize: 12,
                              color: isDark
                                  ? AppColors.darkTextMuted
                                  : AppColors.textMuted)),
                    ]),
              ),
            ]),
            const SizedBox(height: 14),
            if (blind)
              _infoTag(
                  Icons.visibility_off_outlined,
                  isAdmin
                      ? 'Blind group — only you see the members'
                      : 'Blind group — members appear as “Member N”'),
            if (announcement)
              _infoTag(Icons.campaign_outlined,
                  isAdmin
                      ? 'Announcement group — only you can send'
                      : 'Announcement group — only the admin can send'),
            if (blind || announcement) const SizedBox(height: 8),
            if (members != null && members.isNotEmpty) ...[
              Text('MEMBERS',
                  style: TextStyle(
                      fontSize: 10.5,
                      letterSpacing: 1.5,
                      fontWeight: FontWeight.w800,
                      color: isDark
                          ? AppColors.darkTextMuted
                          : AppColors.textMuted)),
              const SizedBox(height: 8),
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 260),
                child: ListView(
                  shrinkWrap: true,
                  children: [
                    for (final m in members)
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 6),
                        child: Row(children: [
                          CircleAvatar(
                            radius: 15,
                            backgroundColor: personColor(
                                m['pubkey'] as String? ?? ''),
                            child: Text(
                              ((m['alias_n'] as num?)?.toInt() ?? 0) == 0
                                  ? '👑'
                                  : '${m['alias_n']}',
                              style: const TextStyle(
                                  fontSize: 12, color: Colors.white),
                            ),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Text(
                              (m['pubkey'] as String?) == widget.myPubkey
                                  ? 'You'
                                  : (nameFor[m['pubkey']] ??
                                      '#${Contact.shortIdFor(m['pubkey'] as String? ?? '')}'),
                              style: const TextStyle(
                                  fontSize: 14.5, fontWeight: FontWeight.w600),
                            ),
                          ),
                          if (((m['alias_n'] as num?)?.toInt() ?? -1) == 0)
                            Text('admin',
                                style: TextStyle(
                                    fontSize: 11,
                                    color: isDark
                                        ? AppColors.darkTextMuted
                                        : AppColors.textMuted)),
                        ]),
                      ),
                  ],
                ),
              ),
            ] else if (blind && !isAdmin)
              _infoTag(Icons.lock_outline, 'The member list is hidden in blind groups'),
          ],
        ),
      ),
    );
  }

  Widget _infoTag(IconData icon, String text) => NoticeBanner(
      icon: icon, text: text, margin: const EdgeInsets.only(bottom: 6));

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final name = _group?['name'] as String? ?? 'Group';
    final count = _group?['memberCount'] as int? ?? 0;
    final blind = (_group?['membersVisible'] as int? ?? 1) == 0;
    final isAdmin = (_group?['isAdmin'] as int? ?? 0) == 1;
    final announcementOnly =
        (_group?['membersCanMessage'] as int? ?? 1) == 0 && !isAdmin;

    return Scaffold(
      appBar: AppBar(
        titleSpacing: 0,
        title: InkWell(
          onTap: _showGroupInfo,
          child: Row(
            children: [
              PeerAvatar(
                  name: name, size: 36, bgColor: personColor(widget.groupId)),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(name,
                        style: const TextStyle(
                            fontSize: 16, fontWeight: FontWeight.w700)),
                    Row(
                      children: [
                        if (blind)
                          const Padding(
                            padding: EdgeInsets.only(right: 5),
                            child: Icon(Icons.visibility_off,
                                size: 12, color: Colors.white),
                          ),
                        Text(
                          count > 0
                              ? '$count ${count == 1 ? 'member' : 'members'} · tap for info'
                              : (blind ? 'Blind group' : 'Group'),
                          style: TextStyle(
                              fontSize: 12,
                              color: Colors.white.withAlpha(220)),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
        actions: [
          ListenableBuilder(
            listenable: widget.peerSettings,
            builder: (context, _) {
              final muted = widget.peerSettings.isMuted(widget.groupId);
              return IconButton(
                tooltip: muted ? 'Unmute' : 'Mute',
                icon: Icon(muted
                    ? Icons.notifications_off_outlined
                    : Icons.notifications_outlined),
                onPressed: () => muted
                    ? widget.peerSettings.setMutedUntil(widget.groupId, 0)
                    : showMuteSheet(
                        context, widget.peerSettings, widget.groupId),
              );
            },
          ),
        ],
      ),
      body: ChatGround(
        child: Column(
        children: [
          if (blind)
            NoticeBanner(
              icon: Icons.visibility_off_outlined,
              text: isAdmin
                  ? 'Blind group — members can\'t see each other, only you can'
                  : 'Blind group — members appear as “Member N”',
            ),
          Expanded(
            child: _messages.isEmpty
                ? Center(
                    child: Text('No messages yet',
                        style: TextStyle(color: AppColors.textMuted)))
                : ListView.builder(
                    controller: _scrollController,
                    reverse: true, // newest stays above the keyboard
                    padding: const EdgeInsets.fromLTRB(12, 12, 12, 8),
                    itemCount: _messages.length,
                    itemBuilder: (_, i) {
                      final at = _messages.length - 1 - i;
                      return Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          if (DayPill.between(
                              at == 0 ? null : _messages[at - 1],
                              _messages[at]))
                            DayPill(_messages[at].timestamp),
                          _bubble(_messages[at], isDark),
                        ],
                      );
                    },
                  ),
          ),
          if (announcementOnly)
            // Announcement group: members read but can't reply.
            const SafeArea(
              top: false,
              child: Padding(
                padding: EdgeInsets.fromLTRB(16, 6, 16, 12),
                child: ChatRemark('Only the admin can send messages here',
                    icon: Icons.campaign_outlined),
              ),
            )
          else
            MessageComposer(
              controller: _textController,
              onSend: _send,
              onPhoto: _pickAndSendImage,
              onVoice: _sendVoice,
            ),
        ],
        ),
      ),
    );
  }

  Widget _bubble(Message m, bool isDark) {
    final isMe = m.senderPubkey == widget.myPubkey;
    final label = m.senderLabel ?? 'Member';
    final waiting =
        isMe && m.status == 'pending' && !widget.groupService.isConnected;
    final isPhoto = m.type == 'image';

    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Column(
        crossAxisAlignment:
            isMe ? CrossAxisAlignment.end : CrossAxisAlignment.start,
        children: [
          ChatBubble(
            isMe: isMe,
            isPhoto: isPhoto,
            waiting: waiting,
            footer: BubbleFooter(
              timestamp: m.timestamp,
              // "Sent" is all the server tells us about a group.
              status: isMe ? m.status : null,
              waitingFor: waiting ? 'Waiting to send' : null,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                if (!isMe)
                  Padding(
                    padding: EdgeInsets.fromLTRB(
                        isPhoto ? 6 : 0, 0, 0, isPhoto ? 5 : 2),
                    child: Text(label,
                        style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w800,
                            color: personTextColor(
                                // In a blind group the label is all we know.
                                _group?['membersVisible'] == 0
                                    ? label
                                    : m.senderPubkey,
                                isDark: isDark))),
                  ),
                switch (m.type) {
                  'image' => ClipRRect(
                      borderRadius: BorderRadius.circular(12),
                      child: ChatPhoto(source: m.content, width: 240),
                    ),
                  'voice_note' => VoicePlayer(
                      source: m.content, secsLabel: m.replySnippet ?? '0'),
                  _ => Text(m.content,
                      style: TextStyle(
                          fontSize: 15,
                          height: 1.38,
                          color: isDark
                              ? AppColors.darkTextPrimary
                              : AppColors.textPrimary)),
                },
              ],
            ),
          ),
          if (isMe && m.status == 'failed')
            GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () => widget.groupService.retryMessage(m.id),
              child: const Padding(
                padding: EdgeInsets.fromLTRB(16, 6, 0, 10),
                child: Text('Not sent · Tap to retry',
                    style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: AppColors.error)),
              ),
            ),
        ],
      ),
    );
  }
}
