import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:bitchat_messenger/core/theme.dart';
import 'package:bitchat_messenger/core/widgets/chat_look.dart';
import 'package:bitchat_messenger/core/widgets/look.dart';
import 'package:bitchat_messenger/core/widgets/permission_ui.dart';
import 'package:bitchat_messenger/features/campfire/services/campfire_service.dart';
import 'package:bitchat_messenger/features/chat/services/message_service.dart';
import 'package:bitchat_messenger/features/contacts/screens/clink_screen.dart';

/// The Campfire room — an ephemeral space that exists while people are
/// physically together and burns when they part. Nothing here is ever
/// written to disk; when the fire burns out this screen becomes the
/// ember picker.
class CampfireScreen extends StatefulWidget {
  final CampfireService campfireService;
  final MessageService messageService;
  const CampfireScreen({
    super.key,
    required this.campfireService,
    required this.messageService,
  });

  @override
  State<CampfireScreen> createState() => _CampfireScreenState();
}

class _CampfireScreenState extends State<CampfireScreen> {
  final _textController = TextEditingController();
  final _scroll = ScrollController();
  StreamSubscription? _roomSub;
  StreamSubscription? _burnSub;
  bool _burnOnly = false;
  bool _sendingPhoto = false;
  BurnedFire? _burned;
  FireMoment? _pickedEmber;
  bool _emberKept = false;

  CampfireService get fire => widget.campfireService;

  @override
  void initState() {
    super.initState();
    _burned = fire.pendingBurn;
    _roomSub = fire.roomUpdates.listen((_) {
      if (!mounted) return;
      setState(() {});
      _autoscroll();
    });
    _burnSub = fire.burns.listen((b) {
      if (!mounted) return;
      setState(() => _burned = b);
    });
  }

  @override
  void dispose() {
    _roomSub?.cancel();
    _burnSub?.cancel();
    _textController.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _autoscroll() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scroll.hasClients) {
        _scroll.animateTo(_scroll.position.maxScrollExtent,
            duration: const Duration(milliseconds: 200), curve: Curves.easeOut);
      }
    });
  }

  void _send() {
    final text = _textController.text.trim();
    if (text.isEmpty) return;
    fire.sendMoment(text, burnOnly: _burnOnly);
    _textController.clear();
    setState(() => _burnOnly = false);
  }

  Future<void> _sendPhoto() async {
    // Aggressive compression: this travels over Bluetooth in chunks.
    final picked = await pickImage(
      context,
      source: ImageSource.gallery,
      quality: 50,
      maxSize: 800,
    );
    if (picked == null || !mounted) return;
    final wasBurnOnly = _burnOnly;
    setState(() {
      _sendingPhoto = true;
      _burnOnly = false;
    });
    final ok = await fire.sendPhoto(File(picked.path), burnOnly: wasBurnOnly);
    if (!mounted) return;
    setState(() => _sendingPhoto = false);
    if (!ok) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content:
              Text('Couldn\'t share the photo — is anyone still in range?')));
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_burned != null) return _burnView(context);
    if (!fire.inFire) {
      // Fire gone and nothing pending — burned or went out unjoined.
      return Scaffold(
        appBar: AppBar(title: const Text('Campfire')),
        body: const Center(
            child: Text('The fire went out 🌙',
                style: TextStyle(fontSize: 15))),
      );
    }
    return _roomView(context);
  }

  // ── The room ─────────────────────────────────────────────────────────────

  Widget _roomView(BuildContext context) {
    final moments = fire.moments;
    final people = fire.headcount;

    return Scaffold(
      appBar: AppBar(
        backgroundColor: AppColors.fireDeep,
        flexibleSpace: const DecoratedBox(
            decoration: BoxDecoration(gradient: AppDepth.fireBar)),
        titleSpacing: 0,
        title: Row(children: [
          const Text('🔥', style: TextStyle(fontSize: 24)),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('${fire.litBy}\'s campfire',
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                          fontSize: 17, fontWeight: FontWeight.w800)),
                  Text(
                      people == 1
                          ? 'Only you so far · Bluetooth'
                          : '$people people here · Bluetooth',
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                          fontSize: 12,
                          letterSpacing: 0,
                          fontWeight: FontWeight.w500,
                          color: Color(0xE6FFFFFF))),
                ]),
          ),
        ]),
      ),
      body: ChatGround(
        child: Column(children: [
          const NoticeBanner(
            icon: Icons.lock_outline,
            title: 'Only people at this fire can read this',
            text: 'Encrypted for this group. It all burns when everyone '
                'leaves.',
          ),
          Expanded(
            child: ListView.builder(
              controller: _scroll,
              padding: const EdgeInsets.fromLTRB(12, 12, 12, 8),
              itemCount: moments.length,
              itemBuilder: (_, i) => _momentBubble(moments[i]),
            ),
          ),
          if (_burnOnly)
            const ChatRemark('This one burns with the fire: nobody can keep it',
                tone: Tone.amber, icon: Icons.local_fire_department),
          MessageComposer(
            controller: _textController,
            hint: 'Message the fire…',
            color: AppColors.fire,
            onSend: _send,
            onPhoto: _sendPhoto,
            sendingPhoto: _sendingPhoto,
            extra: IconButton(
              onPressed: () => setState(() => _burnOnly = !_burnOnly),
              isSelected: _burnOnly,
              tooltip: 'Burns with the fire (can\'t be kept)',
              icon: Icon(
                _burnOnly
                    ? Icons.local_fire_department
                    : Icons.local_fire_department_outlined,
                color: _burnOnly ? Tone.amber.text(context) : null,
              ),
            ),
          ),
        ]),
      ),
    );
  }

  Widget _momentBubble(FireMoment m) {
    if (m.system) return ChatRemark(m.body);
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final mine = m.senderPubkey == widget.messageService.publicKey;
    final photo = m.kind == 'photo' ? m.photoBytes : null;
    final bubble = ChatBubble(
      isMe: mine,
      isPhoto: photo != null,
      // No ticks: the fire doesn't tell who got it.
      footer: BubbleFooter(timestamp: m.tsMs ~/ 1000),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (!mine)
            Padding(
              padding: const EdgeInsets.only(bottom: 2),
              child: Text(m.senderName,
                  style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w800,
                      color: personTextColor(m.senderPubkey, isDark: isDark))),
            ),
          if (photo != null)
            ClipRRect(
              borderRadius: BorderRadius.circular(12),
              child: Image.memory(photo,
                  width: 210, fit: BoxFit.cover, gaplessPlayback: true),
            )
          else
            Text(m.body, style: const TextStyle(fontSize: 15, height: 1.4)),
          if (m.burnOnly)
            Padding(
              padding: const EdgeInsets.only(top: 3),
              child: Text('🔥 burns with the fire',
                  style: TextStyle(
                      fontSize: 11,
                      color: isDark
                          ? AppColors.darkTextMuted
                          : AppColors.textSecondary)),
            ),
        ],
      ),
    );
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Align(
        alignment: mine ? Alignment.centerRight : Alignment.centerLeft,
        child: bubble,
      ),
    );
  }

  // ── The burn + ember pick ────────────────────────────────────────────────

  Widget _burnView(BuildContext context) {
    final b = _burned!;
    final keepable = b.keepable;
    final mins = b.duration.inMinutes;
    final gifted = 0; // photos/gifts land in a later version

    return Scaffold(
      backgroundColor: const Color(0xFF2A1208),
      body: SafeArea(
        child: Column(children: [
          const Spacer(flex: 2),
          const Text('🔥', style: TextStyle(fontSize: 52)),
          const SizedBox(height: 12),
          const Text('The campfire burned out',
              style: TextStyle(
                  fontSize: 25,
                  fontWeight: FontWeight.w800,
                  letterSpacing: -0.7,
                  color: Colors.white)),
          const SizedBox(height: 8),
          Text(
            '${mins < 1 ? 'a few moments' : '$mins min'} · ${b.peakCount} ${b.peakCount == 1 ? 'person' : 'people'} · ${b.moments.where((m) => !m.system).length} moments'
            '${gifted > 0 ? '\n$gifted gifted to everyone' : ''}\nAll of it is gone — except one thing you choose.',
            textAlign: TextAlign.center,
            style: const TextStyle(
                fontSize: 12.5, height: 1.6, color: Color(0xFFD6BFAF)),
          ),
          const Spacer(),
          if (!_emberKept && keepable.isNotEmpty) ...[
            const Text('KEEP ONE EMBER',
                style: TextStyle(
                    fontSize: 10.5,
                    letterSpacing: 3,
                    fontWeight: FontWeight.w800,
                    color: Color(0xFFFDBA74))),
            const SizedBox(height: 12),
            SizedBox(
              height: 110,
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(horizontal: 20),
                itemCount: keepable.length,
                separatorBuilder: (_, __) => const SizedBox(width: 10),
                itemBuilder: (_, i) {
                  final m = keepable[i];
                  final picked = _pickedEmber?.id == m.id;
                  return GestureDetector(
                    onTap: () => setState(() => _pickedEmber = m),
                    child: Container(
                      width: 150,
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: const Color(0xFF431D0E),
                        borderRadius: BorderRadius.circular(18),
                        border: Border.all(
                          color: picked
                              ? AppColors.fire
                              : const Color(0xFF6B3A22),
                          width: picked ? 2 : 1,
                        ),
                        boxShadow: picked
                            ? AppDepth.lift(AppColors.fire)
                            : null,
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(m.senderName,
                              style: const TextStyle(
                                  fontSize: 10.5,
                                  fontWeight: FontWeight.w800,
                                  color: Color(0xFFFDBA74))),
                          const SizedBox(height: 4),
                          Expanded(
                            child: (m.kind == 'photo' && m.photoBytes != null)
                                ? ClipRRect(
                                    borderRadius: BorderRadius.circular(8),
                                    child: Image.memory(m.photoBytes!,
                                        width: double.infinity,
                                        fit: BoxFit.cover),
                                  )
                                : Text(m.body,
                                    maxLines: 3,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                        fontSize: 12.5,
                                        height: 1.4,
                                        color: Colors.white)),
                          ),
                        ],
                      ),
                    ),
                  );
                },
              ),
            ),
            const SizedBox(height: 18),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 24),
              child: SizedBox(
                width: double.infinity,
                child: FilledButton(
                  style: FilledButton.styleFrom(
                      backgroundColor: AppColors.fire,
                      padding: const EdgeInsets.symmetric(vertical: 14)),
                  onPressed: _pickedEmber == null
                      ? null
                      : () async {
                          await fire.keepEmber(b, _pickedEmber!);
                          if (mounted) setState(() => _emberKept = true);
                        },
                  child: const Text('Keep this ember',
                      style: TextStyle(fontWeight: FontWeight.w800)),
                ),
              ),
            ),
            TextButton(
              onPressed: () {
                fire.letItAllBurn();
                Navigator.pop(context);
              },
              child: const Text('or let it all burn ›',
                  style: TextStyle(fontSize: 12, color: Color(0xFFD6BFAF))),
            ),
          ] else ...[
            if (_emberKept) ...[
              const Icon(Icons.check_circle, color: Color(0xFFFDBA74), size: 30),
              const SizedBox(height: 8),
              const Text('Kept. Find it on your Ember shelf.',
                  style: TextStyle(fontSize: 13, color: Colors.white)),
              const SizedBox(height: 18),
            ] else
              const Padding(
                padding: EdgeInsets.only(bottom: 18),
                child: Text('Nothing was keepable — the whole night was ash 🌙',
                    style: TextStyle(fontSize: 12.5, color: Color(0xFFD6BFAF))),
              ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 24),
              child: Row(children: [
                Expanded(
                  child: OutlinedButton.icon(
                    style: OutlinedButton.styleFrom(
                        foregroundColor: Colors.white,
                        side: const BorderSide(color: Color(0xFF6B3A22))),
                    onPressed: () {
                      Navigator.push(
                        context,
                        MaterialPageRoute(
                          builder: (_) => ClinkScreen(
                              messageService: widget.messageService),
                        ),
                      );
                    },
                    icon: const Text('🥂', style: TextStyle(fontSize: 15)),
                    label: const Text('Clink someone'),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: FilledButton(
                    onPressed: () {
                      fire.letItAllBurn();
                      Navigator.pop(context);
                    },
                    child: const Text('Done'),
                  ),
                ),
              ]),
            ),
          ],
          const Spacer(flex: 2),
        ]),
      ),
    );
  }
}
