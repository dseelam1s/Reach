import 'package:flutter/material.dart';

import 'package:bitchat_messenger/core/theme.dart';

/// Shown when the phone can't hand over the account key. Nothing is deleted:
/// it often works a moment later or after restarting the phone.
class KeyUnreadableScreen extends StatelessWidget {
  const KeyUnreadableScreen(
      {super.key, required this.onRetry, required this.onGiveUp});

  final VoidCallback onRetry;

  /// Restore a backup or make a new account instead.
  final VoidCallback onGiveUp;

  Future<void> _confirmGiveUp(BuildContext context) async {
    final sure = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Use a backup or a new account?'),
        content: const Text(
            'With your number ID and backup password you get this account '
            'back. Without a backup, a new account replaces it for good.'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel')),
          TextButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Continue')),
        ],
      ),
    );
    if (sure == true) onGiveUp();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(28),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Icon(Icons.lock_clock_outlined,
                    size: 56, color: AppColors.primary),
                const SizedBox(height: 20),
                Text('Can\'t open your account right now',
                    textAlign: TextAlign.center,
                    style: Theme.of(context).textTheme.titleLarge),
                const SizedBox(height: 10),
                const Text(
                  'Your phone didn\'t let Reach read your account key. Nothing '
                  'was deleted. Try again, or restart your phone first.',
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 28),
                FilledButton(
                    onPressed: onRetry, child: const Text('Try again')),
                const SizedBox(height: 8),
                TextButton(
                  onPressed: () => _confirmGiveUp(context),
                  child: const Text('Use a backup or a new account'),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
