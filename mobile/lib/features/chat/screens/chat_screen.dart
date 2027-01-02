import 'dart:async';
import 'dart:io';
import 'dart:math' show max;
import 'package:image_picker/image_picker.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:bitchat_messenger/core/labels.dart';
import 'package:bitchat_messenger/core/message_notifier.dart';
import 'package:bitchat_messenger/core/theme.dart';
import 'package:bitchat_messenger/core/widgets/chat_look.dart';
import 'package:bitchat_messenger/core/widgets/chat_photo.dart';
import 'package:bitchat_messenger/core/widgets/look.dart';
import 'package:bitchat_messenger/core/widgets/voice_player.dart';
import 'package:bitchat_messenger/core/widgets/permission_ui.dart';
import 'package:bitchat_messenger/features/chat/models/message.dart';
import 'package:bitchat_messenger/features/calls/services/call_service.dart';
import 'package:bitchat_messenger/features/chat/services/message_service.dart';
import 'package:bitchat_messenger/features/profile/services/profile_sync_service.dart';
import 'package:bitchat_messenger/features/calls/screens/in_call_screen.dart';
import 'package:bitchat_messenger/features/contacts/models/contact.dart';
import 'package:bitchat_messenger/features/safety/safety_ui.dart';

const _kAccent = AppColors.primary;

class ChatScreen extends StatefulWidget {
  final String contactPubkey;
  final String? contactName;
  final String? contactProfilePictureUrl;
  final String? contactProfilePictureLocalPath;
  final MessageService messageService;
  final CallService? callService;

  const ChatScreen({
    super.key,
    required this.contactPubkey,
    this.contactName,
    this.contactProfilePictureUrl,
    this.contactProfilePictureLocalPath,
    required this.messageService,
    this.callService,
  });

  static final _open = <_ChatScreenState>[];

  /// Whether the most recently opened chat is the one with [pubkey].
  static bool isOpen(String pubkey) =>
      _open.isNotEmpty && _open.last._contactPubkey == pubkey;

  @override
  State<ChatScreen> createState() => _ChatScreenState();
}

class _ChatScreenState extends State<ChatScreen> {
  final _textController = TextEditingController();
  final _scrollController = ScrollController();
  List<Message> _messages = [];
  StreamSubscription? _messageSub;
  StreamSubscription? _rangeSub;
  StreamSubscription? _resolvedSub;

  // Starts as a placeholder when the contact isn't resolved yet.
  late String _contactPubkey = widget.contactPubkey;

  // Live range events shown inline in the conversation.
  bool _inRange = false;
  final List<_RangeEvent> _rangeEvents = [];

  static const _pageSize = 50;
  int _offset = 0;
  bool _isLoadingInitial = true;
  bool _isLoadingMore = false;
  bool _isRefreshing = false;
  bool _pendingRefresh = false;
  bool _hasMore = true;

  String? _displayName;
  String? _localPicPath;

  Message? _replyingTo;

  bool _contactIsTyping = false;
  Timer? _typingDismissTimer;
  Timer? _myTypingThrottle;
  DateTime? _lastTypingSent;
  StreamSubscription? _typingSub;

  StreamSubscription? _internetSub;
  late final AppLifecycleListener _lifecycle;
  bool _readOnReturn = false;

  /// Marks the chat read, which also tells the other side. If the phone is
  /// locked or another app is open, that waits until the user is back.
  void _markRead() {
    if (appIsInBackground) {
      _readOnReturn = true;
    } else {
      _readOnReturn = false;
      widget.messageService.markAsRead(_contactPubkey);
    }
  }

  @override
  void initState() {
    super.initState();
    ChatScreen._open.add(this);
    _lifecycle = AppLifecycleListener(onResume: () {
      if (_readOnReturn) _markRead();
    });
    _inRange = widget.messageService.nearbyUsers.contains(_contactPubkey);
    _rangeSub = widget.messageService.nearbyChangedStream.listen((set) {
      final now = set.contains(_contactPubkey);
      if (now != _inRange && mounted) {
        setState(() {
          _inRange = now;
          _rangeEvents.add(_RangeEvent(
            entered: now,
            timestamp: DateTime.now().millisecondsSinceEpoch ~/ 1000,
          ));
        });
      }
    });
    _resolvedSub = widget.messageService.contactResolvedStream.listen((pubkey) {
      if (!mounted ||
          _contactPubkey != 'pending_${Contact.shortIdFor(pubkey)}') {
        return;
      }
      setState(() => _contactPubkey = pubkey);
      _syncContactProfile();
      _loadMessages();
    });
    widget.messageService.peerSettings.addListener(_onPeerSettingsChanged);
    _internetSub = widget.messageService.internetStream.listen((_) {
      if (mounted) setState(() {});
    });
    _displayName = widget.contactName;
    _localPicPath = widget.contactProfilePictureLocalPath;
    _syncContactProfile();
    _loadMessages(initial: true);
    _markRead();

    _scrollController.addListener(() {
      // The list is reversed: 0 is the newest message, the end the oldest.
      if (_scrollController.position.extentAfter <= 80 && !_isLoadingMore && _hasMore) {
        _loadMoreMessages();
      }
    });

    _messageSub = widget.messageService.messageStream.listen((message) {
      if (message.type == 'status_update') {
        // status_update events carry empty pubkeys, so handle them separately
        // by patching the in-memory list directly (no DB roundtrip needed).
        if (!mounted) return;
        bool found = false;
        setState(() {
          _messages = _messages.map((m) {
            if (m.id == message.id) {
              found = true;
              return m.copyWith(
                  status: message.status,
                  transport:
                      message.transport == 'bitchat' ? 'bitchat' : null);
            }
            return m;
          }).toList();
        });
        // Race condition: status_update arrived before the message was added to
        // _messages (still loading from DB). Fall back to a DB reload — DB is
        // already updated by the time the event fires.
        if (!found) _loadMessages();
        return;
      }
      if (message.senderPubkey == _contactPubkey ||
          message.receiverPubkey == _contactPubkey) {
        _loadMessages();
        _markRead();
      }
    });

    _typingSub = widget.messageService.typingStream.listen((event) {
      final sender = event['senderPubkey'] as String?;
      if (sender == _contactPubkey) {
        _typingDismissTimer?.cancel();
        if (mounted) setState(() => _contactIsTyping = true);
        _typingDismissTimer = Timer(const Duration(seconds: 3), () {
          if (mounted) setState(() => _contactIsTyping = false);
        });
      }
    });

    _textController.addListener(_onTextChanged);
  }

  void _onPeerSettingsChanged() {
    if (mounted) setState(() {});
  }

  /// Mute / block / report, from the chat's menu.
  Future<void> _onSafetyAction(String action, String name) async {
    final settings = widget.messageService.peerSettings;
    final peer = _contactPubkey;
    switch (action) {
      case 'mute':
        await showMuteSheet(context, settings, peer);
      case 'unmute':
        await settings.setMutedUntil(peer, 0);
      case 'block':
        await confirmBlock(context, settings, peer, name);
      case 'unblock':
        await settings.setBlocked(peer, false);
        widget.messageService.retryPendingMessages();
      case 'report':
        await showReportDialog(context, settings, peer, name);
    }
    final calls = widget.callService;
    if (settings.isBlocked(peer) && calls?.currentCall?.remotePubkey == peer) {
      await calls!.endCall();
    }
  }

  void _syncContactProfile() {
    () async {
      final updated = await ProfileSyncService().syncContact(
        _contactPubkey,
        widget.messageService.dbService,
      );
      if (updated != null && mounted) {
        setState(() {
          if (updated.name?.isNotEmpty == true) _displayName = updated.name;
          if (updated.localPath != null) _localPicPath = updated.localPath;
        });
      }
    }();
  }

  void _onTextChanged() {
    if (_textController.text.isEmpty) return;
    final now = DateTime.now();
    if (_lastTypingSent == null ||
        now.difference(_lastTypingSent!).inMilliseconds > 2000) {
      _lastTypingSent = now;
      widget.messageService.sendTypingIndicator(_contactPubkey);
    }
  }

  /// Conversation start: an identity card instead of a bare caption —
  /// who this is, their key, and the present connection context.
  Widget _buildConversationStart(String displayName, bool isDark) {
    final shortId = Contact.shortIdFor(_contactPubkey);
    final isNearby =
        widget.messageService.nearbyUsers.contains(_contactPubkey);
    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 12, 24, 24),
      child: Column(
        children: [
          _buildContactAvatar(displayName, 72),
          const SizedBox(height: 10),
          Text(
            displayName,
            style: const TextStyle(fontSize: 19, fontWeight: FontWeight.w800),
          ),
          const SizedBox(height: 2),
          Text(
            '#$shortId',
            style: TextStyle(
                fontSize: 12,
                color: isDark ? AppColors.darkTextMuted : AppColors.textMuted,
                letterSpacing: 2),
          ),
          const SizedBox(height: 10),
          if (isNearby)
            const ChatRemark('You\'re near each other right now',
                tone: Tone.blue, icon: Icons.bluetooth),
          const _EncryptedPill(),
        ],
      ),
    );
  }

  /// Emoji reactions grouped by the message they point at.
  Map<String, List<String>> get _reactionsByTarget {
    final map = <String, List<String>>{};
    for (final m in _messages) {
      if (m.type == 'reaction' && m.replyToId != null) {
        map.putIfAbsent(m.replyToId!, () => []).add(m.content);
      }
    }
    return map;
  }

  /// Messages merged with live range events, chronologically — the
  /// conversation records when you were actually near each other.
  List<Object> get _chatItems {
    if (_rangeEvents.isEmpty) return _messages;
    final items = <Object>[];
    var ei = 0;
    for (final m in _messages) {
      while (ei < _rangeEvents.length &&
          _rangeEvents[ei].timestamp <= m.timestamp) {
        items.add(_rangeEvents[ei++]);
      }
      items.add(m);
    }
    while (ei < _rangeEvents.length) {
      items.add(_rangeEvents[ei++]);
    }
    return items;
  }

  Future<void> _loadMessages({bool initial = false}) async {
    if (initial) {
      _offset = 0;
      _hasMore = true;
      _isRefreshing = false;
      _pendingRefresh = false;
      if (mounted) setState(() => _isLoadingInitial = true);
    } else {
      if (_isLoadingMore) { _pendingRefresh = true; return; }
      if (_isRefreshing) { _pendingRefresh = true; return; }
      _isRefreshing = true;
    }

    // Keep every page that was opened: dropping them would throw someone who
    // is reading old messages out of their place.
    final limit = initial
        ? _pageSize
        : max(_pageSize, _messages.length) + (_hasMore ? 0 : _pageSize);
    final messages = await widget.messageService.getChatMessages(
      _contactPubkey,
      limit: limit,
      offset: 0,
    );
    if (!mounted) return;

    setState(() {
      _messages = messages;
      _offset = messages.length;
      _hasMore = messages.length == limit;
      _isLoadingInitial = false;
      _isRefreshing = false;
    });

    if (_pendingRefresh) {
      _pendingRefresh = false;
      _loadMessages();
    }
  }

  Future<void> _loadMoreMessages() async {
    if (_isLoadingMore || !_hasMore) return;
    setState(() => _isLoadingMore = true);

    final older = await widget.messageService.getChatMessages(
      _contactPubkey,
      limit: _pageSize,
      offset: _offset,
    );
    if (!mounted) return;

    setState(() {
      _messages = [...older, ..._messages];
      _offset += older.length;
      _hasMore = older.length == _pageSize;
      _isLoadingMore = false;
    });

    if (_pendingRefresh) {
      _pendingRefresh = false;
      _loadMessages();
    }
  }

  Future<void> _call({required bool video}) async {
    final calls = widget.callService!;
    if (calls.hasActiveCall) return;
    final problem = await calls.startCall(
      _contactPubkey,
      remoteName: _displayName ?? widget.contactName,
      isVideo: video,
    );
    if (!mounted) return;
    if (problem != null) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(problem)));
      return;
    }
    Navigator.push(
        context,
        MaterialPageRoute(
            builder: (_) => InCallScreen(callService: calls)));
  }

  void _scrollToNewest() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scrollController.hasClients) {
        _scrollController.animateTo(
          0,
          duration: const Duration(milliseconds: 200),
          curve: Curves.easeOut,
        );
      }
    });
  }

  Future<void> _sendImageMessage() async {
    final hasInternet = widget.messageService.hasInternet;
    final picked = await pickImage(
      context,
      source: ImageSource.gallery,
      quality: hasInternet ? 70 : 30,
      maxSize: hasInternet ? 1280 : 640,
    );
    if (picked == null) return;
    _scrollToNewest();
    await widget.messageService.sendImageMessage(File(picked.path), _contactPubkey);
  }

  Future<void> _sendVoice(File recording, int seconds) async {
    _scrollToNewest();
    await widget.messageService
        .sendVoiceMessage(recording, seconds, _contactPubkey);
  }

  void _sendMessage() async {
    final text = _textController.text.trim();
    if (text.isEmpty) return;
    _textController.clear();
    _scrollToNewest();

    final reply = _replyingTo;
    if (reply != null) setState(() => _replyingTo = null);

    try {
      await widget.messageService.sendMessage(
        _contactPubkey,
        text,
        replyToId: reply?.id,
        replySnippet: reply == null ? null : shorten(reply.preview, 80),
      );
    } catch (_) {}
  }

  Widget _buildContactAvatar(String displayName, double size) {
    final initial = nameInitial(displayName);
    Widget fallback = Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
          color: personColor(_contactPubkey), shape: BoxShape.circle),
      child: Center(
        child: Text(
          initial,
          style: TextStyle(
            color: Colors.white,
            fontSize: size * 0.38,
            fontWeight: FontWeight.w700,
          ),
        ),
      ),
    );
    if (_localPicPath != null) {
      return ClipOval(
        child: Image.file(
          File(_localPicPath!),
          width: size,
          height: size,
          fit: BoxFit.cover,
          errorBuilder: (_, __, ___) => fallback,
        ),
      );
    }
    if (widget.contactProfilePictureUrl != null) {
      return ClipOval(
        child: CachedNetworkImage(
          imageUrl: widget.contactProfilePictureUrl!,
          width: size,
          height: size,
          fit: BoxFit.cover,
          errorWidget: (_, __, ___) => fallback,
        ),
      );
    }
    return fallback;
  }

  /// What keeps my message on this phone right now, or null if it can go.
  String? _waitingFor(Message m) {
    if (m.status != 'pending' || widget.messageService.hasInternet) return null;
    if (m.type == 'voice_note') return 'Waiting for internet';
    return widget.messageService.nearbyUsers.contains(_contactPubkey)
        ? null
        : 'Waiting to send';
  }

  String _authorOf(Message m, String contactName) =>
      m.senderPubkey == widget.messageService.publicKey ? 'You' : contactName;

  @override
  void dispose() {
    ChatScreen._open.remove(this);
    _internetSub?.cancel();
    _lifecycle.dispose();
    _messageSub?.cancel();
    _typingSub?.cancel();
    _typingDismissTimer?.cancel();
    _myTypingThrottle?.cancel();
    _textController.removeListener(_onTextChanged);
    _textController.dispose();
    _scrollController.dispose();
    _rangeSub?.cancel();
    _resolvedSub?.cancel();
    widget.messageService.peerSettings.removeListener(_onPeerSettingsChanged);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final displayName = (_displayName?.isNotEmpty == true)
        ? _displayName!
        : _contactPubkey.length >= 8
            ? '${_contactPubkey.substring(0, 8)}...'
            : _contactPubkey.isNotEmpty
                ? _contactPubkey
                : '?';

    final isNearby = widget.messageService.nearbyUsers.contains(_contactPubkey);
    final isBlocked =
        widget.messageService.peerSettings.isBlocked(_contactPubkey);
    final isMuted = widget.messageService.peerSettings.isMuted(_contactPubkey);
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;

    final hasInternet = widget.messageService.hasInternet;
    final statusLabel = _contactIsTyping
        ? 'typing…'
        : isNearby
            ? (hasInternet
                ? 'Bluetooth nearby'
                : 'Bluetooth nearby · no internet')
            // About this phone. Whether they are online we don't know, so
            // we don't say.
            : hasInternet
                ? null
                : 'Waiting for network…';
    final someoneNearby = widget.messageService.nearbyUsers.isNotEmpty;
    final items = _chatItems;
    final me = widget.messageService.publicKey;
    final queued = _messages
        .any((m) => m.senderPubkey == me && _waitingFor(m) != null);

    return Scaffold(
      appBar: AppBar(
        leadingWidth: 44,
        leading: IconButton(
          icon: const Icon(Icons.arrow_back_ios_new, size: 18),
          onPressed: () => Navigator.pop(context),
          padding: const EdgeInsets.only(left: 12),
        ),
        titleSpacing: 0,
        title: Row(
          children: [
            _buildContactAvatar(displayName, 36),
            const SizedBox(width: 10),
            Flexible(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    displayName,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w700,
                      color: Colors.white,
                      letterSpacing: -0.3,
                    ),
                  ),
                  if (statusLabel != null) Text(
                    statusLabel,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12,
                      color: Colors.white.withAlpha(225),
                      fontWeight: FontWeight.w500,
                      letterSpacing: 0,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
        actions: [
          if (widget.callService != null && hasInternet && !isBlocked) ...[
            IconButton(
              icon: const Icon(Icons.videocam_outlined, size: 24),
              onPressed: () => _call(video: true),
              tooltip: 'Video call',
            ),
            IconButton(
              icon: const Icon(Icons.call_outlined, size: 22),
              onPressed: () => _call(video: false),
              tooltip: 'Voice call',
            ),
          ],
          PopupMenuButton<String>(
            icon: const Icon(Icons.more_vert, size: 22),
            onSelected: (value) async {
              if (value == 'delete') {
                final confirm = await showDialog<bool>(
                  context: context,
                  builder: (ctx) => AlertDialog(
                    title: const Text('Delete conversation'),
                    content: const Text(
                        'All messages with this contact will be deleted. This cannot be undone.'),
                    actions: [
                      TextButton(
                        onPressed: () => Navigator.pop(ctx, false),
                        child: const Text('Cancel'),
                      ),
                      TextButton(
                        onPressed: () => Navigator.pop(ctx, true),
                        child: const Text('Delete', style: TextStyle(color: AppColors.error)),
                      ),
                    ],
                  ),
                );
                if (confirm == true && mounted) {
                  await widget.messageService.deleteConversation(_contactPubkey);
                  if (mounted) Navigator.pop(context);
                }
              } else {
                await _onSafetyAction(value, displayName);
              }
            },
            itemBuilder: (_) => [
              // Nobody to mute or block until the contact has been found.
              if (!Contact.isPlaceholder(_contactPubkey))
                for (final (value, icon, label) in [
                  isMuted
                      ? ('unmute', Icons.notifications_outlined, 'Unmute')
                      : ('mute', Icons.notifications_off_outlined, 'Mute'),
                  isBlocked
                      ? ('unblock', Icons.lock_open_outlined, 'Unblock')
                      : ('block', Icons.block, 'Block'),
                  ('report', Icons.flag_outlined, 'Report'),
                ])
                  PopupMenuItem(
                    value: value,
                    child: Row(
                      children: [
                        Icon(icon, size: 18),
                        const SizedBox(width: 10),
                        Flexible(child: Text(label)),
                      ],
                    ),
                  ),
              const PopupMenuItem(
                value: 'delete',
                child: Row(
                  children: [
                    Icon(Icons.delete_outline, size: 18, color: AppColors.error),
                    SizedBox(width: 10),
                    Flexible(
                      child: Text('Delete conversation',
                          style: TextStyle(color: AppColors.error)),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ],
      ),
      body: ChatGround(
        child: Column(
        children: [
          if (!hasInternet)
            NoticeBanner(
              tone: Tone.amber,
              icon: someoneNearby ? Icons.bluetooth : Icons.wifi_off,
              title: someoneNearby
                  ? 'You\'re offline — sending by Bluetooth'
                  : 'You\'re offline — messages wait here',
              text: someoneNearby
                  ? 'Messages hop phone-to-phone nearby. Keep Reach open.'
                  : 'They go out by themselves once you\'re online or someone '
                      'with Reach is nearby. Keep Reach open.',
            ),
          Expanded(
            child:
                _isLoadingInitial
                    ? const Center(
                        child: CircularProgressIndicator(
                            strokeWidth: 2, color: _kAccent),
                      )
                : _messages.isEmpty
                    ? Center(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            _buildConversationStart(displayName, isDark),
                            // One-tap opener — an empty screen telling you to
                            // type is homework; a wave is an invitation.
                            GestureDetector(
                              onTap: () {
                                widget.messageService.sendMessage(
                                    _contactPubkey, '👋');
                              },
                              child: Container(
                                padding: const EdgeInsets.symmetric(
                                    horizontal: 22, vertical: 12),
                                decoration: BoxDecoration(
                                  color: _kAccent,
                                  borderRadius: BorderRadius.circular(999),
                                ),
                                child: const Text(
                                  '👋  Say hi',
                                  style: TextStyle(
                                    color: Colors.white,
                                    fontWeight: FontWeight.w700,
                                    fontSize: 15,
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ),
                      )
                    : ListView.builder(
                        controller: _scrollController,
                        // Newest at the bottom, and it stays there when the
                        // keyboard opens.
                        reverse: true,
                        padding: const EdgeInsets.fromLTRB(12, 12, 12, 8),
                        // Below the newest: typing and waiting. Above the
                        // oldest: what came before.
                        itemCount: items.length + 2,
                        itemBuilder: (context, index) {
                          if (index == 0) {
                            return Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                if (queued)
                                  const ChatRemark(
                                      'Queued messages send automatically'),
                                if (_contactIsTyping)
                                  Align(
                                    alignment: Alignment.centerLeft,
                                    child: ChatBubble(
                                      isMe: false,
                                      child: Padding(
                                        padding:
                                            const EdgeInsets.only(bottom: 3),
                                        child: Text('$displayName is typing…',
                                            style: TextStyle(
                                                fontSize: 14,
                                                color: isDark
                                                    ? AppColors.darkTextMuted
                                                    : AppColors.textMuted)),
                                      ),
                                    ),
                                  ),
                              ],
                            );
                          }
                          if (index == items.length + 1) {
                            return _isLoadingMore
                                ? const Padding(
                                    padding: EdgeInsets.symmetric(vertical: 12),
                                    child: Center(
                                      child: SizedBox(
                                        width: 20,
                                        height: 20,
                                        child: CircularProgressIndicator(
                                            strokeWidth: 2, color: _kAccent),
                                      ),
                                    ),
                                  )
                                : _hasMore
                                    ? const SizedBox(height: 4)
                                    : const _EncryptedPill();
                          }

                          final at = items.length - index;
                          final item = items[at];
                          if (item is _RangeEvent) {
                            final time = clockLabel(
                                context,
                                DateTime.fromMillisecondsSinceEpoch(
                                    item.timestamp * 1000));
                            return ChatRemark(item.entered
                                ? '$displayName is nearby · $time'
                                : '$displayName is out of range · $time');
                          }
                          final msg = item as Message;
                          if (msg.type == 'delivery_receipt' ||
                              msg.type == 'read_receipt' ||
                              msg.type == 'reaction' ||
                              msg.type == 'status_update') {
                            return const SizedBox.shrink();
                          }

                          final isMe = msg.senderPubkey == me;
                          final canRetry = isMe &&
                              msg.status == 'failed' &&
                              msg.content != Message.deletedText;
                          final quoted = msg.replyToId == null
                              ? null
                              : _messages
                                  .where((m) => m.id == msg.replyToId)
                                  .firstOrNull;
                          return Column(
                            mainAxisSize: MainAxisSize.min,
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              if (DayPill.between(
                                  items
                                      .take(at)
                                      .whereType<Message>()
                                      .lastOrNull,
                                  msg))
                                DayPill(msg.timestamp),
                              _Bubble(
                                message: msg,
                                isMe: isMe,
                                onRetry: canRetry
                                    ? () => widget.messageService
                                        .retryMessage(msg.id)
                                    : null,
                                waitingFor: isMe ? _waitingFor(msg) : null,
                                quotedAuthor: quoted == null
                                    ? null
                                    : _authorOf(quoted, displayName),
                                reactions:
                                    _reactionsByTarget[msg.id] ?? const [],
                                onReact: (emoji) => widget.messageService
                                    .sendReaction(
                                        _contactPubkey, msg.id, emoji),
                                onReply: () =>
                                    setState(() => _replyingTo = msg),
                                onDeleteForMe: () async {
                                  await widget.messageService
                                      .deleteMessageForMe(msg.id);
                                  _loadMessages();
                                },
                                onDeleteForEveryone: () async {
                                  await widget.messageService
                                      .deleteMessageForEveryone(
                                          _contactPubkey, msg.id);
                                  _loadMessages();
                                },
                              ),
                            ],
                          );
                        },
                      ),
          ),

          // ── Reply preview ────────────────────────────────────────────────
          if (_replyingTo != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 6, 12, 0),
              child: Row(
                children: [
                  Expanded(
                    child: QuotedMessage(
                      _replyingTo!.preview,
                      author: _authorOf(_replyingTo!, displayName),
                    ),
                  ),
                  IconButton(
                    tooltip: 'Don\'t reply',
                    icon: const Icon(Icons.close, size: 18),
                    onPressed: () => setState(() => _replyingTo = null),
                  ),
                ],
              ),
            ),

          if (isBlocked)
            BlockedBar(
              name: displayName,
              onUnblock: () => _onSafetyAction('unblock', displayName),
            )
          else
            MessageComposer(
              controller: _textController,
              hint: !hasInternet && someoneNearby
                  ? 'Message — works offline'
                  : 'Message',
              onSend: _sendMessage,
              onPhoto: _sendImageMessage,
              onVoice: _sendVoice,
            ),
        ],
        ),
      ),
    );
  }
}

class _EncryptedPill extends StatelessWidget {
  const _EncryptedPill();

  @override
  Widget build(BuildContext context) => const ChatRemark(
      'End-to-end encrypted',
      tone: Tone.amber,
      icon: Icons.lock_outline);
}

// ── Message bubble ───────────────────────────────────────────────────────────

class _Bubble extends StatelessWidget {
  final Message message;
  final bool isMe;
  final VoidCallback? onRetry;
  final String? waitingFor;
  final String? quotedAuthor;
  final List<String> reactions;
  final void Function(String emoji) onReact;
  final VoidCallback onReply;
  final VoidCallback onDeleteForMe;
  final VoidCallback onDeleteForEveryone;

  const _Bubble({
    required this.message,
    required this.isMe,
    required this.onRetry,
    required this.waitingFor,
    required this.quotedAuthor,
    required this.reactions,
    required this.onReact,
    required this.onReply,
    required this.onDeleteForMe,
    required this.onDeleteForEveryone,
  });

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final isPhoto = message.type == 'image';
    final isDeleted = message.content == Message.deletedText;
    final snippet = message.type == 'text' ? message.replySnippet : null;

    return GestureDetector(
      onLongPress: () => _showMessageMenu(context),
      child: Padding(
        padding: const EdgeInsets.only(bottom: 8),
        child: Column(
          crossAxisAlignment:
              isMe ? CrossAxisAlignment.end : CrossAxisAlignment.start,
          children: [
            ChatBubble(
              isMe: isMe,
              isPhoto: isPhoto,
              waiting: waitingFor != null,
              footer: BubbleFooter(
                timestamp: message.timestamp,
                status: isMe && !isDeleted ? message.status : null,
                viaBluetooth: message.transport == 'bitchat',
                waitingFor: waitingFor,
              ),
              child: switch (message.type) {
                'image' => ClipRRect(
                    borderRadius: BorderRadius.circular(12),
                    child: ChatPhoto(
                        source: message.content, width: 250, height: 290),
                  ),
                'voice_note' => VoicePlayer(
                    source: message.content,
                    secsLabel: message.replySnippet ?? '',
                  ),
                _ => Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (message.replyToId != null && snippet != null)
                        QuotedMessage(snippet, author: quotedAuthor),
                      Text(
                        isDeleted ? 'Message deleted' : message.content,
                        style: TextStyle(
                          fontSize: 15,
                          height: 1.38,
                          fontStyle: isDeleted ? FontStyle.italic : null,
                          color: isDeleted
                              ? (isDark
                                  ? AppColors.darkTextMuted
                                  : AppColors.textMuted)
                              : (isDark
                                  ? AppColors.darkTextPrimary
                                  : AppColors.textPrimary),
                        ),
                      ),
                    ],
                  ),
              },
            ),
            if (reactions.isNotEmpty) _reactionChip(isDark),
            if (onRetry != null)
              GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: onRetry,
                child: const Padding(
                  padding: EdgeInsets.fromLTRB(16, 6, 0, 10),
                  child: Text(
                    'Not delivered · Tap to retry',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: AppColors.error,
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _reactionChip(bool isDark) {
    final counts = <String, int>{};
    for (final emoji in reactions) {
      counts[emoji] = (counts[emoji] ?? 0) + 1;
    }
    return Transform.translate(
      offset: const Offset(0, -4),
      child: Container(
        margin: const EdgeInsets.symmetric(horizontal: 6),
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
        decoration: BoxDecoration(
          color: isDark ? AppColors.darkCardHover : Colors.white,
          borderRadius: BorderRadius.circular(999),
          boxShadow: const [
            BoxShadow(
                color: Color(0x26000000), blurRadius: 3, offset: Offset(0, 1)),
          ],
        ),
        child: Text(
          [for (final e in counts.entries) '${e.key} ${e.value}'].join('  '),
          style: const TextStyle(fontSize: 12),
        ),
      ),
    );
  }

  void _showMessageMenu(BuildContext context) {
    // A photo's content is a link and its key: not something to paste.
    final hasText = message.type == 'text' &&
        message.content != Message.deletedText;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: isDark ? AppColors.darkCard : Colors.white,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            // Quick reactions
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 14, 12, 4),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                  children: [
                    for (final e in const ['❤️', '😂', '👍', '✨', '👋'])
                      GestureDetector(
                        onTap: () {
                          Navigator.pop(ctx);
                          onReact(e);
                        },
                        child: Container(
                          width: 48,
                          height: 48,
                          alignment: Alignment.center,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: isDark
                                ? AppColors.darkCardHover
                                : AppColors.inputBg,
                          ),
                          child: Text(e, style: const TextStyle(fontSize: 24)),
                        ),
                      ),
                  ],
                ),
              ),
              ListTile(
                leading: const Icon(Icons.reply_outlined),
                title: const Text('Reply'),
                onTap: () {
                  Navigator.pop(ctx);
                  onReply();
                },
              ),
            if (hasText)
              ListTile(
                leading: const Icon(Icons.copy_outlined),
                title: const Text('Copy'),
                onTap: () {
                  Navigator.pop(ctx);
                  Clipboard.setData(ClipboardData(text: message.content));
                },
              ),
              ListTile(
                leading: const Icon(Icons.delete_outline),
                title: const Text('Delete for me'),
                onTap: () {
                  Navigator.pop(ctx);
                  onDeleteForMe();
                },
              ),
            if (isMe)
              ListTile(
                leading: const Icon(Icons.delete_forever_outlined,
                    color: AppColors.error),
                title: const Text('Delete for everyone',
                    style: TextStyle(color: AppColors.error)),
                onTap: () {
                  Navigator.pop(ctx);
                  onDeleteForEveryone();
                },
              ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
  }

}


/// A live presence change recorded while the chat was open.
class _RangeEvent {
  final bool entered;
  final int timestamp; // epoch seconds
  _RangeEvent({required this.entered, required this.timestamp});
}
