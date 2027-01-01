import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart'
    show BluetoothAdapterState;
import 'package:flutter_test/flutter_test.dart';
import 'package:image_picker/image_picker.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:bitchat_messenger/core/device_permissions.dart';
import 'package:bitchat_messenger/core/nostr_service.dart';
import 'package:bitchat_messenger/core/signaling_service.dart';
import 'package:bitchat_messenger/core/widgets/permission_ui.dart';
import 'package:bitchat_messenger/features/calls/services/call_service.dart';
import 'package:bitchat_messenger/features/mesh/services/bitchat_service.dart';

class _FakePhone extends DevicePermissions {
  NearbyProblem? problem;
  bool notificationsOff = false;
  bool micAllowed = true;
  bool cameraAllowed = true;
  bool canAskAgain = false;
  final radio = StreamController<void>.broadcast();
  final calls = <String>[];

  @override
  Stream<void> get radioChanges => radio.stream;
  @override
  Future<NearbyProblem?> nearbyProblem() async => problem;
  @override
  bool get canTurnOnBluetooth => true;
  @override
  Future<void> allowNearby() async => calls.add('allowNearby');
  @override
  Future<void> turnOnBluetooth() async => calls.add('turnOnBluetooth');
  @override
  Future<bool> notificationsBlocked() async => notificationsOff;
  @override
  Future<void> allowNotifications() async => notificationsOff = false;
  @override
  Future<void> openSettings() async => calls.add('settings');
  @override
  Future<({bool allowed, bool needsSettings})> microphone() async =>
      (allowed: micAllowed, needsSettings: !micAllowed && !canAskAgain);
  @override
  Future<({bool allowed, bool needsSettings})> camera() async =>
      (allowed: cameraAllowed, needsSettings: !cameraAllowed && !canAskAgain);
}

class _Socket implements SignalingService {
  @override
  bool get isConnected => true;
  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

void main() {
  late _FakePhone phone;
  setUp(() {
    phone = _FakePhone();
    DevicePermissions.instance = phone;
    SharedPreferences.setMockInitialValues({});
  });

  Future<void> show(WidgetTester tester, Widget child) async {
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: child)));
    await tester.pumpAndSettle();
  }

  /// The user comes back from the system settings.
  Future<void> resume(WidgetTester tester) async {
    for (final s in [
      AppLifecycleState.inactive, AppLifecycleState.hidden, //
      AppLifecycleState.paused, AppLifecycleState.hidden,
      AppLifecycleState.inactive, AppLifecycleState.resumed,
    ]) {
      tester.binding.handleAppLifecycleStateChanged(s);
    }
    await tester.pumpAndSettle();
  }

  testWidgets('radar says why it sees nobody, until it is fixed',
      (tester) async {
    phone.problem = NearbyProblem.permission;
    await show(tester, const NearbyStatus(ready: Text('No one in range')));
    expect(find.text('No one in range'), findsNothing);
    expect(find.textContaining('isn\'t allowed'), findsOneWidget);
    await tester.tap(find.text('Allow'));
    await tester.pumpAndSettle();
    expect(phone.calls, ['allowNearby']);

    phone.problem = null;
    await resume(tester);
    expect(find.text('No one in range'), findsOneWidget);

    phone.problem = NearbyProblem.bluetoothOff;
    phone.radio.add(null); // switched off while looking at the radar
    await tester.pumpAndSettle();
    expect(find.textContaining('Bluetooth is off'), findsOneWidget);
    await tester.tap(find.text('Turn on'));
    await tester.pumpAndSettle();
    expect(phone.calls.last, 'turnOnBluetooth');

    phone.problem = NearbyProblem.locationOff;
    phone.radio.add(null);
    await tester.pumpAndSettle();
    expect(find.textContaining('Location is off'), findsOneWidget);
  });

  testWidgets('notifications notice: turn on, or dismiss for good',
      (tester) async {
    final notice = find.textContaining('Notifications are off');
    await show(tester, const NotificationsNotice());
    expect(notice, findsNothing);

    phone.notificationsOff = true;
    await resume(tester);
    expect(notice, findsOneWidget);
    await tester.tap(find.text('Turn on'));
    await tester.pumpAndSettle();
    expect(notice, findsNothing);

    phone.notificationsOff = true;
    await resume(tester);
    await tester.tap(find.byTooltip('Dismiss'));
    await tester.pumpAndSettle();
    await resume(tester);
    expect(notice, findsNothing);
  });

  /// Runs [action] with a live context from a button press.
  Future<T> run<T>(WidgetTester tester, Future<T> Function(BuildContext) action,
      {String? thenTap}) async {
    late Future<T> result;
    await show(
      tester,
      Builder(
        builder: (c) => TextButton(
            onPressed: () => result = action(c), child: const Text('go')),
      ),
    );
    await tester.tap(find.text('go'));
    await tester.pumpAndSettle();
    if (thenTap != null) {
      await tester.tap(find.text(thenTap));
      await tester.pumpAndSettle();
    }
    return result;
  }

  testWidgets('blocked microphone explains and opens Settings', (tester) async {
    phone.micAllowed = false;
    expect(await run(tester, ensureMicrophone, thenTap: 'Open Settings'),
        isFalse);
    expect(phone.calls, ['settings']);

    // Just said no to the system prompt: don't nag with a second dialog.
    phone.canAskAgain = true;
    expect(await run(tester, ensureMicrophone), isFalse);
    expect(find.byType(AlertDialog), findsNothing);
  });

  testWidgets('a blocked camera stops video calls, not voice calls',
      (tester) async {
    phone.cameraAllowed = false;
    expect(await run(tester, (c) => ensureCallAccess(c, video: false)), isTrue);
    expect(
        await run(tester, (c) => ensureCallAccess(c, video: true),
            thenTap: 'Not now'),
        isFalse);
  });

  testWidgets('a blocked camera is explained when taking a photo',
      (tester) async {
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/image_picker'),
      (_) async => throw PlatformException(code: 'camera_access_denied'),
    );
    await run(
        tester,
        (c) => pickImage(c,
            source: ImageSource.camera, maxSize: 100, quality: 50),
        thenTap: 'Open Settings');
    expect(phone.calls, ['settings']);
  });

  test('the mesh restarts when Bluetooth is switched off and on', () async {
    final log = <String>[];
    final states = StreamController<BluetoothAdapterState>();
    final sub = watchBluetooth(states.stream,
        onOff: () => log.add('off'), onOn: () => log.add('on'));
    Future<void> emit(List<BluetoothAdapterState> s) async {
      s.forEach(states.add);
      await Future<void>.delayed(Duration.zero);
    }

    await emit([BluetoothAdapterState.unknown, BluetoothAdapterState.on]);
    expect(log, isEmpty); // already running
    await emit([
      BluetoothAdapterState.turningOff, BluetoothAdapterState.off, //
      BluetoothAdapterState.turningOn, BluetoothAdapterState.on,
      BluetoothAdapterState.on,
    ]);
    expect(log, ['off', 'on']);
    await sub.cancel();
  });

  test('without a microphone no call is started', () async {
    final calls =
        CallService(nostrService: NostrService(), signalingService: _Socket())
          ..ensureMediaAccess = ({required bool video}) async => false;
    expect(await calls.startCall('peer'), contains('microphone'));
    expect(await calls.startCall('peer', isVideo: true), contains('camera'));
    expect(calls.currentCall, isNull);
  });
}
