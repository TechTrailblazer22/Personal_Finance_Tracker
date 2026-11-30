import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';

import '../controllers/transactions_controller.dart';
import '../models/period_summary.dart';
import '../models/search_filters.dart';
import '../ui/format.dart';
import '../ui/widgets.dart';

const _monthNames = [
  'January', 'February', 'March', 'April', 'May', 'June',
  'July', 'August', 'September', 'October', 'November', 'December',
];

/// The transaction search form. Nothing is applied while typing: pressing "Search Transactions" validates
/// every field and searches with all of them together. When another tab changes the view (say, "View in
/// Transactions" after an import) the form follows, so it always shows what the list is showing.
class SearchPanel extends StatefulWidget {
  const SearchPanel({super.key, required this.controller, this.onSearched});

  final TransactionsController controller;

  /// Called after a valid search was started, so the screen can bring the results into view.
  final VoidCallback? onSearched;

  @override
  State<SearchPanel> createState() => _SearchPanelState();
}

class _SearchPanelState extends State<SearchPanel> {
  late SearchFilters _draft;
  Map<String, String> _errors = const {};
  bool _expanded = false;
  int _version = -1;

  final _min = TextEditingController();
  final _max = TextEditingController();
  final _account = TextEditingController();

  TransactionsController get _c => widget.controller;

  @override
  void initState() {
    super.initState();
    _c.addListener(_syncFromController);
    _syncFromController();
  }

  @override
  void dispose() {
    _c.removeListener(_syncFromController);
    _min.dispose();
    _max.dispose();
    _account.dispose();
    super.dispose();
  }

  /// The list was re-pointed (by this form or by another tab): show its criteria in the form.
  void _syncFromController() {
    if (_version == _c.filtersVersion) return;
    _version = _c.filtersVersion;
    _draft = _c.filters;
    _min.text = _draft.minAmount;
    _max.text = _draft.maxAmount;
    _account.text = _draft.account;
    _errors = const {};
    if (mounted) setState(() {});
  }

  void _edit(SearchFilters next, {String? clearError}) {
    setState(() {
      _draft = next;
      if (clearError != null && _errors.containsKey(clearError)) _errors = {..._errors}..remove(clearError);
    });
  }

  void _search() {
    final candidate = _draft.copyWith(
      merchant: _c.merchantText, // the merchant box sits under the summary; this reads what is in it
      minAmount: _min.text,
      maxAmount: _max.text,
      account: _account.text,
    );
    final problems = _c.validate(candidate);
    setState(() {
      _draft = candidate;
      _errors = problems;
    });
    if (problems.isNotEmpty) return;
    FocusManager.instance.primaryFocus?.unfocus();
    _c.applyFilters(candidate);
    setState(() => _expanded = false);
    widget.onSearched?.call();
  }

  void _clear() {
    FocusManager.instance.primaryFocus?.unfocus();
    _c.clearFilters();
  }

  void _chooseMode(DateMode mode) {
    final now = _c.today;
    var next = _draft.copyWith(dateMode: mode);
    if (mode == DateMode.month && next.month == null) next = next.copyWith(month: now.month, year: now.year);
    setState(() {
      _draft = next;
      _errors = const {};
    });
  }

  Future<void> _pickDay({required bool from}) async {
    final now = _c.today;
    final current = DateTime.tryParse(from ? _draft.from : _draft.to);
    final picked = await showDatePicker(
      context: context,
      initialDate: current ?? now,
      firstDate: DateTime(2000),
      lastDate: now,
    );
    if (picked == null) return;
    _edit(from ? _draft.copyWith(from: isoDay(picked)) : _draft.copyWith(to: isoDay(picked)), clearError: from ? 'from' : 'to');
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final active = _c.filters;
    final chips = active.chips(_c.today);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Badge(
          isLabelVisible: active.extraCount > 0,
          label: Text('${active.extraCount}'),
          child: SizedBox(
            width: double.infinity,
            child: FilledButton.tonalIcon(
              key: const Key('search_toggle'),
              onPressed: () => setState(() => _expanded = !_expanded),
              icon: Icon(_expanded ? Icons.expand_less : Icons.manage_search),
              label: const Text('Search & filters'),
            ),
          ),
        ),
        const SizedBox(height: 10),
        Wrap(
          spacing: 6,
          runSpacing: 4,
          children: [
            for (final chip in chips)
              Chip(
                label: Text(chip, style: theme.textTheme.labelMedium),
                visualDensity: VisualDensity.compact,
                materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
          ],
        ),
        if (_expanded) ...[
          const SizedBox(height: 8),
          Card(
            key: const Key('search_form'),
            child: Padding(padding: const EdgeInsets.all(16), child: _form(context)),
          ),
        ],
      ],
    );
  }

  Widget _form(BuildContext context) {
    final theme = Theme.of(context);
    final categories = _c.categories;

    InputDecoration deco(String label, {String? error, IconData? icon, String? hint}) =>
        InputDecoration(labelText: label, errorText: error, hintText: hint, prefixIcon: icon == null ? null : Icon(icon), contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12));

    Widget gap() => const SizedBox(height: 12);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        DropdownButtonFormField<DateMode>(
          key: ValueKey('date_mode_${_draft.dateMode.name}'),
          initialValue: _draft.dateMode,
          isExpanded: true,
          decoration: deco('Date', icon: Icons.calendar_month_outlined),
          items: [for (final m in DateMode.values) DropdownMenuItem(value: m, child: Text(dateModeLabel(m)))],
          onChanged: (m) {
            if (m != null) _chooseMode(m);
          },
        ),
        if (_draft.dateMode == DateMode.month) ...[
          gap(),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                flex: 3,
                child: DropdownButtonFormField<int>(
                  key: ValueKey('month_pick_${_draft.month}'),
                  initialValue: _draft.month,
                  isExpanded: true,
                  decoration: deco('Month', error: _errors['month']),
                  items: [for (var i = 0; i < 12; i++) DropdownMenuItem(value: i + 1, child: Text(_monthNames[i]))],
                  onChanged: (m) => _edit(_draft.copyWith(month: m), clearError: 'month'),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                flex: 2,
                child: DropdownButtonFormField<int>(
                  key: ValueKey('year_pick_${_draft.year}'),
                  initialValue: _draft.year,
                  isExpanded: true,
                  decoration: deco('Year', error: _errors['year']),
                  items: [for (final y in _c.yearChoices) DropdownMenuItem(value: y, child: Text('$y'))],
                  onChanged: (y) => _edit(_draft.copyWith(year: y), clearError: 'year'),
                ),
              ),
            ],
          ),
        ],
        if (_draft.dateMode == DateMode.range) ...[
          gap(),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(child: _dayButton(const Key('range_from'), 'From', _draft.from, _errors['from'], () => _pickDay(from: true), () => _edit(_draft.copyWith(from: '')))),
              const SizedBox(width: 10),
              Expanded(child: _dayButton(const Key('range_to'), 'To', _draft.to, _errors['to'], () => _pickDay(from: false), () => _edit(_draft.copyWith(to: '')))),
            ],
          ),
        ],
        if (_draft.dateMode == DateMode.last1 || _draft.dateMode == DateMode.last2) ...[
          const SizedBox(height: 6),
          Text(
            'Rolling window: ${_draft.describeDate(_c.today).replaceFirst(RegExp(r'^Last \d Months? '), '').replaceAll(RegExp(r'[()]'), '')}',
            style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
          ),
        ],
        gap(),
        Row(
          children: [
            Expanded(
              child: DropdownButtonFormField<String>(
                key: ValueKey('type_${_draft.type}'),
                initialValue: _draft.type,
                isExpanded: true,
                decoration: deco('Type'),
                items: const [
                  DropdownMenuItem(value: 'All', child: Text('All types')),
                  DropdownMenuItem(value: 'debit', child: Text('Debit')),
                  DropdownMenuItem(value: 'credit', child: Text('Credit')),
                  DropdownMenuItem(value: 'bill', child: Text('Bill')),
                  DropdownMenuItem(value: 'investment', child: Text('Investment')),
                ],
                onChanged: (v) => _edit(_draft.copyWith(type: v)),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: DropdownButtonFormField<String>(
                key: ValueKey('category_${_draft.category}_${categories.length}'),
                initialValue: categories.contains(_draft.category) || _draft.category == 'All' ? _draft.category : 'All',
                isExpanded: true,
                decoration: deco('Category'),
                items: [
                  const DropdownMenuItem(value: 'All', child: Text('All categories')),
                  for (final c in categories) DropdownMenuItem(value: c, child: Text(c)),
                ],
                onChanged: (v) => _edit(_draft.copyWith(category: v)),
              ),
            ),
          ],
        ),
        gap(),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: TextField(
                key: const Key('min_amount'),
                controller: _min,
                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'[0-9.\-]'))],
                onChanged: (_) => _errors.containsKey('minAmount') ? setState(() => _errors = {..._errors}..remove('minAmount')) : null,
                decoration: deco('Min amount (₹)', error: _errors['minAmount']),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: TextField(
                key: const Key('max_amount'),
                controller: _max,
                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'[0-9.\-]'))],
                onChanged: (_) => _errors.containsKey('maxAmount') ? setState(() => _errors = {..._errors}..remove('maxAmount')) : null,
                decoration: deco('Max amount (₹)', error: _errors['maxAmount']),
              ),
            ),
          ],
        ),
        gap(),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: TextField(
                key: const Key('account_field'),
                controller: _account,
                keyboardType: TextInputType.number,
                maxLength: 8,
                onChanged: (_) => _errors.containsKey('account') ? setState(() => _errors = {..._errors}..remove('account')) : null,
                decoration: deco('Account (last 4)', error: _errors['account']).copyWith(counterText: ''),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: DropdownButtonFormField<String>(
                key: ValueKey('source_${_draft.source}'),
                initialValue: _draft.source,
                isExpanded: true,
                decoration: deco('Source'),
                items: const [
                  DropdownMenuItem(value: 'All', child: Text('All sources')),
                  DropdownMenuItem(value: 'statement', child: Text('Bank statement')),
                  DropdownMenuItem(value: 'sms', child: Text('SMS import')),
                  DropdownMenuItem(value: 'notification', child: Text('Mobile push')),
                  DropdownMenuItem(value: 'email', child: Text('Gmail sync')),
                  DropdownMenuItem(value: 'both', child: Text('Cross-source')),
                ],
                onChanged: (v) => _edit(_draft.copyWith(source: v)),
              ),
            ),
          ],
        ),
        const SizedBox(height: 18),
        FilledButton.icon(
          key: const Key('search_button'),
          onPressed: _search,
          icon: const Icon(Icons.search),
          label: const Text('Search Transactions'),
        ),
        const SizedBox(height: 8),
        OutlinedButton.icon(
          key: const Key('clear_filters_button'),
          onPressed: _clear,
          icon: const Icon(Icons.close),
          label: const Text('Clear filters'),
        ),
        const SizedBox(height: 10),
        Text(
          'Last 1 / 2 Months count back from today (a rolling window). Specific Month is the whole calendar month. All filters apply together. Searching also checks your messages for new transactions.',
          style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
        ),
      ],
    );
  }

  Widget _dayButton(Key key, String label, String value, String? error, VoidCallback onPick, VoidCallback onClear) {
    final theme = Theme.of(context);
    final shown = value.isEmpty ? 'Any' : DateFormat('d MMM yyyy').format(DateTime.parse(value));
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        OutlinedButton(
          key: key,
          onPressed: onPick,
          style: OutlinedButton.styleFrom(
            alignment: Alignment.centerLeft,
            minimumSize: const Size.fromHeight(48),
            side: error == null ? null : BorderSide(color: theme.colorScheme.error),
          ),
          child: Row(
            children: [
              Expanded(child: Text('$label: $shown', overflow: TextOverflow.ellipsis)),
              if (value.isNotEmpty)
                InkWell(
                  onTap: onClear,
                  child: Semantics(label: 'Clear $label date', child: const Padding(padding: EdgeInsets.all(4), child: Icon(Icons.close, size: 18))),
                ),
            ],
          ),
        ),
        if (error != null)
          Padding(
            padding: const EdgeInsets.only(left: 12, top: 4),
            child: Text(error, style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.error)),
          ),
      ],
    );
  }
}

/// Count of matches plus the credit / debit / net card: shown above the list.
class ResultsHeader extends StatelessWidget {
  const ResultsHeader({super.key, required this.total, required this.periodLabel, required this.child, this.summary});

  final int total;
  final String periodLabel;
  final Widget child;

  /// When given, a line explains any part of the totals that the Home dashboard leaves out.
  final PeriodSummary? summary;

  String _note() {
    final s = summary;
    if (s == null || s.excludedCount == 0) {
      return 'Totals cover every matching transaction. Nothing here is left out of the Home dashboard.';
    }
    final parts = [
      if (s.excludedDebit > 0) '${formatInr(s.excludedDebit)} of the debit',
      if (s.excludedCredit > 0) '${formatInr(s.excludedCredit)} of the credit',
    ].join(' and ');
    final what = s.cardsAtPayment
        ? 'a credit-card purchase (counted when the card bill is paid)'
        : 'a credit-card bill payment';
    return '$parts (${s.excludedCount} transaction${s.excludedCount == 1 ? '' : 's'}) is money moved between your own accounts or '
        '$what. It is counted here but not on Home, which would show debit ${formatInr(s.debit - s.excludedDebit)}'
        '${s.excludedCredit > 0 ? ' and credit ${formatInr(s.credit - s.excludedCredit)}' : ''}.';
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return SectionCard(
      title: 'Summary · $periodLabel',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '${NumberFormat.decimalPattern('en_IN').format(total)} matching transaction${total == 1 ? '' : 's'}',
            key: const Key('match_count'),
            style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: 12),
          child,
          const SizedBox(height: 10),
          Text(
            _note(),
            key: const Key('reconcile_note'),
            style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
          ),
        ],
      ),
    );
  }
}

/// The merchant search under the summary box: type to narrow the list, **Clear** to empty the screen.
///
/// Clear only resets what is displayed (rows, totals, filters, this text). Nothing stored is deleted, and
/// the list stays empty until the user searches again.
class MerchantSearchRow extends StatefulWidget {
  const MerchantSearchRow({super.key, required this.controller});

  final TransactionsController controller;

  @override
  State<MerchantSearchRow> createState() => _MerchantSearchRowState();
}

class _MerchantSearchRowState extends State<MerchantSearchRow> {
  final _text = TextEditingController();
  Timer? _debounce;
  int _version = -1;

  TransactionsController get _c => widget.controller;

  @override
  void initState() {
    super.initState();
    _c.addListener(_follow);
    _follow();
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _c.removeListener(_follow);
    _text.dispose();
    super.dispose();
  }

  /// The list was re-pointed or cleared from elsewhere: show its merchant text here.
  void _follow() {
    if (_version == _c.filtersVersion) return;
    _version = _c.filtersVersion;
    _debounce?.cancel();
    if (_text.text != _c.merchantText) _text.text = _c.merchantText;
  }

  void _changed(String text) {
    _c.typeMerchant(text);
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 350), () => _c.setMerchant(text));
    setState(() {}); // shows / hides the clear icon
  }

  void _submitted(String text) {
    _debounce?.cancel();
    _c.setMerchant(text);
  }

  void _clear() {
    _debounce?.cancel();
    FocusManager.instance.primaryFocus?.unfocus();
    _text.clear(); // programmatic: does not count as typing, so it cannot start a search
    _c.clearResults();
    setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        Expanded(
          child: TextField(
            key: const Key('merchant_field'),
            controller: _text,
            onChanged: _changed,
            onSubmitted: _submitted,
            textInputAction: TextInputAction.search,
            decoration: const InputDecoration(
              labelText: 'Merchant',
              hintText: 'Part of a name, e.g. swig',
              prefixIcon: Icon(Icons.storefront_outlined),
              contentPadding: EdgeInsets.symmetric(horizontal: 12, vertical: 12),
            ),
          ),
        ),
        const SizedBox(width: 10),
        OutlinedButton(
          key: const Key('clear_results_button'),
          onPressed: _clear,
          style: OutlinedButton.styleFrom(minimumSize: const Size(72, 52)),
          child: const Text('Clear'),
        ),
      ],
    );
  }
}
