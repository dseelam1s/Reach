import 'package:flutter/foundation.dart' show kDebugMode;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:bitchat_messenger/core/demo_data.dart';
import 'package:bitchat_messenger/core/read_receipts.dart';
import 'package:bitchat_messenger/core/server_service.dart';
import 'package:bitchat_messenger/core/theme.dart';
import 'package:bitchat_messenger/core/widgets/look.dart';
import 'package:bitchat_messenger/features/chat/services/message_backup_service.dart';
import 'package:bitchat_messenger/features/chat/services/message_service.dart';
import 'package:bitchat_messenger/main.dart' show themeNotifier;

/// Profile → More settings.
class SettingsScreen extends StatefulWidget {
  final MessageService messageService;
  const SettingsScreen({super.key, required this.messageService});

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  String? _lastMessageBackup;

  @override
  void initState() {
    super.initState();
    _loadLastMessageBackup();
  }

  Future<void> _loadLastMessageBackup() async {
    final at = await MessageBackupService().lastBackup();
    if (!mounted) return;
    String two(int n) => n.toString().padLeft(2, '0');
    setState(() => _lastMessageBackup = at == null
        ? 'Not backed up yet'
        : 'Last backup: ${at.year}-${two(at.month)}-${two(at.day)} '
            '${two(at.hour)}:${two(at.minute)}');
  }

  void _showPublicKeyDialog() {
    final pubkey = widget.messageService.publicKey ?? 'Not generated';
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Public Key'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text(
              'Your 64-character identity. Share it so others can message you directly.',
              style: TextStyle(fontSize: 12, color: AppColors.textMuted),
            ),
            const SizedBox(height: 14),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(color: Theme.of(ctx).inputDecorationTheme.fillColor, borderRadius: BorderRadius.circular(8)),
              child: SelectableText(pubkey, style: const TextStyle(fontSize: 11, fontFamily: 'monospace', height: 1.6)),
            ),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Close')),
          TextButton(
            onPressed: () {
              Clipboard.setData(ClipboardData(text: pubkey));
              Navigator.pop(ctx);
              ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Public key copied')));
            },
            child: const Text('Copy'),
          ),
        ],
      ),
    );
  }

  Future<void> _backupMessagesNow() async {
    final messenger = ScaffoldMessenger.of(context);
    final privateKey = widget.messageService.privateKey;
    final publicKey = widget.messageService.publicKey;
    if (privateKey == null || publicKey == null) return;
    messenger.showSnackBar(const SnackBar(
      content: Text('Backing up messages…'),
      duration: Duration(minutes: 3), // hidden when it is done
    ));
    final ok = await MessageBackupService().backupNow(
      dbService: widget.messageService.dbService,
      privateKey: privateKey,
      publicKey: publicKey,
    );
    if (!mounted) return;
    _loadLastMessageBackup();
    messenger.hideCurrentSnackBar();
    messenger.showSnackBar(SnackBar(
      content: Text(ok
          ? 'Messages backed up — encrypted, only you can read them'
          : 'Backup failed — check your connection and try again'),
    ));
  }

  Future<void> _testConnection() async {
    final messenger = ScaffoldMessenger.of(context);
    messenger.showSnackBar(const SnackBar(
      content: Row(children: [
        SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white)),
        SizedBox(width: 12),
        Text('Checking server...'),
      ]),
      duration: Duration(seconds: 10),
    ));
    final ok = await ServerService().ping();
    if (!mounted) return;
    final wsConnected = widget.messageService.isSignalingConnected;
    messenger.hideCurrentSnackBar();
    final String msg;
    final Color color;
    if (!ok) {
      msg = 'Server unreachable — check your internet connection';
      color = Colors.red[700]!;
    } else if (!wsConnected) {
      msg = 'Server reachable but real-time connection not ready yet';
      color = Colors.orange[700]!;
    } else {
      msg = 'Server reachable and real-time connection active';
      color = Colors.green[700]!;
    }
    messenger.showSnackBar(SnackBar(content: Text(msg), backgroundColor: color, duration: const Duration(seconds: 4)));
  }

  @override
  Widget build(BuildContext context) {
    final service = widget.messageService;
    const grey = Color(0xFF64748B);
    return Scaffold(
      appBar: AppBar(title: const Text('More settings')),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(14, 14, 14, 32),
        children: [
          ValueListenableBuilder(
            valueListenable: ReadReceipts.enabled,
            builder: (_, on, __) => SettingRow.toggle(
              icon: Icons.done_all,
              color: AppColors.primary,
              title: 'Read receipts',
              detail: 'If off, others don\'t see when you read their messages, '
                  'and you don\'t see when they read yours',
              value: on,
              onChanged: ReadReceipts.set,
            ),
          ),
          SettingRow(
            icon: Icons.cloud_upload_outlined,
            color: AppColors.unread,
            title: 'Back up messages now',
            detail: _lastMessageBackup,
            onTap: _backupMessagesNow,
          ),
          ListenableBuilder(
            listenable: themeNotifier,
            builder: (context, _) => SettingRow(
              icon: Icons.brightness_6_outlined,
              color: const Color(0xFF7C3AED),
              title: 'Light or dark',
              detail: _themes[themeNotifier.mode]!.$1,
              onTap: _pickTheme,
            ),
          ),
          SettingRow(
            icon: Icons.fingerprint,
            color: grey,
            title: 'Public key',
            detail: 'Your full identity, 64 characters',
            onTap: _showPublicKeyDialog,
          ),
          SettingRow(
            icon: Icons.network_check,
            color: grey,
            title: 'Test connection',
            detail: 'Is the Reach server reachable?',
            onTap: _testConnection,
          ),
          SettingRow(
            icon: Icons.privacy_tip_outlined,
            color: grey,
            title: 'Privacy policy',
            onTap: () => _showPrivacyPolicy(context),
          ),
          if (kDebugMode) ...[
            SettingRow(
              icon: Icons.auto_awesome_outlined,
              color: grey,
              title: 'Load demo data',
              detail: 'Only in test builds',
              onTap: () async {
                await DemoData.seed(service.dbService, service.publicKey ?? '');
                if (!context.mounted) return;
                ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
                    content: Text('Demo data loaded — reopen Chats')));
              },
            ),
            SettingRow(
              icon: Icons.cleaning_services_outlined,
              color: grey,
              title: 'Clear demo data',
              detail: 'Only in test builds',
              onTap: () async {
                await DemoData.clear(service.dbService);
                if (!context.mounted) return;
                ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(content: Text('Demo data cleared')));
              },
            ),
          ],
          const SizedBox(height: 14),
          Text('Reach 1.0.0',
              textAlign: TextAlign.center,
              style: TextStyle(
                  fontSize: 12,
                  color: Theme.of(context).brightness == Brightness.dark
                      ? AppColors.darkTextMuted
                      : AppColors.textMuted)),
        ],
      ),
    );
  }

  static const _themes = {
    ThemeMode.system: ('Same as the phone', Icons.brightness_auto_outlined),
    ThemeMode.light: ('Light', Icons.light_mode_outlined),
    ThemeMode.dark: ('Dark', Icons.dark_mode_outlined),
  };

  Future<void> _pickTheme() async {
    final mode = await showModalBottomSheet<ThemeMode>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const SizedBox(height: 12),
            for (final MapEntry(:key, value: (label, icon)) in _themes.entries)
              ListTile(
                leading: Icon(icon),
                title: Text(label),
                trailing: themeNotifier.mode == key
                    ? const Icon(Icons.check_rounded)
                    : null,
                onTap: () => Navigator.pop(ctx, key),
              ),
          ],
        ),
      ),
    );
    switch (mode) {
      case ThemeMode.light:
        themeNotifier.setLight();
      case ThemeMode.dark:
        themeNotifier.setDark();
      case ThemeMode.system:
        themeNotifier.setSystem();
      case null:
    }
  }

  void _showPrivacyPolicy(BuildContext context) {
    showDialog(
      context: context,
      builder: (_) => AlertDialog(
        title: const Text('Privacy Policy'),
        content: const SingleChildScrollView(
          child: Text(
            'Reach is a decentralized, end-to-end encrypted messaging app.\n\n'
            'Data We Collect:\n'
            '• Your keypair is generated on-device and never sent to any server in plaintext.\n'
            '• Messages are encrypted on-device before transmission.\n'
            '• If you enable key backup, your encrypted private key is stored on our server. Only you can decrypt it with your password.\n'
            '• Firebase may collect crash diagnostics if enabled.\n\n'
            'Data We Do Not Collect:\n'
            '• We do not collect your phone number, email, or real name.\n'
            '• We cannot read your messages.\n'
            '• We do not sell or share your data with third parties.\n\n'
            'Permissions:\n'
            '• Bluetooth: Required for offline peer-to-peer messaging.\n'
            '• Location: Required on Android for Bluetooth scanning.\n'
            '• Notifications: For incoming message and call alerts.\n'
            '• Camera/Photos: For photos you send and your profile picture.\n'
            '• Microphone: For calls and voice messages.\n\n'
            'By using Reach you agree to these terms.',
            style: TextStyle(fontSize: 13, height: 1.5),
          ),
        ),
        actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('Close'))],
      ),
    );
  }
}
