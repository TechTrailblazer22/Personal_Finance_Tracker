import 'package:flutter/foundation.dart';

import '../models/permission_state.dart';
import 'permission_service.dart';

/// Drives the first-run permission flow. UI-free, so the whole flow is unit-testable.
class OnboardingController extends ChangeNotifier {
  OnboardingController(this.gateway);

  final PermissionGateway gateway;

  PermissionSnapshot _snapshot = PermissionSnapshot.initial();
  PermissionSnapshot get snapshot => _snapshot;

  bool _busy = false;

  /// True while a system dialog / settings screen is being handled.
  bool get busy => _busy;

  /// Re-read every status. Call on start and whenever the app returns from system settings.
  Future<void> refresh() async {
    final next = <AppPermission, PermStatus>{};
    for (final p in AppPermission.values) {
      final fresh = await gateway.status(p);
      // `status()` can only say granted/denied: keep a known "blocked" until it is actually granted
      next[p] = (fresh != PermStatus.granted && _snapshot.of(p) == PermStatus.blocked) ? PermStatus.blocked : fresh;
    }
    _snapshot = _snapshot.copyWith(statuses: next);
    notifyListeners();
  }

  /// What a first-time user should see without tapping anything: the SMS dialog, then (Android 13+)
  /// the notification dialog. Notification *access* and battery open system screens, so they wait
  /// for an explicit tap.
  Future<void> runFirstOpenSequence() async {
    await refresh();
    for (final p in const [AppPermission.sms, AppPermission.postNotifications]) {
      if (!_snapshot.isGranted(p)) await grant(p);
    }
  }

  /// Ask for one permission (dialog or settings screen) and record the outcome.
  Future<void> grant(AppPermission permission) async {
    if (_busy) return;
    _busy = true;
    notifyListeners();
    try {
      final result = await gateway.request(permission);
      final statuses = Map<AppPermission, PermStatus>.from(_snapshot.statuses)..[permission] = result;
      _snapshot = _snapshot.copyWith(
        statuses: statuses,
        notificationAccessAttempted:
            permission == AppPermission.notificationAccess ? true : _snapshot.notificationAccessAttempted,
      );
    } finally {
      _busy = false;
      notifyListeners();
    }
  }

  bool _waitingForAppInfo = false;

  /// Open App Info so the user can choose "Allow restricted settings".
  Future<void> openAppInfo() {
    _waitingForAppInfo = true;
    return gateway.openAppInfo();
  }

  /// Call whenever the app returns to the foreground (e.g. from a system settings screen).
  ///
  /// Re-reads every status; and if the user just came back from App Info, asks for the blocked
  /// SMS permission again straight away, since the dialog works once restricted settings is allowed.
  Future<void> onAppResumed() async {
    await refresh();
    if (_waitingForAppInfo) {
      _waitingForAppInfo = false;
      if (_snapshot.of(AppPermission.sms) == PermStatus.blocked) {
        await grant(AppPermission.sms);
      }
    }
  }
}
