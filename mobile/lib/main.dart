import 'dart:async';
import 'dart:io' show Platform;
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:bitchat_messenger/firebase_options.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:bitchat_messenger/core/account_wipe.dart';
import 'package:bitchat_messenger/core/app_files.dart';
import 'package:bitchat_messenger/core/key_manager.dart';
import 'package:bitchat_messenger/features/auth/screens/key_unreadable_screen.dart';
import 'package:bitchat_messenger/core/message_notifier.dart';
import 'package:bitchat_messenger/core/push_config.dart';
import 'package:bitchat_messenger/core/read_receipts.dart';
import 'package:bitchat_messenger/core/theme.dart';
import 'package:bitchat_messenger/core/theme_notifier.dart';
import 'package:bitchat_messenger/core/widgets/permission_ui.dart';
import 'package:bitchat_messenger/features/contacts/models/contact.dart';
import 'package:bitchat_messenger/core/database_service.dart';
import 'package:bitchat_messenger/core/nostr_service.dart';
import 'package:bitchat_messenger/features/mesh/services/bitchat_service.dart';
import 'package:bitchat_messenger/features/chat/services/message_service.dart';
import 'package:bitchat_messenger/core/server_service.dart';
import 'package:bitchat_messenger/core/signaling_service.dart';
import 'package:bitchat_messenger/features/calls/services/call_service.dart';
import 'package:bitchat_messenger/features/calls/services/native_calls.dart';
import 'package:bitchat_messenger/features/contacts/services/contact_resolver_service.dart';
import 'package:bitchat_messenger/features/contacts/services/contacts_backup_service.dart';
import 'package:bitchat_messenger/features/chat/services/message_backup_service.dart';
import 'package:bitchat_messenger/features/mesh/services/foreground_service.dart';
import 'package:bitchat_messenger/features/chat/screens/chat_screen.dart';
import 'package:bitchat_messenger/app/home_screen.dart';
import 'package:bitchat_messenger/features/campfire/services/campfire_service.dart';
import 'package:bitchat_messenger/features/groups/screens/group_chat_screen.dart';
import 'package:bitchat_messenger/features/groups/services/group_service.dart';
import 'package:bitchat_messenger/features/auth/screens/onboarding_screen.dart';

final themeNotifier = ThemeNotifier();

/// Global navigator key — used to navigate from notification taps
/// without requiring a BuildContext.
final navigatorKey = GlobalKey<NavigatorState>();

// Globals set once services are ready — safe to read from notification handlers
MessageService? _globalMessageService;
DatabaseService? _globalDbService;
GroupService? _globalGroupService;
CallService? _globalCallService;
SignalingService? _globalSignalingService;

/// Chat to open once the services are ready (app launched from a notification).
String? _pendingChat;

/// Opens the chat a notification is about: [chatId] is a person's pubkey or a
/// group id.
void _openChat(String chatId) async {
  final messageService = _globalMessageService;
  if (messageService == null) {
    _pendingChat = chatId;
    return;
  }
  final groupService = _globalGroupService;
  final db = _globalDbService;
  if (chatId.startsWith('g_')) {
    if (groupService == null || db == null) return;
    if (GroupChatScreen.isOpen(chatId)) return;
    if (await db.getGroup(chatId) == null) return; // no longer in it
    navigatorKey.currentState?.push(MaterialPageRoute(
      builder: (_) => GroupChatScreen(
        groupId: chatId,
        dbService: db,
        groupService: groupService,
        myPubkey: messageService.publicKey ?? '',
        peerSettings: messageService.peerSettings,
      ),
    ));
    return;
  }
  final senderPubkey = chatId;
  if (ChatScreen.isOpen(senderPubkey)) return; // already looking at it

  String? contactName;
  final dbService = _globalDbService;
  if (dbService != null) {
    final contacts = await dbService.getAllContacts();
    final match = contacts.where((c) => c.pubkey == senderPubkey).toList();
    if (match.isNotEmpty) contactName = match.first.name;
  }

  navigatorKey.currentState?.push(MaterialPageRoute(
    builder: (_) => ChatScreen(
      contactPubkey: senderPubkey,
      contactName: contactName,
      messageService: messageService,
    ),
  ));
}

/// Handle a notification tap — routes to chat for messages, ignores for calls.
/// (Call signals are delivered over WebSocket; tapping a call notification when
/// the app is backgrounded/killed cannot replay the WebRTC offer.)
void _handleNotificationTap(RemoteMessage message) {
  final type = message.data['type'] as String?;
  if (type == 'call') return; // call offer comes via WebSocket, not tap
  final chatId = (message.data['groupId'] ?? message.data['senderPubkey'])
      as String?;
  if (chatId != null && chatId.isNotEmpty) {
    _openChat(chatId);
  }
}

// Must be top-level — called by FCM when app is in background/terminated
@pragma('vm:entry-point')
Future<void> _firebaseBackgroundHandler(RemoteMessage message) async {
  // Message pushes carry a notification block and are shown by Android itself.
  // Call pushes are data-only (see backend send_push data_only) so we can show
  // a full-screen ringing UI with Answer/Decline — like any real calling app.
  if (message.data['type'] == 'call') {
    await ringForPush(message.data);
  }
}

// Used for foreground notifications
final _localNotifications = FlutterLocalNotificationsPlugin();
const _androidChannel = MessageNotifier.channel;
final _messageNotifier = MessageNotifier(_localNotifications);

/// Separate from Firebase: Bluetooth messages need notifications even in a
/// build, or on a phone, without push.
Future<void> _setUpLocalNotifications() async {
  void onTap(String? payload) {
    // "type|senderPubkey"
    final parts = (payload ?? '').split('|');
    if (parts.length > 1 && parts[0] != 'call' && parts[1].isNotEmpty) {
      _openChat(parts[1]);
    }
  }

  try {
    await _localNotifications.initialize(
      const InitializationSettings(
        android: AndroidInitializationSettings('@mipmap/ic_launcher'),
        iOS: DarwinInitializationSettings(),
      ),
      onDidReceiveNotificationResponse: (details) => onTap(details.payload),
    );
    await _localNotifications
        .resolvePlatformSpecificImplementation<
            AndroidFlutterLocalNotificationsPlugin>()
        ?.createNotificationChannel(_androidChannel);
    final launch = await _localNotifications.getNotificationAppLaunchDetails();
    if (launch?.didNotificationLaunchApp == true) {
      onTap(launch!.notificationResponse?.payload);
    }
  } catch (e) {
    debugPrint('[NOTIFY] local notifications unavailable: $e');
  }
}

/// Push notifications. Without a real Firebase config the app runs normally
/// without them.
Future<void> _setUpPush() async {
  try {
    final options = DefaultFirebaseOptions.currentPlatform;
    if (!isRealFirebaseConfig(options)) {
      debugPrint('[PUSH] no Firebase config in this build: push is off');
      return;
    }
    await Firebase.initializeApp(options: options);

    // Register background handler (must be before any other Firebase calls)
    FirebaseMessaging.onBackgroundMessage(_firebaseBackgroundHandler);

    // Request FCM permission (required on Android 13+ and iOS)
    await FirebaseMessaging.instance.requestPermission(
      alert: true,
      sound: true,
      badge: true,
    );

    // Foreground FCM: only show call notifications — message notifications
    // are suppressed because the WebSocket already delivers them in real-time.
    // Background/killed FCM is shown automatically by Android without this handler.
    FirebaseMessaging.onMessage.listen((message) {
      final notifType = message.data['type'] as String?;
      if (notifType != 'call') return; // messages arrive via WS; skip duplicate pop-up

      // An iPhone rings by itself (in the app, or through a call push); this
      // is only the fallback banner. Make sure the offer gets here.
      if (Platform.isIOS) {
        _globalSignalingService?.connect();
        return;
      }

      // Call pushes are data-only. Reaching this listener in the foreground
      // means the WS missed the offer (e.g. silently disconnected while BLE
      // kept messaging alive) — ring the native UI and revive the WS so the
      // server replays the stored offer.
      if (message.notification == null) {
        if (_globalCallService?.hasActiveCall != true) {
          ringForPush(message.data);
        }
        _globalSignalingService?.connect();
        return;
      }
      final notification = message.notification;
      if (notification == null) return;
      final senderPubkey = message.data['senderPubkey'] as String?;
      _localNotifications.show(
        notification.hashCode,
        notification.title,
        notification.body,
        NotificationDetails(
          android: AndroidNotificationDetails(
            _androidChannel.id,
            _androidChannel.name,
            channelDescription: _androidChannel.description,
            importance: Importance.high,
            priority: Priority.high,
            icon: '@mipmap/ic_launcher',
          ),
        ),
        payload: '${notifType ?? ''}|${senderPubkey ?? ''}',
      );
    });

    // App in background — user taps notification
    FirebaseMessaging.onMessageOpenedApp.listen(_handleNotificationTap);

    // App was terminated — user taps notification that launched the app
    final initialMessage = await FirebaseMessaging.instance.getInitialMessage();
    if (initialMessage != null) {
      // Delay until the app's navigator is ready
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _handleNotificationTap(initialMessage);
      });
    }
  } catch (_) {
    // Firebase not configured — push notifications disabled, app works normally.
  }
}

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await _setUpLocalNotifications();
  await _setUpPush();
  await themeNotifier.load(); // restore saved theme before first frame
  await ReadReceipts.load();
  SystemChrome.setSystemUIOverlayStyle(const SystemUiOverlayStyle(
    statusBarColor: Colors.transparent,
  ));
  runApp(const BitChatApp());
}

class BitChatApp extends StatefulWidget {
  const BitChatApp({super.key});

  @override
  State<BitChatApp> createState() => _BitChatAppState();
}

class _BitChatAppState extends State<BitChatApp> {
  @override
  void initState() {
    super.initState();
    themeNotifier.addListener(_onThemeChanged);
  }

  @override
  void dispose() {
    themeNotifier.removeListener(_onThemeChanged);
    super.dispose();
  }

  void _onThemeChanged() => setState(() {});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Reach',
      debugShowCheckedModeBanner: false,
      theme: AppTheme.lightTheme,
      darkTheme: AppTheme.darkTheme,
      themeMode: themeNotifier.mode,
      navigatorKey: navigatorKey,
      home: const AppInitializer(),
    );
  }
}

class AppInitializer extends StatefulWidget {
  const AppInitializer({super.key});

  @override
  State<AppInitializer> createState() => _AppInitializerState();
}

class _AppInitializerState extends State<AppInitializer>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  bool _isLoading = true;
  bool _needsOnboarding = false;
  String _statusText = 'Initializing...';
  double _progress = 0.0;
  DatabaseService? _dbService;
  MessageService? _messageService;
  CallService? _callService;
  GroupService? _groupService;
  CampfireService? _campfireService;
  BitChatService? _bitchatService;
  ContactResolverService? _contactResolver;
  SignalingService? _signalingService;
  NativeCalls? _nativeCalls;
  KeyManager? _pendingKeyManager;
  bool _keyUnreadable = false;
  late AnimationController _pulseController;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _pulseController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 2000),
    )..repeat(reverse: true);
    _initialize();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _pulseController.dispose();
    _disposeServices();
    ServerService().dispose();
    ForegroundServiceHelper.stop();
    super.dispose();
  }

  void _disposeServices() {
    _nativeCalls?.dispose();
    _signalingService?.dispose();
    _contactResolver?.dispose();
    _callService?.dispose();
    _campfireService?.dispose();
    _groupService?.dispose();
    _messageService?.dispose(); // also stops Bluetooth
  }

  /// The server deleted the account: stop everything, erase this phone and
  /// start over at the welcome screen.
  Future<void> _onAccountDeleted() async {
    await AccountWipe.markPending(); // finished on next launch if we're killed
    _pendingChat = null;
    _globalMessageService = null;
    _globalCallService = null;
    _globalSignalingService = null;
    _globalDbService = null;
    _globalGroupService = null;
    navigatorKey.currentState?.popUntil((route) => route.isFirst);
    setState(() {
      _isLoading = true;
      _statusText = 'Deleting your data...';
      _progress = 0.5;
    });
    await WidgetsBinding.instance.endOfFrame; // screens let go of services
    _disposeServices();
    _bitchatService = null;
    ForegroundServiceHelper.stop();
    try {
      await _localNotifications.cancelAll();
    } catch (_) {}
    PaintingBinding.instance.imageCache.clear();
    await _initialize(); // sees the pending wipe and runs it
  }

  // Called by iOS when the app returns to foreground after being suspended
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // A locked iPhone can't read the key; it can once it is in someone's hand.
    if (state == AppLifecycleState.resumed && _keyUnreadable) _retryKey();
    if (state == AppLifecycleState.resumed && !_isLoading) {
      // Re-start BLE discovery — iOS kills scanning when app goes to background
      _bitchatService?.restartBle();
    }
  }

  void _updateStatus(String text, double progress) {
    if (mounted) {
      setState(() {
        _statusText = text;
        _progress = progress;
      });
    }
  }

  Future<void> _requestPermissions() async {
    // Only request permissions that aren't already granted — avoids the
    // ~300ms OS round-trip per permission on every launch.
    if (Platform.isAndroid) {
      final needed = <Permission>[
        Permission.bluetooth,
        Permission.bluetoothAdvertise,
        Permission.bluetoothConnect,
        Permission.bluetoothScan,
        Permission.location,
        Permission.nearbyWifiDevices,
        Permission.notification,
      ];
      final toRequest = <Permission>[];
      for (final p in needed) {
        if (!await p.isGranted) toRequest.add(p);
      }
      if (toRequest.isNotEmpty) await toRequest.request();
    } else {
      final needed = <Permission>[
        Permission.bluetooth,
        Permission.bluetoothAdvertise,
        Permission.bluetoothConnect,
        Permission.bluetoothScan,
      ];
      final toRequest = <Permission>[];
      for (final p in needed) {
        if (!await p.isGranted) toRequest.add(p);
      }
      if (toRequest.isNotEmpty) await toRequest.request();
    }
    // Do not wait for BT/Location services to be enabled — if they're off,
    // BLE/mesh simply won't start. The user can enable them later and the
    // 15-second _checkAndRestart timer will pick it up automatically.
  }

  Future<void> _initialize() async {
    try {
      if (await AccountWipe.isPending()) {
        await AccountWipe.run(DatabaseService());
        await themeNotifier.load();
      }

      await AppFiles.folder(); // before anything opens a saved photo

      final keyManager = KeyManager();
      _pendingKeyManager = keyManager;

      // Single secure-storage read — loads keys + username in one pass.
      // Request permissions in parallel since neither depends on the other.
      final results = await Future.wait<bool?>([
        keyManager.loadExistingKeys().then<bool?>((found) => found,
            onError: (Object e) {
          debugPrint('[KEYS] can\'t read the account key: $e');
          return null;
        }),
        _requestPermissions().then((_) => false), // returns false, ignored
      ]);
      final hasKey = results[0];

      if (hasKey != true) {
        if (mounted) {
          setState(() {
            _isLoading = false;
            // No key on device: show onboarding (Start Fresh / Restore).
            // Unreadable is not the same as none: don't offer a new account
            // to someone who has one.
            _needsOnboarding = hasKey == false;
            _keyUnreadable = hasKey == null;
          });
        }
        return;
      }

      await _completeInitialization(keyManager);
    } catch (_) {
      _updateStatus('Setup failed. Please restart the app.', 0.0);
      await Future.delayed(const Duration(seconds: 3));
      if (mounted) _initialize();
    }
  }

  void _retryKey() {
    setState(() {
      _keyUnreadable = false;
      _isLoading = true;
    });
    _initialize();
  }

  // Called after onboarding (Start Fresh or Restore) completes
  Future<void> _onOnboardingComplete(KeyManager keyManager) async {
    if (!mounted) return;
    setState(() {
      _needsOnboarding = false;
      _isLoading = true;
      _statusText = 'Setting up...';
      _progress = 0.5;
    });
    await _completeInitialization(keyManager);
  }

  Future<void> _completeInitialization(KeyManager keyManager) async {
    try {
      _updateStatus('Setting up services...', 0.6);
      final nostrService = NostrService();
      final dbService = DatabaseService();
      _dbService = dbService;
      final bitchatService = BitChatService(dbService: dbService);
      _bitchatService = bitchatService;

      final messageService = MessageService(
        nostrService: nostrService,
        bitchatService: bitchatService,
        dbService: dbService,
        keyManager: keyManager,
      );
      _messageService = messageService;
      messageService.onAccountDeleted = _onAccountDeleted;

      // Set up SignalingService — WebSocket call signaling
      final signalingService = SignalingService();
      _signalingService = signalingService;

      // Set up CallService — routes WebRTC signals
      final callService = CallService(
        nostrService: nostrService,
        signalingService: signalingService,
      );
      if (keyManager.publicKey != null) {
        callService.setMyPubkey(keyManager.publicKey!);
      }
      callService.setMyName(keyManager.username);
      messageService.onUsernameChanged = callService.setMyName;
      _callService = callService;
      messageService.onMeshMessage = (message) async {
        final contact = await dbService.getContactByPubkey(message.senderPubkey);
        await _messageNotifier.messageArrived(message,
            senderName: contact?.name);
      };
      messageService.onChatRead = _messageNotifier.chatRead;
      callService.fetchIceServers = ServerService().getIceServers;
      callService.isBlocked = messageService.peerSettings.isBlocked;
      callService.ensureMediaAccess = ({required bool video}) async {
        final context = navigatorKey.currentContext;
        return context == null || await ensureCallAccess(context, video: video);
      };
      await messageService.peerSettings.load(); // before the socket connects

      // Wire SignalingService into MessageService for real-time send + receive
      messageService.setSignalingService(signalingService);

      // Groups (incl. blind groups)
      final groupService =
          GroupService(db: dbService, keyManager: keyManager);
      groupService.setSignaling(signalingService);
      messageService.onGroupInviteData = groupService.handleInvite;
      messageService.onGroupMessage = groupService.handleIncomingGroupMessage;
      messageService.onGroupAck = groupService.handleAck;
      messageService.onRetryGroupMessages = groupService.retryPending;
      groupService.onGroupRead = _messageNotifier.chatRead;
      _groupService = groupService;

      // Campfires — ephemeral BLE-only rooms (fire_* packets, never stored)
      final campfireService = CampfireService(
        messageService: messageService,
        dbService: dbService,
        keyManager: keyManager,
      );
      messageService.onFireSignal = campfireService.handleSignal;
      _campfireService = campfireService;

      // Route messaging payloads (dm, receipts, ack) into MessageService
      signalingService.onMessageReceived = (payload) {
        messageService.handleWebSocketPayload(payload);
      };

      // After every (re)connect, pull whatever the server stored while the
      // socket was down — a silently-dead socket can miss live fan-outs.
      signalingService.onConnected = () {
        callService.refreshIceServers();
        messageService.fetchMissedServerMessages();
        messageService.retryPendingMessages();
      };

      // Route call signals arriving from the WebSocket server into CallService
      signalingService.onSignalReceived = (payload) {
        final type = payload['__type'] as String? ?? payload['type'] as String? ?? '';
        final callId = payload['callId'] as String? ?? '';
        switch (type) {
          case 'call_offer':
            callService.handleIncomingOffer(
              callId: callId,
              callerPubkey: payload['senderPubkey'] as String? ?? '',
              callerName: payload['callerName'] as String?,
              sdp: payload['sdp'] as String? ?? '',
              sdpType: payload['sdpType'] as String? ?? 'offer',
              isVideo: payload['isVideo'] as bool? ?? false,
            );
          case 'call_answer':
            callService.handleCallAnswer(
              callId: callId,
              sdp: payload['sdp'] as String? ?? '',
              sdpType: payload['sdpType'] as String? ?? 'answer',
            );
          case 'call_ice':
            callService.handleIceCandidate(
              callId: callId,
              candidate: payload['candidate'] as String? ?? '',
              sdpMid: payload['sdpMid'] as String? ?? '',
              sdpMLineIndex: (payload['sdpMLineIndex'] as int?) ?? 0,
            );
          case 'call_ended':
            callService.handleCallEnded(callId);
          case 'call_declined':
            callService.handleCallDeclined(callId);
          case 'call_busy':
            callService.handleCallBusy(callId);
        }
      };

      // Persist call logs to DB
      callService.onCallLogged = (log) => dbService.insertCallLog(log);

      // The phone's own ringing screen (full-screen, also when Reach is closed)
      final nativeCalls = NativeCalls(callService);
      _nativeCalls = nativeCalls;
      await nativeCalls.start();

      // Contact resolver — auto-resolves pending contacts via server or BLE
      final contactResolver = ContactResolverService(dbService: dbService);
      contactResolver.onContactResolved = messageService.notifyContactResolved;
      _contactResolver = contactResolver;

      // Let screens trigger resolution on demand (e.g. right after saving a
      // pending contact) instead of waiting for a restart or connectivity flip.
      messageService.resolvePendingContacts = () => contactResolver.resolveNow(
            hasInternet: messageService.hasInternet,
            nearbyPubkeys: messageService.nearbyUsers,
          );

      // If the app launched with no internet, the block below bails early
      // and nothing ever retried — groups/invites silently queued forever.
      // Re-run the whole connect sequence when connectivity appears.
      messageService.onInternetRegained = () {
        if (!keyManager.hasKeys) return;
        ServerService().connectAndRegister(
          privateKey: keyManager.privateKey!,
          publicKey: keyManager.publicKey!,
          shortId: Contact.shortIdFor(keyManager.publicKey!),
          displayName: keyManager.username ?? '',
          onAuthenticated: () => signalingService.connect(),
        ).then((_) async {
          await messageService.peerSettings.sync();
          messageService.visibility.sync();
          messageService.syncUsername();
          nativeCalls.uploadToken();
          await messageService.fetchMissedServerMessages();
          messageService.retryPendingMessages();
        });
      };

      // Authenticate with server — fire-and-forget, never blocks startup.
      // connectAndRegister wakes Render first (up to 50 s) then retries auth,
      // so .then() may fire well after the HomeScreen is already visible.
      if (keyManager.hasKeys) {
        ServerService().connectAndRegister(
          privateKey: keyManager.privateKey!,
          publicKey: keyManager.publicKey!,
          shortId: Contact.shortIdFor(keyManager.publicKey!),
          displayName: keyManager.username ?? '',
          onAuthenticated: () {
            // JWT is ready — connect WebSocket immediately.
            // FCM token + short-ID registration continue in parallel.
            signalingService.connect();
          },
        ).then((_) async {
          // Blocks first, so a new phone filters what it's about to fetch.
          await messageService.peerSettings.sync();
          messageService.visibility.sync();
          messageService.syncUsername();
          nativeCalls.uploadToken();

          // Full registration done — catch up on missed messages.
          await messageService.fetchMissedServerMessages();
          messageService.retryPendingMessages();

          // Server is awake and authenticated — pending contacts saved while
          // it was cold-starting can resolve now.
          contactResolver.resolveNow(
            hasInternet: messageService.hasInternet,
            nearbyPubkeys: messageService.nearbyUsers,
          );

          // First launch on this phone: bring back what the server has.
          final contacts = await ContactsBackupService().restoreOnce(
            dbService: dbService,
            privateKey: keyManager.privateKey!,
            publicKey: keyManager.publicKey!,
          );
          if (contacts != null && contacts > 0) {
            messageService.notifyMessagesChanged();
          }
          // Changes made while offline haven't been backed up yet.
          messageService.triggerContactsBackup();

          final n = await MessageBackupService().restoreOnce(
            dbService: dbService,
            privateKey: keyManager.privateKey!,
            publicKey: keyManager.publicKey!,
          );
          if (n != null && n > 0) messageService.notifyMessagesChanged();

          // Daily encrypted message-history backup (no-op if <24h since last)
          MessageBackupService().backupIfDue(
            dbService: dbService,
            privateKey: keyManager.privateKey!,
            publicKey: keyManager.publicKey!,
          );
        });
      }

      // initialize() now returns quickly — BLE starts in background
      await messageService.initialize();

      // Expose to notification tap handler before showing HomeScreen
      _globalMessageService = messageService;
      _globalCallService = callService;
      _globalSignalingService = signalingService;
      _globalDbService = dbService;
      _globalGroupService = groupService;

      // Show HomeScreen immediately — user sees the app right away
      if (mounted) setState(() => _isLoading = false);
      final pendingChat = _pendingChat;
      _pendingChat = null;
      if (pendingChat != null) {
        WidgetsBinding.instance
            .addPostFrameCallback((_) => _openChat(pendingChat));
      }

      // Run remaining startup tasks in background after UI is visible
      contactResolver.start(
        hasInternet: messageService.hasInternet,
        nearbyPubkeys: messageService.nearbyUsers,
        internetStream: messageService.internetStream,
        nearbyStream: messageService.nearbyChangedStream,
      );

      // Foreground service keeps BLE alive when screen locks — not urgent
      ForegroundServiceHelper.start();
    } catch (_) {
      _updateStatus('Setup failed. Please restart the app.', 0.0);
      await Future.delayed(const Duration(seconds: 3));
      if (mounted) _initialize();
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_keyUnreadable) {
      return KeyUnreadableScreen(
        onRetry: _retryKey,
        onGiveUp: () => setState(() {
          _keyUnreadable = false;
          _needsOnboarding = true;
        }),
      );
    }
    if (_needsOnboarding && _pendingKeyManager != null) {
      return OnboardingScreen(
        keyManager: _pendingKeyManager!,
        onComplete: _onOnboardingComplete,
      );
    }

    if (_isLoading) {
      return Scaffold(
        backgroundColor: AppColors.bg,
        body: Center(
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              // Animated mesh icon
              AnimatedBuilder(
                animation: _pulseController,
                builder: (_, __) {
                  final v = _pulseController.value;
                  return Container(
                    width: 88,
                    height: 88,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      border: Border.all(
                        color: AppColors.primary.withAlpha((40 + v * 30).toInt()),
                        width: 1.5,
                      ),
                    ),
                    child: Center(
                      child: Container(
                        width: 60,
                        height: 60,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: AppColors.primary.withAlpha((8 + v * 12).toInt()),
                        ),
                        child: Icon(
                          Icons.hub,
                          size: 30,
                          color: AppColors.primary.withAlpha((160 + v * 95).toInt()),
                        ),
                      ),
                    ),
                  );
                },
              ),
              const SizedBox(height: 40),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 80),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(2),
                  child: LinearProgressIndicator(
                    value: _progress,
                    backgroundColor: AppColors.divider,
                    valueColor: const AlwaysStoppedAnimation<Color>(AppColors.primary),
                    minHeight: 2,
                  ),
                ),
              ),
              const SizedBox(height: 14),
              Text(
                _statusText,
                style: const TextStyle(fontSize: 11, color: AppColors.textMuted),
              ),
            ],
          ),
        ),
      );
    }

    return HomeScreen(
      dbService: _dbService!,
      messageService: _messageService!,
      callService: _callService!,
      groupService: _groupService!,
      campfireService: _campfireService,
    );
  }
}
