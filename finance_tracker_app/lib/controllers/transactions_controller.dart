import 'package:flutter/foundation.dart';

import '../models/finance_models.dart';
import '../models/period_summary.dart';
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

/// The ledger: month + filters, paging, and the actions that change a row.
///
/// Totals come from the server and cover every match, not only the pages loaded so far.
class TransactionsController extends ChangeNotifier {
  TransactionsController(this._services, {String? initialMonth, DateTime Function()? clock, this.pageSize = 30})
      : _clock = clock ?? DateTime.now {
    query = TxnQuery(month: initialMonth ?? currentMonth, limit: pageSize);
  }

  final AppServices _services;
  final DateTime Function() _clock;
  final int pageSize;
  final LatestGate _gate = LatestGate();

  late TxnQuery query;
  LoadStatus status = LoadStatus.loading;
  String? error;

  List<TxnItem> items = const [];
  int total = 0;
  PeriodSummary summary = PeriodSummary.empty;
  List<String> categories = const [];

  bool loadingMore = false;
  String? loadMoreError;

  String get currentMonth => recentMonthKeys(_clock(), count: 1).first;

  /// Months offered in the picker: newest first, plus whatever month was asked for (even an old one).
  List<String> get monthChoices {
    final months = recentMonthKeys(_clock());
    if (query.month != 'All' && !months.contains(query.month)) months.add(query.month);
    return months;
  }

  bool get hasMore => items.length < total;

  bool get filtersActive => query.hasFilters;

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

  /// (Re)load the first page for the current filters.
  Future<void> refresh() async {
    final id = _gate.begin();
    if (status != LoadStatus.ready) {
      status = LoadStatus.loading;
      notifyListeners();
    }
    try {
      final page = await _services.api.transactions(query.copyWith(offset: 0, limit: pageSize));
      if (!_gate.isLatest(id)) return; // the user has changed filters since: ignore this answer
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

  // ---- filters ---------------------------------------------------------------------------

  void _apply(TxnQuery next) {
    if (next.month == query.month &&
        next.payee == query.payee &&
        next.startDate == query.startDate &&
        next.endDate == query.endDate &&
        next.q == query.q &&
        next.type == query.type &&
        next.category == query.category &&
        next.source == query.source) {
      return;
    }
    query = next;
    refresh();
  }

  /// Choosing a month replaces any custom duration (the two never combine in the UI).
  void setMonth(String month) => _apply(query.copyWith(month: month, startDate: '', endDate: ''));

  /// A custom inclusive duration (YYYY-MM-DD, either end may be empty); replaces the month.
  void setRange({String start = '', String end = ''}) => _apply(query.copyWith(month: 'All', startDate: start, endDate: end));

  void setPayee(String payee) => _apply(query.copyWith(payee: payee.trim()));

  /// Set payee + period together, so the list is requested once instead of once per field.
  void setView({String payee = '', String month = 'All', String start = '', String end = ''}) =>
      _apply(query.copyWith(payee: payee.trim(), month: month, startDate: start, endDate: end));
  void setSearch(String text) => _apply(query.copyWith(q: text.trim()));
  void setType(String type) => _apply(query.copyWith(type: type));
  void setCategory(String category) => _apply(query.copyWith(category: category));
  void clearFilters() => _apply(TxnQuery(
        month: query.month,
        payee: query.payee,
        startDate: query.startDate,
        endDate: query.endDate,
        limit: pageSize,
      ));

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
