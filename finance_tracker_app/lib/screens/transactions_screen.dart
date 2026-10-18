import 'dart:async';

import 'package:flutter/material.dart';

import '../controllers/home_controller.dart' show LoadStatus;
import '../controllers/transactions_controller.dart';
import '../models/finance_models.dart';
import '../services/app_services.dart';
import '../ui/format.dart';
import '../ui/txn_tile.dart';
import '../ui/widgets.dart';
import 'payee_screen.dart';

/// Browse, search and fix transactions, one month at a time, with the month's credit / debit / net on top.
class TransactionsScreen extends StatefulWidget {
  const TransactionsScreen({super.key, this.initialMonth, this.monthRequest = 0, this.controller});

  /// Month to open on ('YYYY-MM'); [monthRequest] changes every time another tab asks for one.
  final String? initialMonth;
  final int monthRequest;

  /// Injected by tests.
  final TransactionsController? controller;

  @override
  State<TransactionsScreen> createState() => _TransactionsScreenState();
}

class _TransactionsScreenState extends State<TransactionsScreen> {
  TransactionsController? _controller;
  AppServices? _services;
  final _search = TextEditingController();
  final _scroll = ScrollController();
  Timer? _debounce;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_services == null) {
      _services = ServicesScope.of(context);
      _controller = widget.controller ?? TransactionsController(_services!, initialMonth: widget.initialMonth);
      _controller!.addListener(_onChanged);
      _services!.dataVersion.addListener(_reload);
      _scroll.addListener(_maybeLoadMore);
      _controller!.refresh();
    }
  }

  @override
  void didUpdateWidget(TransactionsScreen old) {
    super.didUpdateWidget(old);
    if (widget.monthRequest != old.monthRequest && widget.initialMonth != null) {
      _controller?.setMonth(widget.initialMonth!);
    }
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _controller?.removeListener(_onChanged);
    _services?.dataVersion.removeListener(_reload);
    if (widget.controller == null) _controller?.dispose();
    _search.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _onChanged() {
    if (mounted) setState(() {});
  }

  void _reload() => _controller?.refresh();

  void _maybeLoadMore() {
    if (_scroll.hasClients && _scroll.position.extentAfter < 400) _controller?.loadMore();
  }

  void _onSearchChanged(String text) {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 350), () => _controller?.setSearch(text));
    setState(() {}); // shows / hides the clear button
  }

  void _toast(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  // ---- sheets ----------------------------------------------------------------------------

  void _openPayee(String? name) =>
      Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => PayeeScreen(initialPayee: name)));

  Future<void> _openFilters() async {
    final c = _controller!;
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (ctx) => _FilterSheet(controller: c),
    );
  }

  Future<void> _openDetails(TxnItem item) async {
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (ctx) => _DetailsSheet(
        item: item,
        categories: _controller!.categories,
        onCategory: (category) async {
          Navigator.of(ctx).pop();
          final problem = await _controller!.changeCategory(item, category);
          _toast(problem ?? 'Category changed to $category');
        },
        onSeePayee: () {
          Navigator.of(ctx).pop();
          _openPayee(item.merchant);
        },
        onNotATransaction: () async {
          Navigator.of(ctx).pop();
          if (await _confirmNotATransaction(item) != true) return;
          final problem = await _controller!.markNotATransaction(item);
          _toast(problem ?? 'Removed. Similar messages will be skipped from now on.');
        },
      ),
    );
  }

  Future<bool?> _confirmNotATransaction(TxnItem item) => showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Not a transaction?'),
          content: Text(
            'Remove "${item.merchant}" (${formatInr(item.amount)})? Messages that look like it will be skipped in future imports.',
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Remove')),
          ],
        ),
      );

  Future<void> _addManual() async {
    final c = _controller!;
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (ctx) => _AddSheet(
        categories: c.categories,
        onSave: (txn) async {
          final problem = await c.addManual(txn);
          if (problem == null && ctx.mounted) Navigator.of(ctx).pop();
          _toast(problem ?? 'Transaction added');
          return problem;
        },
      ),
    );
  }

  // ---- build -----------------------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    final c = _controller!;
    final theme = Theme.of(context);
    final monthText = c.query.month == 'All' ? 'All time' : monthLabel(c.query.month);

    return Scaffold(
      appBar: AppBar(
        title: const Text('Transactions'),
        actions: [
          IconButton(
            key: const Key('open_payees'),
            tooltip: 'Search by payee',
            icon: const Icon(Icons.person_search_outlined),
            onPressed: () => _openPayee(null),
          ),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        key: const Key('add_transaction'),
        onPressed: _addManual,
        icon: const Icon(Icons.add),
        label: const Text('Add'),
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
            child: Column(
              children: [
                Row(
                  children: [
                    Expanded(
                      child: DropdownButtonFormField<String>(
                        key: ValueKey('month_picker_${c.query.month}'),
                        initialValue: c.query.month,
                        isExpanded: true,
                        decoration: const InputDecoration(prefixIcon: Icon(Icons.calendar_month_outlined), contentPadding: EdgeInsets.symmetric(vertical: 12)),
                        items: [
                          const DropdownMenuItem(value: 'All', child: Text('All time')),
                          for (final m in c.monthChoices) DropdownMenuItem(value: m, child: Text(monthLabel(m))),
                        ],
                        onChanged: (m) {
                          if (m != null) c.setMonth(m);
                        },
                      ),
                    ),
                    const SizedBox(width: 8),
                    Badge(
                      isLabelVisible: c.filtersActive,
                      child: IconButton.filledTonal(
                        key: const Key('open_filters'),
                        tooltip: 'Filters',
                        onPressed: _openFilters,
                        icon: const Icon(Icons.tune),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                TextField(
                  key: const Key('search_field'),
                  controller: _search,
                  onChanged: _onSearchChanged,
                  textInputAction: TextInputAction.search,
                  decoration: InputDecoration(
                    hintText: 'Search merchant or amount',
                    prefixIcon: const Icon(Icons.search),
                    contentPadding: const EdgeInsets.symmetric(vertical: 12),
                    suffixIcon: _search.text.isEmpty
                        ? null
                        : IconButton(
                            tooltip: 'Clear search',
                            icon: const Icon(Icons.close),
                            onPressed: () {
                              _search.clear();
                              _debounce?.cancel();
                              c.setSearch('');
                              setState(() {});
                            },
                          ),
                  ),
                ),
              ],
            ),
          ),
          Expanded(
            child: RefreshIndicator(
              onRefresh: c.refresh,
              child: switch (c.status) {
                LoadStatus.loading => ListView(
                    key: const Key('transactions_loading'),
                    padding: const EdgeInsets.all(16),
                    children: const [SkeletonBox(height: 96), SizedBox(height: 16), SkeletonBox(height: 220)],
                  ),
                LoadStatus.error => ListView(children: [
                    SizedBox(height: 380, child: ErrorState(message: c.error ?? 'Please try again.', onRetry: c.refresh)),
                  ]),
                LoadStatus.ready => _list(context, c, theme, monthText),
              },
            ),
          ),
        ],
      ),
    );
  }

  Widget _list(BuildContext context, TransactionsController c, ThemeData theme, String monthText) {
    final days = c.days;

    return ListView(
      controller: _scroll,
      physics: const AlwaysScrollableScrollPhysics(),
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 96),
      children: [
        SectionCard(
          title: 'Summary · $monthText${c.filtersActive ? ' (filtered)' : ''}',
          child: SummaryRow(summary: c.summary),
        ),
        const SizedBox(height: 12),
        if (days.isEmpty)
          SizedBox(
            height: 300,
            child: EmptyState(
              icon: Icons.receipt_long_outlined,
              title: c.filtersActive ? 'No matches' : 'No transactions for $monthText',
              message: c.filtersActive
                  ? 'Try a different search or clear the filters.'
                  : 'Import your SMS history from the Import tab, or add one yourself with the Add button.',
              actionLabel: c.filtersActive ? 'Clear filters' : null,
              onAction: c.filtersActive
                  ? () {
                      _search.clear();
                      c.clearFilters();
                    }
                  : null,
            ),
          ),
        for (final day in days) ...[
          Padding(
            padding: const EdgeInsets.fromLTRB(4, 12, 4, 4),
            child: Semantics(
              header: true,
              child: Text(
                friendlyDay(day.day),
                style: theme.textTheme.labelLarge?.copyWith(color: theme.colorScheme.onSurfaceVariant, fontWeight: FontWeight.w700),
              ),
            ),
          ),
          for (final item in day.items)
            TxnTile(item: item, showDay: false, onTap: () => _openDetails(item), onLongPress: () => _openDetails(item)),
        ],
        if (c.loadingMore) const Padding(padding: EdgeInsets.all(16), child: Center(child: CircularProgressIndicator())),
        if (c.loadMoreError != null)
          Padding(
            padding: const EdgeInsets.only(top: 12),
            child: InfoBanner(message: c.loadMoreError!, tone: Tone.bad, actionLabel: 'Retry', onAction: c.loadMore),
          ),
        if (!c.hasMore && days.isNotEmpty)
          Padding(
            padding: const EdgeInsets.all(16),
            child: Center(
              child: Text('${c.total} transaction${c.total == 1 ? '' : 's'}', style: theme.textTheme.bodySmall),
            ),
          ),
      ],
    );
  }
}

// ---- filter sheet ---------------------------------------------------------------------------

class _FilterSheet extends StatelessWidget {
  const _FilterSheet({required this.controller});

  final TransactionsController controller;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        final q = controller.query;
        final theme = Theme.of(context);

        Widget group(String title, List<(String, String)> options, String selected, void Function(String) onPick) => Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.only(top: 12, bottom: 8),
                  child: Text(title, style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w700)),
                ),
                Wrap(
                  spacing: 8,
                  runSpacing: 4,
                  children: [
                    for (final (value, label) in options)
                      ChoiceChip(
                        key: Key('filter_${title}_$value'),
                        label: Text(label),
                        selected: selected == value,
                        onSelected: (_) => onPick(value),
                      ),
                  ],
                ),
              ],
            );

        return SafeArea(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Filters', style: theme.textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w800)),
                group(
                  'Type',
                  const [('All', 'All'), ('debit', 'Debit'), ('credit', 'Credit'), ('bill', 'Bills'), ('investment', 'Investments')],
                  q.type,
                  controller.setType,
                ),
                group(
                  'Category',
                  [('All', 'All'), for (final c in controller.categories) (c, c)],
                  q.category,
                  controller.setCategory,
                ),
                const SizedBox(height: 16),
                Row(
                  children: [
                    Expanded(
                      child: OutlinedButton(
                        key: const Key('filters_clear'),
                        onPressed: controller.filtersActive ? controller.clearFilters : null,
                        child: const Text('Clear'),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(child: FilledButton(onPressed: () => Navigator.of(context).pop(), child: const Text('Done'))),
                  ],
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

// ---- details sheet --------------------------------------------------------------------------

class _DetailsSheet extends StatelessWidget {
  const _DetailsSheet({
    required this.item,
    required this.categories,
    required this.onCategory,
    required this.onNotATransaction,
    required this.onSeePayee,
  });

  final TxnItem item;
  final List<String> categories;
  final void Function(String category) onCategory;
  final VoidCallback onNotATransaction;
  final VoidCallback onSeePayee;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    Widget fact(String label, String value) => Padding(
          padding: const EdgeInsets.symmetric(vertical: 4),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SizedBox(width: 96, child: Text(label, style: theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant))),
              Expanded(child: Text(value)),
            ],
          ),
        );

    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(item.merchant, style: theme.textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w800)),
            const SizedBox(height: 4),
            AmountText(item.amount, credit: item.isCredit, style: theme.textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.w800)),
            const SizedBox(height: 12),
            fact('When', [friendlyDay(item.displayDate), if (item.time != null) item.time!].join(' · ')),
            fact('Type', item.type),
            if (item.accountLast4 != '----') fact('Account', '•••• ${item.accountLast4}'),
            if (item.upiRef != '----') fact('Reference', item.upiRef),
            if (item.sourceBadge.isNotEmpty) fact('Source', item.sourceBadge),
            const SizedBox(height: 12),
            Text('Category', style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w700)),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 4,
              children: [
                for (final c in categories)
                  ChoiceChip(
                    key: Key('category_$c'),
                    label: Text(c),
                    selected: c == item.category,
                    onSelected: (_) => onCategory(c),
                  ),
              ],
            ),
            const SizedBox(height: 20),
            FilledButton.tonalIcon(
              key: const Key('see_payee'),
              onPressed: onSeePayee,
              icon: const Icon(Icons.person_search_outlined),
              label: Text('All transactions with ${item.merchant}', maxLines: 1, overflow: TextOverflow.ellipsis),
            ),
            const SizedBox(height: 8),
            OutlinedButton.icon(
              key: const Key('not_a_transaction'),
              onPressed: onNotATransaction,
              icon: const Icon(Icons.block),
              label: const Text('This is not a transaction'),
            ),
          ],
        ),
      ),
    );
  }
}

// ---- add sheet ------------------------------------------------------------------------------

class _AddSheet extends StatefulWidget {
  const _AddSheet({required this.categories, required this.onSave});

  final List<String> categories;

  /// Returns an error message, or null when saved.
  final Future<String?> Function(ManualTxn txn) onSave;

  @override
  State<_AddSheet> createState() => _AddSheetState();
}

class _AddSheetState extends State<_AddSheet> {
  final _amount = TextEditingController();
  final _merchant = TextEditingController();
  final _note = TextEditingController();
  bool _credit = false;
  DateTime _date = DateTime.now();
  String _category = 'Other';
  bool _submitted = false;
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _amount.dispose();
    _merchant.dispose();
    _note.dispose();
    super.dispose();
  }

  double? get _amountValue => double.tryParse(_amount.text.replaceAll(',', '').trim());

  String? get _amountError => _submitted && (_amountValue == null || _amountValue! <= 0) ? 'Enter an amount above 0' : null;

  String? get _merchantError => _submitted && _merchant.text.trim().isEmpty ? 'Who was it with?' : null;

  Future<void> _pickDate() async {
    final picked = await showDatePicker(
      context: context,
      initialDate: _date,
      firstDate: DateTime(2015),
      lastDate: DateTime.now(),
    );
    if (picked != null) setState(() => _date = picked);
  }

  Future<void> _save() async {
    setState(() {
      _submitted = true;
      _error = null;
    });
    final amount = _amountValue;
    if (amount == null || amount <= 0 || _merchant.text.trim().isEmpty || _busy) return;

    setState(() => _busy = true);
    final problem = await widget.onSave(ManualTxn(
      date: '${_date.year}-${_date.month.toString().padLeft(2, '0')}-${_date.day.toString().padLeft(2, '0')}',
      amount: amount,
      merchant: _merchant.text.trim(),
      type: _credit ? 'credit' : 'debit',
      category: _category,
      note: _note.text.trim(),
    ));
    if (mounted) {
      setState(() {
        _busy = false;
        _error = problem;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final categories = widget.categories.isEmpty ? const ['Other'] : widget.categories;

    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.of(context).viewInsets.bottom),
      child: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text('Add a transaction', style: theme.textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w800)),
              const SizedBox(height: 4),
              Text('For cash, ATM withdrawals or anything your phone could not see.',
                  style: theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
              const SizedBox(height: 16),
              SegmentedButton<bool>(
                key: const Key('add_type'),
                segments: const [
                  ButtonSegment(value: false, label: Text('Money out'), icon: Icon(Icons.north_east)),
                  ButtonSegment(value: true, label: Text('Money in'), icon: Icon(Icons.south_west)),
                ],
                selected: {_credit},
                onSelectionChanged: (s) => setState(() => _credit = s.first),
              ),
              const SizedBox(height: 14),
              TextField(
                key: const Key('add_amount'),
                controller: _amount,
                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                onChanged: (_) => setState(() {}),
                decoration: InputDecoration(labelText: 'Amount (₹)', prefixIcon: const Icon(Icons.currency_rupee), errorText: _amountError),
              ),
              const SizedBox(height: 12),
              TextField(
                key: const Key('add_merchant'),
                controller: _merchant,
                textCapitalization: TextCapitalization.words,
                onChanged: (_) => setState(() {}),
                decoration: InputDecoration(
                  labelText: _credit ? 'From' : 'Paid to',
                  prefixIcon: const Icon(Icons.storefront_outlined),
                  errorText: _merchantError,
                ),
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton.icon(
                      key: const Key('add_date'),
                      onPressed: _pickDate,
                      icon: const Icon(Icons.event),
                      label: Text(friendlyDay('${_date.year}-${_date.month.toString().padLeft(2, '0')}-${_date.day.toString().padLeft(2, '0')}')),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: DropdownButtonFormField<String>(
                      key: const Key('add_category'),
                      initialValue: categories.contains(_category) ? _category : categories.first,
                      isExpanded: true,
                      decoration: const InputDecoration(contentPadding: EdgeInsets.symmetric(horizontal: 12, vertical: 12)),
                      items: [for (final c in categories) DropdownMenuItem(value: c, child: Text(c))],
                      onChanged: (c) => setState(() => _category = c ?? _category),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              TextField(
                key: const Key('add_note'),
                controller: _note,
                decoration: const InputDecoration(labelText: 'Note (optional)', prefixIcon: Icon(Icons.notes)),
              ),
              if (_error != null) ...[
                const SizedBox(height: 12),
                InfoBanner(message: _error!, tone: Tone.bad, icon: Icons.error_outline),
              ],
              const SizedBox(height: 16),
              FilledButton(
                key: const Key('add_save'),
                onPressed: _busy ? null : _save,
                child: _busy ? const SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2.5)) : const Text('Save'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
