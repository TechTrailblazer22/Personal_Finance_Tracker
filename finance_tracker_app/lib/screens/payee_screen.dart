import 'package:flutter/material.dart';

import '../controllers/home_controller.dart' show LoadStatus;
import '../controllers/payee_controller.dart';
import '../services/app_services.dart';
import '../ui/format.dart';
import '../ui/tokens.dart';
import '../ui/txn_tile.dart';
import '../ui/widgets.dart';

/// Find a payee by name, pick it from the dropdown, and see every transaction with them,
/// with total credit, total debit and net, for all time, a month, or a custom duration.
class PayeeScreen extends StatefulWidget {
  const PayeeScreen({super.key, this.initialPayee, this.controller});

  final String? initialPayee;

  /// Injected by tests.
  final PayeeController? controller;

  @override
  State<PayeeScreen> createState() => _PayeeScreenState();
}

class _PayeeScreenState extends State<PayeeScreen> {
  PayeeController? _controller;
  final _search = TextEditingController();
  final _focus = FocusNode();
  final _scroll = ScrollController();

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_controller == null) {
      final services = ServicesScope.of(context);
      _controller = widget.controller ?? PayeeController(services, initialPayee: widget.initialPayee);
      _controller!.addListener(_onChanged);
      _focus.addListener(() {
        if (_focus.hasFocus) {
          _controller!.openSuggestions();
        }
      });
      _scroll.addListener(() {
        if (_scroll.hasClients && _scroll.position.extentAfter < 400) _controller!.ledger.loadMore();
      });
    }
  }

  @override
  void dispose() {
    _controller?.removeListener(_onChanged);
    if (widget.controller == null) _controller?.dispose();
    _search.dispose();
    _focus.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _onChanged() {
    if (mounted) setState(() {});
  }

  void _choose(String name) {
    _search.clear();
    _focus.unfocus();
    _controller!.selectPayee(name);
  }

  Future<void> _pickDate({required bool isFrom}) async {
    final c = _controller!;
    final current = DateTime.tryParse(isFrom ? c.from : c.to) ?? DateTime.now();
    final picked = await showDatePicker(
      context: context,
      initialDate: current.isAfter(DateTime.now()) ? DateTime.now() : current,
      firstDate: DateTime(2015),
      lastDate: DateTime.now(),
    );
    if (picked == null) return;
    final iso = '${picked.year}-${picked.month.toString().padLeft(2, '0')}-${picked.day.toString().padLeft(2, '0')}';
    isFrom ? c.setFrom(iso) : c.setTo(iso);
  }

  @override
  Widget build(BuildContext context) {
    final c = _controller!;
    final theme = Theme.of(context);

    return Scaffold(
      appBar: AppBar(title: const Text('Payees')),
      body: GestureDetector(
        behavior: HitTestBehavior.translucent,
        onTap: () => _focus.unfocus(),
        child: ListView(
          controller: _scroll,
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 32),
          children: [
            TextField(
              key: const Key('payee_search'),
              controller: _search,
              focusNode: _focus,
              textInputAction: TextInputAction.search,
              onChanged: c.setText,
              decoration: InputDecoration(
                hintText: c.hasPayee ? 'Search another payee' : 'Search a payee, e.g. Swiggy',
                prefixIcon: const Icon(Icons.search),
                suffixIcon: _search.text.isEmpty
                    ? null
                    : IconButton(
                        tooltip: 'Clear search',
                        icon: const Icon(Icons.close),
                        onPressed: () {
                          _search.clear();
                          c.setText('');
                        },
                      ),
              ),
            ),
            if (c.suggestionsOpen) _suggestions(context, c),
            if (c.hasPayee) ...[
              const SizedBox(height: 16),
              _selectedPayee(context, c),
              const SizedBox(height: 12),
              _period(context, c),
              const SizedBox(height: 16),
              ..._results(context, c, theme),
            ] else if (!c.suggestionsOpen) ...[
              const SizedBox(height: 48),
              const EmptyState(
                icon: Icons.groups_outlined,
                title: 'Find everything with one payee',
                message: 'Start typing a name and pick it from the list. You will see every transaction with them and the total credit, debit and net.',
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _suggestions(BuildContext context, PayeeController c) {
    final theme = Theme.of(context);

    Widget body;
    if (c.searchError != null) {
      body = Padding(
        padding: const EdgeInsets.all(12),
        child: InfoBanner(message: c.searchError!, tone: Tone.bad, icon: Icons.error_outline, actionLabel: 'Retry', onAction: c.retrySearch),
      );
    } else if (c.searching && c.suggestions.isEmpty) {
      body = const Padding(padding: EdgeInsets.all(16), child: Center(child: SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2))));
    } else if (c.suggestions.isEmpty) {
      body = Padding(
        padding: const EdgeInsets.all(16),
        child: Text(
          c.text.trim().isEmpty ? 'No payees yet.' : 'No payee matches "${c.text.trim()}".',
          key: const Key('no_payee_match'),
          style: theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant),
        ),
      );
    } else {
      body = Column(
        children: [
          for (final s in c.suggestions)
            ListTile(
              key: Key('suggestion_${s.name}'),
              dense: true,
              leading: const CircleAvatar(radius: 16, child: Icon(Icons.person_outline, size: 18)),
              title: Text(s.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w600)),
              subtitle: Text(
                [
                  '${s.count} transaction${s.count == 1 ? '' : 's'}',
                  if (s.totalDebit > 0) 'paid ${formatInr(s.totalDebit)}',
                  if (s.totalCredit > 0) 'received ${formatInr(s.totalCredit)}',
                ].join(' · '),
                maxLines: 2,
              ),
              onTap: () => _choose(s.name),
            ),
          if (c.suggestionsTotal > c.suggestions.length)
            Padding(
              padding: const EdgeInsets.all(12),
              child: Text(
                'Showing ${c.suggestions.length} of ${c.suggestionsTotal}. Keep typing to narrow it down.',
                style: theme.textTheme.bodySmall,
              ),
            ),
        ],
      );
    }

    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Card(key: const Key('suggestions'), margin: EdgeInsets.zero, child: body),
    );
  }

  Widget _selectedPayee(BuildContext context, PayeeController c) {
    return Align(
      alignment: Alignment.centerLeft,
      child: InputChip(
        key: const Key('selected_payee'),
        avatar: const Icon(Icons.person, size: 18),
        label: Text(c.payee!, style: const TextStyle(fontWeight: FontWeight.w700)),
        onDeleted: c.clearPayee,
        deleteButtonTooltipMessage: 'Clear ${c.payee}',
      ),
    );
  }

  Widget _period(BuildContext context, PayeeController c) {
    final theme = Theme.of(context);
    return SectionCard(
      title: 'Period',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SegmentedButton<PeriodMode>(
            key: const Key('period_mode'),
            showSelectedIcon: false,
            segments: const [
              ButtonSegment(value: PeriodMode.all, label: Text('All time')),
              ButtonSegment(value: PeriodMode.month, label: Text('Month')),
              ButtonSegment(value: PeriodMode.range, label: Text('Custom')),
            ],
            selected: {c.mode},
            onSelectionChanged: (s) => c.setMode(s.first),
          ),
          if (c.mode == PeriodMode.month) ...[
            const SizedBox(height: 12),
            DropdownButtonFormField<String>(
              key: ValueKey('payee_month_${c.month}'),
              initialValue: c.month,
              isExpanded: true,
              decoration: const InputDecoration(prefixIcon: Icon(Icons.calendar_month_outlined)),
              items: [for (final m in c.monthChoices) DropdownMenuItem(value: m, child: Text(monthLabel(m)))],
              onChanged: (m) {
                if (m != null) c.setMonth(m);
              },
            ),
          ],
          if (c.mode == PeriodMode.range) ...[
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton.icon(
                    key: const Key('range_from'),
                    onPressed: () => _pickDate(isFrom: true),
                    icon: const Icon(Icons.event),
                    label: Text(c.from.isEmpty ? 'From' : friendlyDay(c.from)),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: OutlinedButton.icon(
                    key: const Key('range_to'),
                    onPressed: () => _pickDate(isFrom: false),
                    icon: const Icon(Icons.event),
                    label: Text(c.to.isEmpty ? 'To' : friendlyDay(c.to)),
                  ),
                ),
              ],
            ),
            if (c.rangeError != null)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Semantics(
                  liveRegion: true,
                  child: Text(c.rangeError!, key: const Key('range_error'), style: TextStyle(color: theme.colorScheme.error)),
                ),
              ),
          ],
        ],
      ),
    );
  }

  List<Widget> _results(BuildContext context, PayeeController c, ThemeData theme) {
    final l = c.ledger;
    if (c.rangeError != null) return const [];

    if (l.status == LoadStatus.loading) {
      return const [
        SkeletonBox(key: Key('payee_loading'), height: 96),
        SizedBox(height: 12),
        SkeletonBox(height: 200),
      ];
    }
    if (l.status == LoadStatus.error) {
      return [SizedBox(height: 320, child: ErrorState(message: l.error ?? 'Please try again.', onRetry: l.refresh))];
    }

    final days = l.days;
    return [
      SectionCard(
        title: '${c.payee} · ${c.periodLabel}',
        child: SummaryRow(summary: l.summary),
      ),
      const SizedBox(height: 12),
      if (days.isEmpty)
        SizedBox(
          height: 240,
          child: EmptyState(
            icon: Icons.receipt_long_outlined,
            title: 'No transactions with ${c.payee}',
            message: 'Nothing for ${c.periodLabel.toLowerCase()}. Try a different period.',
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
        Card(
          child: Column(
            children: [
              for (var i = 0; i < day.items.length; i++) ...[
                if (i > 0) const Divider(height: 1, indent: Space.lg + 44 + Space.lg),
                TxnTile(item: day.items[i], showDay: false, inset: true),
              ],
            ],
          ),
        ),
      ],
      if (l.loadingMore) const Padding(padding: EdgeInsets.all(16), child: Center(child: CircularProgressIndicator())),
      if (l.loadMoreError != null)
        Padding(
          padding: const EdgeInsets.only(top: 12),
          child: InfoBanner(message: l.loadMoreError!, tone: Tone.bad, actionLabel: 'Retry', onAction: l.loadMore),
        ),
      if (days.isNotEmpty)
        Padding(
          padding: const EdgeInsets.all(16),
          child: Center(
            child: Text(
              l.hasMore ? 'Showing ${l.items.length} of ${l.total}' : '${l.total} transaction${l.total == 1 ? '' : 's'}',
              key: const Key('payee_count'),
              style: theme.textTheme.bodySmall,
            ),
          ),
        ),
    ];
  }
}
