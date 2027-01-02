import 'dart:async';
import 'package:flutter/material.dart';
import 'package:bitchat_messenger/core/theme.dart';
import 'package:bitchat_messenger/features/calls/services/call_service.dart';
import 'package:bitchat_messenger/core/database_service.dart';
import 'package:bitchat_messenger/features/chat/services/message_service.dart';
import 'package:flutter_callkit_incoming/flutter_callkit_incoming.dart';
import 'package:bitchat_messenger/features/calls/screens/incoming_call_screen.dart';
import 'package:bitchat_messenger/features/calls/screens/in_call_screen.dart';
import 'package:bitchat_messenger/features/chat/screens/chats_screen.dart';
import 'package:bitchat_messenger/features/campfire/screens/campfire_tab.dart';
import 'package:bitchat_messenger/features/campfire/services/campfire_service.dart';
import 'package:bitchat_messenger/features/groups/services/group_service.dart';
import 'package:bitchat_messenger/features/profile/screens/profile_screen.dart';
import 'package:bitchat_messenger/features/radar/radar_screen.dart';

class HomeScreen extends StatefulWidget {
  final DatabaseService dbService;
  final MessageService messageService;
  final CallService callService;
  final GroupService groupService;
  final CampfireService? campfireService;

  const HomeScreen({
    super.key,
    required this.dbService,
    required this.messageService,
    required this.callService,
    required this.groupService,
    this.campfireService,
  });

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  int _currentIndex = 0;
  int _totalUnread = 0;
  StreamSubscription? _messageSub;
  StreamSubscription? _groupSub;
  StreamSubscription? _callSub;
  bool _incomingCallShowing = false;
  Timer? _unreadDebounce;

  late final List<Widget> _screens;

  @override
  void initState() {
    super.initState();
    _loadUnread();
    void refreshBadge(Object? _) {
      if (_currentIndex == 0) return; // chats tab visible — badge not shown
      _unreadDebounce?.cancel();
      _unreadDebounce = Timer(const Duration(milliseconds: 300), _loadUnread);
    }

    _messageSub = widget.messageService.messageStream.listen(refreshBadge);
    _groupSub = widget.groupService.groupUpdates.listen(refreshBadge);

    // Show incoming call screen when a call arrives
    _callSub = widget.callService.callStateStream.listen((session) {
      if (session != null &&
          session.state == CallState.ringing &&
          session.direction == CallDirection.incoming) {
        _showIncomingCall(session);
      }
    });

    // Handle the case where a call offer arrived before HomeScreen was mounted
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final pending = widget.callService.currentCall;
      if (pending != null &&
          pending.state == CallState.ringing &&
          pending.direction == CallDirection.incoming) {
        _showIncomingCall(pending);
      }
    });

    _screens = [
      // Tab 0 — Chats (home: conversations + contacts + nearby strip)
      ChatsScreen(
        dbService: widget.dbService,
        messageService: widget.messageService,
        callService: widget.callService,
        groupService: widget.groupService,
      ),
      // Tab 1 — Radar (people around you; search for people far away)
      RadarScreen(
        messageService: widget.messageService,
        callService: widget.callService,
        campfireService: widget.campfireService,
      ),
      // Tab 2 — Campfire (light one, walk in, or go back to yours)
      CampfireTab(
        messageService: widget.messageService,
        campfireService: widget.campfireService,
      ),
      // Tab 3 — Profile
      ProfileScreen(messageService: widget.messageService),
    ];
  }

  void _showIncomingCall(CallSession session, {bool inApp = false}) async {
    if (!mounted || _incomingCallShowing) return;

    // Already answered on the phone's own ringing screen: skip the in-app
    // one and go straight into the call.
    if (widget.callService.shouldAutoAnswer(session)) {
      widget.callService.autoAnswerCallId = null;
      _incomingCallShowing = true;
      // An iPhone keeps its call screen until the call is over.
      if (!widget.callService.usesCallKit) FlutterCallkitIncoming.endAllCalls();
      try {
        await widget.callService.acceptCall();
      } catch (_) {
        _incomingCallShowing = false;
        return;
      }
      if (!mounted) {
        _incomingCallShowing = false;
        return;
      }
      if (widget.callService.currentCall?.state == CallState.ringing) {
        // Couldn't answer (microphone blocked): ring inside the app instead.
        _incomingCallShowing = false;
        _showIncomingCall(session, inApp: true);
        return;
      }
      await Navigator.of(context).push(
        MaterialPageRoute(
          builder: (_) => InCallScreen(callService: widget.callService),
        ),
      );
      _incomingCallShowing = false;
      return;
    }

    if (widget.callService.usesCallKit && !inApp) return; // iOS is ringing

    _incomingCallShowing = true;
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => IncomingCallScreen(
          session: session,
          callService: widget.callService,
        ),
      ),
    ).whenComplete(() => _incomingCallShowing = false);
  }

  Future<void> _loadUnread() async {
    final counts = await widget.messageService.getUnreadCounts();
    final groups = await widget.dbService
        .getGroupUnreadCounts(widget.messageService.publicKey ?? '');
    final total = [...counts.values, ...groups.values]
        .fold(0, (sum, c) => sum + c);
    if (mounted) setState(() => _totalUnread = total);
  }

  @override
  void dispose() {
    _unreadDebounce?.cancel();
    _messageSub?.cancel();
    _groupSub?.cancel();
    _callSub?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: _screens[_currentIndex],
      bottomNavigationBar: Container(
        decoration: BoxDecoration(
          border: Border(
            top: BorderSide(
              color: Theme.of(context).dividerTheme.color ??
                  Theme.of(context).dividerColor,
              width: 0.5,
            ),
          ),
        ),
        child: NavigationBar(
          selectedIndex: _currentIndex,
          onDestinationSelected: (index) {
            setState(() => _currentIndex = index);
            // Reload badge count when switching away from chats — do not zero manually,
            // let _loadUnread() compute the real count from DB
            if (index != 0) _loadUnread();
          },
          height: 60,
          destinations: <NavigationDestination>[
            NavigationDestination(
              icon: Badge(
                isLabelVisible: _totalUnread > 0 && _currentIndex != 0,
                label: Text(
                  _totalUnread > 99 ? '99+' : '$_totalUnread',
                  style: const TextStyle(fontSize: 9),
                ),
                backgroundColor: AppColors.primary,
                textColor: Colors.white,
                child: const Icon(Icons.chat_bubble_outline, size: 22),
              ),
              selectedIcon: const Icon(Icons.chat_bubble, size: 22),
              label: 'Chats',
            ),
            const NavigationDestination(
              icon: Icon(Icons.radar_outlined, size: 22),
              selectedIcon: Icon(Icons.radar, size: 22),
              label: 'Radar',
            ),
            const NavigationDestination(
              icon: Icon(Icons.local_fire_department_outlined, size: 22),
              selectedIcon: Icon(Icons.local_fire_department, size: 22),
              label: 'Campfire',
            ),
            const NavigationDestination(
              icon: Icon(Icons.person_outline, size: 22),
              selectedIcon: Icon(Icons.person, size: 22),
              label: 'Profile',
            ),
          ],
        ),
      ),
    );
  }
}
