import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:bitchat_messenger/core/labels.dart';
import 'package:bitchat_messenger/core/theme.dart';
import 'package:bitchat_messenger/core/key_manager.dart';
import 'package:bitchat_messenger/core/widgets/chat_look.dart';
import 'package:bitchat_messenger/core/widgets/look.dart';
import 'package:bitchat_messenger/features/contacts/models/contact.dart';
import 'package:bitchat_messenger/features/profile/screens/backup_form.dart';
import 'package:bitchat_messenger/features/profile/services/backup_service.dart';

class OnboardingScreen extends StatefulWidget {
  final KeyManager keyManager;
  final Future<void> Function(KeyManager) onComplete;

  const OnboardingScreen({
    super.key,
    required this.keyManager,
    required this.onComplete,
  });

  @override
  State<OnboardingScreen> createState() => _OnboardingScreenState();
}

enum _Step { welcome, backup, restore }

class _OnboardingScreenState extends State<OnboardingScreen> {
  _Step _step = _Step.welcome;

  void _go(_Step step) => setState(() => _step = step);

  @override
  Widget build(BuildContext context) => AnimatedSwitcher(
        duration: const Duration(milliseconds: 300),
        child: switch (_step) {
          _Step.welcome => _WelcomeView(
              keyManager: widget.keyManager,
              onCreated: () => _go(_Step.backup),
              onRestore: () => _go(_Step.restore),
            ),
          _Step.backup => _BackupView(
              keyManager: widget.keyManager,
              onComplete: widget.onComplete,
            ),
          _Step.restore => _RestoreView(
              keyManager: widget.keyManager,
              onComplete: widget.onComplete,
              onBack: () => _go(_Step.welcome),
            ),
        },
      );
}

// ── Welcome ──────────────────────────────────────────────────────────────────

/// The blue of the first screen, also while the app starts.
class WelcomeGround extends StatelessWidget {
  const WelcomeGround({super.key, required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) => AnnotatedRegion<SystemUiOverlayStyle>(
        value: SystemUiOverlayStyle.light,
        child: Scaffold(
          backgroundColor: const Color(0xFF073A86),
          body: DecoratedBox(
            decoration: const BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [AppColors.primary, Color(0xFF073A86)],
              ),
            ),
            child: child,
          ),
        ),
      );
}

class ReachLogo extends StatelessWidget {
  const ReachLogo({super.key});

  @override
  Widget build(BuildContext context) => Container(
        width: 80,
        height: 80,
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(24),
          boxShadow: const [
            BoxShadow(
                color: Color(0x40000000),
                blurRadius: 30,
                offset: Offset(0, 14)),
          ],
        ),
        child: const Icon(Icons.sensors, size: 46, color: AppColors.primary),
      );
}

class _WelcomeView extends StatefulWidget {
  const _WelcomeView({
    required this.keyManager,
    required this.onCreated,
    required this.onRestore,
  });

  final KeyManager keyManager;
  final VoidCallback onCreated;
  final VoidCallback onRestore;

  @override
  State<_WelcomeView> createState() => _WelcomeViewState();
}

class _WelcomeViewState extends State<_WelcomeView> {
  final _name = TextEditingController();
  bool _creating = false;
  String? _error;

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  Future<void> _create() async {
    if (_creating) return;
    final name = _name.text.trim();
    final problem = nameProblem(name);
    setState(() {
      _error = problem;
      _creating = problem == null;
    });
    if (problem != null) return;
    try {
      await widget.keyManager.generateKeyPair();
      await widget.keyManager.setUsername(name);
    } catch (e) {
      debugPrint('[KEYS] could not create the account: $e');
      if (!mounted) return;
      setState(() {
        _creating = false;
        _error = 'This phone couldn\'t save your account. Please try again.';
      });
      return;
    }
    if (mounted) widget.onCreated();
  }

  @override
  Widget build(BuildContext context) {
    const soft = Color(0xE6FFFFFF);
    return WelcomeGround(
      child: FillOrScroll(
        padding: const EdgeInsets.fromLTRB(22, 24, 22, 20),
        children: [
          const Spacer(),
          const Center(child: ReachLogo()),
          const SizedBox(height: 22),
          const Text('Message anyone.\nEven offline.',
              textAlign: TextAlign.center,
              style: TextStyle(
                  fontSize: 28,
                  height: 1.15,
                  letterSpacing: -0.6,
                  fontWeight: FontWeight.w800,
                  color: Colors.white)),
          const SizedBox(height: 12),
          const Text(
            'Reach works over the internet, and phone-to-phone over Bluetooth '
            'when there is none.',
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 15, height: 1.5, color: soft),
          ),
          const SizedBox(height: 26),
          _nameField(),
          const SizedBox(height: 18),
          const StepDots(at: 0),
          const SizedBox(height: 14),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: Colors.white,
              foregroundColor: AppColors.primaryDeep,
              disabledBackgroundColor: const Color(0xCCFFFFFF),
            ),
            onPressed: _creating ? null : _create,
            child: _creating
                ? const SizedBox.square(
                    dimension: 20,
                    child: CircularProgressIndicator(
                        strokeWidth: 2, color: AppColors.primary))
                : const Text('Create my account'),
          ),
          const SizedBox(height: 10),
          OutlinedButton(
            style: OutlinedButton.styleFrom(
              foregroundColor: Colors.white,
              side: const BorderSide(color: Color(0x80FFFFFF), width: 1.5),
            ),
            onPressed: _creating ? null : widget.onRestore,
            child: const Text('I have a backup'),
          ),
          const SizedBox(height: 16),
          const Text(
            '🔒 Your keys are created on this phone.\n'
            'Only you can read your messages.',
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 12.5, height: 1.45, color: soft),
          ),
          const Spacer(),
        ],
      ),
    );
  }

  Widget _nameField() {
    return Container(
      padding: const EdgeInsets.fromLTRB(15, 11, 15, 11),
      decoration: BoxDecoration(
          color: Colors.white, borderRadius: BorderRadius.circular(14)),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const ExcludeSemantics(
            child: Text('YOUR NAME',
                style: TextStyle(
                    fontSize: 11,
                    letterSpacing: 0.5,
                    fontWeight: FontWeight.w700,
                    color: AppColors.textMuted)),
          ),
          Semantics(
            label: 'Your name',
            child: TextField(
              controller: _name,
              enabled: !_creating,
              maxLength: maxNameLength,
              textCapitalization: TextCapitalization.words,
              textInputAction: TextInputAction.done,
              cursorColor: AppColors.primary,
              style: const TextStyle(
                  fontSize: 17,
                  fontWeight: FontWeight.w700,
                  color: AppColors.textPrimary),
              decoration: const InputDecoration(
                hintText: 'What people call you',
                hintStyle: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w500,
                    color: AppColors.textMuted),
                counterText: '',
                isDense: true,
                filled: false,
                border: InputBorder.none,
                enabledBorder: InputBorder.none,
                focusedBorder: InputBorder.none,
                disabledBorder: InputBorder.none,
                contentPadding: EdgeInsets.symmetric(vertical: 5),
              ),
              onChanged: (_) {
                if (_error != null) setState(() => _error = null);
              },
              onSubmitted: (_) => _create(),
            ),
          ),
          if (_error != null)
            Semantics(
              liveRegion: true,
              child: Text(_error!,
                  style: const TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: AppColors.error)),
            ),
        ],
      ),
    );
  }
}

/// Which of the two steps this is: the account, then its backup.
class StepDots extends StatelessWidget {
  const StepDots({super.key, required this.at, this.color = Colors.white});
  final int at;
  final Color color;

  @override
  Widget build(BuildContext context) => Semantics(
        label: 'Step ${at + 1} of 2',
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            for (var i = 0; i < 2; i++)
              Container(
                width: 22,
                height: 5,
                margin: const EdgeInsets.symmetric(horizontal: 3),
                decoration: BoxDecoration(
                  color: i == at ? color : color.withAlpha(90),
                  borderRadius: BorderRadius.circular(99),
                ),
              ),
          ],
        ),
      );
}

// ── Backup view ──────────────────────────────────────────────────────────────

class _BackupView extends StatelessWidget {
  const _BackupView(
      {required this.keyManager, required this.onComplete});
  final KeyManager keyManager;
  final Future<void> Function(KeyManager) onComplete;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Back up your account'),
        automaticallyImplyLeading: false,
      ),
      body: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 20, 20, 28),
        child: SafeArea(
          top: false,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const StepDots(at: 1, color: AppColors.primary),
              const SizedBox(height: 18),
              const NoticeBanner(
                margin: EdgeInsets.only(bottom: 18),
                icon: Icons.key_outlined,
                tone: Tone.amber,
                title: 'A lost phone means a lost account',
                text: 'There is no phone number or email behind your account. '
                    'It exists only on this phone, until you back it up.',
              ),
              BackupForm(
                account: (
                  privateKey: keyManager.privateKey!,
                  publicKey: keyManager.publicKey!,
                  name: keyManager.username ?? '',
                ),
                cancelLabel: 'Skip for now',
                onCancel: () async {
                  await BackupService().snoozeReminder(const Duration(days: 1));
                  await onComplete(keyManager);
                },
                onDone: () => onComplete(keyManager),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// ── Restore view ─────────────────────────────────────────────────────────────

class _RestoreView extends StatefulWidget {
  final KeyManager keyManager;
  final Future<void> Function(KeyManager) onComplete;
  final VoidCallback onBack;

  const _RestoreView({
    required this.keyManager,
    required this.onComplete,
    required this.onBack,
  });

  @override
  State<_RestoreView> createState() => _RestoreViewState();
}

class _RestoreViewState extends State<_RestoreView> {
  final _shortIdController = TextEditingController();
  final _passwordController = TextEditingController();
  bool _obscure = true;
  bool _loading = false;
  String? _error;

  @override
  void dispose() {
    _shortIdController.dispose();
    _passwordController.dispose();
    super.dispose();
  }

  Future<void> _restore() async {
    final shortId = _shortIdController.text.trim().replaceAll('#', '');
    final password = _passwordController.text;

    if (shortId.length != 8 || !shortId.isDigit()) {
      setState(() => _error = 'Your ID has 8 digits.');
      return;
    }
    if (password.isEmpty) {
      setState(() => _error = 'Enter your backup password.');
      return;
    }

    setState(() {
      _loading = true;
      _error = null;
    });

    final result = await BackupService().restoreFromServer(shortId, password);
    if (!mounted) return;
    final privateKey = result.privateKey;
    if (privateKey == null) {
      setState(() {
        _loading = false;
        _error = result.error;
      });
      return;
    }

    final keyApi = widget.keyManager.keyApi;
    if (!keyApi.isValidPrivateKey(privateKey)) {
      setState(() {
        _loading = false;
        _error = 'Restored key is invalid. Try again.';
      });
      return;
    }
    final publicKey = keyApi.getPublicKey(privateKey);
    final derivedShortId = Contact.shortIdFor(publicKey);

    if (derivedShortId != shortId) {
      setState(() {
        _loading = false;
        _error = 'This backup belongs to another ID.';
      });
      return;
    }

    await widget.keyManager.loadKeys(privateKey, publicKey);
    await widget.onComplete(widget.keyManager);
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && !_loading) widget.onBack();
      },
      child: Scaffold(
        appBar: AppBar(
          leading: BackButton(onPressed: _loading ? null : widget.onBack),
          title: const Text('Restore backup'),
        ),
        body: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 24, 20, 28),
          child: SafeArea(
            top: false,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  'Enter your ID and the password you chose for your backup.',
                  style: TextStyle(
                      fontSize: 15,
                      height: 1.5,
                      color: isDark
                          ? AppColors.darkTextSecondary
                          : AppColors.textSecondary),
                ),
                const SizedBox(height: 22),
                TextField(
                  controller: _shortIdController,
                  enabled: !_loading,
                  keyboardType: TextInputType.number,
                  maxLength: 9, // also when typed with the #
                  decoration: const InputDecoration(
                    labelText: 'Your ID, 8 digits',
                    prefixText: '#',
                    counterText: '',
                  ),
                ),
                const SizedBox(height: 14),
                TextField(
                  controller: _passwordController,
                  enabled: !_loading,
                  obscureText: _obscure,
                  autocorrect: false,
                  enableSuggestions: false,
                  onSubmitted: (_) => _restore(),
                  decoration: InputDecoration(
                    labelText: 'Backup password',
                    suffixIcon: IconButton(
                      tooltip: _obscure ? 'Show password' : 'Hide password',
                      icon: Icon(
                          _obscure ? Icons.visibility_off : Icons.visibility,
                          size: 20),
                      onPressed: () => setState(() => _obscure = !_obscure),
                    ),
                  ),
                ),
                if (_error != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 12),
                    child: Text(_error!,
                        style: TextStyle(
                            fontSize: 14,
                            color: isDark
                                ? const Color(0xFFFCA5A5)
                                : AppColors.error)),
                  ),
                const SizedBox(height: 24),
                FilledButton(
                  onPressed: _loading ? null : _restore,
                  child: _loading
                      ? const SizedBox.square(
                          dimension: 20,
                          child: CircularProgressIndicator(strokeWidth: 2))
                      : const Text('Restore'),
                ),
                const SizedBox(height: 6),
                TextButton(
                  onPressed: _loading ? null : widget.onBack,
                  child: const Text('No backup? Create a new account'),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

extension on String {
  bool isDigit() => RegExp(r'^\d+$').hasMatch(this);
}
