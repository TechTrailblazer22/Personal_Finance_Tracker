import 'package:flutter/material.dart';

import '../controllers/home_controller.dart' show LoadStatus;
import '../controllers/transactions_controller.dart';
import '../models/finance_models.dart';
import '../models/search_filters.dart';
import '../services/app_services.dart';
import '../ui/format.dart';
import '../ui/tokens.dart';
import '../ui/txn_tile.dart';
import '../ui/widgets.dart';
import 'payee_screen.dart';
import 'search_panel.dart';

/// The one place for transactions: search them (all criteria together), import more, and fix any of them,
/// with credit / debit / net for exactly what was searched on top.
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
  final _scroll = ScrollController();

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_services == null) {
      _services = ServicesScope.of(context);
      _controller = widget.controller ?? TransactionsController(_services!, initialMonth: widget.initialMonth);
      _controller!.addListener(_onChanged);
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
    _controller?.removeListener(_onChanged);
    if (widget.controller == null) _controller?.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _onChanged() {
    if (mounted) setState(() {});
  }

  void _maybeLoadMore() {
    if (_scroll.hasClients && _scroll.position.extentAfter < 400) _controller?.loadMore();
  }

  /// The form folds away after a search; take the user back to the top so the results (and the sync
  /// banner) are what they see, not whatever the shortened list now happens to be scrolled to.
  void _showResults() {
    if (_scroll.hasClients) _scroll.animateTo(0, duration: const Duration(milliseconds: 200), curve: Curves.easeOut);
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
        onCard: (isCard) async {
          Navigator.of(ctx).pop();
          final problem = await _controller!.setCard(item, isCard);
          _toast(problem ?? (isCard ? 'Marked as a credit-card purchase' : 'Marked as not a credit-card purchase'));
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
      body: RefreshIndicator(
        onRefresh: () async {
          await c.refresh();
          c.syncNow(); // pulling down also looks for new transactions, without holding the spinner
        },
        // One list for every state, so the search form keeps what was typed while results load
        child: ListView(
          controller: _scroll,
          keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
          physics: const AlwaysScrollableScrollPhysics(),
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 96),
          children: [
            SearchPanel(key: const ValueKey('search_panel'), controller: c, onSearched: _showResults),
            const SizedBox(height: 12),
            ..._syncStatus(c),
            ..._results(context, c, Theme.of(context)),
          ],
        ),
      ),
    );
  }

  /// The background "looking for new transactions" step: never blocks the list below it.
  List<Widget> _syncStatus(TransactionsController c) {
    switch (c.syncPhase) {
      case SyncPhase.syncing:
        final progress = c.syncProgress;
        return [
          Column(
            key: const Key('sync_banner'),
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              InfoBanner(
                message: progress.isEmpty
                    ? 'Checking your messages for new transactions… saved ones are shown below.'
                    : 'Checking your messages for new transactions… $progress',
                icon: Icons.sync,
              ),
              const SizedBox(height: 4),
              const LinearProgressIndicator(minHeight: 3),
              const SizedBox(height: 12),
            ],
          ),
        ];
      case SyncPhase.done:
        if (c.syncAdded == 0) return const [];
        return [
          InfoBanner(
            key: const Key('sync_found'),
            message: 'Found ${c.syncAdded} new transaction${c.syncAdded == 1 ? '' : 's'}. The list and totals include them.',
            tone: Tone.good,
            icon: Icons.check_circle_outline,
          ),
          const SizedBox(height: 12),
        ];
      case SyncPhase.unavailable:
        return [
          InfoBanner(
            key: const Key('sync_permission'),
            message: '${c.syncMessage ?? 'SMS access is off.'} Showing saved transactions.',
            tone: Tone.warn,
            icon: Icons.sms_failed_outlined,
            actionLabel: c.syncPermissionBlocked ? 'Open settings' : 'Allow',
            onAction: c.syncPermissionBlocked ? c.openAppInfo : () => c.syncNow(askPermission: true),
          ),
          const SizedBox(height: 12),
        ];
      case SyncPhase.failed:
        return [
          InfoBanner(
            key: const Key('sync_failed'),
            message: "Couldn't check for new transactions. ${c.syncMessage ?? ''} Showing saved transactions.".replaceAll('  ', ' '),
            tone: Tone.warn,
            icon: Icons.cloud_off_outlined,
            actionLabel: 'Retry',
            onAction: () => c.syncNow(),
          ),
          const SizedBox(height: 12),
        ];
      case SyncPhase.idle:
        return const [];
    }
  }

  List<Widget> _results(BuildContext context, TransactionsController c, ThemeData theme) {
    // Order on screen: summary box, merchant search (with Clear), then the list. The search row stays
    // put in every state, so it can always be used to start over.
    final search = MerchantSearchRow(key: const ValueKey('merchant_row'), controller: c);

    switch (c.status) {
      case LoadStatus.loading:
        return [
          const Column(
            key: Key('transactions_loading'),
            children: [SkeletonBox(height: 96), SizedBox(height: 16)],
          ),
          search,
          const SizedBox(height: 16),
          const SkeletonBox(height: 220),
        ];
      case LoadStatus.error:
        return [
          search,
          SizedBox(height: 380, child: ErrorState(message: c.error ?? 'Please try again.', onRetry: c.refresh)),
        ];
      case LoadStatus.ready:
        break;
    }

    final days = c.days;
    return [
      ResultsHeader(total: c.total, periodLabel: c.periodLabel, summary: c.summary, child: SummaryRow(summary: c.summary)),
      const SizedBox(height: 12),
      search,
      const SizedBox(height: 12),
      if (days.isEmpty)
        SizedBox(
          height: 380,
          child: c.cleared
              ? EmptyState(
                  key: const Key('cleared_state'),
                  icon: Icons.playlist_remove,
                  title: 'Results cleared',
                  message: 'This only clears the screen: none of your transactions were deleted. Search again to bring them back.',
                  actionLabel: 'Search Transactions',
                  onAction: () => c.applyFilters(SearchFilters.none),
                )
              : EmptyState(
                  icon: Icons.receipt_long_outlined,
                  title: c.syncing
                      ? 'Looking for transactions…'
                      : c.filtersActive
                          ? 'No matches'
                          : 'No transactions for ${c.periodLabel}',
                  message: c.syncing
                      ? 'Checking your messages. Anything found will appear here by itself.'
                      : c.filtersActive
                          ? 'Nothing matches all of these filters together. Widen the dates, shorten the merchant text, or clear filters.'
                          : 'Search again to check your messages for new transactions, or add one yourself with the Add button.',
                  actionLabel: c.syncing || !c.filtersActive ? null : 'Clear filters',
                  onAction: c.syncing || !c.filtersActive ? null : c.clearFilters,
                ),
        ),
      for (final day in days) ...[
        Padding(
          padding: const EdgeInsets.fromLTRB(Space.xs, Space.lg, Space.xs, Space.sm),
          child: Semantics(
            header: true,
            child: Text(
              friendlyDay(day.day),
              style: theme.textTheme.labelLarge?.copyWith(color: theme.colorScheme.onSurfaceVariant, fontWeight: FontWeight.w700),
            ),
          ),
        ),
        // One card per day, rows separated by hairlines that start after the avatar
        Card(
          child: Column(
            children: [
              for (var i = 0; i < day.items.length; i++) ...[
                if (i > 0) const Divider(height: 1, indent: Space.lg + 44 + Space.lg),
                TxnTile(
                  item: day.items[i],
                  showDay: false,
                  inset: true,
                  onTap: () => _openDetails(day.items[i]),
                  onLongPress: () => _openDetails(day.items[i]),
                ),
              ],
            ],
          ),
        ),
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
    ];
  }
}

// ---- details sheet --------------------------------------------------------------------------

class _DetailsSheet extends StatelessWidget {
  const _DetailsSheet({
    required this.item,
    required this.categories,
    required this.onCategory,
    required this.onCard,
    required this.onNotATransaction,
    required this.onSeePayee,
  });

  final TxnItem item;
  final List<String> categories;
  final void Function(String category) onCategory;
  final void Function(bool isCard) onCard;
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
            if (item.type == 'debit' || item.type == 'credit') ...[
              const SizedBox(height: 8),
              SwitchListTile(
                key: const Key('card_switch'),
                contentPadding: EdgeInsets.zero,
                secondary: const Icon(Icons.credit_card_outlined),
                title: const Text('Made on a credit card'),
                subtitle: const Text('If you count cards when the bill is paid, this is left out of your spending'),
                value: item.isCard,
                onChanged: onCard,
              ),
            ],
            const SizedBox(height: 12),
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
