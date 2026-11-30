import 'package:flutter/material.dart';

import '../services/app_services.dart';
import '../services/finance_api.dart';
import '../ui/widgets.dart';
import 'auth_screen.dart';

/// Ask for a password-reset link. The link opens in the phone's browser (the website's reset page), where the
/// new password is chosen; then the person comes back here and signs in with it.
class ForgotPasswordScreen extends StatefulWidget {
  const ForgotPasswordScreen({super.key, this.initialEmail = ''});

  final String initialEmail;

  @override
  State<ForgotPasswordScreen> createState() => _ForgotPasswordScreenState();
}

class _ForgotPasswordScreenState extends State<ForgotPasswordScreen> {
  late final TextEditingController _email = TextEditingController(text: widget.initialEmail);
  bool _busy = false;
  bool _submitted = false;
  String? _error;
  String? _sent;

  @override
  void dispose() {
    _email.dispose();
    super.dispose();
  }

  String? get _emailError => _submitted && !AuthScreen.isValidEmail(_email.text) ? 'Enter a valid email address' : null;

  Future<void> _send() async {
    setState(() {
      _submitted = true;
      _error = null;
    });
    if (!AuthScreen.isValidEmail(_email.text) || _busy) return;

    setState(() => _busy = true);
    try {
      final message = await ServicesScope.of(context).api.forgotPassword(_email.text);
      if (mounted) setState(() => _sent = message);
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

    return Scaffold(
      appBar: AppBar(title: const Text('Forgot password')),
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 440),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    'Enter the email you signed up with. We will send a link to choose a new password.',
                    style: theme.textTheme.bodyLarge?.copyWith(color: theme.colorScheme.onSurfaceVariant),
                  ),
                  const SizedBox(height: 20),
                  if (_sent == null) ...[
                    TextField(
                      key: const Key('reset_email_field'),
                      controller: _email,
                      keyboardType: TextInputType.emailAddress,
                      textInputAction: TextInputAction.done,
                      autocorrect: false,
                      autofillHints: const [AutofillHints.email],
                      onChanged: (_) => setState(() {}),
                      onSubmitted: (_) => _send(),
                      decoration: InputDecoration(
                        labelText: 'Email',
                        prefixIcon: const Icon(Icons.alternate_email),
                        errorText: _emailError,
                      ),
                    ),
                    if (_error != null) ...[
                      const SizedBox(height: 14),
                      Semantics(
                        liveRegion: true,
                        child: InfoBanner(key: const Key('reset_error'), message: _error!, tone: Tone.bad, icon: Icons.error_outline),
                      ),
                    ],
                    const SizedBox(height: 20),
                    FilledButton(
                      key: const Key('reset_submit'),
                      onPressed: _busy ? null : _send,
                      child: _busy
                          ? const SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2.5))
                          : const Text('Send reset link'),
                    ),
                  ] else ...[
                    Semantics(
                      liveRegion: true,
                      child: InfoBanner(key: const Key('reset_sent'), message: _sent!, tone: Tone.good, icon: Icons.mark_email_read_outlined),
                    ),
                    const SizedBox(height: 14),
                    Text(
                      'Open the email on this phone and tap the link. After choosing a new password, come back here and sign in. '
                      'Nothing arriving? Check the spam folder.',
                      style: theme.textTheme.bodyMedium,
                    ),
                    const SizedBox(height: 20),
                    FilledButton(key: const Key('reset_done'), onPressed: () => Navigator.of(context).pop(), child: const Text('Back to sign in')),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
