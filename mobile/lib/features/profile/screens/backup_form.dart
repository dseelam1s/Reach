import 'package:flutter/material.dart';

import 'package:bitchat_messenger/core/theme.dart';
import 'package:bitchat_messenger/features/contacts/models/contact.dart';
import 'package:bitchat_messenger/features/profile/services/backup_password.dart';
import 'package:bitchat_messenger/features/profile/services/backup_service.dart';

/// The account a backup is made for.
typedef BackupAccount = ({String privateKey, String publicKey, String name});

/// Choose a backup password and upload the backup. Used by onboarding,
/// Settings and the reminder in the chat list.
class BackupForm extends StatefulWidget {
  const BackupForm({
    super.key,
    required this.account,
    required this.onDone,
    required this.onCancel,
    required this.cancelLabel,
  });

  final BackupAccount account;

  /// Called only once the server has confirmed it holds the backup.
  final VoidCallback onDone;
  final VoidCallback onCancel;
  final String cancelLabel;

  @override
  State<BackupForm> createState() => _BackupFormState();
}

class _BackupFormState extends State<BackupForm> {
  final _password = TextEditingController();
  final _confirm = TextEditingController();
  bool _obscure = true;
  bool _saving = false;
  String? _error;

  @override
  void dispose() {
    _password.dispose();
    _confirm.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final shortId = Contact.shortIdFor(widget.account.publicKey);
    final problem = backupPasswordProblem(_password.text, shortId: shortId) ??
        (_password.text != _confirm.text ? 'Passwords don\'t match.' : null);
    setState(() {
      _error = problem;
      _saving = problem == null;
    });
    if (problem != null) return;

    final ok = await BackupService().createBackup(
      privateKey: widget.account.privateKey,
      publicKey: widget.account.publicKey,
      displayName: widget.account.name,
      password: _password.text,
    );
    if (!mounted) return;
    setState(() {
      _saving = false;
      if (!ok) {
        _error = 'Not backed up: couldn\'t reach the server. '
            'Check your connection and try again.';
      }
    });
    if (ok) widget.onDone();
  }

  @override
  Widget build(BuildContext context) {
    final shortId = Contact.shortIdFor(widget.account.publicKey);
    return PopScope(
      canPop: !_saving,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            'To restore you need your ID, #$shortId, and this password. '
            'Write both down. Nobody can reset the password, not even us.',
            style: const TextStyle(fontSize: 13, height: 1.45),
          ),
          const SizedBox(height: 14),
          TextField(
            controller: _password,
            enabled: !_saving,
            obscureText: _obscure,
            autocorrect: false,
            enableSuggestions: false,
            decoration: InputDecoration(
              labelText: 'Password',
              helperText: 'At least $minBackupPasswordLength characters. '
                  'Three or four random words work well.',
              helperMaxLines: 2,
              suffixIcon: IconButton(
                tooltip: _obscure ? 'Show password' : 'Hide password',
                icon: Icon(_obscure ? Icons.visibility_off : Icons.visibility,
                    size: 18),
                onPressed: () => setState(() => _obscure = !_obscure),
              ),
            ),
          ),
          const SizedBox(height: 10),
          TextField(
            controller: _confirm,
            enabled: !_saving,
            obscureText: _obscure,
            autocorrect: false,
            enableSuggestions: false,
            decoration: const InputDecoration(labelText: 'Confirm password'),
            onSubmitted: (_) => _save(),
          ),
          if (_saving)
            const Padding(
              padding: EdgeInsets.only(top: 12),
              child: Text('Backing up… this can take a minute.',
                  style: TextStyle(fontSize: 13)),
            ),
          if (_error != null)
            Padding(
              padding: const EdgeInsets.only(top: 12),
              child: Text(_error!,
                  style: const TextStyle(fontSize: 13, color: AppColors.error)),
            ),
          const SizedBox(height: 18),
          FilledButton(
            onPressed: _saving ? null : _save,
            style: FilledButton.styleFrom(
              backgroundColor: AppColors.primary,
              foregroundColor: Colors.white,
              padding: const EdgeInsets.symmetric(vertical: 14),
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(14)),
            ),
            child: const Text('Back up'),
          ),
          TextButton(
            onPressed: _saving ? null : widget.onCancel,
            child: Text(widget.cancelLabel),
          ),
        ],
      ),
    );
  }
}

/// Shows [BackupForm] in a dialog. True if a backup was made.
Future<bool> showBackupDialog(BuildContext context, BackupAccount account,
    {bool isUpdate = false}) async {
  final done = await showDialog<bool>(
    context: context,
    barrierDismissible: false,
    builder: (ctx) => AlertDialog(
      title: Text(isUpdate ? 'Change backup password' : 'Back up your account'),
      content: SingleChildScrollView(
        child: BackupForm(
          account: account,
          cancelLabel: 'Cancel',
          onCancel: () => Navigator.pop(ctx, false),
          onDone: () => Navigator.pop(ctx, true),
        ),
      ),
    ),
  );
  if (done == true && context.mounted) {
    ScaffoldMessenger.of(context)
        .showSnackBar(const SnackBar(content: Text('Account backed up.')));
  }
  return done ?? false;
}

/// Reminder above the chat list while the account has no backup.
class BackupReminder extends StatefulWidget {
  const BackupReminder({super.key, required this.account});

  /// Null while the keys aren't loaded.
  final BackupAccount? Function() account;

  @override
  State<BackupReminder> createState() => _BackupReminderState();
}

class _BackupReminderState extends State<BackupReminder> {
  bool _show = false;
  bool _outdated = false;

  @override
  void initState() {
    super.initState();
    _check();
  }

  Future<void> _check() async {
    final backup = BackupService();
    final show = await backup.shouldRemind();
    final outdated = await backup.needsNewBackup();
    if (!mounted) return;
    setState(() {
      _show = show;
      _outdated = outdated;
    });
  }

  @override
  Widget build(BuildContext context) {
    if (!_show) return const SizedBox.shrink();
    return Container(
      margin: const EdgeInsets.fromLTRB(14, 4, 14, 6),
      padding: const EdgeInsets.fromLTRB(14, 10, 4, 4),
      decoration: BoxDecoration(
        color: AppColors.amber.withAlpha(30),
        borderRadius: BorderRadius.circular(14),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(right: 10),
            child: Text(
              _outdated
                  ? 'Your old backup no longer works. Make a new one, or you '
                      'lose your account if you lose this phone.'
                  : 'Your account is only on this phone. If you lose the '
                      'phone, you lose your account.',
              style: const TextStyle(fontSize: 13, height: 1.4),
            ),
          ),
          Wrap(
            children: [
              TextButton(
                onPressed: () async {
                  final account = widget.account();
                  if (account == null) return;
                  await showBackupDialog(context, account);
                  await _check();
                },
                child: const Text('Back up now'),
              ),
              TextButton(
                onPressed: () async {
                  await BackupService().snoozeReminder(const Duration(days: 7));
                  await _check();
                },
                child: const Text('Later'),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
