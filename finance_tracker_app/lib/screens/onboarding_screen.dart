import 'package:flutter/material.dart';

import '../models/permission_state.dart';
import '../services/onboarding_controller.dart';
import '../services/permission_service.dart';
import '../services/storage_service.dart';

/// First-run flow: links the account email, asks for the SMS and notification permissions
/// automatically, and walks the user through Android's "Allow restricted settings" gate.
class OnboardingScreen extends StatefulWidget {
  const OnboardingScreen({
    super.key,
    required this.onFinished,
    this.allowSkip = true,
    this.controller,
    this.storage,
  });

  /// Called after "Continue" or "Skip for now".
  final VoidCallback onFinished;
  final bool allowSkip;

  /// Injected by tests; defaults to the real Android implementation.
  final OnboardingController? controller;
  final StorageService? storage;

  static final RegExp _emailPattern = RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$');

  static bool isValidEmail(String value) => _emailPattern.hasMatch(value.trim());

  @override
  State<OnboardingScreen> createState() => _OnboardingScreenState();
}

class _OnboardingScreenState extends State<OnboardingScreen> with WidgetsBindingObserver {
  late final OnboardingController _controller =
      widget.controller ?? OnboardingController(AndroidPermissionGateway());
  late final StorageService _storage = widget.storage ?? StorageService();
  final TextEditingController _email = TextEditingController();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _controller.addListener(_onChanged);
    _email.addListener(_onChanged);
    _storage.getUserEmail().then((saved) {
      if (mounted && _email.text.isEmpty) _email.text = saved;
    });
    // Ask straight away: the system SMS dialog appears as soon as the screen is up
    WidgetsBinding.instance.addPostFrameCallback((_) => _controller.runFirstOpenSequence());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _controller.removeListener(_onChanged);
    _email.dispose();
    if (widget.controller == null) _controller.dispose();
    super.dispose();
  }

  void _onChanged() {
    if (mounted) setState(() {});
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Back from a system settings screen: re-check and continue where we left off
    if (state == AppLifecycleState.resumed) _controller.onAppResumed();
  }

  bool get _emailOk => OnboardingScreen.isValidEmail(_email.text);

  Future<void> _continue() async {
    await _storage.setUserEmail(_email.text.trim().toLowerCase());
    await _storage.setOnboardingSkipped(false);
    widget.onFinished();
  }

  Future<void> _skip() async {
    if (_emailOk) await _storage.setUserEmail(_email.text.trim().toLowerCase());
    await _storage.setOnboardingSkipped(true);
    widget.onFinished();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final snap = _controller.snapshot;
    final ready = snap.requiredGranted && _emailOk;

    return Scaffold(
      body: SafeArea(
        child: Column(
          children: [
            Expanded(
              child: ListView(
                padding: const EdgeInsets.fromLTRB(20, 24, 20, 12),
                children: [
                  Icon(Icons.account_balance_wallet_outlined, size: 44, color: theme.colorScheme.primary),
                  const SizedBox(height: 12),
                  Text('Set up Finance Tracker',
                      style: theme.textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.bold)),
                  const SizedBox(height: 6),
                  Text(
                    'Three quick steps so your payments show up on your dashboard automatically.',
                    style: theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant),
                  ),
                  const SizedBox(height: 20),
                  _stepHeader(theme, '1', 'Your account'),
                  const SizedBox(height: 8),
                  TextField(
                    key: const Key('email_field'),
                    controller: _email,
                    keyboardType: TextInputType.emailAddress,
                    autocorrect: false,
                    decoration: InputDecoration(
                      labelText: 'Email you sign in with on the website',
                      prefixIcon: const Icon(Icons.alternate_email),
                      border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
                      errorText: _email.text.isNotEmpty && !_emailOk ? 'Enter a valid email address' : null,
                      helperText: 'Payments from this phone appear under this account',
                    ),
                  ),
                  const SizedBox(height: 22),
                  _stepHeader(theme, '2', 'Permissions'),
                  const SizedBox(height: 8),
                  // Right under the header, so it is on screen exactly when a permission gets blocked
                  if (snap.needsRestrictedSettingsHelp) _restrictedSettingsHelp(theme),
                  _permissionCard(
                    theme,
                    snap,
                    AppPermission.sms,
                    icon: Icons.sms_outlined,
                    title: 'Read SMS',
                    why: 'Import your past bank and UPI messages. Only payment messages are sent to your account; '
                        'personal chats never leave this phone.',
                  ),
                  _permissionCard(
                    theme,
                    snap,
                    AppPermission.notificationAccess,
                    icon: Icons.notifications_active_outlined,
                    title: 'Notification access',
                    why: 'Capture payment alerts from Google Pay, PhonePe, Paytm and bank apps the moment they arrive.',
                    actionLabel: 'Open settings',
                  ),
                  _permissionCard(
                    theme,
                    snap,
                    AppPermission.postNotifications,
                    icon: Icons.campaign_outlined,
                    title: 'Show notifications',
                    why: 'Let the app tell you when something needs attention.',
                  ),
                  _permissionCard(
                    theme,
                    snap,
                    AppPermission.battery,
                    icon: Icons.battery_charging_full_outlined,
                    title: 'Keep running in background',
                    why: 'Stops the phone from putting the alert listener to sleep.',
                    actionLabel: 'Allow',
                  ),
                  if (snap.requiredGranted)
                    Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: Row(
                        children: [
                          const Icon(Icons.check_circle, color: Colors.green),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text('Permissions done. ${_emailOk ? "You are ready." : "Enter your email to continue."}',
                                style: theme.textTheme.bodyMedium?.copyWith(color: Colors.green)),
                          ),
                        ],
                      ),
                    ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 4, 20, 16),
              child: Column(
                children: [
                  SizedBox(
                    width: double.infinity,
                    child: FilledButton(
                      key: const Key('continue_button'),
                      onPressed: ready ? _continue : null,
                      style: FilledButton.styleFrom(padding: const EdgeInsets.symmetric(vertical: 14)),
                      child: const Text('Continue'),
                    ),
                  ),
                  if (widget.allowSkip)
                    TextButton(
                      key: const Key('skip_button'),
                      onPressed: _skip,
                      child: const Text('Skip for now'),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _stepHeader(ThemeData theme, String number, String label) => Row(
        children: [
          CircleAvatar(
            radius: 12,
            backgroundColor: theme.colorScheme.primary,
            child: Text(number, style: TextStyle(fontSize: 13, color: theme.colorScheme.onPrimary, fontWeight: FontWeight.bold)),
          ),
          const SizedBox(width: 10),
          Text(label, style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.bold)),
        ],
      );

  Widget _permissionCard(
    ThemeData theme,
    PermissionSnapshot snap,
    AppPermission permission, {
    required IconData icon,
    required String title,
    required String why,
    String actionLabel = 'Allow',
  }) {
    final status = snap.of(permission);
    final granted = status == PermStatus.granted;
    final blocked = status == PermStatus.blocked;

    final chipText = granted
        ? 'GRANTED'
        : blocked
            ? 'BLOCKED'
            : permission.isRequired
                ? 'REQUIRED'
                : permission == AppPermission.battery
                    ? 'RECOMMENDED'
                    : 'OPTIONAL';
    final chipColor = granted ? Colors.green : (blocked ? Colors.red : (permission.isRequired ? Colors.orange : Colors.blueGrey));

    return Card(
      key: Key('perm_${permission.name}'),
      margin: const EdgeInsets.only(bottom: 10),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(icon, color: granted ? Colors.green : theme.colorScheme.primary),
                const SizedBox(width: 10),
                Expanded(child: Text(title, style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.bold))),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                  decoration: BoxDecoration(
                    color: chipColor.withAlpha(30),
                    borderRadius: BorderRadius.circular(20),
                    border: Border.all(color: chipColor.withAlpha(120)),
                  ),
                  child: Text(chipText, style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold, color: chipColor)),
                ),
              ],
            ),
            const SizedBox(height: 6),
            Text(why, style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
            if (!granted) ...[
              const SizedBox(height: 10),
              Align(
                alignment: Alignment.centerRight,
                child: FilledButton.tonal(
                  key: Key('grant_${permission.name}'),
                  onPressed: _controller.busy ? null : () => _controller.grant(permission),
                  child: Text(blocked ? 'Try again' : actionLabel),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  /// Android blocks SMS and Notification access for apps installed from a file until the user opts in.
  Widget _restrictedSettingsHelp(ThemeData theme) {
    Widget step(String n, String text) => Padding(
          padding: const EdgeInsets.only(top: 6),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SizedBox(width: 22, child: Text('$n.', style: const TextStyle(fontWeight: FontWeight.bold))),
              Expanded(child: Text(text)),
            ],
          ),
        );

    return Card(
      key: const Key('restricted_help'),
      color: Colors.amber.withAlpha(35),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: Colors.amber.withAlpha(140)),
      ),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Icon(Icons.shield_outlined, color: Colors.amber),
                const SizedBox(width: 8),
                Expanded(
                  child: Text('Android is blocking this permission',
                      style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.bold)),
                ),
              ],
            ),
            const SizedBox(height: 6),
            const Text(
              'Because this app was installed from a file (not the Play Store), Android 13+ keeps SMS and '
              'notification access switched off until you allow it once:',
            ),
            step('1', 'Tap "Open App info" below.'),
            step('2', 'Tap the ⋮ menu in the top-right corner.'),
            step('3', 'Tap "Allow restricted settings" and confirm with your PIN or fingerprint.'),
            step('4', 'Come back here. We will ask again automatically.'),
            const SizedBox(height: 6),
            Text(
              'Can\'t see the menu option? Press "Try again" on a blocked permission first: Android only shows it '
              'after the app has tried once.',
              style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
            ),
            const SizedBox(height: 10),
            Align(
              alignment: Alignment.centerRight,
              child: FilledButton.icon(
                key: const Key('open_app_info'),
                onPressed: _controller.openAppInfo,
                icon: const Icon(Icons.open_in_new, size: 18),
                label: const Text('Open App info'),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
