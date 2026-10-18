import 'package:flutter/material.dart';

import '../controllers/sms_import_controller.dart';
import '../models/sms_time_window.dart';
import '../services/app_services.dart';
import '../ui/format.dart';
import '../ui/txn_tile.dart';
import '../ui/widgets.dart';

/// Pick a period, import the payment messages from it, see credit / debit / net for that period.
class ImportScreen extends StatefulWidget {
  const ImportScreen({super.key, required this.onViewTransactions, this.controller});

  /// Open the Transactions tab on a month ('YYYY-MM').
  final void Function(String month) onViewTransactions;

  /// Injected by tests.
  final SmsImportController? controller;

  @override
  State<ImportScreen> createState() => _ImportScreenState();
}

class _ImportScreenState extends State<ImportScreen> {
  SmsImportController? _controller;
  AppServices? _services;

  static const Map<SmsWindowKind, String> _presets = {
    SmsWindowKind.lastWeek: '1 week',
    SmsWindowKind.lastMonth: '1 month',
    SmsWindowKind.last3Months: '3 months',
    SmsWindowKind.last6Months: '6 months',
    SmsWindowKind.lastYear: '1 year',
    SmsWindowKind.allTime: 'All time',
  };

  static const Map<String, String> _reasonLabels = {
    'promotional_offer': 'offers and ads',
    'loan_or_card_offer': 'loan and card offers',
    'plan_expiry_notice': 'plan-expiry notices',
    'statement_or_due_reminder': 'statements and reminders',
    'market_tips': 'stock and IPO tips',
    'scheduled_future_payment': 'upcoming payments',
    'otp': 'OTPs',
    'failed_transaction': 'failed payments',
    'payment_request': 'payment requests',
    'card_bill_payment_ack': 'card-bill acknowledgements',
    'no_transaction_event': 'not payments',
    'promotional_sender': 'promotional senders',
    'blocked_by_user': 'marked "not a transaction"',
    'blocked_by_llm': 'known ads',
    'ambiguous_unverified': 'unclear (not imported)',
  };

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_services == null) {
      _services = ServicesScope.of(context);
      _controller = widget.controller ?? SmsImportController(_services!);
      _controller!.addListener(_onChanged);
    }
  }

  @override
  void dispose() {
    _controller?.removeListener(_onChanged);
    if (widget.controller == null) _controller?.dispose();
    super.dispose();
  }

  void _onChanged() {
    if (mounted) setState(() {});
  }

  Future<void> _pickCustomRange() async {
    final now = DateTime.now();
    final current = _controller!.window;
    final picked = await showDateRangePicker(
      context: context,
      firstDate: DateTime(2015),
      lastDate: now,
      initialDateRange: current.kind == SmsWindowKind.custom && current.start != null
          ? DateTimeRange(start: current.start!, end: current.end!.subtract(const Duration(days: 1)))
          : DateTimeRange(start: SmsTimeWindow.monthsAgo(now, 1), end: now),
    );
    if (picked != null) _controller!.setWindow(SmsTimeWindow.custom(picked.start, picked.end));
  }

  Future<void> _openDashboard() async {
    final url = Uri.tryParse(await _services!.storage.getDashboardUrl());
    if (url != null && url.hasScheme) await _services!.openUrl(url);
  }

  @override
  Widget build(BuildContext context) {
    final c = _controller!;
    return Scaffold(
      appBar: AppBar(title: const Text('Import Transactions')),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
          children: switch (c.phase) {
            ImportPhase.idle => _picker(context, c),
            ImportPhase.askingPermission || ImportPhase.scanning || ImportPhase.uploading => _progress(context, c),
            ImportPhase.failed => _failed(context, c),
            ImportPhase.done => _done(context, c),
          },
        ),
      ),
    );
  }

  // ---- idle: choose a period ------------------------------------------------------------

  List<Widget> _picker(BuildContext context, SmsImportController c) {
    final theme = Theme.of(context);
    final w = c.window;

    return [
      Text('Import your payment messages', style: theme.textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w800)),
      const SizedBox(height: 6),
      Text(
        'Pick a period. Bank and UPI messages in it are added to your account, and you get its credit, debit and net.',
        style: theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant),
      ),
      const SizedBox(height: 20),
      Wrap(
        spacing: 8,
        runSpacing: 4,
        children: [
          for (final entry in _presets.entries)
            ChoiceChip(
              key: Key('period_${entry.key.name}'),
              label: Text(entry.value),
              selected: w.kind == entry.key,
              onSelected: (_) => c.setWindow(SmsTimeWindow.preset(entry.key)),
            ),
          ChoiceChip(
            key: const Key('period_month'),
            label: const Text('Specific month'),
            selected: w.kind == SmsWindowKind.month,
            onSelected: (_) {
              final now = DateTime.now();
              c.setWindow(SmsTimeWindow.month(now.year, now.month));
            },
          ),
          ChoiceChip(
            key: const Key('period_custom'),
            label: const Text('Custom range'),
            selected: w.kind == SmsWindowKind.custom,
            onSelected: (_) => _pickCustomRange(),
          ),
        ],
      ),
      const SizedBox(height: 12),
      if (w.kind == SmsWindowKind.month)
        DropdownButtonFormField<DateTime>(
          key: ValueKey('month_${w.start}'),
          initialValue: w.start,
          decoration: const InputDecoration(labelText: 'Month', prefixIcon: Icon(Icons.calendar_month_outlined)),
          items: [
            for (final m in SmsTimeWindow.recentMonths(DateTime.now()))
              DropdownMenuItem(value: m, child: Text(monthLabel('${m.year}-${m.month.toString().padLeft(2, '0')}'))),
          ],
          onChanged: (m) {
            if (m != null) c.setWindow(SmsTimeWindow.month(m.year, m.month));
          },
        ),
      if (w.kind == SmsWindowKind.custom)
        OutlinedButton.icon(onPressed: _pickCustomRange, icon: const Icon(Icons.date_range), label: Text(w.label)),
      const SizedBox(height: 8),
      Text('Selected: ${w.label}', style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
      const SizedBox(height: 20),
      const InfoBanner(
        icon: Icons.lock_outline,
        message: 'Only payment messages are sent to your account. Personal chats stay on this phone.',
      ),
      const SizedBox(height: 20),
      FilledButton.icon(
        key: const Key('start_import'),
        onPressed: c.start,
        icon: const Icon(Icons.download_outlined),
        label: const Text('Import messages'),
      ),
    ];
  }

  // ---- running ----------------------------------------------------------------------------

  List<Widget> _progress(BuildContext context, SmsImportController c) {
    final theme = Theme.of(context);
    return [
      const SizedBox(height: 24),
      SectionCard(
        child: Column(
          key: const Key('import_progress'),
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Importing ${c.window.label}', style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700)),
            const SizedBox(height: 16),
            Semantics(
              label: c.progress == null ? 'Working' : 'Progress ${(c.progress! * 100).round()} percent',
              child: LinearProgressIndicator(value: c.progress, minHeight: 8, borderRadius: BorderRadius.circular(8)),
            ),
            const SizedBox(height: 12),
            Semantics(liveRegion: true, child: Text(c.statusText, key: const Key('import_status'))),
            const SizedBox(height: 4),
            Text(
              'Keep the app open. Nothing is duplicated if you have to start again.',
              style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
            ),
          ],
        ),
      ),
    ];
  }

  // ---- failed -----------------------------------------------------------------------------

  List<Widget> _failed(BuildContext context, SmsImportController c) {
    return [
      const SizedBox(height: 8),
      Semantics(
        liveRegion: true,
        child: InfoBanner(
          key: const Key('import_failed'),
          message: c.errorMessage ?? 'The import did not finish.',
          tone: c.nothingFound ? Tone.info : Tone.bad,
          icon: c.nothingFound ? Icons.inbox_outlined : Icons.error_outline,
        ),
      ),
      const SizedBox(height: 16),
      if (c.permissionBlocked) ...[
        FilledButton.icon(
          key: const Key('open_app_info'),
          onPressed: c.openAppInfo,
          icon: const Icon(Icons.open_in_new),
          label: const Text('Open App info'),
        ),
        const SizedBox(height: 8),
      ],
      OutlinedButton(
        key: const Key('import_retry'),
        onPressed: c.nothingFound ? c.reset : c.start,
        child: Text(c.nothingFound ? 'Choose another period' : 'Try again'),
      ),
      if (!c.nothingFound)
        TextButton(onPressed: c.reset, child: const Text('Choose another period')),
    ];
  }

  // ---- done -------------------------------------------------------------------------------

  List<Widget> _done(BuildContext context, SmsImportController c) {
    final r = c.result!;
    final theme = Theme.of(context);
    final shown = r.items.take(100).toList();

    return [
      if (r.incompleteReason != null) ...[
        InfoBanner(
          key: const Key('import_incomplete'),
          message: '${r.incompleteReason}',
          tone: Tone.warn,
          icon: Icons.warning_amber_outlined,
          actionLabel: 'Retry',
          onAction: c.retryUnsent,
        ),
        const SizedBox(height: 12),
      ],
      SectionCard(
        title: 'Summary · ${r.windowLabel}${r.unsent > 0 ? ' (incomplete)' : ''}',
        child: r.summary.count == 0
            ? Text(
                'No payments found in this period.',
                key: const Key('import_none'),
                style: theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant),
              )
            : SummaryRow(summary: r.summary),
      ),
      const SizedBox(height: 12),
      SectionCard(
        child: Wrap(
          spacing: 24,
          runSpacing: 12,
          children: [
            _count(theme, '${r.imported}', 'new', const Key('count_new')),
            _count(theme, '${r.alreadySaved}', 'already saved', const Key('count_saved')),
            _count(theme, '${r.skipped}', 'not payments', const Key('count_skipped')),
            _count(theme, '${r.scanned}', 'messages read', const Key('count_scanned')),
          ],
        ),
      ),
      const SizedBox(height: 12),
      FilledButton.icon(
        key: const Key('view_transactions'),
        onPressed: () => widget.onViewTransactions(r.viewMonth ?? 'All'),
        icon: const Icon(Icons.receipt_long_outlined),
        label: const Text('View in Transactions'),
      ),
      const SizedBox(height: 8),
      OutlinedButton(key: const Key('import_another'), onPressed: c.reset, child: const Text('Import another period')),
      if (r.reasons.isNotEmpty) ...[
        const SizedBox(height: 12),
        Card(
          child: ExpansionTile(
            key: const Key('skipped_details'),
            shape: const Border(),
            collapsedShape: const Border(),
            title: Text('Why ${r.skipped} messages were skipped'),
            children: [
              for (final e in r.reasons.entries)
                ListTile(dense: true, title: Text(_reasonLabels[e.key] ?? e.key.replaceAll('_', ' ')), trailing: Text('${e.value}')),
            ],
          ),
        ),
      ],
      if (shown.isNotEmpty) ...[
        const SizedBox(height: 16),
        Text('New transactions (${r.items.length})', style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w700)),
        const SizedBox(height: 4),
        for (final item in shown) TxnTile(item: item),
        if (r.items.length > shown.length)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text('+ ${r.items.length - shown.length} more in Transactions', style: theme.textTheme.bodySmall),
          ),
      ],
      const SizedBox(height: 8),
      Center(
        child: TextButton.icon(
          onPressed: _openDashboard,
          icon: const Icon(Icons.open_in_new, size: 18),
          label: const Text('Open dashboard in browser'),
        ),
      ),
    ];
  }

  Widget _count(ThemeData theme, String value, String label, Key key) => Semantics(
        label: '$value $label',
        excludeSemantics: true,
        child: Column(
          key: key,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(value, style: theme.textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w800)),
            Text(label, style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
          ],
        ),
      );
}
