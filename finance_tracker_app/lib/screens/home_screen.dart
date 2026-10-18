import 'package:flutter/material.dart';

import '../controllers/home_controller.dart';
import '../models/dashboard_data.dart';
import '../services/app_services.dart';
import '../ui/format.dart';
import '../ui/widgets.dart';
import 'home_widgets.dart';

/// The first thing a client sees: is everything working, how is the month and the year going, what needs doing.
class HomeScreen extends StatefulWidget {
  const HomeScreen({
    super.key,
    required this.onOpenTransactions,
    required this.onFixPermissions,
    this.controller,
  });

  /// Jump to the Transactions tab, optionally on a given 'YYYY-MM'.
  final void Function({String? month}) onOpenTransactions;
  final VoidCallback onFixPermissions;

  /// Injected by tests.
  final HomeController? controller;

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> with WidgetsBindingObserver {
  HomeController? _controller;
  AppServices? _services;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_services == null) {
      _services = ServicesScope.of(context);
      _controller = widget.controller ?? HomeController(_services!);
      _controller!.addListener(_onChanged);
      WidgetsBinding.instance.addObserver(this);
      // Home loads its own figures from the moment it appears; nothing here waits on the Transactions tab
      _controller!.start();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Back from Settings or from another app: re-read permissions, refresh figures if they have gone stale
    if (state == AppLifecycleState.resumed && mounted) _controller?.onAppResumed();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _controller?.removeListener(_onChanged);
    if (widget.controller == null) _controller?.dispose();
    super.dispose();
  }

  void _onChanged() {
    if (mounted) setState(() {});
  }

  Future<void> _openDashboard() async {
    final services = _services!;
    final url = Uri.tryParse(await services.storage.getDashboardUrl());
    if (url == null || !url.hasScheme) return;
    final opened = await services.openUrl(url);
    if (!opened && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Could not open the dashboard.')));
    }
  }

  Future<void> _payBill(DueBill bill) async {
    final problem = await _controller!.payBill(bill);
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(problem ?? '${bill.name} marked as paid')),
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

  /// Only a problem is worth a box at the top: when everything works there is nothing to say.
  List<Widget> _status(HomeController c) {
    if (c.health == HomeHealth.ok) return const [];
    return [_StatusCard(controller: c, onFix: widget.onFixPermissions), const SizedBox(height: 16)];
  }

  Widget _content(BuildContext context, HomeController c) {
    final data = c.data!;
    const gap = SizedBox(height: 16);

    Widget heading(String text) => Padding(
          padding: const EdgeInsets.fromLTRB(4, 20, 4, 8),
          child: Semantics(
            header: true,
            child: Text(
              text.toUpperCase(),
              style: Theme.of(context).textTheme.labelMedium?.copyWith(letterSpacing: 1, fontWeight: FontWeight.w700, color: Theme.of(context).colorScheme.onSurfaceVariant),
            ),
          ),
        );

    if (!data.hasTransactions) {
      return ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
        children: [
          ..._status(c),
          SizedBox(
            height: 480,
            child: EmptyState(
              icon: Icons.receipt_long_outlined,
              title: 'Your dashboard is waiting for data',
              message: 'Search your transactions to bring them in, or let the app capture payments as they happen. Your income, spending and investments will show up here automatically.',
              actionLabel: 'Go to Transactions',
              onAction: () => widget.onOpenTransactions(),
            ),
          ),
        ],
      );
    }

    return ListView(
      key: const Key('home_content'),
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
      children: [
        ..._status(c),
        if (c.fromCache) ...[
          InfoBanner(
            key: const Key('cached_banner'),
            message: c.cachedAt == null
                ? 'Showing the figures saved on this phone. Updating…'
                : 'Showing the figures saved ${timeAgo(c.cachedAt!)}. Updating…',
            icon: Icons.history,
          ),
          gap,
        ],
        if (c.refreshError != null) ...[
          InfoBanner(
            key: const Key('stale_banner'),
            message: "Couldn't refresh just now, so these figures may be slightly out of date. ${c.refreshError}",
            tone: Tone.warn,
            actionLabel: 'Retry',
            onAction: c.load,
          ),
          gap,
        ],
        if (!data.hasMonthData) ...[
          InfoBanner(
            message: 'Nothing has been recorded for ${data.month.label} yet, so the monthly figures are zero. Year to date and history are unaffected.',
            icon: Icons.event_busy_outlined,
          ),
          gap,
        ],
        heading('Cash flow'),
        CashFlowCard(
          key: const Key('month_card'),
          title: 'This month · ${data.month.label}',
          note: 'Actual, up to today',
          flow: data.month.flow,
          versus: data.hasMonthData || data.month.versusLast.previousHasData ? data.month.versusLast : null,
          showSavings: true,
        ),
        gap,
        CashFlowCard(
          key: const Key('ytd_card'),
          title: 'Year to date · ${data.ytd.label}',
          note: 'Actual, 1 Jan to today',
          flow: data.ytd.flow,
        ),
        heading('Investments'),
        InvestmentsCard(investments: data.investments),
        heading('Trends'),
        SectionCard(
          key: const Key('trend_card'),
          title: 'Monthly cash flow',
          trailing: Text('Last 12 months', style: Theme.of(context).textTheme.bodySmall),
          child: TrendChart(trend: data.trend, currentKey: data.month.key),
        ),
        gap,
        CategoriesCard(monthLabel: data.month.label, debit: data.month.flow.debit, categories: data.categories),
        gap,
        LargestCard(debits: data.largestDebits, credits: data.largestCredits),
        if (data.alerts.isNotEmpty || data.bills.isNotEmpty || data.subscriptions.isNotEmpty || data.recurringCount > 0) ...[
          heading('Coming up & alerts'),
          CommitmentsCard(data: data, onPay: _payBill),
          if (data.alerts.isNotEmpty) ...[gap, AlertsCard(alerts: data.alerts)],
        ],
        heading('Recent activity'),
        RecentCard(
          recent: data.recent,
          onSeeAll: () => widget.onOpenTransactions(),
          onTap: (t) => widget.onOpenTransactions(month: t.date.length >= 7 ? t.date.substring(0, 7) : null),
        ),
        heading('Transparency'),
        HowCalculatedCard(data: data),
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
    // Only reached for a problem (see HomeScreen._status): a healthy phone shows no box at all
    final offline = controller.health == HomeHealth.offline;
    final (tone, icon, title, detail, label) = offline
        ? (
            Tone.bad,
            Icons.cloud_off_outlined,
            "Can't reach the server",
            'Captured payments are kept on your phone and sent when you are back online.',
            null,
          )
        : (
            Tone.warn,
            Icons.error_outline,
            'Needs attention',
            'Allow SMS and notification access so your payments are captured.',
            'Fix now',
          );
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
