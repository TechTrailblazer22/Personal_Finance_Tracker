import 'package:flutter/material.dart';

import '../models/permission_state.dart';
import '../services/permission_service.dart';
import '../services/storage_service.dart';
import 'home_screen.dart';
import 'onboarding_screen.dart';

/// Decides what a launch shows: the first-run onboarding until the required permissions and the
/// account email are in place (or the user skipped it), otherwise the normal home screen.
class StartupGate extends StatefulWidget {
  const StartupGate({super.key, this.gateway, this.storage, this.home});

  /// Injected by tests.
  final PermissionGateway? gateway;
  final StorageService? storage;
  final Widget? home;

  @override
  State<StartupGate> createState() => _StartupGateState();
}

class _StartupGateState extends State<StartupGate> {
  late final PermissionGateway _gateway = widget.gateway ?? AndroidPermissionGateway();
  late final StorageService _storage = widget.storage ?? StorageService();
  late final Future<bool> _needsOnboarding = _decide();
  bool _finished = false;

  Future<bool> _decide() async {
    try {
      if (await _storage.isOnboardingSkipped()) return false;
      final email = await _storage.getUserEmail();
      final sms = await _gateway.status(AppPermission.sms);
      final access = await _gateway.status(AppPermission.notificationAccess);
      final complete = sms == PermStatus.granted &&
          access == PermStatus.granted &&
          OnboardingScreen.isValidEmail(email);
      return !complete;
    } catch (_) {
      // If the state cannot be read, onboarding is the safe screen: it re-checks and asks again
      return true;
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_finished) return widget.home ?? const HomeScreen();

    return FutureBuilder<bool>(
      future: _needsOnboarding,
      builder: (context, snapshot) {
        if (!snapshot.hasData) {
          return const Scaffold(body: Center(child: CircularProgressIndicator()));
        }
        if (!snapshot.data!) return widget.home ?? const HomeScreen();
        return OnboardingScreen(
          storage: _storage,
          onFinished: () => setState(() => _finished = true),
        );
      },
    );
  }
}
