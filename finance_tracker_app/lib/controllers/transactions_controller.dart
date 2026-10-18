import 'package:flutter/foundation.dart';

import '../models/finance_models.dart';
import '../models/period_summary.dart';
import '../models/search_filters.dart';
import '../models/sms_time_window.dart';
import '../services/app_services.dart';
import '../services/finance_api.dart';
import '../services/latest_request.dart';
import '../services/sms_sync_ledger.dart';
import '../ui/format.dart';
import 'home_controller.dart' show LoadStatus;
import 'sms_import_controller.dart';

/// Where the automatic "look for new transactions" step that follows a search stands.
enum SyncPhase { idle, syncing, done, unavailable, failed }

/// One day's worth of rows, for the grouped list.
class TxnDay {
  const TxnDay(this.day, this.items);

  final String day; // YYYY-MM-DD
  final List<TxnItem> items;
}

/// The ledger: search criteria, paging, and the actions that change a row.
///
/// Criteria are applied together and only when asked (the screen's "Search Transactions" button calls
/// [applyFilters]). Totals come from the server and cover every match, not only the pages loaded so far.
///
/// A search also brings in anything new: the saved results are shown at once, while the part of the
/// phone's message inbox that matches the search is synced in the background (see [syncNow]). When that
/// finds something the list and every other screen reload by themselves, so there is no separate import step.
class TransactionsController extends ChangeNotifier {
  TransactionsController(
    this._services, {
    String? initialMonth,
    DateTime Function()? clock,
    this.pageSize = 30,
    SmsImportController? importer,
    SmsSyncLedger? ledger,
  })  : _clock = clock ?? DateTime.now,
        _importer = importer ?? SmsImportController(_services),
        _ledger = ledger ?? SmsSyncLedger(clock: clock) {
    filters = SearchFilters.forMonth(initialMonth ?? currentMonth);
    query = filters.toQuery(_clock(), base: TxnQuery(limit: pageSize));
    _services.dataVersion.addListener(_onDataChanged);
    _importer.addListener(_onImporterChanged);
  }

  final AppServices _services;
  final DateTime Function() _clock;
  final int pageSize;
  final LatestGate _gate = LatestGate();
  final SmsImportController _importer;
  final SmsSyncLedger _ledger;
  bool _disposed = false;

  // ---- background sync ---------------------------------------------------------------------
  SyncPhase syncPhase = SyncPhase.idle;

  /// Why the sync could not run or finish (shown with the saved results).
  String? syncMessage;

  /// New transactions the last sync brought in.
  int syncAdded = 0;

  /// The sync is waiting on SMS access that has not been granted.
  bool syncNeedsPermission = false;

  /// ...and Android's "restricted settings" gate is the reason: only App Info can fix it.
  bool syncPermissionBlocked = false;

  bool _syncRunning = false;
  bool _syncAgain = false;
  bool _askAgain = false;

  bool get syncing => syncPhase == SyncPhase.syncing;

  /// Live progress text while syncing ("Checking messages 1–150 of 600...").
  String get syncProgress => _importer.statusText;

  /// What the list currently shows (the last searched criteria).
  late SearchFilters filters;
  late TxnQuery query;

  /// Bumped whenever [filters] change, so a form can re-sync when another tab changes the view.
  int filtersVersion = 0;

  LoadStatus status = LoadStatus.loading;
  String? error;

  List<TxnItem> items = const [];
  int total = 0;
  PeriodSummary summary = PeriodSummary.empty;
  List<String> categories = const [];

  bool loadingMore = false;
  String? loadMoreError;

  DateTime get today => _clock();

  String get currentMonth => recentMonthKeys(_clock(), count: 1).first;

  /// Years offered for "Specific Month": this year back ten years, plus any older year already chosen.
  List<int> get yearChoices {
    final years = List.generate(11, (i) => _clock().year - i);
    final chosen = filters.year;
    if (chosen != null && !years.contains(chosen)) years.add(chosen);
    return years;
  }

  bool get hasMore => items.length < total;

  /// Narrowing beyond the date (merchant, type, amount...). Drives the "No matches" wording.
  bool get filtersActive => filters.extraCount > 0;

  /// 'October 2026' / 'Last 1 Month (18 Sep 2026 – 18 Oct 2026)' / 'All time', for the summary heading.
  String get periodLabel => filters.describeDate(_clock());

  List<TxnDay> get days {
    final result = <TxnDay>[];
    for (final item in items) {
      if (result.isNotEmpty && result.last.day == item.displayDate) {
        result.last.items.add(item);
      } else {
        result.add(TxnDay(item.displayDate, [item]));
      }
    }
    return result;
  }

  // ---- loading ---------------------------------------------------------------------------

  /// (Re)load the first page for the current criteria.
  Future<void> refresh() async {
    final id = _gate.begin();
    if (status != LoadStatus.ready) {
      status = LoadStatus.loading;
      notifyListeners();
    }
    try {
      final page = await _services.api.transactions(query.copyWith(offset: 0, limit: pageSize));
      if (!_gate.isLatest(id)) return; // the user has searched again since: ignore this answer
      items = List.of(page.items);
      total = page.total;
      summary = page.summary;
      if (page.categories.isNotEmpty) categories = page.categories;
      status = LoadStatus.ready;
      error = null;
      loadMoreError = null;
    } catch (e) {
      if (!_gate.isLatest(id)) return;
      error = _describe(e);
      if (items.isEmpty) status = LoadStatus.error; // keep showing old rows if we have them
    }
    loadingMore = false;
    notifyListeners();
  }

  Future<void> loadMore() async {
    if (loadingMore || !hasMore || status != LoadStatus.ready) return;
    final id = _gate.begin();
    loadingMore = true;
    loadMoreError = null;
    notifyListeners();
    try {
      final page = await _services.api.transactions(query.copyWith(offset: items.length, limit: pageSize));
      if (!_gate.isLatest(id)) return;
      items = [...items, ...page.items];
      total = page.total;
      summary = page.summary;
    } catch (e) {
      if (!_gate.isLatest(id)) return;
      loadMoreError = _describe(e);
    }
    loadingMore = false;
    notifyListeners();
  }

  // ---- searching -------------------------------------------------------------------------

  /// Problems with [candidate] that stop it being searched (empty when fine).
  Map<String, String> validate(SearchFilters candidate) => candidate.validate(_clock());

  /// Search with every criterion at once. Returns false (and searches nothing) when the form is invalid.
  /// The saved results appear immediately; anything new is synced in the background and added when found.
  bool applyFilters(SearchFilters next) {
    if (next.validate(_clock()).isNotEmpty) return false;
    _set(next, payee: query.payee);
    syncNow();
    return true;
  }

  // ---- sync ------------------------------------------------------------------------------

  void _onDataChanged() {
    if (!_disposed) refresh();
  }

  void _onImporterChanged() {
    if (syncing && !_disposed) notifyListeners(); // progress text
  }

  /// Sync the messages that belong to the current search, then reload (the importer announces new data).
  ///
  /// Safe to call as often as you like: one sync runs at a time, a call made meanwhile is folded into a
  /// single follow-up run for the then-current search, and windows that are already up to date are skipped.
  /// [askPermission] is only true when the user just tapped "Allow", so searching never pops a dialog.
  Future<void> syncNow({bool askPermission = false}) async {
    if (_syncRunning) {
      _syncAgain = true;
      _askAgain = _askAgain || askPermission;
      return;
    }
    _syncRunning = true;
    try {
      var ask = askPermission;
      do {
        _syncAgain = false;
        await _syncOnce(askPermission: ask);
        ask = _askAgain;
        _askAgain = false;
      } while (_syncAgain && !_disposed);
    } finally {
      _syncRunning = false;
    }
  }

  void _setSync(SyncPhase phase, {String? message, int added = 0, bool needsPermission = false, bool blocked = false}) {
    syncPhase = phase;
    syncMessage = message;
    syncAdded = added;
    syncNeedsPermission = needsPermission;
    syncPermissionBlocked = blocked;
    if (!_disposed) notifyListeners();
  }

  Future<void> _syncOnce({required bool askPermission}) async {
    if (_disposed) return;
    final account = _services.session.user?.sub ?? '';
    final requested = filters.smsWindow(_clock());

    SmsTimeWindow? planned;
    try {
      planned = await _ledger.plan(account, requested);
    } catch (_) {
      planned = requested;
    }
    if (planned == null) {
      if (syncPhase == SyncPhase.syncing) _setSync(SyncPhase.idle);
      return; // already up to date
    }

    final startedAt = _clock();
    _setSync(SyncPhase.syncing);
    _importer.setWindow(planned);
    await _importer.start(askPermission: askPermission);

    if (_importer.phase == ImportPhase.done) {
      final result = _importer.result!;
      if (result.unsent > 0) {
        _setSync(SyncPhase.failed, message: result.incompleteReason);
      } else {
        await _markSynced(account, requested, startedAt);
        _setSync(SyncPhase.done, added: result.imported + result.newBills);
      }
    } else if (_importer.permissionBlocked || _importer.permissionDenied) {
      _setSync(
        SyncPhase.unavailable,
        message: _importer.permissionBlocked
            ? 'Android is blocking SMS access for this app, so transactions from your messages cannot be checked.'
            : 'SMS access is off, so transactions from your messages are not being checked.',
        needsPermission: true,
        blocked: _importer.permissionBlocked,
      );
    } else if (_importer.nothingFound) {
      await _markSynced(account, requested, startedAt); // an empty inbox for the window is a complete answer
      _setSync(SyncPhase.done);
    } else {
      _setSync(SyncPhase.failed, message: _importer.errorMessage ?? 'Something went wrong.');
    }
    _importer.reset();
  }

  /// Opens Android's App Info page (for the restricted-settings case).
  Future<void> openAppInfo() => _services.permissions.openAppInfo();

  Future<void> _markSynced(String account, SmsTimeWindow requested, DateTime startedAt) async {
    try {
      await _ledger.markSynced(account, requested, startedAt);
    } catch (_) {} // not remembering costs one repeat sync, nothing more
  }

  @override
  void dispose() {
    _disposed = true;
    _services.dataVersion.removeListener(_onDataChanged);
    _importer.removeListener(_onImporterChanged);
    _importer.dispose();
    super.dispose();
  }

  void _set(SearchFilters next, {required String payee}) {
    final nextQuery = next.toQuery(_clock(), base: TxnQuery(payee: payee, limit: pageSize));
    final unchanged = mapEquals(nextQuery.toParams(), query.toParams());
    filters = next;
    filtersVersion++;
    if (unchanged) {
      notifyListeners();
      return;
    }
    query = nextQuery;
    refresh();
  }

  /// Back to everything: all time, no other criteria (a payee set by the payee screen is kept).
  void clearFilters() => _set(SearchFilters.none, payee: query.payee);

  /// Jump to one calendar month ('YYYY-MM'), or 'All' for all time; other criteria are kept.
  void setMonth(String month) => _set(_withMonth(filters, month), payee: query.payee);

  /// A custom inclusive duration (YYYY-MM-DD, either end may be empty).
  void setRange({String start = '', String end = ''}) =>
      _set(filters.copyWith(dateMode: DateMode.range, from: start, to: end, clearMonth: true), payee: query.payee);

  /// Payee + period together (the payee screen), so the list is requested once instead of once per field.
  void setView({String payee = '', String month = 'All', String start = '', String end = ''}) {
    final base = start.isNotEmpty || end.isNotEmpty
        ? SearchFilters(dateMode: DateMode.range, from: start, to: end)
        : _withMonth(SearchFilters.none, month);
    _set(base, payee: payee.trim());
  }

  void setType(String type) => _set(filters.copyWith(type: type), payee: query.payee);
  void setCategory(String category) => _set(filters.copyWith(category: category), payee: query.payee);

  SearchFilters _withMonth(SearchFilters base, String month) {
    if (month == 'All') return base.copyWith(dateMode: DateMode.all, from: '', to: '', clearMonth: true);
    final parts = month.split('-');
    return base.copyWith(dateMode: DateMode.month, year: int.tryParse(parts.first), month: parts.length > 1 ? int.tryParse(parts[1]) : null, from: '', to: '');
  }

  // ---- actions ---------------------------------------------------------------------------

  /// Each returns a message to show on failure, or null on success. Success tells the other tabs to reload.
  Future<String?> changeCategory(TxnItem item, String category) async {
    if (item.category == category) return null;
    try {
      await _services.api.updateCategory(item.id, category);
    } catch (e) {
      return _describe(e);
    }
    items = [for (final t in items) t.id == item.id ? t.withCategory(category) : t];
    notifyListeners();
    _services.notifyDataChanged();
    return null;
  }

  Future<String?> markNotATransaction(TxnItem item) async {
    try {
      await _services.api.markNotATransaction(item.id);
    } catch (e) {
      return _describe(e);
    }
    items = items.where((t) => t.id != item.id).toList();
    total = total > 0 ? total - 1 : 0;
    notifyListeners();
    _services.notifyDataChanged(); // reloads the screen too, so the totals are recomputed by the server
    return null;
  }

  Future<String?> addManual(ManualTxn txn) async {
    try {
      await _services.api.addManual(txn);
    } catch (e) {
      return _describe(e);
    }
    _services.notifyDataChanged();
    return null;
  }

  String _describe(Object e) => e is ApiException ? e.message : 'Something went wrong. Please try again.';
}
