import 'package:flutter/material.dart';

import '../models/permission_state.dart';
import '../services/app_services.dart';
import '../services/auth_session.dart';
import '../services/permission_service.dart';
import 'auth_screen.dart';
import 'main_shell.dart';
import 'onboarding_screen.dart';
import '../services/onboarding_controller.dart';

/// Decides what a launch shows:
///
/// * not signed in            -> [AuthScreen]
/// * signed in, first launch -> [OnboardingScreen] (until Continue or Skip)
/// * signed in, any later launch -> [MainShell], whatever was granted or refused: permissions are
///   optional features, and Home reports what is missing instead of being gated behind it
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

  // Built once: the gate rebuilds whenever the session changes, and the first-run flow must not restart with it
  late final OnboardingController? _onboarding = widget.gateway == null ? null : OnboardingController(widget.gateway!);

  @override
  void dispose() {
    _onboarding?.dispose();
    super.dispose();
  }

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
      // Asked once already (even if the app was closed, or crashed, right after): do not gate Home again
      if (await services.storage.isOnboardingShown()) return false;
      final gateway = widget.gateway ?? services.permissions;
      final sms = await gateway.status(AppPermission.sms).timeout(_readTimeout);
      final access = await gateway.status(AppPermission.notificationAccess).timeout(_readTimeout);
      return !(sms == PermStatus.granted && access == PermStatus.granted);
    } catch (_) {
      // The state cannot be read. Do not hold the user on a spinner or a gate: Home explains any gap.
      return false;
    }
  }

  static const _readTimeout = Duration(seconds: 5);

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
                  controller: _onboarding,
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
