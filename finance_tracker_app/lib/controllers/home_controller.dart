import 'dart:async';

import 'package:flutter/foundation.dart';

import '../models/dashboard_data.dart';
import '../models/permission_state.dart';
import '../models/sms_time_window.dart';
import '../services/app_services.dart';
import '../services/finance_api.dart';
import '../services/latest_request.dart';
import '../ui/format.dart';

enum LoadStatus { loading, ready, error }

/// The one-line answer to "is it working?" shown at the top of Home.
enum HomeHealth { ok, needsPermission, offline }

/// Everything Home shows, on its own: it never waits for, or depends on, the Transactions screen.
///
/// When Home opens it
///  1. shows the last dashboard it saved for this account straight away (if any),
///  2. fetches a fresh one from the server (one call, `/api/dashboard`, so every figure is one snapshot),
///  3. in parallel, asks the shared sync service to bring in recent messages, which refreshes Home again
///     when something new arrives,
///  4. and checks the phone's permissions separately, so a slow or failing check can never hold the numbers back.
///
/// Every step ends: nothing here can leave the screen on a spinner forever.
class HomeController extends ChangeNotifier {
  HomeController(
    this._services, {
    DateTime Function()? clock,
    this.dashboardTimeout = const Duration(seconds: 60),
    this.permissionTimeout = const Duration(seconds: 5),
    this.staleAfter = const Duration(seconds: 60),
  }) : _clock = clock ?? DateTime.now {
    // Something changed elsewhere (a sync found payments, a bill was paid, a category was edited)
    _services.dataVersion.addListener(_onDataChanged);
  }

  final AppServices _services;
  final DateTime Function() _clock;
  final LatestGate _gate = LatestGate();

  /// Longest wait for the server (a sleeping free-tier host can need most of a minute).
  final Duration dashboardTimeout;
  final Duration permissionTimeout;

  /// On returning to the app, figures younger than this are not fetched again.
  final Duration staleAfter;

  LoadStatus status = LoadStatus.loading;
  String? error;

  /// The dashboard on screen: fresh, or the saved copy until the fresh one arrives. Kept when a refresh
  /// fails, with [refreshError] explaining why it may be out of date.
  DashboardData? data;
  String? refreshError;

  /// [data] is the saved copy from an earlier visit and a fresh one has not arrived yet.
  bool fromCache = false;
  DateTime? cachedAt;

  /// A fetch is under way while figures are already on screen.
  bool refreshing = false;

  bool permissionsOk = true;
  bool serverReachable = true;

  DateTime? _lastFresh;
  bool _started = false;
  bool _disposed = false;

  /// 'YYYY-MM' of the current month, for "See all" links.
  String get monthKey => recentMonthKeys(_clock(), count: 1).first;

  HomeHealth get health {
    if (!serverReachable) return HomeHealth.offline;
    if (!permissionsOk) return HomeHealth.needsPermission;
    return HomeHealth.ok;
  }

  @override
  void notifyListeners() {
    if (!_disposed) super.notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _services.dataVersion.removeListener(_onDataChanged);
    super.dispose();
  }

  void _onDataChanged() {
    if (_started && !_disposed) load();
  }

  String get _account => _services.session.user?.sub ?? '';

  /// Begin everything Home needs. Safe to call more than once: it only starts once.
  Future<void> start() async {
    if (_started) return;
    _started = true;
    unawaited(checkPermissions());
    await _showSavedCopy();
    unawaited(_syncRecentMessages());
    await load();
  }

  Future<void> _showSavedCopy() async {
    try {
      final cached = await _services.storage.getDashboardCache(_account);
      if (cached == null || data != null || _disposed) return;
      data = DashboardData.fromJson(cached.data);
      fromCache = true;
      cachedAt = cached.savedAt;
      status = LoadStatus.ready;
      notifyListeners();
    } catch (_) {
      // an unreadable copy is simply not shown
    }
  }

  /// Bring in recent messages for the period the dashboard covers (12 months), by itself and without a
  /// dialog. When it finds something the sync announces new data and [load] runs again.
  Future<void> _syncRecentMessages() async {
    try {
      final now = _clock();
      await _services.sync.sync(SmsTimeWindow.between(DateTime(now.year, now.month - 11, 1), null), topic: 'home');
    } catch (_) {
      // syncing is a bonus: the dashboard shows what the server already has either way
    }
  }

  /// Fetch the dashboard. The newest call wins; an older, slower answer is dropped.
  Future<void> load() async {
    final id = _gate.begin();
    if (data == null) {
      status = LoadStatus.loading;
    } else {
      refreshing = true;
    }
    notifyListeners();

    DashboardData? fresh;
    Object? failure;
    try {
      fresh = await _services.api.dashboard().timeout(dashboardTimeout);
    } on TimeoutException {
      failure = const ApiException(ApiErrorKind.network, 'The server is taking too long to respond. It may be waking up: try again in a moment.');
    } catch (e) {
      failure = e;
    }

    if (!_gate.isLatest(id)) return; // a newer refresh superseded this one

    refreshing = false;
    if (fresh != null) {
      serverReachable = true;
      data = fresh;
      fromCache = false;
      cachedAt = null;
      status = LoadStatus.ready;
      error = null;
      refreshError = null;
      _lastFresh = _clock();
      unawaited(_services.storage.saveDashboardCache(_account, fresh.raw, _clock()));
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
    notifyListeners();
  }

  /// The app came back to the foreground: re-read permissions (the user may have just changed them in
  /// Settings) and refresh the figures unless they are already fresh.
  Future<void> onAppResumed() async {
    unawaited(checkPermissions());
    final last = _lastFresh;
    if (last == null || _clock().difference(last) >= staleAfter) {
      unawaited(_syncRecentMessages());
      await load();
    }
  }

  /// Whether SMS and notification access are on. Independent of the dashboard and time-boxed.
  Future<void> checkPermissions() async {
    try {
      final sms = await _services.permissions.status(AppPermission.sms).timeout(permissionTimeout);
      final access = await _services.permissions.status(AppPermission.notificationAccess).timeout(permissionTimeout);
      final ok = sms == PermStatus.granted && access == PermStatus.granted;
      if (ok != permissionsOk) {
        permissionsOk = ok;
        notifyListeners();
      }
    } catch (_) {
      // unknown: leave the last known state rather than raise a false alarm
    }
  }

  /// Mark a bill paid, then refresh. Returns an error message to show, or null on success.
  Future<String?> payBill(DueBill bill) async {
    try {
      await _services.api.payBill(bill.id);
    } catch (e) {
      return _describe(e);
    }
    _services.notifyDataChanged(); // reloads this screen and the others
    return null;
  }

  String _describe(Object? e) => e is ApiException ? e.message : 'Something went wrong. Please try again.';
}
