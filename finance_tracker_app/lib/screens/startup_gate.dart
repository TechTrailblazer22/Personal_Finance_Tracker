import 'package:flutter/material.dart';

import '../models/permission_state.dart';
import '../services/app_services.dart';
import '../services/auth_session.dart';
import '../services/permission_service.dart';
import 'auth_screen.dart';
import 'main_shell.dart';
import 'onboarding_screen.dart';

/// Decides what a launch shows:
///
/// * not signed in            -> [AuthScreen]
/// * signed in, not set up    -> [OnboardingScreen] (until required permissions are granted, or skipped)
/// * signed in and set up     -> [MainShell]
class StartupGate extends StatefulWidget {
  const StartupGate({super.key, this.gateway, this.home});

  /// Injected by tests.
  final PermissionGateway? gateway;
  final Widget? home;

  @override
  State<StartupGate> createState() => _StartupGateState();
}

class _StartupGateState extends State<StartupGate> {
  bool _restoreStarted = false;
  Future<bool>? _needsOnboarding;
  bool _finished = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_restoreStarted) {
      _restoreStarted = true;
      ServicesScope.of(context).session.restore();
    }
  }

  Future<bool> _decide(AppServices services) async {
    try {
      if (await services.storage.isOnboardingSkipped()) return false;
      final gateway = widget.gateway ?? services.permissions;
      final sms = await gateway.status(AppPermission.sms);
      final access = await gateway.status(AppPermission.notificationAccess);
      return !(sms == PermStatus.granted && access == PermStatus.granted);
    } catch (_) {
      // If the state cannot be read, onboarding is the safe screen: it re-checks and asks again
      return true;
    }
  }

  @override
  Widget build(BuildContext context) {
    final services = ServicesScope.of(context);

    return ListenableBuilder(
      listenable: services.session,
      builder: (context, _) {
        switch (services.session.status) {
          case SessionStatus.loading:
            return const Scaffold(body: Center(child: CircularProgressIndicator()));
          case SessionStatus.signedOut:
            // A new sign-in starts the setup check afresh
            _needsOnboarding = null;
            _finished = false;
            return const AuthScreen();
          case SessionStatus.signedIn:
            if (_finished) return widget.home ?? const MainShell();
            return FutureBuilder<bool>(
              future: _needsOnboarding ??= _decide(services),
              builder: (context, snapshot) {
                if (!snapshot.hasData) {
                  return const Scaffold(body: Center(child: CircularProgressIndicator()));
                }
                if (!snapshot.data!) return widget.home ?? const MainShell();
                return OnboardingScreen(
                  storage: services.storage,
                  onFinished: () => setState(() => _finished = true),
                );
              },
            );
        }
      },
    );
  }
}
