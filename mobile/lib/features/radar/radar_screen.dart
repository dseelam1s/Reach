import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:bitchat_messenger/core/labels.dart';
import 'package:bitchat_messenger/core/theme.dart';
import 'package:bitchat_messenger/core/visibility_service.dart';
import 'package:bitchat_messenger/core/widgets/permission_ui.dart';
import 'package:bitchat_messenger/features/contacts/models/contact.dart';
import 'package:bitchat_messenger/features/chat/services/message_service.dart';
import 'package:bitchat_messenger/features/calls/services/call_service.dart';
import 'package:bitchat_messenger/features/chat/screens/chat_screen.dart';
import 'package:bitchat_messenger/core/widgets/look.dart';
import 'package:bitchat_messenger/core/widgets/peer_avatar.dart';
import 'package:bitchat_messenger/features/campfire/screens/campfire_tab.dart';
import 'package:bitchat_messenger/features/campfire/services/campfire_service.dart';
import 'package:bitchat_messenger/features/contacts/screens/clink_screen.dart';
import 'package:bitchat_messenger/features/contacts/screens/people_search_sheet.dart';
import 'package:share_plus/share_plus.dart';

/// The Radar: who is around, without internet.
///
/// I am in the middle. People in Bluetooth range are on the inner ring, people
/// seen earlier on the outer one. That is all Bluetooth tells us, so there are
/// no metres.
class RadarScreen extends StatefulWidget {
  final MessageService messageService;
  final CallService? callService;
  final CampfireService? campfireService;

  const RadarScreen({
    super.key,
    required this.messageService,
    this.callService,
    this.campfireService,
  });

  @override
  State<RadarScreen> createState() => _RadarScreenState();
}

class _RadarPeer {
  final String pubkey;
  final String name;
  final bool live;
  final int? lastSeenMs; // only for history peers
  _RadarPeer({required this.pubkey, required this.name, required this.live, this.lastSeenMs});
}

class _RadarScreenState extends State<RadarScreen>
    with SingleTickerProviderStateMixin {
  Set<String> _nearby = {};
  List<Map<String, dynamic>> _history = [];
  Map<String, Contact> _contacts = {};
  Set<String> _chats = {}; // people I have written with
  StreamSubscription? _nearbySub;
  StreamSubscription? _fireRadarSub;
  StreamSubscription? _burnSub;
  late final AnimationController _sweep;

  @override
  void initState() {
    super.initState();
    // Slow sweep — an instrument scanning, not a spinner.
    _sweep =
        AnimationController(vsync: this, duration: const Duration(seconds: 6))
          ..repeat();
    _nearby = Set.of(widget.messageService.nearbyUsers);
    _nearbySub = widget.messageService.nearbyChangedStream.listen((set) {
      if (!mounted) return;
      setState(() => _nearby = Set.of(set));
      _loadHistory();
    });
    _fireRadarSub = widget.campfireService?.radarUpdates.listen((_) {
      if (mounted) setState(() {});
    });
    _burnSub = widget.campfireService?.burns.listen((_) {
      if (!mounted) return;
      setState(() {});
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: const Text('Your campfire burned out 🔥'),
        action: SnackBarAction(
          label: 'Pick your ember',
          onPressed: _openFireRoom,
        ),
        duration: const Duration(seconds: 8),
      ));
    });
    _loadHistory();
    _loadContacts();
  }

  @override
  void dispose() {
    _sweep.dispose();
    _nearbySub?.cancel();
    _fireRadarSub?.cancel();
    _burnSub?.cancel();
    super.dispose();
  }

  // ── Campfire ─────────────────────────────────────────────────────────────

  void _openFireRoom() {
    final fs = widget.campfireService;
    if (fs == null) return;
    openCampfire(context, fs, widget.messageService);
  }

  void _showFlameSheet(NearbyFire flame) {
    final fs = widget.campfireService;
    if (fs == null) return;
    showFlameSheet(context, fs, widget.messageService, flame);
  }

  Future<void> _loadHistory() async {
    final rows = await widget.messageService.dbService.getBleHistory();
    if (mounted) setState(() => _history = rows);
  }

  Future<void> _loadContacts() async {
    final contacts = await widget.messageService.dbService.getContacts();
    final last = await widget.messageService.getLastMessages();
    if (!mounted) return;
    setState(() {
      _contacts = {for (final c in contacts) c.pubkey: c};
      _chats = last.keys.toSet();
    });
  }

  String _nameFor(String pubkey, {String? fallback}) {
    final contact = _contacts[pubkey];
    if (contact?.name?.isNotEmpty == true) return contact!.name!;
    final ble = widget.messageService.nearbyDeviceNames[pubkey];
    final cleaned = ble?.replaceAll(RegExp(r'\s*#\d+$'), '').trim();
    if (cleaned != null && cleaned.isNotEmpty) return cleaned;
    if (fallback != null && fallback.isNotEmpty) return fallback;
    return '#${Contact.shortIdFor(pubkey)}';
  }

  bool _isBlocked(String pubkey) =>
      widget.messageService.peerSettings.isBlocked(pubkey);

  List<_RadarPeer> _buildPeers() {
    final peers = <_RadarPeer>[];
    for (final pubkey in _nearby) {
      if (_isBlocked(pubkey)) continue;
      peers.add(_RadarPeer(pubkey: pubkey, name: _nameFor(pubkey), live: true));
    }
    // History peers: seen before, not in range now. Cap to keep the field calm.
    var added = 0;
    for (final row in _history) {
      final pubkey = row['pubkey'] as String? ?? '';
      if (pubkey.isEmpty || _nearby.contains(pubkey) || _isBlocked(pubkey)) {
        continue;
      }
      peers.add(_RadarPeer(
        pubkey: pubkey,
        name: _nameFor(pubkey, fallback: row['displayName'] as String?),
        live: false,
        lastSeenMs: row['lastSeen'] as int?,
      ));
      if (++added >= 8) break;
    }
    return peers;
  }

  /// Position within a band: peers are spread evenly around the circle
  /// (golden-angle spacing, indexed per band) so dots never stack, with a
  /// small hash-based jitter so it doesn't look mechanical. No RSSI in v1 —
  /// the band conveys "in range vs seen earlier", not distance.
  Offset _positionFor(String pubkey, int indexInBand, int bandCount,
      Offset center, double bandRadius, {double turn = 0}) {
    var h = 0;
    for (final unit in pubkey.codeUnits) {
      h = (h * 31 + unit) & 0x7fffffff;
    }
    final base = 2 * math.pi * indexInBand / math.max(bandCount, 1);
    final jitterA = ((h % 100) / 100 - 0.5) * (math.pi / math.max(bandCount, 3));
    // Start offset keeps the first dot away from 12 o'clock, where the
    // ring labels are.
    final angle = base + jitterA - math.pi / 2 + 0.6 + turn;
    final jitterR = 0.85 + ((h >> 12) % 100) / 100 * 0.2; // 0.85–1.05
    final r = bandRadius * jitterR;
    return Offset(center.dx + r * math.cos(angle), center.dy + r * math.sin(angle));
  }

  String _agoLabel(int? ms) {
    if (ms == null) return 'earlier';
    final diff = DateTime.now().difference(DateTime.fromMillisecondsSinceEpoch(ms));
    if (diff.inMinutes < 1) return 'just now';
    if (diff.inMinutes < 60) return '${diff.inMinutes}m ago';
    if (diff.inHours < 24) return '${diff.inHours}h ago';
    return '${diff.inDays}d ago';
  }

  void _openChat(String pubkey, String name) {
    final contact = _contacts[pubkey];
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => ChatScreen(
          contactPubkey: pubkey,
          contactName: name,
          contactProfilePictureUrl: contact?.profilePictureUrl,
          contactProfilePictureLocalPath: contact?.profilePictureLocalPath,
          messageService: widget.messageService,
          callService: widget.callService,
        ),
      ),
    ).then((_) => _loadContacts());
  }

  Future<void> _saveContact(String pubkey, String name) async {
    await widget.messageService.dbService.insertContact(
      Contact(pubkey: pubkey, name: name.startsWith('#') ? null : name),
    );
    widget.messageService.triggerContactsBackup();
    await _loadContacts();
    if (mounted) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('$name saved to contacts')));
    }
  }

  void _showPeerCard(_RadarPeer peer) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final isContact = _contacts.containsKey(peer.pubkey);
    showModalBottomSheet(
      context: context,
      backgroundColor: isDark ? AppColors.darkCard : Colors.white,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 16, 20, 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  PeerAvatar(
                    name: peer.name,
                    localPath: _contacts[peer.pubkey]?.profilePictureLocalPath,
                    picUrl: _contacts[peer.pubkey]?.profilePictureUrl,
                    size: 48,
                    bgColor: personColor(peer.pubkey),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(peer.name,
                            style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w800)),
                        const SizedBox(height: 2),
                        Text(
                          peer.live
                              ? 'In range · Bluetooth'
                              : 'Seen ${_agoLabel(peer.lastSeenMs)}',
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                            color: peer.live && !isDark
                                ? AppColors.primary
                                : (isDark
                                    ? AppColors.darkTextMuted
                                    : AppColors.textMuted),
                          ),
                        ),
                      ],
                    ),
                  ),
                  Text(
                    '#${Contact.shortIdFor(peer.pubkey)}',
                    style: const TextStyle(
                        fontSize: 12, color: AppColors.textMuted, letterSpacing: 1),
                  ),
                ],
              ),
              const SizedBox(height: 16),
              Row(
                children: [
                  Expanded(
                    child: FilledButton(
                      onPressed: () {
                        Navigator.pop(ctx);
                        _openChat(peer.pubkey, peer.name);
                      },
                      child: const Text('Message'),
                    ),
                  ),
                  if (!isContact) ...[
                    const SizedBox(width: 10),
                    Expanded(
                      child: OutlinedButton(
                        onPressed: () {
                          Navigator.pop(ctx);
                          _saveContact(peer.pubkey, peer.name);
                        },
                        child: const Text('Save contact'),
                      ),
                    ),
                  ],
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  // ── Search (find someone far away by name or short ID) ─────────────────

  void _showSearch() {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Theme.of(context).brightness == Brightness.dark
          ? AppColors.darkCard
          : Colors.white,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) => PeopleSearchSheet(
        onOpen: (pubkey, name) {
          Navigator.pop(ctx);
          _openChat(pubkey, name);
        },
        onSave: (pubkey, name) => _saveContact(pubkey, name),
        isContact: (pubkey) => _contacts.containsKey(pubkey),
      ),
    );
  }

  // ── Build ────────────────────────────────────────────────────────────────

  Future<void> _toggleVisible() async {
    final visibility = widget.messageService.visibility;
    // It applies at once; the server may take a while to hear of it.
    await visibility
        .setVisible(!visibility.visible)
        .timeout(const Duration(seconds: 2), onTimeout: () {});
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(
          content: Text(visibilityText(
              visible: visibility.visible, synced: visibility.synced))));
  }

  @override
  Widget build(BuildContext context) {
    final peers = _buildPeers();
    final visibility = widget.messageService.visibility;

    return Scaffold(
      appBar: AppBar(
        title: const Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Radar'),
            Text('People with Reach near you',
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                    fontSize: 12,
                    letterSpacing: 0,
                    fontWeight: FontWeight.w500,
                    color: Color(0xE6FFFFFF))),
          ],
        ),
        actions: [
          ListenableBuilder(
            listenable: visibility,
            builder: (_, __) => Semantics(
              button: true,
              label: visibility.visible ? 'Hide me' : 'Show me',
              child: InkWell(
                borderRadius: BorderRadius.circular(999),
                onTap: _toggleVisible,
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                      horizontal: 4, vertical: 12),
                  child: visibility.visible
                      ? const Pill('● Visible', tone: Tone.green)
                      : const Pill('Hidden', icon: Icons.visibility_off),
                ),
              ),
            ),
          ),
          IconButton(
            icon: const Icon(Icons.smartphone, size: 22),
            tooltip: 'Clink — tap phones to swap contacts',
            onPressed: () => Navigator.push(
              context,
              MaterialPageRoute(
                builder: (_) =>
                    ClinkScreen(messageService: widget.messageService),
              ),
            ),
          ),
          IconButton(
            icon: const Icon(Icons.search, size: 24),
            tooltip: 'Find someone by name or ID',
            onPressed: _showSearch,
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(14, 12, 14, 24),
        children: [
          const NearbyStatus(ready: SizedBox.shrink()),
          _buildRadar(peers),
          const SizedBox(height: 10),
          for (final peer in peers) _buildPerson(peer),
          if (peers.isEmpty) _buildEmpty(),
          const SizedBox(height: 6),
          const Center(
              child: Pill('Only people who chose to be visible appear')),
        ],
      ),
    );
  }

  Widget _buildRadar(List<_RadarPeer> peers) {
    const height = 300.0;
    return Container(
      height: height,
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(20),
        gradient: const RadialGradient(
          radius: 0.72,
          colors: [Color(0xFF123F7D), Color(0xFF071D3A)],
        ),
      ),
      child: LayoutBuilder(builder: (context, constraints) {
        final width = constraints.maxWidth;
        final center = Offset(width / 2, height / 2);
        final outer = math.min(width, height) * 0.45;
        final inRange = outer * 0.64;
        final earlier = outer * 0.94;
        final live = peers.where((p) => p.live).toList();
        final history = peers.where((p) => !p.live).toList();
        final fires = (widget.campfireService?.nearbyFires ??
                const <NearbyFire>[])
            .take(2)
            .toList();
        return Stack(
          children: [
            Positioned.fill(
              child: AnimatedBuilder(
                animation: _sweep,
                builder: (_, __) => CustomPaint(
                  painter: _RingsPainter(
                    radii: [outer * 0.38, inRange, outer],
                    sweep: MediaQuery.disableAnimationsOf(context)
                        ? null
                        : _sweep.value,
                  ),
                ),
              ),
            ),
            for (final (label, radius) in [
              ('IN RANGE', inRange),
              ('SEEN EARLIER', outer),
            ])
              Positioned(
                left: 0,
                right: 0,
                top: center.dy - radius + 3,
                child: Text(label,
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                        fontSize: 8.5,
                        letterSpacing: 1.2,
                        fontWeight: FontWeight.w700,
                        color: Color(0xB3BFDBFE))),
              ),
            Positioned(
              left: center.dx - 23,
              top: center.dy - 23,
              child: Container(
                width: 46,
                height: 46,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: Colors.white,
                  border: Border.all(color: AppColors.primary, width: 4),
                ),
                child: const Text('You',
                    style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w900,
                        color: AppColors.primary)),
              ),
            ),
            for (final (i, peer) in history.indexed)
              _buildPin(
                peer,
                _positionFor(
                    peer.pubkey, i, history.length, center, earlier,
                    turn: math.pi / 2), // not behind the people in range
                width,
              ),
            for (final (i, peer) in live.indexed)
              _buildPin(
                peer,
                _positionFor(peer.pubkey, i, live.length, center, inRange),
                width,
              ),
            for (final (i, f) in fires.indexed)
              _pin(
                _positionFor(
                    f.fireId, i, fires.length, center, outer * 0.42),
                width,
                label: 'Campfire · ${f.count}',
                onTap: () => _showFlameSheet(f),
                child: Container(
                  width: 34,
                  height: 34,
                  alignment: Alignment.center,
                  decoration: const BoxDecoration(
                      shape: BoxShape.circle, gradient: AppDepth.fireBar),
                  child: const Text('🔥', style: TextStyle(fontSize: 17)),
                ),
              ),
          ],
        );
      }),
    );
  }

  Widget _buildPin(_RadarPeer peer, Offset at, double width) {
    final contact = _contacts[peer.pubkey];
    return _pin(
      at,
      width,
      label: shorten(peer.name, 11),
      faded: !peer.live,
      onTap: () => _showPeerCard(peer),
      child: PeerAvatar(
        name: peer.name,
        localPath: contact?.profilePictureLocalPath,
        picUrl: contact?.profilePictureUrl,
        size: 36,
        bgColor: personColor(peer.pubkey),
        border: Border.all(color: Colors.white, width: 2.5),
      ),
    );
  }

  /// Something on the radar with its name below, kept inside the edges.
  Widget _pin(Offset at, double width,
      {required Widget child,
      required String label,
      required VoidCallback onTap,
      bool faded = false}) {
    const size = 76.0;
    return Positioned(
      left: (at.dx - size / 2).clamp(0, width - size),
      top: (at.dy - 18).clamp(2, 246),
      width: size,
      child: GestureDetector(
        onTap: onTap,
        child: Opacity(
          opacity: faded ? 0.6 : 1,
          child: Column(
            children: [
              child,
              const SizedBox(height: 3),
              Text(label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                      fontSize: 10.5,
                      fontWeight: FontWeight.w700,
                      color: Colors.white)),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildPerson(_RadarPeer peer) {
    final contact = _contacts[peer.pubkey];
    final chatting = _chats.contains(peer.pubkey);
    final where = peer.live
        ? (chatting ? 'In range · already chatting' : 'In range · Bluetooth')
        : 'Seen ${_agoLabel(peer.lastSeenMs)}';
    return PersonCard(
      onTap: () => _showPeerCard(peer),
      avatar: PeerAvatar(
        name: peer.name,
        localPath: contact?.profilePictureLocalPath,
        picUrl: contact?.profilePictureUrl,
        size: 42,
        bgColor: personColor(peer.pubkey),
      ),
      name: peer.name,
      detail: where,
      action: PillButton(
        chatting ? 'Open' : 'Say hi',
        soft: chatting,
        onPressed: () => _openChat(peer.pubkey, peer.name),
      ),
    );
  }

  /// Give the screen a job: invite people.
  Widget _buildEmpty() {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 8, 20, 12),
      child: Column(
        children: [
          Text(
            'No one here yet. People with Reach appear when they\'re nearby: '
            'same room, same street. No internet needed.',
            textAlign: TextAlign.center,
            style: TextStyle(
                fontSize: 13,
                height: 1.5,
                color: isDark ? AppColors.darkTextMuted : AppColors.textMuted),
          ),
          const SizedBox(height: 12),
          FilledButton(
            onPressed: () {
              final pubkey = widget.messageService.publicKey;
              if (pubkey == null) return;
              SharePlus.instance.share(ShareParams(
                text:
                    'Find me on Reach — my ID is #${Contact.shortIdFor(pubkey)}',
              ));
            },
            child: const Text('Invite a friend'),
          ),
        ],
      ),
    );
  }
}

class _RingsPainter extends CustomPainter {
  const _RingsPainter({required this.radii, required this.sweep});

  final List<double> radii;

  /// 0 to 1, once around. Null: standing still.
  final double? sweep;

  @override
  void paint(Canvas canvas, Size size) {
    final center = size.center(Offset.zero);
    for (final radius in radii) {
      canvas.drawCircle(
          center,
          radius,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1.5
            ..color = const Color(0x7393C5FD));
    }
    final turn = sweep;
    if (turn == null) return;
    const width = math.pi * 70 / 180;
    final circle = Rect.fromCircle(center: center, radius: radii.last);
    canvas.save();
    canvas.translate(center.dx, center.dy);
    canvas.rotate(turn * 2 * math.pi);
    canvas.translate(-center.dx, -center.dy);
    canvas.drawArc(
        circle,
        0.03, // at 0 the gradient starts over, which shows as a line
        width - 0.03,
        true,
        Paint()
          ..shader = const SweepGradient(
            endAngle: width,
            colors: [Color(0x0060A5FA), Color(0x8060A5FA)],
          ).createShader(circle));
    canvas.restore();
  }

  @override
  bool shouldRepaint(_RingsPainter old) =>
      old.sweep != sweep || old.radii.last != radii.last;
}
