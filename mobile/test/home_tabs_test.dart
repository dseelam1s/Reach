import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:bitchat_messenger/app/home_screen.dart';
import 'package:bitchat_messenger/core/database_service.dart';
import 'package:bitchat_messenger/core/device_permissions.dart';
import 'package:bitchat_messenger/core/peer_settings_service.dart';
import 'package:bitchat_messenger/core/theme.dart';
import 'package:bitchat_messenger/core/visibility_service.dart';
import 'package:bitchat_messenger/features/calls/services/call_service.dart';
import 'package:bitchat_messenger/features/campfire/screens/campfire_tab.dart';
import 'package:bitchat_messenger/features/campfire/services/campfire_service.dart';
import 'package:bitchat_messenger/features/chat/models/message.dart';
import 'package:bitchat_messenger/features/chat/services/message_service.dart';
import 'package:bitchat_messenger/features/contacts/models/contact.dart';
import 'package:bitchat_messenger/features/groups/services/group_service.dart';
import 'package:bitchat_messenger/features/profile/screens/profile_screen.dart';
import 'package:bitchat_messenger/features/radar/radar_screen.dart';

class _Phone extends DevicePermissions {
  @override
  Stream<void> get radioChanges => const Stream.empty();
  @override
  Future<NearbyProblem?> nearbyProblem() async => null;
  @override
  Future<bool> notificationsBlocked() async => false;
  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

class _Db implements DatabaseService {
  @override
  Future<List<Contact>> getContacts() async => [];
  @override
  Future<List<Map<String, dynamic>>> getGroups() async => [];
  @override
  Future<Map<String, Message>> getGroupLastMessages() async => {};
  @override
  Future<List<Map<String, dynamic>>> getBleHistory() async => [];
  @override
  Future<Map<String, int>> getGroupUnreadCounts(String me) async => {};
  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

class _Peers extends ChangeNotifier implements PeerSettingsService {
  @override
  bool isBlocked(String pubkey) => false;
  @override
  List<String> get muted => [];
  @override
  List<String> get blocked => [];
  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

class _Messages implements MessageService {
  @override
  final DatabaseService dbService = _Db();
  @override
  final PeerSettingsService peerSettings = _Peers();
  @override
  final VisibilityService visibility = VisibilityService();
  @override
  String? get publicKey => null;
  @override
  String? get privateKey => null;
  @override
  String? get username => 'Asha';
  @override
  String? get profilePictureUrl => null;
  @override
  Set<String> get nearbyUsers => {};
  @override
  Map<String, String> get nearbyDeviceNames => {};
  @override
  Stream<Message> get messageStream => const Stream.empty();
  @override
  Stream<Set<String>> get nearbyChangedStream => const Stream.empty();
  @override
  Future<Map<String, int>> getUnreadCounts() async => {};
  @override
  Future<Map<String, Message>> getLastMessages() async => {};
  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

class _Calls implements CallService {
  @override
  Stream<CallSession?> get callStateStream => const Stream.empty();
  @override
  CallSession? get currentCall => null;
  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

class _Groups implements GroupService {
  @override
  dynamic noSuchMethod(Invocation i) =>
      i.isGetter ? const Stream<String>.empty() : super.noSuchMethod(i);
}

class _Fire implements CampfireService {
  final changes = StreamController<void>.broadcast();
  @override
  bool inFire = false;
  @override
  BurnedFire? pendingBurn;
  @override
  List<NearbyFire> nearbyFires = [];
  @override
  int get headcount => 3;
  @override
  String get litBy => 'Ravi';
  @override
  Stream<void> get roomUpdates => changes.stream;
  @override
  Stream<void> get radarUpdates => const Stream.empty();
  @override
  Stream<BurnedFire> get burns => const Stream.empty();
  @override
  List<FireMoment> get moments => const [];
  @override
  Future<String?> light() async => 'No one is in range';
  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

double _contrast(Color a, Color b) {
  final x = a.computeLuminance(), y = b.computeLuminance();
  return x > y ? (x + 0.05) / (y + 0.05) : (y + 0.05) / (x + 0.05);
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    DevicePermissions.instance = _Phone();
  });

  testWidgets('the four tabs open their screens', (tester) async {
    await tester.pumpWidget(MaterialApp(
      home: HomeScreen(
        dbService: _Db(),
        messageService: _Messages(),
        callService: _Calls(),
        groupService: _Groups(),
        campfireService: _Fire(),
      ),
    ));
    await tester.pump(const Duration(seconds: 3));
    Finder tab(String name) => find.descendant(
        of: find.byType(NavigationBar), matching: find.text(name));
    for (final name in ['Chats', 'Radar', 'Campfire', 'Profile']) {
      expect(tab(name), findsOneWidget);
    }

    await tester.tap(tab('Radar'));
    await tester.pump(const Duration(seconds: 1));
    expect(find.byType(RadarScreen), findsOneWidget);

    await tester.tap(tab('Campfire'));
    await tester.pump(const Duration(seconds: 1));
    expect(find.byType(CampfireTab), findsOneWidget);

    await tester.tap(tab('Profile'));
    await tester.pump(const Duration(seconds: 1));
    expect(find.byType(ProfileScreen), findsOneWidget);
    expect(find.text('Asha'), findsWidgets);
    expect(tester.takeException(), isNull);
  });

  group('campfire tab', () {
    late _Fire fire;
    Future<void> show(WidgetTester tester) async {
      await tester.pumpWidget(MaterialApp(
          home: CampfireTab(messageService: _Messages(), campfireService: fire)));
    }

    setUp(() => fire = _Fire());

    testWidgets('says why a fire could not be lit', (tester) async {
      await show(tester);
      await tester.tap(find.text('Light a campfire'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Light it 🔥'));
      await tester.pumpAndSettle();
      expect(find.text('No one is in range'), findsOneWidget);
      expect(find.text('No campfire yet'), findsOneWidget);
    });

    testWidgets('leads back to my fire once I am at one', (tester) async {
      await show(tester);
      expect(find.text('Open campfire'), findsNothing);
      fire.inFire = true;
      fire.changes.add(null);
      await tester.pumpAndSettle();
      expect(find.text('3 around the fire · lit by Ravi'), findsOneWidget);
      await tester.tap(find.text('Open campfire'));
      await tester.pumpAndSettle();
      expect(find.text('Message the fire…'), findsOneWidget);
    });

    testWidgets('shows the fires in range', (tester) async {
      fire.nearbyFires = [
        NearbyFire(
            fireId: 'f',
            litBy: 'Meera',
            count: 2,
            viaPubkey: 'p',
            lastSeen: DateTime(2027)),
      ];
      await show(tester);
      await tester.tap(find.text('Lit by Meera'));
      await tester.pumpAndSettle();
      expect(find.text('Walk in'), findsOneWidget);
    });
  });

  test('text is readable on the new colours', () {
    for (final (text, ground) in [
      (Colors.white, AppColors.primary),
      (Colors.white, AppColors.primaryDeep),
      (Colors.white, AppColors.fire),
      (AppColors.textPrimary, AppColors.bg),
      (AppColors.textSecondary, AppColors.card),
      (AppColors.textMuted, AppColors.bg),
      (AppColors.darkTextMuted, AppColors.darkCard),
    ]) {
      expect(_contrast(text, ground), greaterThanOrEqualTo(4.5),
          reason: '$text on $ground');
    }
  });
}
