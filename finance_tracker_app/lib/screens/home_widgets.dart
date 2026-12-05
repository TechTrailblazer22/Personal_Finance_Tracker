import 'package:flutter/material.dart';

import '../models/dashboard_data.dart';
import '../ui/format.dart';
import '../ui/theme.dart';
import '../ui/tokens.dart';
import '../ui/widgets.dart';

String _signed(double v) => v == 0 ? formatInr(0) : '${v > 0 ? '+' : '-'}${formatInr(v.abs())}';

/// "+11.1%" / "-4.0%" / "0.0%". Empty when there is nothing to compare with.
String formatPercentChange(double? pct) {
  if (pct == null) return '';
  return '${pct > 0 ? '+' : pct < 0 ? '-' : ''}${pct.abs().toStringAsFixed(1)}%';
}

/// Credit / debit / net for a period, optionally with the change versus last month.
///
/// With [hero] the card leads with the net figure on a brand-coloured band (used for the current month, the
/// number a person opens the app to see); otherwise it is a plain card (year to date).
class CashFlowCard extends StatelessWidget {
  const CashFlowCard({super.key, required this.title, required this.note, required this.flow, this.versus, this.showSavings = false, this.hero = false});

  final String title;
  final String note;
  final CashFlow flow;
  final MonthComparison? versus;

  /// Adds the savings rate (share of income kept) under the figures.
  final bool showSavings;

  /// Lead with the net figure on a coloured band.
  final bool hero;

  String _count(int n) => '$n transaction${n == 1 ? '' : 's'}';

  /// "+11.1% vs last month", coloured by whether the change is good news (or [fixed] when it sits on the band).
  Widget _delta(BuildContext context, double? pct, {required bool higherIsBetter, Color? fixed}) {
    final theme = Theme.of(context);
    final colors = FinanceColors.of(context);
    if (versus == null) return const SizedBox.shrink();
    if (pct == null) {
      return Text('No comparison yet', style: theme.textTheme.bodySmall?.copyWith(color: fixed ?? theme.colorScheme.onSurfaceVariant));
    }
    final flat = pct.abs() < 0.05;
    final good = higherIsBetter ? pct > 0 : pct < 0;
    final color = fixed ?? (flat ? theme.colorScheme.onSurfaceVariant : (good ? colors.credit : colors.debit));
    return Semantics(
      label: '${formatPercentChange(pct)} compared with the ${versus!.basis}',
      excludeSemantics: true,
      child: Text('${formatPercentChange(pct)} vs last month', style: theme.textTheme.bodySmall?.copyWith(color: color, fontWeight: FontWeight.w700)),
    );
  }

  Widget _netVersusLast(BuildContext context) {
    final theme = Theme.of(context);
    return Text(
      versus!.netChange == 0 ? 'Compared with the ${versus!.basis}.' : 'Net ${_signed(versus!.netChange)} versus the ${versus!.basis}.',
      key: const Key('net_vs_last'),
      style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
    );
  }

  @override
  Widget build(BuildContext context) => hero ? _buildHero(context) : _buildPlain(context);

  Widget _buildPlain(BuildContext context) {
    final theme = Theme.of(context);
    final colors = FinanceColors.of(context);

    return SectionCard(
      title: title,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(note, style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
          const SizedBox(height: Space.md),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              MetricTile(label: 'Credit', value: formatInr(flow.credit), sub: _count(flow.creditCount), color: colors.credit, extra: versus == null ? null : _delta(context, versus!.creditPct, higherIsBetter: true)),
              const SizedBox(width: Space.md),
              MetricTile(label: 'Debit', value: formatInr(flow.debit), sub: _count(flow.debitCount), color: colors.debit, extra: versus == null ? null : _delta(context, versus!.debitPct, higherIsBetter: false)),
              const SizedBox(width: Space.md),
              MetricTile(label: 'Net', value: _signed(flow.net), sub: flow.net >= 0 ? 'saved' : 'overspent', color: flow.net >= 0 ? colors.credit : colors.debit),
            ],
          ),
          if (versus != null && versus!.previousHasData) ...[const SizedBox(height: Space.md), _netVersusLast(context)],
          if (showSavings) ...[const SizedBox(height: Space.lg), _SavingsRate(flow: flow)],
        ],
      ),
    );
  }

  Widget _buildHero(BuildContext context) {
    final theme = Theme.of(context);
    final colors = FinanceColors.of(context);
    final on = colors.onHero;
    final onMuted = on.withValues(alpha: 0.92);

    // Credit and debit sit on the band as translucent panels: an arrow and a word say which is which, not colour
    Widget panel(IconData icon, String label, double amount, int n, Widget? delta) {
      final value = formatInr(amount);
      return Expanded(
        child: Semantics(
          label: '$label $value, ${_count(n)}',
          excludeSemantics: delta == null,
          child: Container(
            padding: const EdgeInsets.all(Space.md),
            decoration: BoxDecoration(color: on.withValues(alpha: 0.13), borderRadius: BorderRadius.circular(Radii.md)),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(children: [
                  Icon(icon, size: 16, color: onMuted),
                  const SizedBox(width: 6),
                  Flexible(child: Text(label, overflow: TextOverflow.ellipsis, style: theme.textTheme.labelMedium?.copyWith(color: onMuted, fontWeight: FontWeight.w600))),
                ]),
                const SizedBox(height: Space.xs),
                FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.centerLeft,
                  child: Text(value, style: tabular(theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w800, color: on))),
                ),
                const SizedBox(height: 2),
                Text(_count(n), style: theme.textTheme.bodySmall?.copyWith(color: onMuted)),
                if (delta != null) ...[const SizedBox(height: Space.xs), delta],
              ],
            ),
          ),
        ),
      );
    }

    final netValue = _signed(flow.net);
    final netSub = flow.net >= 0 ? 'saved' : 'overspent';

    return Card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            padding: const EdgeInsets.all(Space.lg),
            decoration: BoxDecoration(
              gradient: LinearGradient(begin: Alignment.topLeft, end: Alignment.bottomRight, colors: [colors.heroStart, colors.heroEnd]),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Semantics(header: true, child: Text(title, style: theme.textTheme.titleSmall?.copyWith(color: on, fontWeight: FontWeight.w700))),
                Text(note, style: theme.textTheme.bodySmall?.copyWith(color: onMuted)),
                const SizedBox(height: Space.lg),
                Semantics(
                  label: 'Net $netValue, $netSub',
                  excludeSemantics: true,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('Net', style: theme.textTheme.labelMedium?.copyWith(color: onMuted, fontWeight: FontWeight.w600)),
                      FittedBox(
                        fit: BoxFit.scaleDown,
                        alignment: Alignment.centerLeft,
                        child: Text(netValue, style: tabular(theme.textTheme.headlineMedium?.copyWith(color: on, fontWeight: FontWeight.w800))),
                      ),
                      Text(netSub, style: theme.textTheme.bodyMedium?.copyWith(color: onMuted)),
                    ],
                  ),
                ),
                const SizedBox(height: Space.lg),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    panel(Icons.south_west, 'Credit', flow.credit, flow.creditCount, versus == null ? null : _delta(context, versus!.creditPct, higherIsBetter: true, fixed: on)),
                    const SizedBox(width: Space.md),
                    panel(Icons.north_east, 'Debit', flow.debit, flow.debitCount, versus == null ? null : _delta(context, versus!.debitPct, higherIsBetter: false, fixed: on)),
                  ],
                ),
              ],
            ),
          ),
          if ((versus != null && versus!.previousHasData) || showSavings)
            Padding(
              padding: const EdgeInsets.all(Space.lg),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (versus != null && versus!.previousHasData) _netVersusLast(context),
                  if (versus != null && versus!.previousHasData && showSavings) const SizedBox(height: Space.lg),
                  if (showSavings) _SavingsRate(flow: flow),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

class InvestmentsCard extends StatelessWidget {
  const InvestmentsCard({super.key, required this.investments});

  final InvestmentSummary investments;

  static const _kindColors = {'sip': Color(0xFF6366F1), 'ipo': Color(0xFF0EA5E9), 'other': Color(0xFF94A3B8)};

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final ytd = investments.ytd;
    final month = investments.month;

    return SectionCard(
      key: const Key('investments_card'),
      title: 'Invested this year',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Money moved into investments. Not part of credit, debit or net.', style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
          const SizedBox(height: Space.md),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              MetricTile(label: 'Total SIP', value: formatInr(ytd.sip), sub: '${formatInr(month.sip)} this month', large: false),
              const SizedBox(width: Space.md),
              MetricTile(label: 'Total IPO', value: formatInr(ytd.ipo), sub: '${formatInr(month.ipo)} this month', large: false),
              const SizedBox(width: Space.md),
              MetricTile(label: 'All', value: formatInr(ytd.total), sub: ytd.other > 0 ? 'incl. ${formatInr(ytd.other)} other' : '${formatInr(month.total)} this month', large: false),
            ],
          ),
          if (investments.allocation.isEmpty) ...[
            const SizedBox(height: Space.md),
            Text('No investments recorded this year.', style: theme.textTheme.bodySmall),
          ] else ...[
            const SizedBox(height: Space.lg),
            Semantics(
              label: 'Allocation: ${investments.allocation.map((a) => '${a.label} ${a.percentage}%').join(', ')}',
              excludeSemantics: true,
              child: ClipRRect(
                borderRadius: BorderRadius.circular(99),
                child: SizedBox(
                  height: 10,
                  child: Row(
                    children: [
                      for (final a in investments.allocation)
                        Expanded(flex: (a.percentage * 10).round().clamp(1, 1000), child: ColoredBox(color: _kindColors[a.kind] ?? Colors.grey)),
                    ],
                  ),
                ),
              ),
            ),
            const SizedBox(height: Space.sm),
            Wrap(
              spacing: 14,
              runSpacing: 4,
              children: [
                for (final a in investments.allocation)
                  Row(mainAxisSize: MainAxisSize.min, children: [
                    Container(width: 9, height: 9, decoration: BoxDecoration(color: _kindColors[a.kind], borderRadius: BorderRadius.circular(2))),
                    const SizedBox(width: 6),
                    Flexible(child: Text('${a.label} ${a.percentage.toStringAsFixed(1)}%', style: theme.textTheme.bodySmall)),
                  ]),
              ],
            ),
          ],
        ],
      ),
    );
  }
}

/// Twelve months of credit vs debit. A month with no transactions is a flat line, not "zero spending".
class TrendChart extends StatefulWidget {
  const TrendChart({super.key, required this.trend, required this.currentKey});

  final List<TrendMonth> trend;
  final String currentKey;

  @override
  State<TrendChart> createState() => _TrendChartState();
}

class _TrendChartState extends State<TrendChart> {
  int? _selected;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = FinanceColors.of(context);
    final trend = widget.trend;

    if (trend.isEmpty || !trend.any((t) => t.hasData)) {
      return Text(
        'Not enough history yet. Once a few months of transactions are imported, your income and spending trend appears here.',
        style: theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant),
      );
    }

    final peak = trend.fold<double>(1, (m, t) => [m, t.flow.credit, t.flow.debit].reduce((a, b) => a > b ? a : b));
    const plot = 150.0;
    final sel = _selected == null ? null : trend[_selected!];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          height: plot + 24,
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              for (var i = 0; i < trend.length; i++)
                Expanded(
                  child: Semantics(
                    button: true,
                    label: trend[i].hasData
                        ? '${trend[i].label}: credit ${formatInr(trend[i].flow.credit)}, debit ${formatInr(trend[i].flow.debit)}, net ${_signed(trend[i].flow.net)}'
                        : '${trend[i].label}: no transactions',
                    excludeSemantics: true,
                    child: InkWell(
                      key: Key('trend_bar_$i'),
                      onTap: () => setState(() => _selected = _selected == i ? null : i),
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.end,
                        children: [
                          SizedBox(
                            height: plot,
                            child: Row(
                              crossAxisAlignment: CrossAxisAlignment.end,
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: trend[i].hasData
                                  ? [
                                      _bar(trend[i].flow.credit / peak * plot, colors.credit),
                                      const SizedBox(width: 2),
                                      _bar(trend[i].flow.debit / peak * plot, colors.debit),
                                    ]
                                  : [Container(width: 10, height: 2, color: theme.colorScheme.outlineVariant)],
                            ),
                          ),
                          const SizedBox(height: 4),
                          SizedBox(
                            height: 20,
                            child: i.isEven || trend[i].monthKey == widget.currentKey
                                ? FittedBox(
                                    child: Text(
                                      trend[i].shortLabel,
                                      style: theme.textTheme.labelSmall?.copyWith(
                                        fontWeight: trend[i].monthKey == widget.currentKey ? FontWeight.w800 : FontWeight.w400,
                                        color: trend[i].monthKey == widget.currentKey ? theme.colorScheme.onSurface : theme.colorScheme.onSurfaceVariant,
                                      ),
                                    ),
                                  )
                                : null,
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
        const SizedBox(height: 8),
        AnimatedSwitcher(
          duration: const Duration(milliseconds: 150),
          child: sel == null
              ? Text('Tap a month for the figures.', key: const ValueKey('none'), style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant))
              : Text(
                  sel.hasData
                      ? '${sel.label} · Credit ${formatInr(sel.flow.credit)} · Debit ${formatInr(sel.flow.debit)} · Net ${_signed(sel.flow.net)}'
                      : '${sel.label} · no transactions',
                  key: const Key('trend_detail'),
                  style: theme.textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w600),
                ),
        ),
        const SizedBox(height: 10),
        Wrap(spacing: 14, runSpacing: 4, children: [
          _legend(colors.credit, 'Credit (income)', theme),
          _legend(colors.debit, 'Debit (spending)', theme),
          _legend(theme.colorScheme.outlineVariant, 'No transactions that month', theme),
        ]),
      ],
    );
  }

  Widget _bar(double height, Color color) {
    final h = height.isNaN ? 0.0 : height.clamp(0.0, 150.0);
    return Container(
      width: 7,
      height: h > 0 && h < 2 ? 2 : h,
      decoration: BoxDecoration(color: color, borderRadius: const BorderRadius.vertical(top: Radius.circular(3))),
    );
  }

  Widget _legend(Color color, String text, ThemeData theme) => Row(mainAxisSize: MainAxisSize.min, children: [
        Container(width: 9, height: 9, decoration: BoxDecoration(color: color, borderRadius: BorderRadius.circular(2))),
        const SizedBox(width: 6),
        Flexible(child: Text(text, style: theme.textTheme.bodySmall)),
      ]);
}

class CategoriesCard extends StatelessWidget {
  const CategoriesCard({super.key, required this.monthLabel, required this.debit, required this.categories});

  final String monthLabel;
  final double debit;
  final List<CategorySlice> categories;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return SectionCard(
      key: const Key('categories_card'),
      title: "Where ${monthLabel.split(' ').first}'s money went",
      trailing: Text('${formatInr(debit)} spent', textAlign: TextAlign.end, style: tabular(theme.textTheme.bodySmall)),
      child: categories.isEmpty
          ? Text('No spending recorded this month yet.', style: theme.textTheme.bodyMedium)
          : Column(
              children: [
                for (var i = 0; i < categories.length; i++)
                  Padding(
                    padding: EdgeInsets.only(bottom: i == categories.length - 1 ? 0 : Space.lg),
                    child: Semantics(
                      label: '${categories[i].category} ${formatInr(categories[i].amount)}, ${categories[i].percentage} percent',
                      excludeSemantics: true,
                      child: Row(
                        children: [
                          CategoryAvatar(category: categories[i].category, size: 40),
                          const SizedBox(width: Space.md),
                          Expanded(
                            child: Column(
                              children: [
                                Row(
                                  children: [
                                    Expanded(child: Text('${categories[i].category} · ${categories[i].count}', style: const TextStyle(fontWeight: FontWeight.w600), overflow: TextOverflow.ellipsis)),
                                    const SizedBox(width: Space.sm),
                                    Text('${formatInr(categories[i].amount)}  ${categories[i].percentage.toStringAsFixed(1)}%', style: tabular(theme.textTheme.bodyMedium)),
                                  ],
                                ),
                                const SizedBox(height: 6),
                                ClipRRect(
                                  borderRadius: BorderRadius.circular(99),
                                  child: LinearProgressIndicator(
                                    minHeight: 6,
                                    value: (categories[i].percentage / 100).clamp(0, 1),
                                    color: categoryStyle(categories[i].category).color,
                                    backgroundColor: theme.colorScheme.surfaceContainerHighest,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
              ],
            ),
    );
  }
}

class LargestCard extends StatelessWidget {
  const LargestCard({super.key, required this.debits, required this.credits});

  final List<DashTxn> debits;
  final List<DashTxn> credits;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = FinanceColors.of(context);

    Widget row(DashTxn t, {required bool credit}) => Padding(
          padding: const EdgeInsets.symmetric(vertical: 6),
          child: Row(
            children: [
              CategoryAvatar(category: t.category, credit: credit, size: 40),
              const SizedBox(width: Space.md),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(t.merchant, style: const TextStyle(fontWeight: FontWeight.w600), overflow: TextOverflow.ellipsis),
                    Text('${friendlyDay(t.date)} · ${credit ? 'income' : t.category}', style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
                  ],
                ),
              ),
              const SizedBox(width: Space.sm),
              AmountText(t.amount, credit: credit, style: TextStyle(fontWeight: FontWeight.w700, color: credit ? colors.credit : colors.debit)),
            ],
          ),
        );

    return SectionCard(
      key: const Key('largest_card'),
      title: 'Largest this month',
      trailing: Text('Excludes transfers', textAlign: TextAlign.end, style: theme.textTheme.bodySmall),
      child: debits.isEmpty && credits.isEmpty
          ? Text('Nothing yet this month.', style: theme.textTheme.bodyMedium)
          : Column(children: [
              for (final t in debits.take(3)) row(t, credit: false),
              for (final t in credits.take(2)) row(t, credit: true),
            ]),
    );
  }
}

class CommitmentsCard extends StatelessWidget {
  const CommitmentsCard({super.key, required this.data, required this.onPay});

  final DashboardData data;
  final void Function(DueBill bill) onPay;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = FinanceColors.of(context);

    return SectionCard(
      key: const Key('commitments_card'),
      title: 'Upcoming commitments',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (data.bills.isEmpty && data.subscriptions.isEmpty) Text('No bills due in the next 30 days.', style: theme.textTheme.bodyMedium),
          for (final bill in data.bills)
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: IconBadge(bill.state == 'overdue' ? Icons.event_busy_outlined : Icons.event_note_outlined, color: bill.state == 'overdue' ? colors.debit : colors.warning, size: 40),
              title: Text(bill.name, style: const TextStyle(fontWeight: FontWeight.w600)),
              subtitle: Text(bill.state == 'overdue'
                  ? '${formatInr(bill.amount)} · ${-bill.daysLeft} day${bill.daysLeft == -1 ? '' : 's'} overdue'
                  : '${formatInr(bill.amount)} · due ${friendlyDay(bill.dueDate)}'),
              trailing: TextButton(key: Key('pay_${bill.id}'), onPressed: () => onPay(bill), child: const Text('Mark paid')),
            ),
          for (final sub in data.subscriptions)
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: IconBadge(categoryStyle('subscriptions').icon, color: categoryStyle('subscriptions').color, size: 40),
              title: Text(sub.name, style: const TextStyle(fontWeight: FontWeight.w600)),
              subtitle: Text('Subscription · renews in ${sub.daysLeft} day${sub.daysLeft == 1 ? '' : 's'}'),
              trailing: Text(formatInr(sub.amount), style: tabular(const TextStyle(fontWeight: FontWeight.w700))),
            ),
          if (data.recurringCount > 0) ...[
            const SizedBox(height: 6),
            Text(
              '${data.recurringCount} active subscription${data.recurringCount == 1 ? '' : 's'} ≈ ${formatInr(data.recurringMonthly)} a month',
              style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
            ),
          ],
        ],
      ),
    );
  }
}

class AlertsCard extends StatelessWidget {
  const AlertsCard({super.key, required this.alerts});

  final List<DashAlert> alerts;

  @override
  Widget build(BuildContext context) {
    return SectionCard(
      key: const Key('alerts_card'),
      title: 'Needs attention',
      child: alerts.isEmpty
          ? Text('All clear. Nothing unusual right now.', style: Theme.of(context).textTheme.bodyMedium)
          : Column(
              children: [
                for (final a in alerts)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: InfoBanner(
                      message: '${a.title}. ${a.detail}',
                      tone: a.severity == 'high' ? Tone.bad : Tone.warn,
                      icon: Icons.warning_amber_rounded,
                    ),
                  ),
              ],
            ),
    );
  }
}

class RecentCard extends StatelessWidget {
  const RecentCard({super.key, required this.recent, required this.onSeeAll, required this.onTap});

  final List<DashTxn> recent;
  final VoidCallback onSeeAll;
  final void Function(DashTxn txn) onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = FinanceColors.of(context);

    return SectionCard(
      title: 'Recent transactions',
      trailing: recent.isEmpty ? null : TextButton(onPressed: onSeeAll, child: const Text('See all')),
      child: recent.isEmpty
          ? Padding(
              padding: const EdgeInsets.symmetric(vertical: Space.sm),
              child: Text(
                'Nothing here yet. Import your SMS history, or make a payment: it will appear on its own.',
                textAlign: TextAlign.center,
                style: theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant),
              ),
            )
          : Column(
              children: [
                for (final t in recent)
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    onTap: () => onTap(t),
                    leading: CategoryAvatar(category: t.category, credit: t.isCredit, investment: t.type == 'investment', size: 40),
                    title: Text(t.merchant, style: const TextStyle(fontWeight: FontWeight.w600), overflow: TextOverflow.ellipsis),
                    subtitle: Text('${friendlyDay(t.date)} · ${t.type == 'investment' ? 'Investment' : t.category}'),
                    trailing: t.type == 'investment'
                        ? Text(formatInr(t.amount), style: tabular(TextStyle(fontWeight: FontWeight.w700, color: theme.colorScheme.primary)))
                        : AmountText(t.amount, credit: t.isCredit, style: TextStyle(fontWeight: FontWeight.w700, color: t.isCredit ? colors.credit : colors.debit)),
                  ),
              ],
            ),
    );
  }
}

/// Plain-language definitions, what was left out, and what is deliberately not shown.
class HowCalculatedCard extends StatelessWidget {
  const HowCalculatedCard({super.key, required this.data});

  final DashboardData data;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final ex = data.excluded;

    Widget point(String lead, String text) => Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: Text.rich(TextSpan(children: [TextSpan(text: '$lead ', style: const TextStyle(fontWeight: FontWeight.w700)), TextSpan(text: text)]), style: theme.textTheme.bodyMedium),
        );

    return Card(
      child: ExpansionTile(
        key: const Key('how_calculated'),
        shape: const Border(),
        collapsedShape: const Border(),
        title: const Text('How these numbers are calculated', style: TextStyle(fontWeight: FontWeight.w700)),
        childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
        expandedCrossAxisAlignment: CrossAxisAlignment.start,
        children: [
          point('Credit, debit and net', 'count real money movement only. Net = credit − debit. "This month" and "Year to date" run up to today (Indian time); rows dated in the future are ignored.'),
          if (data.cardsAtPayment)
            point(
              'Not counted as spending or income:',
              'transfers between your own accounts or wallets, and purchases made on a credit card. You chose to count cards when the bill is paid, '
              'so the bank debit that pays the card counts in the month it happens.'
              '${ex.total > 0 ? ' This year that is ${formatInr(ex.total)} (${ex.transfersCount} transfer${ex.transfersCount == 1 ? '' : 's'} ${formatInr(ex.transfers)}, ${ex.cardPurchasesCount} card purchase${ex.cardPurchasesCount == 1 ? '' : 's'} ${formatInr(ex.cardPurchases)}).' : ''}'
              ' If a payment was made on a credit card but is not marked as one, open it in Transactions and switch on "Made on a credit card". You can change this in More.',
            )
          else
            point(
              'Not counted as spending or income:',
              'transfers between your own accounts or wallets, and credit-card bill payments (the card purchases they settle are already counted).'
              '${ex.total > 0 ? ' This year that is ${formatInr(ex.total)} (${ex.transfersCount} transfer${ex.transfersCount == 1 ? '' : 's'} ${formatInr(ex.transfers)}, ${ex.cardPaymentsCount} card payment${ex.cardPaymentsCount == 1 ? '' : 's'} ${formatInr(ex.cardPayments)}).' : ''}'
              ' If a transfer is miscounted, change its category to "Transfers".',
            ),
          point('Investments', '(SIPs, mutual funds, IPO applications) are shown separately and never reduce net. SIP vs IPO is read from the payee name.'),
          point('Bank statements', 'parsed from email are bills, not money leaving, so they are not in debit.'),
          point('Versus last month', 'compares the same number of days of each month (${data.month.versusLast.basis}).'),
          point('Savings rate', '= (credit − debit) ÷ credit, shown only when there is income.'),
          if (data.unavailable.isNotEmpty) ...[
            const SizedBox(height: 4),
            Text('Not shown, because it cannot be known reliably:', style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w700)),
            const SizedBox(height: 6),
            for (final u in data.unavailable) point('${u.title}.', u.reason),
          ],
        ],
      ),
    );
  }
}

/// Share of income kept. Blank (never 0%) when there was no income to measure against.
class _SavingsRate extends StatelessWidget {
  const _SavingsRate({required this.flow});

  final CashFlow flow;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = FinanceColors.of(context);
    final rate = flow.savingsRate;
    final color = rate == null
        ? theme.colorScheme.outline
        : rate >= 20
            ? colors.credit
            : rate >= 0
                ? colors.warning
                : colors.debit;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('Savings rate', style: theme.textTheme.labelMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
        const SizedBox(height: 4),
        Row(
          children: [
            Text(
              rate == null ? '—' : '${rate.toStringAsFixed(1)}%',
              key: const Key('savings_rate'),
              style: theme.textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w800, color: color),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: ClipRRect(
                borderRadius: BorderRadius.circular(99),
                child: LinearProgressIndicator(
                  minHeight: 8,
                  value: ((rate ?? 0).clamp(0, 100)) / 100,
                  color: color,
                  backgroundColor: theme.colorScheme.surfaceContainerHighest,
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 6),
        Text(
          rate == null
              ? (flow.hasData ? 'No income recorded this month, so a rate would be meaningless.' : 'Appears once this month has income.')
              : rate < 0
                  ? 'Spending is above income this month.'
                  : "Share of this month's income you have kept.",
          style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
        ),
      ],
    );
  }
}

