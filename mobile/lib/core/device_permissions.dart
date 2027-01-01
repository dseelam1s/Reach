import 'dart:async';
import 'dart:io';

import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:record/record.dart';

/// Why people nearby can't be found right now.
enum NearbyProblem { permission, bluetoothOff, locationOff }

/// What the phone currently allows Reach to do.
///
/// On iOS each plugin is asked directly: permission_handler only answers
/// there for permissions compiled into the build, and reports the rest as
/// denied.
class DevicePermissions {
  /// Replaced in tests.
  static DevicePermissions instance = DevicePermissions();

  static const _nearby = [
    Permission.bluetoothScan,
    Permission.bluetoothConnect,
    Permission.bluetoothAdvertise,
    Permission.location, // Android won't report nearby devices without it
  ];

  /// Fires when Bluetooth is switched on or off.
  Stream<void> get radioChanges => FlutterBluePlus.adapterState;

  Future<NearbyProblem?> nearbyProblem() async {
    if (Platform.isAndroid) {
      for (final p in _nearby) {
        if (!await p.isGranted) return NearbyProblem.permission;
      }
    }
    final adapter = await FlutterBluePlus.adapterState
        .firstWhere((s) => s != BluetoothAdapterState.unknown)
        .timeout(const Duration(seconds: 3),
            onTimeout: () => BluetoothAdapterState.unknown);
    if (adapter == BluetoothAdapterState.unauthorized) {
      return NearbyProblem.permission;
    }
    if (adapter == BluetoothAdapterState.off) return NearbyProblem.bluetoothOff;
    if (Platform.isAndroid &&
        await Permission.location.serviceStatus.isDisabled) {
      return NearbyProblem.locationOff;
    }
    return null;
  }

  /// Ask again, or open Settings where the phone no longer lets us ask.
  Future<void> allowNearby() async {
    if (Platform.isAndroid) {
      final result = await _nearby.request();
      if (!result.values.any((s) => s.isPermanentlyDenied)) return;
    }
    await openSettings();
  }

  /// Only Android lets an app offer this.
  bool get canTurnOnBluetooth => Platform.isAndroid;
  Future<void> turnOnBluetooth() async {
    try {
      await FlutterBluePlus.turnOn();
    } catch (_) {} // the user said no
  }

  Future<bool> notificationsBlocked() async {
    if (Platform.isAndroid) return !await Permission.notification.isGranted;
    if (Firebase.apps.isEmpty) {
      // A build without push still shows notifications of its own.
      final allowed = await FlutterLocalNotificationsPlugin()
          .resolvePlatformSpecificImplementation<
              IOSFlutterLocalNotificationsPlugin>()
          ?.checkPermissions();
      return allowed != null &&
          !allowed.isEnabled &&
          !allowed.isProvisionalEnabled;
    }
    final settings = await FirebaseMessaging.instance.getNotificationSettings();
    return settings.authorizationStatus == AuthorizationStatus.denied;
  }

  Future<void> allowNotifications() async {
    if (Platform.isAndroid) {
      final status = await Permission.notification.request();
      if (!status.isPermanentlyDenied) return;
    }
    await openSettings();
  }

  /// Asks if needed. [needsSettings] means asking no longer works.
  Future<({bool allowed, bool needsSettings})> microphone() async {
    if (Platform.isAndroid) return _ask(Permission.microphone);
    final recorder = AudioRecorder();
    try {
      final allowed = await recorder.hasPermission();
      return (allowed: allowed, needsSettings: !allowed);
    } finally {
      await recorder.dispose();
    }
  }

  /// On iOS the system asks when the camera starts.
  Future<({bool allowed, bool needsSettings})> camera() async =>
      Platform.isAndroid
          ? _ask(Permission.camera)
          : (allowed: true, needsSettings: false);

  Future<({bool allowed, bool needsSettings})> _ask(Permission p) async {
    final status = await p.request();
    return (
      allowed: status.isGranted,
      needsSettings: status.isPermanentlyDenied
    );
  }

  Future<void> openSettings() => openAppSettings();
}
