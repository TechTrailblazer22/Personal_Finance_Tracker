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
  bool _disposed = false;

  /// True while a system dialog / settings screen is being handled.
  bool get busy => _busy;

  @override
  void notifyListeners() {
    if (!_disposed) super.notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }

  Future<void>? _refreshing;
  bool _refreshAgain = false;

  /// Re-read every status. Call on start and whenever the app returns from system settings.
  ///
  /// Calls that overlap (the app can report "resumed" several times in a row when it returns from
  /// settings) share one run, with a single follow-up so the latest state is always read.
  Future<void> refresh() {
    if (_refreshing != null) {
      _refreshAgain = true;
      return _refreshing!;
    }
    return _refreshing = _refreshLoop().whenComplete(() => _refreshing = null);
  }

  Future<void> _refreshLoop() async {
    do {
      _refreshAgain = false;
      final next = <AppPermission, PermStatus>{};
      for (final p in AppPermission.values) {
        PermStatus fresh;
        try {
          fresh = await gateway.status(p);
        } catch (_) {
          fresh = PermStatus.denied; // an unreadable status is "not granted", never a stuck screen
        }
        // `status()` can only say granted/denied: keep a known "blocked" until it is actually granted
        next[p] = (fresh != PermStatus.granted && _snapshot.of(p) == PermStatus.blocked) ? PermStatus.blocked : fresh;
      }
      _snapshot = _snapshot.copyWith(statuses: next);
      notifyListeners();
    } while (_refreshAgain && !_disposed);
  }

  bool _sequenceStarted = false;

  /// What a first-time user should see without tapping anything: the SMS dialog, then (Android 13+)
  /// the notification dialog. Notification *access* and battery open system screens, so they wait
  /// for an explicit tap.
  ///
  /// Runs once per controller: rebuilding the screen, or coming back to it, must not ask again.
  Future<void> runFirstOpenSequence() async {
    if (_sequenceStarted) return;
    _sequenceStarted = true;
    await refresh();
    for (final p in const [AppPermission.sms, AppPermission.postNotifications]) {
      // A permission Android has already refused for good is not asked again (it would only loop)
      if (_disposed) return;
      if (!_snapshot.isGranted(p) && _snapshot.of(p) != PermStatus.blocked) await grant(p);
    }
  }

  /// Ask for one permission (dialog or settings screen) and record the outcome.
  Future<void> grant(AppPermission permission) async {
    if (_busy) return;
    _busy = true;
    notifyListeners();
    var attempted = _snapshot.notificationAccessAttempted;
    var result = PermStatus.denied;
    try {
      result = await gateway.request(permission);
    } catch (_) {
      // The request itself failed (no such settings screen, platform error): treat as "not granted"
      // but keep going, so the screen never ends up waiting on something that will not happen
    } finally {
      if (permission == AppPermission.notificationAccess) attempted = true;
      final statuses = Map<AppPermission, PermStatus>.from(_snapshot.statuses)..[permission] = result;
      _snapshot = _snapshot.copyWith(statuses: statuses, notificationAccessAttempted: attempted);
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
