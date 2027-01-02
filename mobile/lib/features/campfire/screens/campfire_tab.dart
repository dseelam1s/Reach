import 'dart:async';

import 'package:flutter/material.dart';
import 'package:bitchat_messenger/core/theme.dart';
import 'package:bitchat_messenger/features/campfire/screens/campfire_screen.dart';
import 'package:bitchat_messenger/features/campfire/services/campfire_service.dart';
import 'package:bitchat_messenger/features/chat/services/message_service.dart';

// Shared by the Campfire tab and the radar.

void openCampfire(
    BuildContext context, CampfireService fire, MessageService messages) {
  Navigator.push(
    context,
    MaterialPageRoute(
      builder: (_) =>
          CampfireScreen(campfireService: fire, messageService: messages),
    ),
  );
}

/// Goes to my fire if there is one (or its embers), otherwise offers to
/// light one.
Future<void> lightOrOpenCampfire(BuildContext context, CampfireService fire,
    MessageService messages) async {
  if (fire.inFire || fire.pendingBurn != null) {
    openCampfire(context, fire, messages);
    return;
  }
  final isDark = Theme.of(context).brightness == Brightness.dark;
  final confirmed = await showModalBottomSheet<bool>(
    context: context,
    builder: (ctx) => Padding(
      padding: EdgeInsets.fromLTRB(
          24, 24, 24, 24 + MediaQuery.of(ctx).viewPadding.bottom),
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        const Text('🔥', style: TextStyle(fontSize: 40)),
        const SizedBox(height: 10),
        const Text('Light a campfire?',
            style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800)),
        const SizedBox(height: 8),
        Text(
          'A room that exists while people are together — anyone in range '
          'sees the flame and can walk in. It burns when everyone leaves; '
          'nothing is saved.',
          textAlign: TextAlign.center,
          style: TextStyle(
              fontSize: 12.5,
              height: 1.5,
              color: isDark ? AppColors.darkTextMuted : AppColors.textMuted),
        ),
        const SizedBox(height: 18),
        SizedBox(
          width: double.infinity,
          child: FilledButton(
            style: FilledButton.styleFrom(backgroundColor: AppColors.fire),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Light it 🔥',
                style: TextStyle(fontWeight: FontWeight.w800)),
          ),
        ),
      ]),
    ),
  );
  if (confirmed != true || !context.mounted) return;
  final err = await fire.light();
  if (!context.mounted) return;
  if (err != null) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(err)));
    return;
  }
  openCampfire(context, fire, messages);
}

void showFlameSheet(BuildContext context, CampfireService fire,
    MessageService messages, NearbyFire flame) {
  final isDark = Theme.of(context).brightness == Brightness.dark;
  showModalBottomSheet(
    context: context,
    builder: (ctx) => Padding(
      padding: EdgeInsets.fromLTRB(
          24, 24, 24, 24 + MediaQuery.of(ctx).viewPadding.bottom),
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        const Text('🔥', style: TextStyle(fontSize: 40)),
        const SizedBox(height: 10),
        const Text('Campfire',
            style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800)),
        const SizedBox(height: 4),
        Text('lit by ${flame.litBy} · ${flame.count} around it',
            style: TextStyle(
                fontSize: 12,
                color: isDark ? AppColors.darkTextMuted : AppColors.textMuted)),
        const SizedBox(height: 12),
        Container(
          width: double.infinity,
          padding: const EdgeInsets.symmetric(vertical: 8),
          decoration: BoxDecoration(
            color: AppColors.coral.withAlpha(22),
            borderRadius: BorderRadius.circular(10),
          ),
          child: const Text('You\'re close enough to join',
              textAlign: TextAlign.center,
              style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: AppColors.coral)),
        ),
        const SizedBox(height: 14),
        Row(children: [
          Expanded(
            child: OutlinedButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Not now'),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: FilledButton(
              style: FilledButton.styleFrom(backgroundColor: AppColors.fire),
              onPressed: () async {
                Navigator.pop(ctx);
                final ok = await fire.join(flame.fireId);
                if (!context.mounted) return;
                if (ok) {
                  openCampfire(context, fire, messages);
                } else {
                  ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
                      content: Text(
                          'Couldn\'t reach the fire — walk a little closer and try again')));
                }
              },
              child: const Text('Walk in',
                  style: TextStyle(fontWeight: FontWeight.w800)),
            ),
          ),
        ]),
      ]),
    ),
  );
}

/// The Campfire tab: my fire if I'm at one, the fires in range, or a button
/// to light one.
class CampfireTab extends StatefulWidget {
  final MessageService messageService;
  final CampfireService? campfireService;

  const CampfireTab({
    super.key,
    required this.messageService,
    this.campfireService,
  });

  @override
  State<CampfireTab> createState() => _CampfireTabState();
}

class _CampfireTabState extends State<CampfireTab> {
  final _subs = <StreamSubscription>[];

  @override
  void initState() {
    super.initState();
    final fire = widget.campfireService;
    if (fire == null) return;
    for (final changes in [fire.roomUpdates, fire.radarUpdates, fire.burns]) {
      _subs.add(changes.listen((_) {
        if (mounted) setState(() {});
      }));
    }
  }

  @override
  void dispose() {
    for (final s in _subs) {
      s.cancel();
    }
    super.dispose();
  }

  Future<void> _lightOrOpen() async {
    final fire = widget.campfireService;
    if (fire == null) return;
    await lightOrOpenCampfire(context, fire, widget.messageService);
  }

  @override
  Widget build(BuildContext context) {
    final fire = widget.campfireService;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final muted = isDark ? AppColors.darkTextMuted : AppColors.textMuted;
    final inFire = fire?.inFire ?? false;
    final burnedOut = !inFire && fire?.pendingBurn != null;
    final flames = inFire
        ? const <NearbyFire>[]
        : fire?.nearbyFires ?? const <NearbyFire>[];

    final (title, detail, button) = inFire
        ? (
            'Your campfire is burning',
            '${fire!.headcount} around the fire · lit by ${fire.litBy}',
            'Open campfire'
          )
        : burnedOut
            ? (
                'Your campfire burned out',
                'You can keep one moment from it.',
                'Pick your ember'
              )
            : (
                'No campfire yet',
                'A room for people who are together right now, over Bluetooth. '
                    'It burns when everyone leaves; nothing is saved.',
                'Light a campfire'
              );

    return Scaffold(
      appBar: AppBar(
        backgroundColor: AppColors.fireDeep,
        flexibleSpace: const DecoratedBox(
            decoration: BoxDecoration(gradient: AppDepth.fireBar)),
        title: const Text('Campfire'),
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(14, 24, 14, 24),
        children: [
          const Text('🔥',
              textAlign: TextAlign.center, style: TextStyle(fontSize: 52)),
          const SizedBox(height: 12),
          Text(title,
              textAlign: TextAlign.center,
              style:
                  const TextStyle(fontSize: 20, fontWeight: FontWeight.w800)),
          const SizedBox(height: 6),
          Text(detail,
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 13, height: 1.5, color: muted)),
          const SizedBox(height: 20),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: AppColors.fire),
            onPressed: fire == null ? null : _lightOrOpen,
            child: Text(button),
          ),
          if (flames.isNotEmpty) ...[
            const SizedBox(height: 28),
            Text('Burning near you',
                style: TextStyle(
                    fontSize: 13, fontWeight: FontWeight.w700, color: muted)),
            const SizedBox(height: 8),
            for (final f in flames)
              Card(
                margin: const EdgeInsets.only(bottom: 10),
                child: ListTile(
                  leading: const Text('🔥', style: TextStyle(fontSize: 24)),
                  title: Text('Lit by ${f.litBy}'),
                  subtitle: Text('${f.count} around it'),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () => showFlameSheet(
                      context, fire!, widget.messageService, f),
                ),
              ),
          ],
        ],
      ),
    );
  }
}
