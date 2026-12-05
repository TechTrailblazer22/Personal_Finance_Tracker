import 'package:flutter/material.dart';

import '../controllers/async_loader.dart';
import '../controllers/home_controller.dart' show LoadStatus;
import '../models/finance_models.dart';
import '../services/app_services.dart';
import '../services/finance_api.dart';
import '../ui/format.dart';
import '../ui/widgets.dart';
import '../ui/theme.dart';
import '../ui/tokens.dart';

/// Upcoming and paid bills, with a one-tap "Mark paid".
class BillsScreen extends StatefulWidget {
  const BillsScreen({super.key});

  @override
  State<BillsScreen> createState() => _BillsScreenState();
}

class _BillsScreenState extends State<BillsScreen> {
  AsyncLoader<BillsPage>? _loader;
  AppServices? _services;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_services == null) {
      _services = ServicesScope.of(context);
      _loader = AsyncLoader(_services!.api.bills)..addListener(_onChanged);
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

  Future<void> _pay(BillItem bill) async {
    String message;
    try {
      await _services!.api.payBill(bill.id);
      _services!.notifyDataChanged();
      message = '${bill.billerName} marked as paid';
      await _loader!.load();
    } on ApiException catch (e) {
      message = e.message;
    } catch (_) {
      message = 'Something went wrong. Please try again.';
    }
    if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
  }

  @override
  Widget build(BuildContext context) {
    final l = _loader!;
    final theme = Theme.of(context);

    return Scaffold(
      appBar: AppBar(title: const Text('Bills')),
      body: RefreshIndicator(
        onRefresh: l.load,
        child: switch (l.status) {
          LoadStatus.loading => ListView(padding: const EdgeInsets.all(16), children: const [SkeletonBox(height: 72), SizedBox(height: 12), SkeletonBox(height: 72)]),
          LoadStatus.error => ListView(children: [SizedBox(height: 420, child: ErrorState(message: l.error ?? 'Please try again.', onRetry: l.load))]),
          LoadStatus.ready => _content(context, l.data!, theme),
        },
      ),
    );
  }

  Widget _content(BuildContext context, BillsPage page, ThemeData theme) {
    if (page.items.isEmpty) {
      return ListView(children: const [
        SizedBox(
          height: 420,
          child: EmptyState(
            icon: Icons.event_available_outlined,
            title: 'No bills yet',
            message: 'When a credit-card statement or a due-date reminder arrives, by SMS or email, it appears here with its amount and due date. Search your transactions to check for new messages.',
          ),
        ),
      ]);
    }
    final pending = page.items.where((b) => !b.isPaid).toList();
    final paid = page.items.where((b) => b.isPaid).toList();

    final colors = FinanceColors.of(context);
    final today = DateTime.now();
    final startOfToday = DateTime(today.year, today.month, today.day);
    int? daysLate(BillItem b) {
      final due = DateTime.tryParse(b.dueDate.length >= 10 ? b.dueDate.substring(0, 10) : b.dueDate);
      if (due == null || b.isPaid) return null;
      final late = startOfToday.difference(DateTime(due.year, due.month, due.day)).inDays;
      return late > 0 ? late : null;
    }

    Widget tile(BillItem b) => Padding(
          padding: const EdgeInsets.symmetric(vertical: 6),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  IconBadge(
                    b.isPaid ? Icons.check_circle_outline : (daysLate(b) != null ? Icons.event_busy_outlined : Icons.event_note_outlined),
                    color: b.isPaid ? colors.credit : (daysLate(b) != null ? colors.debit : colors.warning),
                    size: 40,
                  ),
                  const SizedBox(width: Space.md),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(b.billerName, style: const TextStyle(fontWeight: FontWeight.w600)),
                        const SizedBox(height: 2),
                        Text(
                          '${b.isPaid ? 'Was due' : 'Due'} ${friendlyDay(b.dueDate)}${b.minimumDue != null ? ' · minimum ${formatInr(b.minimumDue!)}' : ''}',
                          style: theme.textTheme.bodySmall,
                        ),
                        if (daysLate(b) != null) ...[
                          const SizedBox(height: 4),
                          StatusPill('OVERDUE by ${daysLate(b)} day${daysLate(b) == 1 ? '' : 's'}', tone: Tone.bad),
                        ],
                      ],
                    ),
                  ),
                  const SizedBox(width: 12),
                  if (b.isPaid) const StatusPill('PAID', tone: Tone.good) else Text(formatInr(b.amountDue), style: tabular(const TextStyle(fontWeight: FontWeight.w700))),
                ],
              ),
              // A full-size button on its own line: small inline buttons are hard to hit
              if (!b.isPaid)
                Align(
                  alignment: Alignment.centerRight,
                  child: TextButton(key: Key('pay_${b.id}'), onPressed: () => _pay(b), child: const Text('Mark paid')),
                ),
            ],
          ),
        );

    return ListView(
      padding: const EdgeInsets.fromLTRB(Space.page, Space.sm, Space.page, Space.xl),
      children: [
        if (pending.isNotEmpty)
          SectionCard(
            title: 'To pay · ${formatInr(page.pendingAmount)}',
            child: Column(children: [for (var i = 0; i < pending.length; i++) ...[if (i > 0) const Divider(height: Space.lg), tile(pending[i])]]),
          ),
        if (pending.isNotEmpty && paid.isNotEmpty) const SizedBox(height: Space.lg),
        if (paid.isNotEmpty) SectionCard(title: 'Paid', child: Column(children: [for (var i = 0; i < paid.length; i++) ...[if (i > 0) const Divider(height: Space.lg), tile(paid[i])]])),
      ],
    );
  }
}
