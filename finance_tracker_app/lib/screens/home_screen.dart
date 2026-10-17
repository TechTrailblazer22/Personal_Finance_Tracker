import 'package:flutter/material.dart';

import '../controllers/home_controller.dart';
import '../models/finance_models.dart';
import '../services/app_services.dart';
import '../ui/format.dart';
import '../ui/txn_tile.dart';
import '../ui/widgets.dart';

/// The first thing a client sees: is everything working, how is this month going, what needs doing.
class HomeScreen extends StatefulWidget {
  const HomeScreen({
    super.key,
    required this.onOpenTransactions,
    required this.onOpenImport,
    required this.onFixPermissions,
    this.controller,
  });

  /// Jump to the Transactions tab, optionally on a given 'YYYY-MM'.
  final void Function({String? month}) onOpenTransactions;
  final VoidCallback onOpenImport;
  final VoidCallback onFixPermissions;

  /// Injected by tests.
  final HomeController? controller;

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  HomeController? _controller;
  AppServices? _services;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_services == null) {
      _services = ServicesScope.of(context);
      _controller = widget.controller ?? HomeController(_services!);
      _controller!.addListener(_onChanged);
      _services!.dataVersion.addListener(_reload);
      _controller!.load();
    }
  }

  @override
  void dispose() {
    _controller?.removeListener(_onChanged);
    _services?.dataVersion.removeListener(_reload);
    if (widget.controller == null) _controller?.dispose();
    super.dispose();
  }

  void _onChanged() {
    if (mounted) setState(() {});
  }

  void _reload() => _controller?.load();

  Future<void> _openDashboard() async {
    final services = _services!;
    final url = Uri.tryParse(await services.storage.getDashboardUrl());
    if (url == null || !url.hasScheme) return;
    final opened = await services.openUrl(url);
    if (!opened && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Could not open the dashboard.')));
    }
  }

  Future<void> _payBill(BillItem bill) async {
    final problem = await _controller!.payBill(bill);
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(problem ?? '${bill.billerName} marked as paid')),
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = _controller!;
    final user = ServicesScope.of(context).session.user;
    final firstName = (user?.name ?? '').split(' ').first;

    return Scaffold(
      appBar: AppBar(title: Text(firstName.isEmpty ? 'Home' : 'Hi, $firstName')),
      body: RefreshIndicator(
        onRefresh: c.load,
        child: switch (c.status) {
          LoadStatus.loading => _loading(),
          LoadStatus.error => ListView(children: [
              SizedBox(height: 420, child: ErrorState(message: c.error ?? 'Please try again.', onRetry: c.load)),
            ]),
          LoadStatus.ready => _content(context, c),
        },
      ),
    );
  }

  Widget _loading() => ListView(
        key: const Key('home_loading'),
        padding: const EdgeInsets.all(16),
        children: const [
          SkeletonBox(height: 84),
          SizedBox(height: 16),
          SkeletonBox(height: 130),
          SizedBox(height: 16),
          SkeletonBox(height: 200),
        ],
      );

  Widget _content(BuildContext context, HomeController c) {
    final theme = Theme.of(context);

    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
      children: [
        _StatusCard(controller: c, onFix: widget.onFixPermissions),
        const SizedBox(height: 16),
        SectionCard(
          title: monthLabel(c.monthKey),
          trailing: TextButton(
            onPressed: () => widget.onOpenTransactions(month: c.monthKey),
            child: const Text('See all'),
          ),
          child: SummaryRow(summary: c.summary),
        ),
        const SizedBox(height: 12),
        FilledButton.icon(
          key: const Key('home_import'),
          onPressed: widget.onOpenImport,
          icon: const Icon(Icons.sms_outlined),
          label: const Text('Import messages'),
        ),
        if (c.pendingBills.isNotEmpty) ...[
          const SizedBox(height: 16),
          SectionCard(
            title: 'Upcoming bills',
            child: Column(
              children: [
                for (final bill in c.pendingBills)
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text(bill.billerName, style: const TextStyle(fontWeight: FontWeight.w600)),
                    subtitle: Text('Due ${friendlyDay(bill.dueDate)} · ${formatInr(bill.amountDue)}'),
                    trailing: TextButton(
                      key: Key('pay_${bill.id}'),
                      onPressed: () => _payBill(bill),
                      child: const Text('Mark paid'),
                    ),
                  ),
              ],
            ),
          ),
        ],
        const SizedBox(height: 16),
        SectionCard(
          title: 'Recent transactions',
          trailing: c.recent.isEmpty
              ? null
              : TextButton(onPressed: () => widget.onOpenTransactions(), child: const Text('See all')),
          child: c.recent.isEmpty
              ? Padding(
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  child: Column(
                    children: [
                      Text(
                        'Nothing here yet. Import your SMS history, or make a payment: it will appear on its own.',
                        textAlign: TextAlign.center,
                        style: theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant),
                      ),
                    ],
                  ),
                )
              : Column(
                  children: [
                    for (final t in c.recent) TxnTile(item: t, onTap: () => widget.onOpenTransactions(month: t.displayDate.length >= 7 ? t.displayDate.substring(0, 7) : null)),
                  ],
                ),
        ),
        const SizedBox(height: 8),
        Center(
          child: TextButton.icon(
            key: const Key('open_dashboard'),
            onPressed: _openDashboard,
            icon: const Icon(Icons.open_in_new, size: 18),
            label: const Text('Open dashboard in browser'),
          ),
        ),
      ],
    );
  }
}

class _StatusCard extends StatelessWidget {
  const _StatusCard({required this.controller, required this.onFix});

  final HomeController controller;
  final VoidCallback onFix;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final (tone, icon, title, detail, label) = switch (controller.health) {
      HomeHealth.ok => (
          Tone.good,
          Icons.check_circle_outline,
          'All set',
          controller.lastCapture != null
              ? 'Last payment alert captured ${timeAgo(controller.lastCapture!)}.'
              : 'Waiting for your first payment alert. You can also import your SMS history.',
          null,
        ),
      HomeHealth.needsPermission => (
          Tone.warn,
          Icons.error_outline,
          'Needs attention',
          'Allow SMS and notification access so your payments are captured.',
          'Fix now',
        ),
      HomeHealth.offline => (
          Tone.bad,
          Icons.cloud_off_outlined,
          "Can't reach the server",
          'Captured payments are kept on your phone and sent when you are back online.',
          null,
        ),
    };
    final color = toneColor(context, tone);

    return Card(
      key: Key('status_${controller.health.name}'),
      color: color.withValues(alpha: 0.10),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16), side: BorderSide(color: color.withValues(alpha: 0.45))),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Row(
          children: [
            Icon(icon, color: color, size: 32),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Semantics(header: true, child: Text(title, style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w800))),
                  const SizedBox(height: 2),
                  Text(detail, style: theme.textTheme.bodyMedium),
                ],
              ),
            ),
            if (label != null) FilledButton.tonal(key: const Key('status_fix'), onPressed: onFix, child: Text(label)),
          ],
        ),
      ),
    );
  }
}
