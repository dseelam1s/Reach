import 'package:flutter/material.dart';

import 'package:bitchat_messenger/core/labels.dart';
import 'package:bitchat_messenger/core/peer_settings_service.dart';
import 'package:bitchat_messenger/core/server_service.dart';
import 'package:bitchat_messenger/core/theme.dart';
import 'package:bitchat_messenger/core/widgets/chat_look.dart';
import 'package:bitchat_messenger/core/widgets/look.dart';
import 'package:bitchat_messenger/core/widgets/peer_avatar.dart';
import 'package:bitchat_messenger/features/chat/services/message_service.dart';
import 'package:bitchat_messenger/features/contacts/models/contact.dart';

/// Ask, then block. Returns true if blocked.
Future<bool> confirmBlock(BuildContext context, PeerSettingsService settings,
    String pubkey, String name) async {
  final ok = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text('Block $name?'),
      content: const Text(
          'They can\'t message or call you, and won\'t show up on your radar. '
          'They aren\'t told that you blocked them.'),
      actions: [
        TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel')),
        TextButton(
          onPressed: () => Navigator.pop(ctx, true),
          child: const Text('Block', style: TextStyle(color: AppColors.error)),
        ),
      ],
    ),
  );
  if (ok != true) return false;
  await settings.setBlocked(pubkey, true);
  return true;
}

/// Pick how long to mute notifications for.
Future<void> showMuteSheet(
    BuildContext context, PeerSettingsService settings, String pubkey) async {
  final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
  final until = await showModalBottomSheet<int>(
    context: context,
    builder: (ctx) => SafeArea(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const ListTile(
            title: Text('Mute notifications',
                style: TextStyle(fontWeight: FontWeight.w700)),
            subtitle: Text('Messages still arrive. Calls still ring.'),
          ),
          for (final (label, value) in [
            ('8 hours', now + 8 * 3600),
            ('1 week', now + 7 * 24 * 3600),
            ('Always', PeerSettingsService.mutedForever),
          ])
            ListTile(
              title: Text(label),
              onTap: () => Navigator.pop(ctx, value),
            ),
        ],
      ),
    ),
  );
  if (until != null) await settings.setMutedUntil(pubkey, until);
}

/// Report someone for abuse, optionally blocking them too.
Future<void> showReportDialog(BuildContext context,
    PeerSettingsService settings, String pubkey, String name) {
  return showDialog<void>(
    context: context,
    builder: (_) =>
        _ReportDialog(settings: settings, pubkey: pubkey, name: name),
  );
}

class _ReportDialog extends StatefulWidget {
  const _ReportDialog(
      {required this.settings, required this.pubkey, required this.name});
  final PeerSettingsService settings;
  final String pubkey;
  final String name;

  @override
  State<_ReportDialog> createState() => _ReportDialogState();
}

class _ReportDialogState extends State<_ReportDialog> {
  // Keys match UserReport.REASONS on the server.
  static const _reasons = {
    'spam': 'Spam',
    'harassment': 'Harassment or bullying',
    'sexual': 'Sexual or inappropriate',
    'violence': 'Threats or violence',
    'fake': 'Fake identity',
    'other': 'Something else',
  };

  final _details = TextEditingController();
  String? _reason;
  bool _alsoBlock = true;
  bool _sending = false;
  bool _failed = false;

  @override
  void dispose() {
    _details.dispose();
    super.dispose();
  }

  Future<void> _send() async {
    setState(() {
      _sending = true;
      _failed = false;
    });
    // Block first: it works offline and must not depend on the report.
    if (_alsoBlock && !widget.settings.isBlocked(widget.pubkey)) {
      await widget.settings.setBlocked(widget.pubkey, true);
    }
    final ok = await ServerService()
        .reportUser(widget.pubkey, _reason!, _details.text.trim());
    if (!mounted) return;
    if (!ok) {
      setState(() {
        _sending = false;
        _failed = true;
      });
      return;
    }
    final messenger = ScaffoldMessenger.of(context);
    Navigator.pop(context);
    messenger.showSnackBar(
        const SnackBar(content: Text('Report sent. Thank you.')));
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text('Report ${widget.name}'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Your messages are encrypted, so we only see what you write here. '
              'They aren\'t told about the report.',
              style: TextStyle(fontSize: 13),
            ),
            const SizedBox(height: 14),
            Wrap(
              spacing: 8,
              runSpacing: 4,
              children: [
                for (final MapEntry(:key, :value) in _reasons.entries)
                  ChoiceChip(
                    label: Text(value),
                    selected: _reason == key,
                    onSelected: (_) => setState(() => _reason = key),
                  ),
              ],
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _details,
              maxLength: 1000,
              minLines: 2,
              maxLines: 4,
              decoration:
                  const InputDecoration(hintText: 'What happened? (optional)'),
            ),
            if (!widget.settings.isBlocked(widget.pubkey))
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Also block them'),
                value: _alsoBlock,
                onChanged: (v) => setState(() => _alsoBlock = v ?? false),
              ),
            if (_failed)
              const Text(
                'Couldn\'t send the report. Check your connection and try again.',
                style: TextStyle(color: AppColors.error, fontSize: 13),
              ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: _sending ? null : () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        TextButton(
          onPressed: _sending || _reason == null ? null : _send,
          child: Text(_sending ? 'Sending…' : 'Send report'),
        ),
      ],
    );
  }
}

/// Takes the place of the message box in a chat with someone I blocked.
class BlockedBar extends StatelessWidget {
  const BlockedBar({super.key, required this.name, required this.onUnblock});
  final String name;
  final VoidCallback onUnblock;

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 8, 12, 8),
        child: Row(
          children: [
            Expanded(
              child: Text('You blocked $name',
                  maxLines: 1, overflow: TextOverflow.ellipsis),
            ),
            TextButton(onPressed: onUnblock, child: const Text('Unblock')),
          ],
        ),
      ),
    );
  }
}

/// What to call people I have a setting for: the contact's name, or the ID.
Future<Map<String, String>> _knownNames(MessageService service) async => {
      for (final c in await service.dbService.getContacts())
        if (c.name?.isNotEmpty == true) c.pubkey: c.name!,
    };

/// Profile → Blocked people.
class BlockedPeopleScreen extends StatefulWidget {
  const BlockedPeopleScreen({super.key, required this.messageService});
  final MessageService messageService;

  @override
  State<BlockedPeopleScreen> createState() => _BlockedPeopleScreenState();
}

class _BlockedPeopleScreenState extends State<BlockedPeopleScreen> {
  Map<String, String> _names = {};
  PeerSettingsService get _settings => widget.messageService.peerSettings;

  @override
  void initState() {
    super.initState();
    _knownNames(widget.messageService).then((names) {
      if (mounted) setState(() => _names = names);
    });
  }

  Future<void> _unblock(String pubkey, String name) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Unblock $name?'),
        content: const Text('They can message and call you again.'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel')),
          TextButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Unblock')),
        ],
      ),
    );
    if (ok == true) await _settings.setBlocked(pubkey, false);
  }

  Future<void> _blockSomeone() async {
    final others = [
      for (final e in _names.entries)
        if (!_settings.isBlocked(e.key)) e
    ]..sort((a, b) => a.value.toLowerCase().compareTo(b.value.toLowerCase()));
    final picked = await showModalBottomSheet<MapEntry<String, String>>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => SafeArea(
        child: ConstrainedBox(
          constraints:
              BoxConstraints(maxHeight: MediaQuery.sizeOf(ctx).height * 0.7),
          child: ListView(
            shrinkWrap: true,
            padding: const EdgeInsets.fromLTRB(8, 16, 8, 8),
            children: [
              const ListTile(
                title: Text('Block someone',
                    style:
                        TextStyle(fontSize: 18, fontWeight: FontWeight.w800)),
              ),
              if (others.isEmpty)
                const ListTile(
                    title: Text('There is nobody in your contacts to block.')),
              for (final e in others)
                ListTile(
                  leading: PeerAvatar(
                      name: e.value, size: 40, bgColor: personColor(e.key)),
                  title: Text(e.value,
                      maxLines: 1, overflow: TextOverflow.ellipsis),
                  onTap: () => Navigator.pop(ctx, e),
                ),
            ],
          ),
        ),
      ),
    );
    if (picked == null || !mounted) return;
    await confirmBlock(context, _settings, picked.key, picked.value);
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final muted = isDark ? AppColors.darkTextMuted : AppColors.textMuted;
    return Scaffold(
      appBar: AppBar(
        title: const _TitleWithLine(
            'Blocked people', 'They can\'t message or call you'),
      ),
      body: ListenableBuilder(
        listenable: _settings,
        builder: (context, _) {
          final blocked = _settings.blocked;
          return FillOrScroll(
            padding: const EdgeInsets.fromLTRB(14, 14, 14, 20),
            children: [
              const NoticeBanner(
                margin: EdgeInsets.only(bottom: 14),
                icon: Icons.shield_outlined,
                // Not "can't see you on Radar": their phone still picks up
                // my Bluetooth.
                text: 'Blocked people can\'t message you or call you, and you '
                    'don\'t see them on Radar. They are not told.',
              ),
              if (blocked.isEmpty)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 32),
                  child: Text('You haven\'t blocked anyone',
                      textAlign: TextAlign.center,
                      style: TextStyle(fontSize: 15, color: muted)),
                ),
              for (final pubkey in blocked) _person(pubkey),
              const Spacer(),
              const SizedBox(height: 16),
              OutlinedButton(
                onPressed: _blockSomeone,
                child: const Text('+ Block someone'),
              ),
              const SizedBox(height: 10),
              Text(
                'You can also block from any chat:\nopen the menu at the '
                'top right, then Block.',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 12.5, height: 1.5, color: muted),
              ),
            ],
          );
        },
      ),
    );
  }

  Widget _person(String pubkey) {
    final known = _names[pubkey];
    final id = '#${Contact.shortIdFor(pubkey)}';
    return PersonCard(
      avatar: PeerAvatar(
          name: known ?? '?', size: 42, bgColor: const Color(0xFF64748B)),
      name: known ?? 'Unknown person',
      detail: id,
      action: PillButton('Unblock',
          soft: true, onPressed: () => _unblock(pubkey, known ?? id)),
    );
  }
}

/// Profile → Muted chats.
class MutedChatsScreen extends StatefulWidget {
  const MutedChatsScreen({super.key, required this.messageService});
  final MessageService messageService;

  @override
  State<MutedChatsScreen> createState() => _MutedChatsScreenState();
}

class _MutedChatsScreenState extends State<MutedChatsScreen> {
  Map<String, String> _names = {};
  Map<String, String> _groups = {};

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final names = await _knownNames(widget.messageService);
    final groups = await widget.messageService.dbService.getGroups();
    if (!mounted) return;
    setState(() {
      _names = names;
      _groups = {
        for (final g in groups)
          g['groupId'] as String: g['name'] as String? ?? 'Group'
      };
    });
  }

  String _until(BuildContext context, int until) {
    if (until >= PeerSettingsService.mutedForever) return 'Muted always';
    final at = DateTime.fromMillisecondsSinceEpoch(until * 1000);
    return 'Muted until ${dayLabel(at)}, ${clockLabel(context, at)}';
  }

  @override
  Widget build(BuildContext context) {
    final settings = widget.messageService.peerSettings;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Scaffold(
      appBar: AppBar(
        title: const _TitleWithLine(
            'Muted chats', 'Messages still arrive, calls still ring'),
      ),
      body: ListenableBuilder(
        listenable: settings,
        builder: (context, _) {
          final muted = settings.muted;
          if (muted.isEmpty) {
            return Center(
              child: Padding(
                padding: const EdgeInsets.all(32),
                child: Text(
                  'No muted chats.\nTo mute one, open it and choose Mute.',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                      fontSize: 15,
                      height: 1.5,
                      color: isDark
                          ? AppColors.darkTextMuted
                          : AppColors.textMuted),
                ),
              ),
            );
          }
          return ListView(
            padding: const EdgeInsets.all(14),
            children: [
              for (final id in muted)
                PersonCard(
                  avatar: PeerAvatar(
                      name: _groups[id] ?? _names[id] ?? '?',
                      size: 42,
                      bgColor: personColor(id)),
                  name: _groups[id] ??
                      _names[id] ??
                      (id.startsWith('g_')
                          ? 'A group you left'
                          : '#${Contact.shortIdFor(id)}'),
                  detail: _until(context, settings.muteEnd(id)),
                  action: PillButton('Unmute',
                      soft: true,
                      onPressed: () => settings.setMutedUntil(id, 0)),
                ),
            ],
          );
        },
      ),
    );
  }
}

class _TitleWithLine extends StatelessWidget {
  const _TitleWithLine(this.title, this.line);
  final String title, line;

  @override
  Widget build(BuildContext context) => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(title, style: const TextStyle(fontSize: 18)),
          Text(line,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                  fontSize: 12,
                  letterSpacing: 0,
                  fontWeight: FontWeight.w500,
                  color: Color(0xE6FFFFFF))),
        ],
      );
}
