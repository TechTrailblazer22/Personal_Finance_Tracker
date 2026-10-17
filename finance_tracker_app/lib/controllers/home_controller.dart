import 'package:flutter/foundation.dart';

import '../models/finance_models.dart';
import '../models/permission_state.dart';
import '../models/period_summary.dart';
import '../services/app_services.dart';
import '../services/finance_api.dart';
import '../services/latest_request.dart';
import '../ui/format.dart';

enum LoadStatus { loading, ready, error }

/// The one-line answer to "is it working?" shown at the top of Home.
enum HomeHealth { ok, needsPermission, offline }

class _Outcome<T> {
  _Outcome.value(this.value) : error = null;
  _Outcome.error(this.error) : value = null;

  final T? value;
  final Object? error;
  bool get failed => error != null;
}

Future<_Outcome<T>> _attempt<T>(Future<T> Function() body) async {
  try {
    return _Outcome.value(await body());
  } catch (e) {
    return _Outcome.error(e);
  }
}

/// Loads everything Home shows. Each section is fetched independently, so one failing call
/// (say, bills) never blanks the whole screen; only a total failure becomes an error state.
class HomeController extends ChangeNotifier {
  HomeController(this._services, {DateTime Function()? clock}) : _clock = clock ?? DateTime.now;

  final AppServices _services;
  final DateTime Function() _clock;
  final LatestGate _gate = LatestGate();

  LoadStatus status = LoadStatus.loading;
  String? error;

  PeriodSummary summary = PeriodSummary.empty;
  List<TxnItem> recent = const [];
  List<BillItem> pendingBills = const [];
  DateTime? lastCapture;
  bool permissionsOk = true;
  bool serverReachable = true;

  /// 'YYYY-MM' of the month shown in the summary card.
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

    final api = _services.api;
    final month = _attempt(() => api.transactions(TxnQuery(month: monthKey, limit: 1)));
    final latest = _attempt(() => api.transactions(const TxnQuery(limit: 5)));
    final bills = _attempt(api.bills);
    final perms = _attempt(() async {
      final sms = await _services.permissions.status(AppPermission.sms);
      final access = await _services.permissions.status(AppPermission.notificationAccess);
      return sms == PermStatus.granted && access == PermStatus.granted;
    });
    final capture = _attempt(_services.captureLog.lastDelivered);

    final monthResult = await month;
    final latestResult = await latest;
    final billsResult = await bills;
    final permsResult = await perms;
    final captureResult = await capture;

    if (!_gate.isLatest(id)) return; // a newer refresh superseded this one

    if (monthResult.failed && latestResult.failed) {
      serverReachable = false;
      if (status != LoadStatus.ready) {
        status = LoadStatus.error;
        error = _describe(monthResult.error);
      }
    } else {
      serverReachable = true;
      status = LoadStatus.ready;
      error = null;
      if (!monthResult.failed) summary = monthResult.value!.summary;
      if (!latestResult.failed) recent = latestResult.value!.items;
      if (!billsResult.failed) {
        pendingBills = billsResult.value!.items.where((b) => !b.isPaid).take(3).toList();
      }
    }
    if (!permsResult.failed) permissionsOk = permsResult.value!;
    if (!captureResult.failed) lastCapture = captureResult.value;
    notifyListeners();
  }

  /// Mark a bill paid, then refresh. Returns an error message to show, or null on success.
  Future<String?> payBill(BillItem bill) async {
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
