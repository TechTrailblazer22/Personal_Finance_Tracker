import 'package:flutter/material.dart';

import '../models/period_summary.dart';
import 'format.dart';
import 'theme.dart';

/// A titled, rounded container: the standard way to group content on every screen.
class SectionCard extends StatelessWidget {
  const SectionCard({super.key, this.title, this.trailing, required this.child, this.padding = const EdgeInsets.all(16)});

  final String? title;
  final Widget? trailing;
  final Widget child;
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Card(
      child: Padding(
        padding: padding,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (title != null || trailing != null)
              Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: Row(
                  children: [
                    if (title != null)
                      Expanded(
                        child: Semantics(
                          header: true,
                          child: Text(title!, style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700)),
                        ),
                      ),
                    // Flexible, so a long trailing note or large text size squeezes it rather than overflowing
                    if (trailing != null) Flexible(child: trailing!),
                  ],
                ),
              ),
            child,
          ],
        ),
      ),
    );
  }
}

enum Tone { neutral, good, warn, bad, info }

Color toneColor(BuildContext context, Tone tone) {
  final c = FinanceColors.of(context);
  return switch (tone) {
    Tone.good => c.credit,
    Tone.bad => c.debit,
    Tone.warn => c.warning,
    Tone.info => c.info,
    Tone.neutral => Theme.of(context).colorScheme.onSurfaceVariant,
  };
}

/// Short status label. Always text (never colour alone) so it works for colour-blind users.
class StatusPill extends StatelessWidget {
  const StatusPill(this.text, {super.key, this.tone = Tone.neutral});

  final String text;
  final Tone tone;

  @override
  Widget build(BuildContext context) {
    final color = toneColor(context, tone);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: color.withValues(alpha: 0.5)),
      ),
      child: Text(text, style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: color)),
    );
  }
}

/// Inline message with an optional action, for guidance and non-blocking problems.
class InfoBanner extends StatelessWidget {
  const InfoBanner({super.key, required this.message, this.tone = Tone.info, this.icon, this.actionLabel, this.onAction});

  final String message;
  final Tone tone;
  final IconData? icon;
  final String? actionLabel;
  final VoidCallback? onAction;

  @override
  Widget build(BuildContext context) {
    final color = toneColor(context, tone);
    final theme = Theme.of(context);
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: color.withValues(alpha: 0.4)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon ?? Icons.info_outline, color: color, size: 22),
          const SizedBox(width: 10),
          Expanded(child: Text(message, style: theme.textTheme.bodyMedium)),
          if (actionLabel != null && onAction != null) TextButton(onPressed: onAction, child: Text(actionLabel!)),
        ],
      ),
    );
  }
}

/// Nothing to show yet: say why and offer the next step.
class EmptyState extends StatelessWidget {
  const EmptyState({super.key, required this.icon, required this.title, this.message, this.actionLabel, this.onAction});

  final IconData icon;
  final String title;
  final String? message;
  final String? actionLabel;
  final VoidCallback? onAction;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 56, color: theme.colorScheme.outline),
            const SizedBox(height: 12),
            Text(title, textAlign: TextAlign.center, style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700)),
            if (message != null) ...[
              const SizedBox(height: 6),
              Text(
                message!,
                textAlign: TextAlign.center,
                style: theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant),
              ),
            ],
            if (actionLabel != null && onAction != null) ...[
              const SizedBox(height: 16),
              FilledButton.tonal(onPressed: onAction, child: Text(actionLabel!)),
            ],
          ],
        ),
      ),
    );
  }
}

/// A failed load, with a retry that always works.
class ErrorState extends StatelessWidget {
  const ErrorState({super.key, required this.message, required this.onRetry});

  final String message;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) => EmptyState(
        icon: Icons.cloud_off_outlined,
        title: "Couldn't load this",
        message: message,
        actionLabel: 'Try again',
        onAction: onRetry,
      );
}

/// Placeholder bar shown while content loads.
class SkeletonBox extends StatelessWidget {
  const SkeletonBox({super.key, this.height = 16, this.width});

  final double height;
  final double? width;

  @override
  Widget build(BuildContext context) => Container(
        height: height,
        width: width,
        decoration: BoxDecoration(
          color: Theme.of(context).colorScheme.surfaceContainerHighest,
          borderRadius: BorderRadius.circular(8),
        ),
      );
}

/// A rupee amount coloured by direction, with an explicit sign.
class AmountText extends StatelessWidget {
  const AmountText(this.amount, {super.key, required this.credit, this.style});

  final double amount;
  final bool credit;
  final TextStyle? style;

  @override
  Widget build(BuildContext context) {
    final colors = FinanceColors.of(context);
    return Semantics(
      label: '${credit ? 'Credit' : 'Debit'} ${formatInr(amount)}',
      excludeSemantics: true,
      child: Text(
        formatSignedInr(amount, credit: credit),
        style: (style ?? const TextStyle(fontWeight: FontWeight.w700)).copyWith(color: credit ? colors.credit : colors.debit),
      ),
    );
  }
}

/// Total credit, total debit and net: used by Home, Transactions and the import result.
class SummaryRow extends StatelessWidget {
  const SummaryRow({super.key, required this.summary});

  final PeriodSummary summary;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = FinanceColors.of(context);
    final net = summary.net;

    Widget stat(String label, String value, String sub, Color color) => Expanded(
          child: Semantics(
            label: '$label $value, $sub',
            excludeSemantics: true,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(label, style: theme.textTheme.labelMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
                const SizedBox(height: 4),
                FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.centerLeft,
                  child: Text(value, style: theme.textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w800, color: color)),
                ),
                const SizedBox(height: 2),
                Text(sub, style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
              ],
            ),
          ),
        );

    String txns(int n) => '$n transaction${n == 1 ? '' : 's'}';

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            stat('Credit', formatInr(summary.credit), txns(summary.creditCount), colors.credit),
            const SizedBox(width: 12),
            stat('Debit', formatInr(summary.debit), txns(summary.debitCount), colors.debit),
            const SizedBox(width: 12),
            stat('Net', '${net >= 0 ? '+' : '-'}${formatInr(net.abs())}', 'credit − debit', net >= 0 ? colors.credit : colors.debit),
          ],
        ),
        if (summary.invested > 0) ...[
          const SizedBox(height: 10),
          Text(
            'Invested (IPO / SIP, not in net): ${formatInr(summary.invested)}',
            style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
          ),
        ],
      ],
    );
  }
}
