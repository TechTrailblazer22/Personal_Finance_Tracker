import 'package:flutter/material.dart';

import '../services/app_services.dart';
import '../services/finance_api.dart';
import '../ui/widgets.dart';
import 'server_address_dialog.dart';

/// Sign in or create an account. The same email + password works on the website.
class AuthScreen extends StatefulWidget {
  const AuthScreen({super.key});

  static final RegExp _emailPattern = RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$');

  static bool isValidEmail(String value) => _emailPattern.hasMatch(value.trim());

  @override
  State<AuthScreen> createState() => _AuthScreenState();
}

class _AuthScreenState extends State<AuthScreen> {
  final _name = TextEditingController();
  final _email = TextEditingController();
  final _password = TextEditingController();

  bool _registering = false;
  bool _showPassword = false;
  bool _busy = false;
  bool _submitted = false;
  String? _error;
  bool _addressProblem = false;

  @override
  void dispose() {
    _name.dispose();
    _email.dispose();
    _password.dispose();
    super.dispose();
  }

  String? get _emailError => _submitted && !AuthScreen.isValidEmail(_email.text) ? 'Enter a valid email address' : null;

  String? get _passwordError {
    if (!_submitted) return null;
    if (_password.text.isEmpty) return 'Enter your password';
    if (_registering && _password.text.length < 6) return 'Use at least 6 characters';
    return null;
  }

  bool get _valid =>
      AuthScreen.isValidEmail(_email.text) && _password.text.isNotEmpty && (!_registering || _password.text.length >= 6);

  Future<void> _submit() async {
    setState(() {
      _submitted = true;
      _error = null;
      _addressProblem = false;
    });
    if (!_valid || _busy) return;

    final session = ServicesScope.of(context).session;
    setState(() => _busy = true);
    try {
      if (_registering) {
        await session.register(_name.text, _email.text, _password.text);
      } else {
        await session.signIn(_email.text, _password.text);
      }
      // StartupGate reacts to the new session; nothing to navigate here
    } on ApiException catch (e) {
      if (mounted) {
        setState(() {
          _error = e.message;
          _addressProblem = e.addressProblem;
        });
      }
    } catch (_) {
      if (mounted) setState(() => _error = 'Something went wrong. Please try again.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final notice = ServicesScope.of(context).session.notice;

    return Scaffold(
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 440),
              child: AutofillGroup(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Icon(Icons.account_balance_wallet_outlined, size: 48, color: theme.colorScheme.primary),
                    const SizedBox(height: 12),
                    Text(
                      'Finance Tracker',
                      textAlign: TextAlign.center,
                      style: theme.textTheme.headlineMedium?.copyWith(fontWeight: FontWeight.w800),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      _registering ? 'Create your account' : 'Sign in to see your payments',
                      textAlign: TextAlign.center,
                      style: theme.textTheme.bodyLarge?.copyWith(color: theme.colorScheme.onSurfaceVariant),
                    ),
                    const SizedBox(height: 24),
                    SegmentedButton<bool>(
                      key: const Key('auth_mode'),
                      segments: const [
                        ButtonSegment(value: false, label: Text('Sign in')),
                        ButtonSegment(value: true, label: Text('Create account')),
                      ],
                      selected: {_registering},
                      onSelectionChanged: _busy ? null : (s) => setState(() {
                            _registering = s.first;
                            _error = null;
                            _submitted = false;
                          }),
                    ),
                    const SizedBox(height: 20),
                    if (notice != null) ...[
                      InfoBanner(message: notice, tone: Tone.warn, icon: Icons.lock_clock_outlined),
                      const SizedBox(height: 16),
                    ],
                    if (_registering) ...[
                      TextField(
                        key: const Key('name_field'),
                        controller: _name,
                        textCapitalization: TextCapitalization.words,
                        textInputAction: TextInputAction.next,
                        autofillHints: const [AutofillHints.name],
                        decoration: const InputDecoration(labelText: 'Name (optional)', prefixIcon: Icon(Icons.person_outline)),
                      ),
                      const SizedBox(height: 14),
                    ],
                    TextField(
                      key: const Key('email_field'),
                      controller: _email,
                      keyboardType: TextInputType.emailAddress,
                      textInputAction: TextInputAction.next,
                      autocorrect: false,
                      autofillHints: const [AutofillHints.email],
                      onChanged: (_) => setState(() {}),
                      decoration: InputDecoration(
                        labelText: 'Email',
                        prefixIcon: const Icon(Icons.alternate_email),
                        errorText: _emailError,
                      ),
                    ),
                    const SizedBox(height: 14),
                    TextField(
                      key: const Key('password_field'),
                      controller: _password,
                      obscureText: !_showPassword,
                      textInputAction: TextInputAction.done,
                      autofillHints: [_registering ? AutofillHints.newPassword : AutofillHints.password],
                      onChanged: (_) => setState(() {}),
                      onSubmitted: (_) => _submit(),
                      decoration: InputDecoration(
                        labelText: 'Password',
                        prefixIcon: const Icon(Icons.lock_outline),
                        errorText: _passwordError,
                        helperText: _registering ? 'At least 6 characters' : null,
                        suffixIcon: IconButton(
                          tooltip: _showPassword ? 'Hide password' : 'Show password',
                          icon: Icon(_showPassword ? Icons.visibility_off_outlined : Icons.visibility_outlined),
                          onPressed: () => setState(() => _showPassword = !_showPassword),
                        ),
                      ),
                    ),
                    if (_error != null) ...[
                      const SizedBox(height: 14),
                      Semantics(
                        liveRegion: true,
                        child: InfoBanner(
                          key: const Key('auth_error'),
                          message: _error!,
                          tone: Tone.bad,
                          icon: Icons.error_outline,
                          actionLabel: _addressProblem ? 'Fix address' : null,
                          onAction: _addressProblem ? () => showServerAddressDialog(context) : null,
                        ),
                      ),
                    ],
                    const SizedBox(height: 20),
                    FilledButton(
                      key: const Key('auth_submit'),
                      onPressed: _busy ? null : _submit,
                      child: _busy
                          ? const SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2.5))
                          : Text(_registering ? 'Create account' : 'Sign in'),
                    ),
                    const SizedBox(height: 8),
                    Center(
                      child: TextButton.icon(
                        key: const Key('connection_settings'),
                        onPressed: () => showServerAddressDialog(context),
                        icon: const Icon(Icons.settings_ethernet, size: 18),
                        label: const Text('Connection settings'),
                      ),
                    ),
                    if (!_registering) ...[
                      const SizedBox(height: 12),
                      const InfoBanner(
                        key: Key('google_hint'),
                        message: 'Signed up on the website with Google or Microsoft? Open the website, go to your '
                            'profile and set a "Mobile app password", then sign in here with the same email.',
                        icon: Icons.help_outline,
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
