import 'package:flutter/material.dart';

import 'package:bitchat_messenger/core/server_service.dart';
import 'package:bitchat_messenger/core/theme.dart';
import 'package:bitchat_messenger/features/chat/services/message_service.dart';

/// Settings → Delete account. Nothing on the phone is touched until the
/// server has confirmed the deletion.
class DeleteAccountDialog extends StatefulWidget {
  const DeleteAccountDialog({super.key, required this.messageService});
  final MessageService messageService;

  @override
  State<DeleteAccountDialog> createState() => _DeleteAccountDialogState();
}

class _DeleteAccountDialogState extends State<DeleteAccountDialog> {
  final _confirm = TextEditingController();
  bool _deleting = false;
  bool _failed = false;

  @override
  void dispose() {
    _confirm.dispose();
    super.dispose();
  }

  Future<void> _delete() async {
    final privateKey = widget.messageService.privateKey;
    final publicKey = widget.messageService.publicKey;
    if (privateKey == null || publicKey == null) return;
    setState(() {
      _deleting = true;
      _failed = false;
    });
    final ok = await ServerService().deleteAccount(privateKey, publicKey);
    if (ok) {
      // Erases the phone and returns to the welcome screen, closing this.
      await widget.messageService.onAccountDeleted?.call();
    } else if (mounted) {
      setState(() {
        _deleting = false;
        _failed = true;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final typed = _confirm.text.trim().toUpperCase() == 'DELETE';
    return PopScope(
      canPop: !_deleting,
      child: AlertDialog(
        title: const Text('Delete account?'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'This permanently deletes your ID, profile, backups, messages '
                'and contacts from our server and this phone. Messages not '
                'delivered yet are lost. Nobody can undo this, not even us.\n\n'
                'Messages people already received stay on their phones.',
                style: TextStyle(fontSize: 14),
              ),
              const SizedBox(height: 16),
              TextField(
                controller: _confirm,
                enabled: !_deleting,
                autocorrect: false,
                textCapitalization: TextCapitalization.characters,
                decoration:
                    const InputDecoration(hintText: 'Type DELETE to confirm'),
                onChanged: (_) => setState(() {}),
              ),
              if (_deleting)
                const Padding(
                  padding: EdgeInsets.only(top: 14),
                  child: Text('Deleting… this can take a minute.'),
                ),
              if (_failed)
                const Padding(
                  padding: EdgeInsets.only(top: 14),
                  child: Text(
                    'Couldn\'t delete your account, so nothing on this phone '
                    'was removed. Check your connection and try again.',
                    style: TextStyle(color: AppColors.error, fontSize: 13),
                  ),
                ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: _deleting ? null : () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: typed && !_deleting ? _delete : null,
            style: TextButton.styleFrom(foregroundColor: AppColors.error),
            child: const Text('Delete account'),
          ),
        ],
      ),
    );
  }
}
