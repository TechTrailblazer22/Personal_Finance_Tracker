import 'package:flutter/material.dart';

import '../models/finance_models.dart';
import '../services/app_services.dart';
import '../services/finance_api.dart';
import '../services/google_sign_in_gateway.dart';
import '../ui/theme.dart';
import '../ui/tokens.dart';
import '../ui/widgets.dart';
import 'forgot_password_screen.dart';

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
  AuthConfig _config = const AuthConfig();
  bool _configAsked = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_configAsked) {
      _configAsked = true;
      // Which options to offer (Google, password reset): asked once, never blocks the form
      ServicesScope.of(context).api.authConfig().then((c) {
        if (mounted) setState(() => _config = c);
      });
    }
  }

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
    if (_registering && _password.text.length < _config.minPasswordLength) return 'Use at least ${_config.minPasswordLength} characters';
    return null;
  }

  bool get _valid =>
      AuthScreen.isValidEmail(_email.text) &&
      _password.text.isNotEmpty &&
      (!_registering || _password.text.length >= _config.minPasswordLength);

  Future<void> _google() async {
    if (_busy) return;
    final services = ServicesScope.of(context);
    final messenger = ScaffoldMessenger.of(context);
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final idToken = await services.googleSignIn.idToken(serverClientId: _config.googleClientId);
      if (idToken == null) return; // closed the chooser
      await services.session.signInWithGoogle(idToken);
      final notice = services.session.afterSignInNotice;
      services.session.afterSignInNotice = null;
      if (notice != null) messenger.showSnackBar(SnackBar(content: Text(notice), duration: const Duration(seconds: 10)));
    } on GoogleSignInProblem catch (e) {
      if (mounted) setState(() => _error = e.message);
    } on ApiException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } catch (_) {
      if (mounted) setState(() => _error = 'Google sign-in did not work. Please try again or use email and password.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _forgot() => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => ForgotPasswordScreen(initialEmail: _email.text.trim())));

  Future<void> _submit() async {
    setState(() {
      _submitted = true;
      _error = null;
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
      if (mounted) setState(() => _error = e.message);
    } catch (_) {
      if (mounted) setState(() => _error = 'Something went wrong. Please try again.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = FinanceColors.of(context);
    final notice = ServicesScope.of(context).session.notice;

    return Scaffold(
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
            padding: const EdgeInsets.all(Space.xl),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 440),
              child: AutofillGroup(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    // The brand mark: the wallet on the same gradient as Home's headline band
                    Center(
                      child: ExcludeSemantics(
                        child: Container(
                          width: 72,
                          height: 72,
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(Radii.lg),
                            gradient: LinearGradient(begin: Alignment.topLeft, end: Alignment.bottomRight, colors: [colors.heroStart, colors.heroEnd]),
                          ),
                          child: Icon(Icons.account_balance_wallet_outlined, size: 36, color: colors.onHero),
                        ),
                      ),
                    ),
                    const SizedBox(height: Space.lg),
                    Text(
                      'Finance Tracker',
                      textAlign: TextAlign.center,
                      style: theme.textTheme.headlineMedium?.copyWith(fontWeight: FontWeight.w800),
                    ),
                    const SizedBox(height: Space.sm),
                    Text(
                      _registering ? 'Create your account' : 'Sign in to see your payments',
                      textAlign: TextAlign.center,
                      style: theme.textTheme.bodyLarge?.copyWith(color: theme.colorScheme.onSurfaceVariant),
                    ),
                    const SizedBox(height: Space.xl),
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
                    if (_config.googleEnabled) ...[
                      OutlinedButton.icon(
                        key: const Key('google_button'),
                        onPressed: _busy ? null : _google,
                        icon: const Text('G', style: TextStyle(fontSize: 20, fontWeight: FontWeight.w800, color: Color(0xFF4285F4))),
                        label: Text(_registering ? 'Sign up with Google' : 'Continue with Google'),
                      ),
                      const SizedBox(height: 16),
                      Row(children: [
                        const Expanded(child: Divider()),
                        Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 12),
                          child: Text('or use email', style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
                        ),
                        const Expanded(child: Divider()),
                      ]),
                      const SizedBox(height: 16),
                    ],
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
                        helperText: _registering ? 'At least ${_config.minPasswordLength} characters' : null,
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
                    if (!_registering) ...[
                      if (_config.passwordResetAvailable)
                        Align(
                          alignment: Alignment.center,
                          child: TextButton(key: const Key('forgot_password'), onPressed: _busy ? null : _forgot, child: const Text('Forgot password?')),
                        ),
                      if (!_config.googleEnabled) ...[
                        const SizedBox(height: 12),
                        const InfoBanner(
                          key: Key('google_hint'),
                          message: 'Signed up on the website with Google? Use "Forgot password?" with the same email to choose a '
                              'password for the app.',
                          icon: Icons.help_outline,
                        ),
                      ],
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
