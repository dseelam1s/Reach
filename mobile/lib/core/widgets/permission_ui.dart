import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:bitchat_messenger/core/device_permissions.dart';
import 'package:bitchat_messenger/core/theme.dart';

/// Says what is switched off and offers the system settings.
Future<void> _showSettingsDialog(
    BuildContext context, String title, String text) async {
  final open = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(title),
      content: Text(text),
      actions: [
        TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Not now')),
        TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Open Settings')),
      ],
    ),
  );
  if (open == true) await DevicePermissions.instance.openSettings();
}

/// True if Reach may use the microphone. Asks, and explains when it's blocked.
Future<bool> ensureMicrophone(BuildContext context) async {
  final mic = await DevicePermissions.instance.microphone();
  if (!mic.allowed && mic.needsSettings && context.mounted) {
    await _showSettingsDialog(context, 'Microphone is off',
        'Reach needs the microphone for voice notes and calls. Turn it on in Settings.');
  }
  return mic.allowed;
}

/// True if a call can start: microphone, plus the camera for video.
Future<bool> ensureCallAccess(BuildContext context,
    {required bool video}) async {
  if (!await ensureMicrophone(context)) return false;
  if (!video) return true;
  final camera = await DevicePermissions.instance.camera();
  if (!camera.allowed && camera.needsSettings && context.mounted) {
    await _showSettingsDialog(context, 'Camera is off',
        'Reach needs the camera for video calls. Turn it on in Settings, or make a voice call.');
  }
  return camera.allowed;
}

/// Picks an image; explains if the camera or photos are blocked.
Future<XFile?> pickImage(
  BuildContext context, {
  required ImageSource source,
  required double maxSize,
  required int quality,
}) async {
  try {
    return await ImagePicker().pickImage(
      source: source,
      maxWidth: maxSize,
      maxHeight: maxSize,
      imageQuality: quality,
    );
  } on PlatformException catch (e) {
    if (!context.mounted) return null;
    if (e.code.startsWith('camera_access')) {
      await _showSettingsDialog(context, 'Camera is off',
          'Reach needs the camera to take a photo. Turn it on in Settings.');
    } else if (e.code.startsWith('photo_access')) {
      await _showSettingsDialog(context, 'Photos are off',
          'Reach needs access to your photos to send one. Turn it on in Settings.');
    } else {
      ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Couldn\'t open that photo.')));
    }
    return null;
  }
}

/// Re-checks when the user comes back from Settings or a system prompt.
mixin _RecheckOnResume<T extends StatefulWidget> on State<T> {
  late final AppLifecycleListener _lifecycle;

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(onResume: check);
    check();
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    super.dispose();
  }

  Future<void> check();
}

/// Explains why nobody nearby can be found, or shows [ready] if all is well.
class NearbyStatus extends StatefulWidget {
  const NearbyStatus({super.key, required this.ready});
  final Widget ready;

  @override
  State<NearbyStatus> createState() => _NearbyStatusState();
}

class _NearbyStatusState extends State<NearbyStatus> with _RecheckOnResume {
  NearbyProblem? _problem;
  StreamSubscription<void>? _radio;

  @override
  void initState() {
    super.initState();
    _radio = DevicePermissions.instance.radioChanges
        .listen((_) => check(), onError: (_) {});
  }

  @override
  void dispose() {
    _radio?.cancel();
    super.dispose();
  }

  @override
  Future<void> check() async {
    NearbyProblem? problem;
    try {
      problem = await DevicePermissions.instance.nearbyProblem();
    } catch (_) {} // can't tell, so don't claim anything is wrong
    if (mounted) setState(() => _problem = problem);
  }

  @override
  Widget build(BuildContext context) {
    final phone = DevicePermissions.instance;
    return switch (_problem) {
      null => widget.ready,
      NearbyProblem.permission => _Notice(
          icon: Icons.bluetooth_disabled,
          text: 'Radar can\'t see anyone: Reach isn\'t allowed to look for '
              'nearby phones. Your location is never read or shared.',
          action: 'Allow',
          onAction: () async {
            await phone.allowNearby();
            await check();
          },
        ),
      NearbyProblem.bluetoothOff => _Notice(
          icon: Icons.bluetooth_disabled,
          text: 'Bluetooth is off. Turn it on to find people nearby and to '
              'message without internet.',
          action: phone.canTurnOnBluetooth ? 'Turn on' : null,
          onAction: () async {
            await phone.turnOnBluetooth();
            await check();
          },
        ),
      NearbyProblem.locationOff => const _Notice(
          icon: Icons.location_off_outlined,
          text: 'Location is off. Android needs it on to find nearby phones. '
              'Swipe down from the top of the screen to turn it on. Reach '
              'never reads your position.',
        ),
    };
  }
}

/// Tells the user they won't hear about messages. Can be dismissed for good,
/// since some people switch notifications off on purpose.
class NotificationsNotice extends StatefulWidget {
  const NotificationsNotice({super.key});

  @override
  State<NotificationsNotice> createState() => _NotificationsNoticeState();
}

class _NotificationsNoticeState extends State<NotificationsNotice>
    with _RecheckOnResume {
  static const _dismissedKey = 'notifications_notice_dismissed';
  bool _show = false;

  @override
  Future<void> check() async {
    var show = false;
    try {
      final prefs = await SharedPreferences.getInstance();
      show = !(prefs.getBool(_dismissedKey) ?? false) &&
          await DevicePermissions.instance.notificationsBlocked();
    } catch (_) {} // push isn't set up in this build
    if (mounted) setState(() => _show = show);
  }

  @override
  Widget build(BuildContext context) {
    if (!_show) return const SizedBox.shrink();
    return _Notice(
      icon: Icons.notifications_off_outlined,
      text: 'Notifications are off. You won\'t know about new messages or '
          'calls unless Reach is open.',
      action: 'Turn on',
      onAction: () async {
        await DevicePermissions.instance.allowNotifications();
        await check();
      },
      onDismiss: () async {
        final prefs = await SharedPreferences.getInstance();
        await prefs.setBool(_dismissedKey, true);
        await check();
      },
    );
  }
}

class _Notice extends StatelessWidget {
  const _Notice(
      {required this.icon,
      required this.text,
      this.action,
      this.onAction,
      this.onDismiss});
  final IconData icon;
  final String text;
  final String? action;
  final VoidCallback? onAction;
  final VoidCallback? onDismiss;

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.fromLTRB(14, 4, 14, 6),
      padding: const EdgeInsets.fromLTRB(14, 10, 10, 10),
      decoration: BoxDecoration(
        color: AppColors.amber.withAlpha(30),
        borderRadius: BorderRadius.circular(14),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 20, color: AppColors.amber),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(text, style: const TextStyle(fontSize: 13, height: 1.4)),
                if (action != null)
                  TextButton(
                    style: TextButton.styleFrom(padding: EdgeInsets.zero),
                    onPressed: onAction,
                    child: Text(action!),
                  ),
              ],
            ),
          ),
          if (onDismiss != null)
            IconButton(
              tooltip: 'Dismiss',
              icon: const Icon(Icons.close, size: 18),
              onPressed: onDismiss,
            ),
        ],
      ),
    );
  }
}
