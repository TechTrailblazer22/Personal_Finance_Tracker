import 'package:flutter/foundation.dart';

import '../models/dashboard_data.dart';
import '../models/permission_state.dart';
import '../services/app_services.dart';
import '../services/finance_api.dart';
import '../services/latest_request.dart';
import '../ui/format.dart';

enum LoadStatus { loading, ready, error }

/// The one-line answer to "is it working?" shown at the top of Home.
enum HomeHealth { ok, needsPermission, offline }

/// Loads everything Home shows from one server call (`/api/dashboard`), so every figure comes from the
/// same snapshot. The phone's own status (permissions, last capture) is read locally and never blocks it.
class HomeController extends ChangeNotifier {
  HomeController(this._services, {DateTime Function()? clock}) : _clock = clock ?? DateTime.now;

  final AppServices _services;
  final DateTime Function() _clock;
  final LatestGate _gate = LatestGate();

  LoadStatus status = LoadStatus.loading;
  String? error;

  /// The last good dashboard. Kept when a refresh fails, with [refreshError] explaining why it may be stale.
  DashboardData? data;
  String? refreshError;

  DateTime? lastCapture;
  bool permissionsOk = true;
  bool serverReachable = true;

  /// 'YYYY-MM' of the current month, for "See all" links.
  String get monthKey => recentMonthKeys(_clock(), count: 1).first;

  HomeHealth get health {
    if (!serverReachable) return HomeHealth.offline;
    if (!permissionsOk) return HomeHealth.needsPermission;
    return HomeHealth.ok;
  }

  Future<void> load() async {
    final id = _gate.begin();
    if (status != LoadStatus.ready) {
      status = LoadStatus.loading;
      notifyListeners();
    }

    DashboardData? fresh;
    Object? failure;
    try {
      fresh = await _services.api.dashboard();
    } catch (e) {
      failure = e;
    }

    bool? permsOk;
    try {
      final sms = await _services.permissions.status(AppPermission.sms);
      final access = await _services.permissions.status(AppPermission.notificationAccess);
      permsOk = sms == PermStatus.granted && access == PermStatus.granted;
    } catch (_) {}

    DateTime? capture;
    try {
      capture = await _services.captureLog.lastDelivered();
    } catch (_) {}

    if (!_gate.isLatest(id)) return; // a newer refresh superseded this one

    if (fresh != null) {
      serverReachable = true;
      data = fresh;
      status = LoadStatus.ready;
      error = null;
      refreshError = null;
    } else {
      serverReachable = false;
      if (data == null) {
        status = LoadStatus.error;
        error = _describe(failure);
      } else {
        status = LoadStatus.ready; // keep showing the last numbers, but say they may be old
        refreshError = _describe(failure);
      }
    }
    if (permsOk != null) permissionsOk = permsOk;
    if (capture != null) lastCapture = capture;
    notifyListeners();
  }

  /// Mark a bill paid, then refresh. Returns an error message to show, or null on success.
  Future<String?> payBill(DueBill bill) async {
    try {
      await _services.api.payBill(bill.id);
    } catch (e) {
      return _describe(e);
    }
    _services.notifyDataChanged();
    await load();
    return null;
  }

  String _describe(Object? e) => e is ApiException ? e.message : 'Something went wrong. Please try again.';
}
