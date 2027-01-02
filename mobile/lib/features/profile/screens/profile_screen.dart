import 'dart:io';

import 'package:flutter/material.dart';
import 'package:share_plus/share_plus.dart';
import 'package:bitchat_messenger/core/labels.dart';
import 'package:bitchat_messenger/core/visibility_service.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';
import 'package:bitchat_messenger/core/theme.dart';
import 'package:bitchat_messenger/core/device_permissions.dart';
import 'package:bitchat_messenger/core/widgets/look.dart';
import 'package:bitchat_messenger/core/widgets/peer_avatar.dart';
import 'package:bitchat_messenger/core/widgets/permission_ui.dart';
import 'package:bitchat_messenger/features/chat/services/message_service.dart';
import 'package:bitchat_messenger/features/profile/screens/backup_form.dart';
import 'package:bitchat_messenger/features/profile/services/backup_service.dart';
import 'package:bitchat_messenger/core/server_service.dart';
import 'package:bitchat_messenger/features/profile/services/profile_picture_cache_service.dart';
import 'package:bitchat_messenger/features/contacts/models/contact.dart';
import 'package:bitchat_messenger/features/campfire/screens/ember_shelf_screen.dart';
import 'package:bitchat_messenger/features/profile/screens/delete_account_dialog.dart';
import 'package:bitchat_messenger/features/profile/screens/settings_screen.dart';
import 'package:bitchat_messenger/features/safety/safety_ui.dart';

/// The Profile tab: who I am, and the settings people look for most.
class ProfileScreen extends StatefulWidget {
  final MessageService messageService;
  const ProfileScreen({super.key, required this.messageService});

  @override
  State<ProfileScreen> createState() => _ProfileScreenState();
}

class _ProfileScreenState extends State<ProfileScreen>
    with WidgetsBindingObserver {
  late TextEditingController _usernameController;
  String? _profilePictureUrl;
  String? _localProfilePicturePath;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _usernameController = TextEditingController(text: widget.messageService.username ?? '');
    _loadProfilePicture();
    _checkNotifications();
    _loadBackup();
  }

  bool? _notificationsOff; // null: can't tell
  bool _backupActive = false;
  bool _needsNewBackup = false;

  Future<void> _loadBackup() async {
    final active = await BackupService().isBackupActive();
    final needsNew = await BackupService().needsNewBackup();
    if (!mounted) return;
    setState(() {
      _backupActive = active;
      _needsNewBackup = needsNew;
    });
  }

  Future<void> _checkNotifications() async {
    bool? off;
    try {
      off = await DevicePermissions.instance.notificationsBlocked();
    } catch (_) {} // push isn't set up in this build
    if (mounted) setState(() => _notificationsOff = off);
  }

  Future<void> _openNotifications() async {
    final phone = DevicePermissions.instance;
    _notificationsOff == true
        ? await phone.allowNotifications()
        : await phone.openSettings();
    await _checkNotifications();
  }

  Future<void> _showBackupDialog() async {
    final service = widget.messageService;
    final privateKey = service.privateKey, publicKey = service.publicKey;
    if (privateKey == null || publicKey == null) return;
    await showBackupDialog(
      context,
      (
        privateKey: privateKey,
        publicKey: publicKey,
        name: service.username ?? '',
      ),
      isUpdate: _backupActive,
    );
    await _loadBackup();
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

  /// Back from the phone's settings.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _checkNotifications();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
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

  void _open(Widget screen) =>
      Navigator.push(context, MaterialPageRoute(builder: (_) => screen));

  @override
  Widget build(BuildContext context) {
    final service = widget.messageService;
    final peers = service.peerSettings;
    final pubkey = service.publicKey;
    final shortId = pubkey != null ? Contact.shortIdFor(pubkey) : '——————';
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final muted = isDark ? AppColors.darkTextMuted : AppColors.textMuted;
    final name = _usernameController.text.trim();

    // No blue bar here, so the clock and battery need the page's own contrast.
    return Scaffold(
      body: AnnotatedRegion<SystemUiOverlayStyle>(
        value: isDark ? SystemUiOverlayStyle.light : SystemUiOverlayStyle.dark,
        child: SafeArea(
          child: ListView(
            padding: const EdgeInsets.fromLTRB(14, 16, 14, 24),
            children: [
              Center(
                child: Semantics(
                  button: true,
                  label: 'Change profile picture',
                  child: GestureDetector(
                    onTap: _showProfilePictureOptions,
                    child: Stack(
                      children: [
                        PeerAvatar(
                          name: name,
                          localPath: _localProfilePicturePath,
                          picUrl: _profilePictureUrl,
                          size: 84,
                          bgColor: AppColors.primary,
                        ),
                        Positioned(
                          right: 0,
                          bottom: 0,
                          child: Container(
                            width: 28,
                            height: 28,
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              color: AppColors.primaryDark,
                              border: Border.all(
                                  color: Theme.of(context)
                                      .scaffoldBackgroundColor,
                                  width: 2.5),
                            ),
                            child: const Icon(Icons.camera_alt,
                                size: 13, color: Colors.white),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 6),
              Center(
                child: TextButton.icon(
                  onPressed: _showEditNameDialog,
                  iconAlignment: IconAlignment.end,
                  style: TextButton.styleFrom(
                      foregroundColor:
                          Theme.of(context).colorScheme.onSurface),
                  icon: Icon(Icons.edit, size: 15, color: muted),
                  label: Text(name.isNotEmpty ? name : 'Set your name',
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                          fontSize: 21, fontWeight: FontWeight.w800)),
                ),
              ),
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Flexible(
                    child: TextButton.icon(
                      onPressed: () {
                        Clipboard.setData(ClipboardData(text: '#$shortId'));
                        ScaffoldMessenger.of(context).showSnackBar(
                            const SnackBar(content: Text('ID copied')));
                      },
                      icon: const Icon(Icons.copy, size: 15),
                      label: Text('#$shortId',
                          style: const TextStyle(
                              fontSize: 16,
                              letterSpacing: 1.5,
                              fontWeight: FontWeight.w700)),
                    ),
                  ),
                  Flexible(
                    child: TextButton.icon(
                      onPressed: () => SharePlus.instance.share(ShareParams(
                          text: 'Find me on Reach — my ID is #$shortId')),
                      icon: const Icon(Icons.share_outlined, size: 16),
                      label: const Text('Share'),
                    ),
                  ),
                ],
              ),
              Text(
                'No phone number: your ID is how people find you.',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 12.5, color: muted),
              ),
              const SizedBox(height: 14),
              ListenableBuilder(
                listenable: service.visibility,
                builder: (_, __) {
                  final v = service.visibility;
                  return SettingRow.toggle(
                    icon: Icons.radar,
                    color: AppColors.primary,
                    title: 'Visible on Radar',
                    detail:
                        visibilityText(visible: v.visible, synced: v.synced),
                    value: v.visible,
                    onChanged: v.setVisible,
                  );
                },
              ),
              SettingRow(
                icon: Icons.notifications_outlined,
                color: const Color(0xFF7C3AED),
                title: 'Notifications',
                detail: switch (_notificationsOff) {
                  null => 'Messages and calls',
                  true => 'Off: you won\'t hear about messages and calls',
                  false => 'On for messages and calls',
                },
                trailing: _notificationsOff == true
                    ? const Pill('Turn on', tone: Tone.amber)
                    : null,
                onTap: _openNotifications,
              ),
              ListenableBuilder(
                listenable: peers,
                builder: (_, __) {
                  final mutedChats = peers.muted.length;
                  final blocked = peers.blocked.length;
                  return Column(
                    children: [
                      SettingRow(
                        icon: Icons.notifications_off_outlined,
                        color: const Color(0xFF64748B),
                        title: 'Muted chats',
                        detail: switch (mutedChats) {
                          0 => 'None',
                          1 => '1 chat muted',
                          _ => '$mutedChats chats muted',
                        },
                        onTap: () =>
                            _open(MutedChatsScreen(messageService: service)),
                      ),
                      SettingRow(
                        icon: Icons.key_outlined,
                        color: AppColors.unread,
                        title: 'Key backup',
                        detail: _backupActive
                            ? 'Backed up · tap to redo'
                            : _needsNewBackup
                                ? 'Set a new password'
                                : 'Without it, a lost phone is a lost account',
                        trailing: _backupActive
                            ? const Pill('✓ Done', tone: Tone.green)
                            : const Pill('Not done', tone: Tone.amber),
                        onTap: _showBackupDialog,
                      ),
                      SettingRow(
                        icon: Icons.block,
                        color: AppColors.error,
                        title: 'Blocked people',
                        detail: switch (blocked) {
                          0 => 'Nobody',
                          1 => '1 person',
                          _ => '$blocked people',
                        },
                        onTap: () =>
                            _open(BlockedPeopleScreen(messageService: service)),
                      ),
                    ],
                  );
                },
              ),
              SettingRow(
                icon: Icons.local_fire_department_outlined,
                color: AppColors.fire,
                title: 'Embers',
                detail: 'Moments you kept from campfires',
                onTap: () =>
                    _open(EmberShelfScreen(dbService: service.dbService)),
              ),
              SettingRow(
                icon: Icons.settings_outlined,
                color: const Color(0xFF475569),
                title: 'More settings',
                detail: 'Read receipts, message backup, light or dark, privacy',
                onTap: () => _open(SettingsScreen(messageService: service)),
              ),
              const SizedBox(height: 10),
              OutlinedButton(
                style: OutlinedButton.styleFrom(
                  foregroundColor:
                      isDark ? const Color(0xFFFCA5A5) : const Color(0xFFB91C1C),
                  side: BorderSide(
                      width: 1.5,
                      color: isDark
                          ? const Color(0xFF7F1D1D)
                          : const Color(0xFFF1B4B4)),
                ),
                onPressed: () => showDialog<void>(
                  context: context,
                  barrierDismissible: false,
                  builder: (_) => DeleteAccountDialog(messageService: service),
                ),
                child: const Text('Delete account'),
              ),
            ],
          ),
        ),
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
