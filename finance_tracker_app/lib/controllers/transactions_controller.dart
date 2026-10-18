import 'package:flutter/foundation.dart';

import '../models/finance_models.dart';
import '../models/period_summary.dart';
import '../models/search_filters.dart';
import '../services/app_services.dart';
import '../services/finance_api.dart';
import '../services/latest_request.dart';
import '../ui/format.dart';
import 'home_controller.dart' show LoadStatus;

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
class TransactionsController extends ChangeNotifier {
  TransactionsController(this._services, {String? initialMonth, DateTime Function()? clock, this.pageSize = 30})
      : _clock = clock ?? DateTime.now {
    filters = SearchFilters.forMonth(initialMonth ?? currentMonth);
    query = filters.toQuery(_clock(), base: TxnQuery(limit: pageSize));
  }

  final AppServices _services;
  final DateTime Function() _clock;
  final int pageSize;
  final LatestGate _gate = LatestGate();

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
  bool applyFilters(SearchFilters next) {
    if (next.validate(_clock()).isNotEmpty) return false;
    _set(next, payee: query.payee);
    return true;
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
