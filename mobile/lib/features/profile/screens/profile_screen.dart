import 'dart:io';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/foundation.dart' show kDebugMode;
import 'package:flutter/material.dart';
import 'package:share_plus/share_plus.dart';
import 'package:bitchat_messenger/core/labels.dart';
import 'package:bitchat_messenger/core/demo_data.dart';
import 'package:bitchat_messenger/core/read_receipts.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';
import 'package:bitchat_messenger/core/theme.dart';
import 'package:bitchat_messenger/core/widgets/permission_ui.dart';
import 'package:bitchat_messenger/main.dart' show themeNotifier;
import 'package:bitchat_messenger/features/chat/services/message_service.dart';
import 'package:bitchat_messenger/features/profile/screens/backup_form.dart';
import 'package:bitchat_messenger/features/profile/services/backup_service.dart';
import 'package:bitchat_messenger/features/chat/services/message_backup_service.dart';
import 'package:bitchat_messenger/core/server_service.dart';
import 'package:bitchat_messenger/features/profile/services/profile_picture_cache_service.dart';
import 'package:bitchat_messenger/features/contacts/models/contact.dart';
import 'package:bitchat_messenger/features/campfire/screens/ember_shelf_screen.dart';
import 'package:bitchat_messenger/features/profile/screens/delete_account_dialog.dart';
import 'package:bitchat_messenger/features/safety/safety_ui.dart';

// ── Profile Screen (Tab: Me) ──────────────────────────────────────────────────

/// What the visibility switch means right now.
String visibilityText({required bool visible, required bool synced}) {
  final radar = visible
      ? 'People can find you on the radar'
      : 'You\'re hidden from the radar';
  if (!synced) return '$radar. Search changes once you\'re online.';
  return visible
      ? '$radar and by search.'
      : '$radar and search. People you chat with can still reach you.';
}

class ProfileScreen extends StatefulWidget {
  final MessageService messageService;
  const ProfileScreen({super.key, required this.messageService});

  @override
  State<ProfileScreen> createState() => _ProfileScreenState();
}

class _ProfileScreenState extends State<ProfileScreen> {
  late TextEditingController _usernameController;
  String? _profilePictureUrl;
  String? _localProfilePicturePath;

  @override
  void initState() {
    super.initState();
    _usernameController = TextEditingController(text: widget.messageService.username ?? '');
    _loadProfilePicture();
  }

  Future<void> _loadProfilePicture() async {
    final pubkey = widget.messageService.publicKey;
    if (pubkey == null) return;
    final cached = await ProfilePictureCacheService().localPath(pubkey);
    if (cached != null && mounted) setState(() => _localProfilePicturePath = cached);

    final result = await ServerService().getMyProfile();
    final url = result?['profile_picture_url'] as String?;
    if (url != null && url.isNotEmpty && mounted) {
      setState(() => _profilePictureUrl = url);
      final localPath = await ProfilePictureCacheService().download(pubkey, url);
      if (localPath != null && mounted) setState(() => _localProfilePicturePath = localPath);
    }
  }

  @override
  void dispose() {
    _usernameController.dispose();
    super.dispose();
  }

  Future<void> _showEditNameDialog() async {
    final name = await showDialog<String>(
      context: context,
      builder: (_) => EditNameDialog(name: _usernameController.text),
    );
    if (name == null || !mounted) return;
    setState(() => _usernameController.text = name);
    await widget.messageService.setUsername(name);
  }

  Future<void> _showProfilePictureOptions() async {
    final result = await showModalBottomSheet<Object>(
      context: context,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(16))),
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const SizedBox(height: 8),
            Container(width: 36, height: 4, decoration: BoxDecoration(color: AppColors.divider, borderRadius: BorderRadius.circular(2))),
            const SizedBox(height: 16),
            ListTile(
              leading: const Icon(Icons.photo_library_outlined),
              title: const Text('Choose from gallery'),
              onTap: () => Navigator.pop(ctx, ImageSource.gallery),
            ),
            ListTile(
              leading: const Icon(Icons.camera_alt_outlined),
              title: const Text('Take a photo'),
              onTap: () => Navigator.pop(ctx, ImageSource.camera),
            ),
            if (_profilePictureUrl != null)
              ListTile(
                leading: const Icon(Icons.delete_outline, color: AppColors.error),
                title: const Text('Remove photo', style: TextStyle(color: AppColors.error)),
                onTap: () => Navigator.pop(ctx, '_remove'),
              ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
    if (!mounted) return;
    if (result == '_remove') { await _removeProfilePicture(); return; }
    if (result is! ImageSource) return;
    await _pickAndUpload(result);
  }

  Future<void> _pickAndUpload(ImageSource source) async {
    final picked = await pickImage(context, source: source, maxSize: 512, quality: 85);
    if (picked == null || !mounted) return;

    ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
      content: Row(children: [
        SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white)),
        SizedBox(width: 12),
        Text('Uploading photo...'),
      ]),
      duration: Duration(days: 1),
    ));

    try {
      final url = await ServerService().uploadProfilePicture(File(picked.path));
      if (!mounted) return;
      ScaffoldMessenger.of(context).hideCurrentSnackBar();
      final saved = await ServerService().updateProfile(profilePictureUrl: url);
      if (!mounted) return;
      if (!saved) throw Exception('not saved');
      setState(() => _profilePictureUrl = url);
      widget.messageService.setProfilePictureUrl(url);
      final pubkey = widget.messageService.publicKey;
      if (pubkey != null) {
        final localPath = await ProfilePictureCacheService().download(pubkey, url);
        if (localPath != null && mounted) setState(() => _localProfilePicturePath = localPath);
      }
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Profile picture updated')));
    } on ServerUploadException catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).hideCurrentSnackBar();
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Upload failed — ${e.message}'), duration: const Duration(seconds: 5)));
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).hideCurrentSnackBar();
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Upload failed')));
    }
  }

  Future<void> _removeProfilePicture() async {
    final removed = await ServerService().updateProfile(profilePictureUrl: '');
    if (!removed) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
            content: Text('Photo not removed. Check your connection and try again.')));
      }
      return;
    }
    widget.messageService.setProfilePictureUrl(null);
    final pubkey = widget.messageService.publicKey;
    if (pubkey != null) await ProfilePictureCacheService().delete(pubkey);
    if (mounted) setState(() { _profilePictureUrl = null; _localProfilePicturePath = null; });
  }

  String _initials() {
    final parts = _usernameController.text
        .split(' ')
        .where((p) => p.isNotEmpty)
        .toList();
    if (parts.length >= 2) return nameInitial(parts[0]) + nameInitial(parts[1]);
    return parts.isEmpty
        ? '?'
        : parts[0].characters.take(2).toString().toUpperCase();
  }

  @override
  Widget build(BuildContext context) {
    final pubkey = widget.messageService.publicKey;
    final shortId = pubkey != null ? Contact.shortIdFor(pubkey) : '——————';
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final cs = Theme.of(context).colorScheme;
    final displayName = _usernameController.text.trim();

    return Scaffold(
      body: CustomScrollView(
        slivers: [
          // ── Instagram-style sticky header ──────────────────────────────
          SliverAppBar(
            backgroundColor: Theme.of(context).scaffoldBackgroundColor,
            surfaceTintColor: Colors.transparent,
            iconTheme: IconThemeData(color: cs.onSurface),
            actionsIconTheme: IconThemeData(color: cs.onSurface),
            pinned: true,
            elevation: 0,
            scrolledUnderElevation: 0,
            centerTitle: false,
            title: Text(
              displayName.isNotEmpty ? displayName : 'Me',
              style: TextStyle(
                  fontWeight: FontWeight.w700,
                  fontSize: 17,
                  color: cs.onSurface),
            ),
            actions: [
              IconButton(
                icon: const Icon(Icons.settings_outlined, size: 24),
                onPressed: () => Navigator.push(
                  context,
                  MaterialPageRoute(
                    builder: (_) => _SettingsScreen(messageService: widget.messageService),
                  ),
                ),
              ),
              const SizedBox(width: 4),
            ],
          ),

          SliverToBoxAdapter(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [

                // ── Identity — calm, centered ───────────────────────────────────
                Center(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(24, 20, 24, 8),
                    child: Column(
                      children: [
                        GestureDetector(
                          onTap: _showProfilePictureOptions,
                          child: Stack(
                            children: [
                              Container(
                                width: 96, height: 96,
                                decoration: BoxDecoration(
                                  shape: BoxShape.circle,
                                  color: isDark ? AppColors.darkCard : AppColors.card,
                                  border: Border.all(color: AppColors.primary.withAlpha(60), width: 2),
                                ),
                                clipBehavior: Clip.antiAlias,
                                child: _localProfilePicturePath != null
                                    ? Image.file(File(_localProfilePicturePath!), fit: BoxFit.cover)
                                    : _profilePictureUrl != null && _profilePictureUrl!.isNotEmpty
                                        ? CachedNetworkImage(
                                            imageUrl: _profilePictureUrl!,
                                            fit: BoxFit.cover,
                                            errorWidget: (_, __, ___) => _initialsWidget(),
                                          )
                                        : _initialsWidget(),
                              ),
                              Positioned(
                                right: 2, bottom: 2,
                                child: Container(
                                  width: 28, height: 28,
                                  decoration: BoxDecoration(
                                    shape: BoxShape.circle,
                                    color: AppColors.primary,
                                    border: Border.all(color: cs.surface, width: 2),
                                  ),
                                  child: const Icon(Icons.camera_alt, size: 14, color: Colors.white),
                                ),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(height: 14),
                        GestureDetector(
                          onTap: _showEditNameDialog,
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                displayName.isNotEmpty ? displayName : 'Set your name',
                                style: TextStyle(
                                  fontSize: 22,
                                  fontWeight: FontWeight.w800,
                                  letterSpacing: -0.3,
                                  color: displayName.isNotEmpty ? cs.onSurface : AppColors.textMuted,
                                ),
                              ),
                              const SizedBox(width: 6),
                              Icon(Icons.edit, size: 15, color: AppColors.textMuted.withAlpha(160)),
                            ],
                          ),
                        ),
                        const SizedBox(height: 12),
                        // Short ID chip + share — the key you hand to people
                        Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            GestureDetector(
                              onTap: () {
                                Clipboard.setData(ClipboardData(text: '#$shortId'));
                                ScaffoldMessenger.of(context).showSnackBar(
                                  const SnackBar(content: Text('ID copied'), duration: Duration(seconds: 2)),
                                );
                              },
                              child: Container(
                                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                                decoration: BoxDecoration(
                                  color: isDark ? AppColors.darkCard : AppColors.card,
                                  borderRadius: BorderRadius.circular(12),
                                ),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Text(
                                      '#$shortId',
                                      style: TextStyle(
                                        fontSize: 17,
                                        fontWeight: FontWeight.w800,
                                        letterSpacing: 2,
                                        color: cs.onSurface,
                                      ),
                                    ),
                                    const SizedBox(width: 8),
                                    const Icon(Icons.copy, size: 15, color: AppColors.textMuted),
                                  ],
                                ),
                              ),
                            ),
                            const SizedBox(width: 8),
                            GestureDetector(
                              onTap: () {
                                SharePlus.instance.share(ShareParams(
                                  text: 'Find me on Reach — my ID is #$shortId',
                                ));
                              },
                              child: Container(
                                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                                decoration: BoxDecoration(
                                  color: AppColors.primary,
                                  borderRadius: BorderRadius.circular(12),
                                ),
                                child: const Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Icon(Icons.share_outlined, size: 15, color: Colors.white),
                                    SizedBox(width: 6),
                                    Text('Share',
                                        style: TextStyle(
                                            color: Colors.white,
                                            fontWeight: FontWeight.w700,
                                            fontSize: 13.5)),
                                  ],
                                ),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 8),
                        const Text(
                          'No phone number — your ID is how people find you.',
                          style: TextStyle(fontSize: 12, color: AppColors.textMuted),
                        ),
                        const SizedBox(height: 12),
                      ],
                    ),
                  ),
                ),

                // ── Visibility ─────────────────────────────────────────────
                _sectionHeader('Visibility'),
                _settingsCard(
                  isDark: isDark,
                  children: [
                    ListenableBuilder(
                      listenable: widget.messageService.visibility,
                      builder: (_, __) {
                        final v = widget.messageService.visibility;
                        return _switchRow(
                          icon: Icons.radar_outlined,
                          label: 'Visible to others',
                          subtitle: visibilityText(
                              visible: v.visible, synced: v.synced),
                          value: v.visible,
                          onChanged: v.setVisible,
                        );
                      },
                    ),
                  ],
                ),

                const SizedBox(height: 20),

                // ── More section ───────────────────────────────────────────
                _sectionHeader('More'),
                _settingsCard(
                  isDark: isDark,
                  children: [
                    _navRow(
                      icon: Icons.settings_outlined,
                      label: 'Settings',
                      isDark: isDark,
                      onTap: () => Navigator.push(
                        context,
                        MaterialPageRoute(
                          builder: (_) => _SettingsScreen(messageService: widget.messageService),
                        ),
                      ),
                    ),
                    _cardDivider(),
                    _navRow(
                      icon: Icons.local_fire_department_outlined,
                      label: 'Embers',
                      isDark: isDark,
                      onTap: () => Navigator.push(
                        context,
                        MaterialPageRoute(
                          builder: (_) => EmberShelfScreen(
                              dbService: widget.messageService.dbService),
                        ),
                      ),
                    ),
                    _cardDivider(),
                    _navRow(
                      icon: Icons.privacy_tip_outlined,
                      label: 'Privacy Policy',
                      isDark: isDark,
                      onTap: () => _showPrivacyPolicy(context),
                    ),
                  ],
                ),

                const SizedBox(height: 32),
                Center(
                  child: Text(
                    'v1.0.0',
                    style: TextStyle(fontSize: 11, color: AppColors.textMuted.withAlpha(80)),
                  ),
                ),
                const SizedBox(height: 24),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _sectionHeader(String title) => Padding(
    padding: const EdgeInsets.fromLTRB(22, 4, 16, 10),
    child: Text(
      title.toUpperCase(),
      style: const TextStyle(
        fontSize: 11,
        fontWeight: FontWeight.w800,
        letterSpacing: 1.4,
        color: AppColors.textMuted,
      ),
    ),
  );

  Widget _settingsCard({required bool isDark, required List<Widget> children}) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 16),
    child: Container(
      decoration: BoxDecoration(
        color: isDark ? AppColors.darkCard : AppColors.card,
        borderRadius: BorderRadius.circular(20),
        boxShadow: isDark
            ? null
            : AppDepth.soft(AppColors.primary, opacity: 0.05),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(children: children),
    ),
  );

  Widget _cardDivider() => const Padding(
    padding: EdgeInsets.only(left: 61),
    child: Divider(height: 1, thickness: 0.5),
  );

  Widget _switchRow({
    required IconData icon,
    required String label,
    required String subtitle,
    required bool value,
    ValueChanged<bool>? onChanged,
  }) =>
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
        child: Row(
          children: [
            Icon(icon, size: 20, color: AppColors.textMuted),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(label, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w500)),
                  Text(
                    subtitle,
                    style: const TextStyle(fontSize: 12, color: AppColors.textMuted),
                  ),
                ],
              ),
            ),
            Switch(
              value: value,
              onChanged: onChanged,
            ),
          ],
        ),
      );

  Widget _navRow({
    required IconData icon,
    required String label,
    required bool isDark,
    required VoidCallback onTap,
  }) =>
      InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(12),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          child: Row(
            children: [
              // Tinted icon chip — bare grey glyphs are the settings-screen
              // equivalent of a flat avatar.
              Container(
                width: 34,
                height: 34,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: AppColors.primary.withValues(alpha: isDark ? 0.20 : 0.10),
                  borderRadius: BorderRadius.circular(11),
                ),
                child: Icon(icon, size: 18, color: AppColors.primary),
              ),
              const SizedBox(width: 13),
              Expanded(
                child: Text(label,
                    style: const TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w600,
                        letterSpacing: -0.2)),
              ),
              Icon(Icons.chevron_right_rounded,
                  size: 20, color: AppColors.textMuted),
            ],
          ),
        ),
      );

  Widget _initialsWidget() => Center(
    child: Text(
      _initials(),
      style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w700, color: AppColors.textMuted),
    ),
  );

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

/// Asks for a new display name, with the same rules as at sign-up.
class EditNameDialog extends StatefulWidget {
  const EditNameDialog({super.key, required this.name});
  final String name;

  @override
  State<EditNameDialog> createState() => _EditNameDialogState();
}

class _EditNameDialogState extends State<EditNameDialog> {
  late final _name = TextEditingController(text: widget.name);
  String? _error;

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  void _save() {
    final problem = nameProblem(_name.text);
    if (problem != null) {
      setState(() => _error = problem);
    } else {
      Navigator.pop(context, _name.text.trim());
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: const Text('Edit name'),
        content: TextField(
          controller: _name,
          autofocus: true,
          maxLength: maxNameLength,
          textCapitalization: TextCapitalization.words,
          decoration: InputDecoration(
              hintText: 'Your name', errorText: _error, counterText: ''),
          onChanged: (_) {
            if (_error != null) setState(() => _error = null);
          },
          onEditingComplete: _save, // keeps the keyboard open on a mistake
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Cancel')),
          TextButton(onPressed: _save, child: const Text('Save')),
        ],
      );
}

// ── Combined Settings Screen ──────────────────────────────────────────────────

class _SettingsScreen extends StatefulWidget {
  final MessageService messageService;
  const _SettingsScreen({required this.messageService});

  @override
  State<_SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<_SettingsScreen> {
  bool _backupActive = false;
  bool _needsNewBackup = false;
  String? _lastMessageBackup;

  @override
  void initState() {
    super.initState();
    BackupService().needsNewBackup().then((v) {
      if (mounted) setState(() => _needsNewBackup = v);
    });
    BackupService().isBackupActive().then((v) {
      if (mounted) setState(() => _backupActive = v);
    });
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
              decoration: BoxDecoration(color: AppColors.inputBg, borderRadius: BorderRadius.circular(8)),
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

  Future<void> _showBackupDialog({required bool isUpdate}) async {
    final privateKey = widget.messageService.privateKey;
    final publicKey = widget.messageService.publicKey;
    if (privateKey == null || publicKey == null) return;
    final done = await showBackupDialog(
      context,
      (
        privateKey: privateKey,
        publicKey: publicKey,
        name: widget.messageService.username ?? '',
      ),
      isUpdate: isUpdate,
    );
    if (done && mounted) {
      setState(() {
        _backupActive = true;
        _needsNewBackup = false;
      });
    }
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
    return Scaffold(
      appBar: AppBar(title: const Text('Settings')),
      body: ListView(
        children: [
          const SizedBox(height: 16),

          // ── Account ──────────────────────────────────────────────────────
          _sectionLabel('ACCOUNT'),
          _tile(Icons.key_outlined, 'Public Key', onTap: _showPublicKeyDialog),
          const Divider(height: 1, indent: 20),
          _tile(
            _backupActive ? Icons.cloud_done_outlined : Icons.cloud_off_outlined,
            _needsNewBackup ? 'Key Backup: set a new password' : 'Key Backup',
            trailing: _backupActive
                ? const Icon(Icons.check_circle, size: 16, color: AppColors.online)
                : const Icon(Icons.warning_amber_rounded, size: 16, color: Colors.amber),
            onTap: () => _showBackupDialog(isUpdate: _backupActive),
          ),
          const Divider(height: 1, indent: 20),
          _tile(Icons.block, 'Blocked People', onTap: () => Navigator.push(
                context,
                MaterialPageRoute(
                  builder: (_) => BlockedPeopleScreen(
                      messageService: widget.messageService),
                ),
              )),
          const Divider(height: 1, indent: 20),
          _tile(Icons.delete_forever_outlined, 'Delete Account',
              onTap: () => showDialog<void>(
                    context: context,
                    barrierDismissible: false,
                    builder: (_) => DeleteAccountDialog(
                        messageService: widget.messageService),
                  )),

          const SizedBox(height: 24),

          // ── Messaging ─────────────────────────────────────────────────────
          // Relay range (mesh TTL) slider removed — an engineer's knob users
          // can't reason about; the default in AppConstants applies.
          _sectionLabel('MESSAGING'),
          _tile(Icons.cloud_upload_outlined, 'Back Up Messages Now',
              subtitle: _lastMessageBackup,
              onTap: _backupMessagesNow),
          const Divider(height: 1, indent: 20),
          _tile(Icons.network_check_outlined, 'Test Connection', onTap: _testConnection),
          const Divider(height: 1, indent: 20),
          ValueListenableBuilder(
            valueListenable: ReadReceipts.enabled,
            builder: (_, on, __) => SwitchListTile(
              contentPadding: const EdgeInsets.symmetric(horizontal: 20),
              secondary: const Icon(Icons.done_all,
                  size: 22, color: AppColors.textMuted),
              title: const Text('Read receipts',
                  style: TextStyle(fontSize: 15, fontWeight: FontWeight.w500)),
              subtitle: const Text(
                  'If off, others don\'t see when you read their messages, and '
                  'you don\'t see when they read yours',
                  style: TextStyle(fontSize: 12, color: AppColors.textMuted)),
              value: on,
              onChanged: ReadReceipts.set,
            ),
          ),

          if (kDebugMode) ...[
            const SizedBox(height: 24),
            _sectionLabel('DEVELOPER'),
            _tile(Icons.auto_awesome_outlined, 'Load demo data', onTap: () async {
              final myPubkey = widget.messageService.publicKey ?? '';
              await DemoData.seed(widget.messageService.dbService, myPubkey);
              if (context.mounted) {
                ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(content: Text('Demo data loaded — reopen Chats')));
              }
            }),
            const Divider(height: 1, indent: 20),
            _tile(Icons.cleaning_services_outlined, 'Clear demo data', onTap: () async {
              await DemoData.clear(widget.messageService.dbService);
              if (context.mounted) {
                ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(content: Text('Demo data cleared')));
              }
            }),
          ],

          const SizedBox(height: 24),

          // ── Appearance ────────────────────────────────────────────────────
          _sectionLabel('APPEARANCE'),
          ListenableBuilder(
            listenable: themeNotifier,
            builder: (_, __) => Column(
              children: [
                _themeRow(Icons.light_mode_outlined, 'Light', ThemeMode.light),
                const Divider(height: 1, indent: 20),
                _themeRow(Icons.dark_mode_outlined, 'Dark', ThemeMode.dark),
                const Divider(height: 1, indent: 20),
                _themeRow(Icons.brightness_auto_outlined, 'System default', ThemeMode.system),
              ],
            ),
          ),

          const SizedBox(height: 32),
        ],
      ),
    );
  }

  Widget _sectionLabel(String text) => Padding(
    padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
    child: Text(
      text,
      style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: AppColors.textMuted.withAlpha(150), letterSpacing: 1.5),
    ),
  );

  Widget _tile(IconData icon, String title, {String? subtitle, Widget? trailing, VoidCallback? onTap}) => ListTile(
    contentPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 2),
    leading: Icon(icon, size: 22, color: AppColors.textMuted),
    title: Text(title, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w500)),
    subtitle: subtitle == null
        ? null
        : Text(subtitle, style: const TextStyle(fontSize: 12, color: AppColors.textMuted)),
    trailing: trailing ?? const Icon(Icons.chevron_right, size: 18, color: AppColors.textMuted),
    onTap: onTap,
  );

  Widget _themeRow(IconData icon, String title, ThemeMode value) {
    final sel = themeNotifier.mode == value;
    // Selected state must read on both grounds — this used the light-theme
    // ink constant, which vanished in dark mode.
    final selColor = AppColors.primary;
    return ListTile(
      contentPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 2),
      leading: Icon(icon, size: 22, color: sel ? selColor : AppColors.textMuted),
      title: Text(title,
          style: TextStyle(
              fontSize: 15,
              fontWeight: sel ? FontWeight.w700 : FontWeight.w500,
              color: sel ? selColor : null)),
      trailing: sel ? Icon(Icons.check_rounded, size: 20, color: selColor) : null,
      onTap: () {
        if (value == ThemeMode.dark) themeNotifier.setDark();
        else if (value == ThemeMode.light) themeNotifier.setLight();
        else themeNotifier.setSystem();
      },
    );
  }
}
