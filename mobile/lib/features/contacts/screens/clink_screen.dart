import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:wakelock_plus/wakelock_plus.dart';
import 'package:bitchat_messenger/core/theme.dart';
import 'package:bitchat_messenger/core/widgets/look.dart';
import 'package:bitchat_messenger/core/widgets/peer_avatar.dart';
import 'package:bitchat_messenger/features/chat/services/message_service.dart';
import 'package:bitchat_messenger/features/contacts/models/contact.dart';
import 'package:bitchat_messenger/features/contacts/services/clink_service.dart';

/// The Clink — tap two phones together to swap contacts.
/// Both people open this screen; a physical tap (accelerometer jolt on both
/// sides + BLE packet) saves each other mutually. No QR, no IDs, no internet.
class ClinkScreen extends StatefulWidget {
  final MessageService messageService;
  const ClinkScreen({super.key, required this.messageService});

  @override
  State<ClinkScreen> createState() => _ClinkScreenState();
}

class _ClinkScreenState extends State<ClinkScreen>
    with SingleTickerProviderStateMixin {
  late final ClinkService _clink;
  late final AnimationController _pulse;
  StreamSubscription<ClinkMatch>? _matchSub;

  static const _star = Color(0xFFF59E0B);

  ClinkMatch? _match;
  bool _flash = false;
  int _undoLeft = 0;
  Timer? _undoTimer;

  @override
  void initState() {
    super.initState();
    _clink = ClinkService(
      messageService: widget.messageService,
      dbService: widget.messageService.dbService,
    );
    _pulse = AnimationController(
        vsync: this, duration: const Duration(milliseconds: 2400))
      ..repeat();
    _matchSub = _clink.matches.listen(_onMatch);
    _clink.arm();
    // The screen must stay awake — people fumble phones into position and
    // a sleeping display kills the sensors mid-clink.
    WakelockPlus.enable();
  }

  @override
  void dispose() {
    WakelockPlus.disable();
    _undoTimer?.cancel();
    _matchSub?.cancel();
    _clink.dispose();
    _pulse.dispose();
    super.dispose();
  }

  void _onMatch(ClinkMatch m) {
    if (!mounted) return;
    setState(() {
      _match = m;
      _flash = true;
      _undoLeft = 5;
    });
    Future.delayed(const Duration(milliseconds: 900), () {
      if (mounted) setState(() => _flash = false);
    });
    _undoTimer?.cancel();
    _undoTimer = Timer.periodic(const Duration(seconds: 1), (t) {
      if (!mounted) return t.cancel();
      setState(() => _undoLeft = _undoLeft > 0 ? _undoLeft - 1 : 0);
      if (_undoLeft <= 0) t.cancel();
    });
  }

  Future<void> _undo() async {
    final m = _match;
    if (m == null) return;
    if (!m.wasAlreadyContact) await _clink.undo(m.pubkey);
    _undoTimer?.cancel();
    if (mounted) {
      setState(() => _match = null);
      ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Clink undone — contact removed')));
    }
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final myName = widget.messageService.username ?? '•';

    return Scaffold(
      appBar: AppBar(
        title: const Text('Clink'),
      ),
      body: Stack(children: [
        if (_match == null) _waiting(isDark, myName) else _saved(isDark),
        // The clink! flash
        IgnorePointer(
          child: AnimatedOpacity(
            opacity: _flash ? 1 : 0,
            duration: const Duration(milliseconds: 250),
            child: Container(
              color: AppColors.fire,
              alignment: Alignment.center,
              child: const Text('clink!',
                  style: TextStyle(
                      fontSize: 44,
                      fontWeight: FontWeight.w800,
                      color: Colors.white,
                      letterSpacing: -1)),
            ),
          ),
        ),
      ]),
    );
  }

  Widget _waiting(bool isDark, String myName) {
    final service = widget.messageService;
    final nearby = service.nearbyUsers
        .where((k) => !service.peerSettings.isBlocked(k))
        .toList();
    // With several people around, only the tap tells who it is.
    final only = nearby.length == 1 ? nearby.single : null;
    final theirName = only == null ? null : _nameOf(only);
    final muted = isDark ? AppColors.darkTextMuted : AppColors.textMuted;

    return _page([
      const SizedBox(height: 10),
      const Text('Clink to connect',
          textAlign: TextAlign.center,
          style: TextStyle(
              fontSize: 24, fontWeight: FontWeight.w800, letterSpacing: -0.6)),
      const SizedBox(height: 8),
      Text(
        'Open this on both phones, then tap them together gently. '
        'No number, no QR code, no internet.',
        textAlign: TextAlign.center,
        style: TextStyle(fontSize: 14, height: 1.5, color: muted),
      ),
      const SizedBox(height: 26),
      // Long-press = simulated tap (accessibility / broken sensor fallback)
      GestureDetector(
        onLongPress: _clink.simulateJolt,
        child: _phones(
          PeerAvatar(
            name: myName,
            picUrl: service.profilePictureUrl,
            size: 42,
            bgColor: AppColors.primary,
          ),
          only == null
              ? const CircleAvatar(
                  radius: 21,
                  backgroundColor: Color(0xFF94A3B8),
                  child: Icon(Icons.person, color: Colors.white),
                )
              : PeerAvatar(
                  name: theirName!,
                  size: 42,
                  bgColor: personColor(only),
                ),
        ),
      ),
      const SizedBox(height: 26),
      if (only != null)
        PersonCard(
          avatar: PeerAvatar(
              name: theirName!, size: 42, bgColor: personColor(only)),
          name: '$theirName is nearby',
          detail: 'Tap your phones together to connect',
        )
      else
        Center(
          child: nearby.isEmpty
              ? const Pill('Waiting for someone in range…', tone: Tone.amber)
              : Pill('${nearby.length} people nearby', tone: Tone.green),
        ),
      const Spacer(),
      const SizedBox(height: 20),
      OutlinedButton(
        style: OutlinedButton.styleFrom(minimumSize: const Size(0, 52)),
        onPressed: () => Navigator.maybePop(context),
        child: const Text('Not now'),
      ),
    ]);
  }

  String _nameOf(String pubkey) {
    final name = widget.messageService.nearbyDeviceNames[pubkey]
        ?.replaceAll(RegExp(r'\s*#\d+$'), '')
        .trim();
    return name == null || name.isEmpty
        ? '#${Contact.shortIdFor(pubkey)}'
        : name;
  }

  /// Fills the screen, and scrolls where it doesn't fit.
  Widget _page(List<Widget> children) => LayoutBuilder(
        builder: (context, box) => SingleChildScrollView(
          child: ConstrainedBox(
            constraints: BoxConstraints(minHeight: box.maxHeight),
            child: IntrinsicHeight(
              child: SafeArea(
                top: false,
                minimum: const EdgeInsets.fromLTRB(20, 20, 20, 20),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: children,
                ),
              ),
            ),
          ),
        ),
      );

  /// Two phones leaning towards each other, a star where they touch.
  Widget _phones(Widget mine, Widget theirs) {
    Widget phone(Widget face, double degrees) => Transform.rotate(
          angle: degrees * math.pi / 180,
          child: Container(
            width: 92,
            height: 166,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(22),
              border: Border.all(
                  color: Theme.of(context).brightness == Brightness.dark
                      ? const Color(0xFF3B5278)
                      : const Color(0xFF0B1220),
                  width: 7),
              gradient: const LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [Color(0xFFDBEAFE), Colors.white],
              ),
            ),
            child: face,
          ),
        );
    final still = MediaQuery.disableAnimationsOf(context);
    return SizedBox(
      height: 190,
      child: Stack(
        alignment: Alignment.center,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              phone(mine, -9),
              const SizedBox(width: 12),
              phone(theirs, 9),
            ],
          ),
          AnimatedBuilder(
            animation: _pulse,
            builder: (_, child) => Transform.scale(
                scale: still
                    ? 1
                    : 1 + 0.08 * math.sin(_pulse.value * 2 * math.pi),
                child: child),
            child: Container(
              width: 52,
              height: 52,
              decoration: const BoxDecoration(
                shape: BoxShape.circle,
                color: _star,
                boxShadow: [
                  BoxShadow(
                      color: Color(0x80F59E0B),
                      blurRadius: 20,
                      offset: Offset(0, 8)),
                ],
              ),
              child: const Icon(Icons.auto_awesome,
                  color: Colors.white, size: 26),
            ),
          ),
        ],
      ),
    );
  }

  Widget _saved(bool isDark) {
    final m = _match!;
    final green = Tone.green.text(context);
    return _page([
      const Spacer(flex: 2),
      Center(
        child: PeerAvatar(
            name: m.name, size: 92, bgColor: personColor(m.pubkey)),
      ),
      const SizedBox(height: 14),
      Text(m.name,
          textAlign: TextAlign.center,
          style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w800)),
      const SizedBox(height: 4),
      Text('#${Contact.shortIdFor(m.pubkey)}',
          textAlign: TextAlign.center,
          style: TextStyle(
              fontSize: 12,
              letterSpacing: 1.5,
              color: isDark ? AppColors.darkTextMuted : AppColors.textMuted)),
      const SizedBox(height: 16),
      Row(mainAxisAlignment: MainAxisAlignment.center, children: [
        Icon(Icons.check_circle, color: green, size: 18),
        const SizedBox(width: 6),
        Flexible(
          child: Text(
              m.wasAlreadyContact
                  ? 'Already in your contacts'
                  : 'Saved to your contacts',
              style: TextStyle(
                  fontSize: 14, fontWeight: FontWeight.w700, color: green)),
        ),
      ]),
      const SizedBox(height: 12),
      const Center(
          child: Pill('Their phone saves you too', tone: Tone.blue)),
      const Spacer(flex: 2),
      const SizedBox(height: 20),
      FilledButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Done'),
      ),
      const SizedBox(height: 10),
      OutlinedButton(
        style: OutlinedButton.styleFrom(minimumSize: const Size(0, 52)),
        onPressed: () => setState(() => _match = null),
        child: const Text('Clink someone else'),
      ),
      SizedBox(
        height: 48,
        child: _undoLeft > 0 && !m.wasAlreadyContact
            ? TextButton(
                onPressed: _undo,
                child: Text('Undo · $_undoLeft',
                    style: const TextStyle(fontWeight: FontWeight.w800)),
              )
            : null,
      ),
    ]);
  }
}
