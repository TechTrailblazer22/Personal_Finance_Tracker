import 'package:flutter/material.dart';

import '../controllers/async_loader.dart';
import '../controllers/home_controller.dart' show LoadStatus;
import '../models/finance_models.dart';
import '../services/app_services.dart';
import '../ui/format.dart';
import '../ui/widgets.dart';

/// Recurring charges the app has detected, with price-rise warnings.
class SubscriptionsScreen extends StatefulWidget {
  const SubscriptionsScreen({super.key});

  @override
  State<SubscriptionsScreen> createState() => _SubscriptionsScreenState();
}

class _SubscriptionsScreenState extends State<SubscriptionsScreen> {
  AsyncLoader<SubscriptionsPage>? _loader;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_loader == null) {
      _loader = AsyncLoader(ServicesScope.of(context).api.subscriptions)..addListener(_onChanged);
      _loader!.load();
    }
  }

  @override
  void dispose() {
    _loader?.removeListener(_onChanged);
    _loader?.dispose();
    super.dispose();
  }

  void _onChanged() {
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final l = _loader!;
    final theme = Theme.of(context);

    return Scaffold(
      appBar: AppBar(title: const Text('Subscriptions')),
      body: RefreshIndicator(
        onRefresh: l.load,
        child: switch (l.status) {
          LoadStatus.loading => ListView(padding: const EdgeInsets.all(16), children: const [SkeletonBox(height: 84), SizedBox(height: 12), SkeletonBox(height: 72)]),
          LoadStatus.error => ListView(children: [SizedBox(height: 420, child: ErrorState(message: l.error ?? 'Please try again.', onRetry: l.load))]),
          LoadStatus.ready => l.data!.items.isEmpty
              ? ListView(children: const [
                  SizedBox(
                    height: 420,
                    child: EmptyState(
                      icon: Icons.autorenew,
                      title: 'No subscriptions found',
                      message: 'When the same merchant charges you every month, it shows up here.',
                    ),
                  ),
                ])
              : ListView(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
                  children: [
                    SectionCard(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text('Per month', style: theme.textTheme.labelMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
                          const SizedBox(height: 4),
                          Text(formatInr(l.data!.totalMonthly), key: const Key('subs_total'), style: theme.textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.w800)),
                        ],
                      ),
                    ),
                    const SizedBox(height: 12),
                    for (final s in l.data!.items) ...[_SubscriptionTile(s), const Divider(height: 1)],
                  ],
                ),
        },
      ),
    );
  }
}

class _SubscriptionTile extends StatelessWidget {
  const _SubscriptionTile(this.sub);

  final SubscriptionItem sub;

  @override
  Widget build(BuildContext context) {
    final next = sub.nextExpectedDate.isEmpty || sub.nextExpectedDate == '----' ? null : friendlyDay(sub.nextExpectedDate);
    return ListTile(
      contentPadding: EdgeInsets.zero,
      title: Text(sub.merchant, style: const TextStyle(fontWeight: FontWeight.w600)),
      subtitle: Text([sub.frequency, if (next != null) 'next $next', if (!sub.isActive) 'inactive'].join(' · ')),
      trailing: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          Text(formatInr(sub.amount), style: const TextStyle(fontWeight: FontWeight.w700)),
          if (sub.priceHike) StatusPill(sub.previousAmount != null ? 'UP from ${formatInr(sub.previousAmount!)}' : 'PRICE UP', tone: Tone.warn),
        ],
      ),
    );
  }
}
