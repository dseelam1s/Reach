import 'package:flutter/material.dart';

import 'package:bitchat_messenger/core/peer_settings_service.dart';
import 'package:bitchat_messenger/core/server_service.dart';
import 'package:bitchat_messenger/core/theme.dart';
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

/// Settings → Blocked people.
class BlockedPeopleScreen extends StatefulWidget {
  const BlockedPeopleScreen({super.key, required this.messageService});
  final MessageService messageService;

  @override
  State<BlockedPeopleScreen> createState() => _BlockedPeopleScreenState();
}

class _BlockedPeopleScreenState extends State<BlockedPeopleScreen> {
  Map<String, String> _names = {};

  @override
  void initState() {
    super.initState();
    widget.messageService.dbService.getContacts().then((contacts) {
      if (!mounted) return;
      setState(() => _names = {
            for (final c in contacts)
              if (c.name?.isNotEmpty == true) c.pubkey: c.name!,
          });
    });
  }

  @override
  Widget build(BuildContext context) {
    final settings = widget.messageService.peerSettings;
    return Scaffold(
      appBar: AppBar(title: const Text('Blocked people')),
      body: ListenableBuilder(
        listenable: settings,
        builder: (context, _) {
          final blocked = settings.blocked;
          if (blocked.isEmpty) {
            return const Center(child: Text('You haven\'t blocked anyone'));
          }
          return ListView(
            children: [
              for (final pubkey in blocked)
                ListTile(
                  title: Text(
                      _names[pubkey] ?? '#${Contact.shortIdFor(pubkey)}'),
                  trailing: TextButton(
                    onPressed: () => settings.setBlocked(pubkey, false),
                    child: const Text('Unblock'),
                  ),
                ),
            ],
          );
        },
      ),
    );
  }
}
