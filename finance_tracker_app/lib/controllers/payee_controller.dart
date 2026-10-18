import 'dart:async';

import 'package:flutter/foundation.dart';

import '../models/finance_models.dart';
import '../services/app_services.dart';
import '../services/finance_api.dart';
import '../services/latest_request.dart';
import '../ui/format.dart';
import 'transactions_controller.dart';

enum PeriodMode { all, month, range }

/// Search a payee, pick it from the suggestions, and see every transaction with them for all time,
/// one month, or a custom duration, with credit / debit / net.
///
/// The list, paging and totals are the same [TransactionsController] the Transactions tab uses,
/// pointed at one payee, so both always agree.
class PayeeController extends ChangeNotifier {
  PayeeController(
    AppServices services, {
    String? initialPayee,
    this.debounce = const Duration(milliseconds: 250),
    DateTime Function()? clock,
  })  : _services = services,
        _clock = clock ?? DateTime.now,
        ledger = TransactionsController(services, initialMonth: 'All', clock: clock, pageSize: 30) {
    ledger.addListener(notifyListeners);
    month = recentMonthKeys(_clock(), count: 1).first;
    if (initialPayee != null && initialPayee.trim().isNotEmpty) selectPayee(initialPayee);
  }

  final AppServices _services;
  final DateTime Function() _clock;
  final Duration debounce;
  final TransactionsController ledger;
  final LatestGate _suggestGate = LatestGate();
  Timer? _timer;

  // ---- search box ------------------------------------------------------------------------------
  String text = '';
  List<PayeeSuggestion> suggestions = const [];
  int suggestionsTotal = 0;
  bool searching = false;
  String? searchError;

  /// The suggestion list is shown while the search box is active.
  bool suggestionsOpen = false;

  // ---- selection + period ----------------------------------------------------------------------
  String? payee;
  PeriodMode mode = PeriodMode.all;
  late String month; // YYYY-MM, used when mode == month
  String from = ''; // YYYY-MM-DD
  String to = '';

  bool get hasPayee => payee != null;

  List<String> get monthChoices => recentMonthKeys(_clock());

  /// A message when the custom duration cannot be used, else null. An open-ended duration is fine.
  String? get rangeError {
    if (mode != PeriodMode.range) return null;
    if (from.isNotEmpty && to.isNotEmpty && to.compareTo(from) < 0) return 'The end date is before the start date.';
    return null;
  }

  String get periodLabel => switch (mode) {
        PeriodMode.all => 'All time',
        PeriodMode.month => monthLabel(month),
        PeriodMode.range => from.isNotEmpty && to.isNotEmpty
            ? '${friendlyDay(from)} – ${friendlyDay(to)}'
            : from.isNotEmpty
                ? 'Since ${friendlyDay(from)}'
                : to.isNotEmpty
                    ? 'Until ${friendlyDay(to)}'
                    : 'All time',
      };

  // ---- search ------------------------------------------------------------------------------------
  void openSuggestions() {
    if (suggestionsOpen) return;
    suggestionsOpen = true;
    _search(immediately: true);
    notifyListeners();
  }

  void closeSuggestions() {
    if (!suggestionsOpen) return;
    suggestionsOpen = false;
    _timer?.cancel();
    notifyListeners();
  }

  void setText(String value) {
    text = value;
    suggestionsOpen = true;
    _timer?.cancel();
    _timer = Timer(debounce, _search);
    searching = true;
    notifyListeners();
  }

  Future<void> _search({bool immediately = false}) async {
    final id = _suggestGate.begin();
    searching = true;
    notifyListeners();
    try {
      final result = await _services.api.payees(text, limit: 12);
      if (!_suggestGate.isLatest(id)) return; // typed again meanwhile
      suggestions = result.items;
      suggestionsTotal = result.total;
      searchError = null;
    } catch (e) {
      if (!_suggestGate.isLatest(id)) return;
      suggestions = const [];
      searchError = e is ApiException ? e.message : 'Could not search payees. Please try again.';
    }
    searching = false;
    notifyListeners();
  }

  /// Retry a failed search.
  Future<void> retrySearch() => _search();

  // ---- selecting ---------------------------------------------------------------------------------
  void selectPayee(String name) {
    final clean = name.trim();
    if (clean.isEmpty) return;
    payee = clean;
    text = '';
    suggestions = const [];
    suggestionsOpen = false;
    _timer?.cancel();
    _applyView();
    notifyListeners();
  }

  void clearPayee() {
    payee = null; // the old results simply stop being shown
    notifyListeners();
  }

  // ---- period ------------------------------------------------------------------------------------
  void setMode(PeriodMode next) {
    mode = next;
    _applyView();
    notifyListeners();
  }

  void setMonth(String value) {
    month = value;
    mode = PeriodMode.month;
    _applyView();
    notifyListeners();
  }

  void setFrom(String value) {
    from = value;
    mode = PeriodMode.range;
    _applyView();
    notifyListeners();
  }

  void setTo(String value) {
    to = value;
    mode = PeriodMode.range;
    _applyView();
    notifyListeners();
  }

  /// Point the list at the chosen payee and period in one step.
  void _applyView() {
    final name = payee;
    if (name == null || rangeError != null) return;
    switch (mode) {
      case PeriodMode.all:
        ledger.setView(payee: name);
      case PeriodMode.month:
        ledger.setView(payee: name, month: month);
      case PeriodMode.range:
        ledger.setView(payee: name, start: from, end: to);
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    ledger.removeListener(notifyListeners);
    ledger.dispose();
    super.dispose();
  }
}
