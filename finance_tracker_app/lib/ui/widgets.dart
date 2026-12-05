import 'package:flutter/material.dart';

import '../models/period_summary.dart';
import 'format.dart';
import 'theme.dart';
import 'tokens.dart';

/// A titled, rounded container: the standard way to group content on every screen.
class SectionCard extends StatelessWidget {
  const SectionCard({super.key, this.title, this.trailing, required this.child, this.padding = const EdgeInsets.all(Space.lg)});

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
                padding: const EdgeInsets.only(bottom: Space.md),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (title != null)
                      Expanded(
                        child: Semantics(
                          header: true,
                          child: Text(title!, style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700)),
                        ),
                      ),
                    if (title != null && trailing != null) const SizedBox(width: Space.md),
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

/// A small uppercase label that introduces a group of cards on a long screen.
class SectionHeading extends StatelessWidget {
  const SectionHeading(this.text, {super.key, this.padding = const EdgeInsets.fromLTRB(Space.xs, Space.xl, Space.xs, Space.sm)});

  final String text;
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: padding,
      child: Semantics(
        header: true,
        child: Text(
          text.toUpperCase(),
          style: theme.textTheme.labelMedium?.copyWith(letterSpacing: 1.1, fontWeight: FontWeight.w700, color: theme.colorScheme.onSurfaceVariant),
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

/// An icon on a softly tinted rounded square (or circle): the app's standard way to give a row an identity.
class IconBadge extends StatelessWidget {
  const IconBadge(this.icon, {super.key, this.color, this.size = 44, this.circle = false});

  final IconData icon;

  /// Defaults to the brand colour.
  final Color? color;
  final double size;
  final bool circle;

  @override
  Widget build(BuildContext context) {
    final c = color ?? Theme.of(context).colorScheme.primary;
    return ExcludeSemantics(
      child: Container(
        width: size,
        height: size,
        decoration: BoxDecoration(
          color: c.withValues(alpha: 0.13),
          shape: circle ? BoxShape.circle : BoxShape.rectangle,
          borderRadius: circle ? null : BorderRadius.circular(size * 0.3),
        ),
        child: Icon(icon, size: size * 0.5, color: c),
      ),
    );
  }
}

/// How a category looks wherever it appears: the same icon and colour on Home, in lists and in charts.
({IconData icon, Color color}) categoryStyle(String category) {
  switch (category.trim().toLowerCase()) {
    case 'food':
      return (icon: Icons.restaurant_outlined, color: const Color(0xFFE2702F));
    case 'groceries':
      return (icon: Icons.shopping_basket_outlined, color: const Color(0xFF2E9E5B));
    case 'travel':
      return (icon: Icons.directions_car_outlined, color: const Color(0xFF2F80ED));
    case 'shopping':
      return (icon: Icons.shopping_bag_outlined, color: const Color(0xFF9B5DE5));
    case 'bills':
      return (icon: Icons.receipt_long_outlined, color: const Color(0xFFD08A00));
    case 'rent':
      return (icon: Icons.home_outlined, color: const Color(0xFF8D6E63));
    case 'entertainment':
      return (icon: Icons.movie_outlined, color: const Color(0xFFE0457B));
    case 'investments':
      return (icon: Icons.trending_up, color: const Color(0xFF5C6BC0));
    case 'subscriptions':
      return (icon: Icons.autorenew, color: const Color(0xFF0AA3C2));
    case 'transfers':
      return (icon: Icons.swap_horiz, color: const Color(0xFF78909C));
    default:
      return (icon: Icons.category_outlined, color: const Color(0xFF7C8B93));
  }
}

/// A transaction's avatar: its category's icon, or an "arrives" arrow for money received.
class CategoryAvatar extends StatelessWidget {
  const CategoryAvatar({super.key, required this.category, this.credit = false, this.investment = false, this.size = 44});

  final String category;
  final bool credit;
  final bool investment;
  final double size;

  @override
  Widget build(BuildContext context) {
    if (credit) return IconBadge(Icons.south_west, color: FinanceColors.of(context).credit, size: size);
    if (investment) return IconBadge(categoryStyle('investments').icon, color: categoryStyle('investments').color, size: size);
    final s = categoryStyle(category);
    return IconBadge(s.icon, color: s.color, size: size);
  }
}

/// A label, a headline figure and a line under it. The building block of every row of numbers.
class MetricTile extends StatelessWidget {
  const MetricTile({super.key, required this.label, required this.value, required this.sub, this.color, this.extra, this.large = true});

  final String label;
  final String value;
  final String sub;
  final Color? color;

  /// Shown under [sub]; when given, screen readers read the parts separately.
  final Widget? extra;
  final bool large;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final muted = theme.colorScheme.onSurfaceVariant;
    final style = (large ? theme.textTheme.titleLarge : theme.textTheme.titleMedium)?.copyWith(fontWeight: FontWeight.w800, color: color);
    return Expanded(
      child: Semantics(
        label: '$label $value, $sub',
        excludeSemantics: extra == null,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(label, style: theme.textTheme.labelMedium?.copyWith(color: muted)),
            const SizedBox(height: Space.xs),
            FittedBox(fit: BoxFit.scaleDown, alignment: Alignment.centerLeft, child: Text(value, style: tabular(style))),
            const SizedBox(height: 2),
            Text(sub, style: theme.textTheme.bodySmall?.copyWith(color: muted)),
            if (extra != null) ...[const SizedBox(height: Space.xs), extra!],
          ],
        ),
      ),
    );
  }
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
        borderRadius: BorderRadius.circular(Radii.pill),
        border: Border.all(color: color.withValues(alpha: 0.45)),
      ),
      child: Text(text, style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: color, letterSpacing: 0.2)),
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
      padding: const EdgeInsets.fromLTRB(Space.md, Space.md, Space.md, Space.md),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.09),
        borderRadius: BorderRadius.circular(Radii.md),
        border: Border.all(color: color.withValues(alpha: 0.35)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 1),
            child: Icon(icon ?? Icons.info_outline, color: color, size: 22),
          ),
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
    // Centred when there is room; scrolls instead of overflowing in a short box or at a large text size
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.symmetric(horizontal: Space.xl, vertical: Space.lg),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 72,
              height: 72,
              decoration: BoxDecoration(color: theme.colorScheme.primaryContainer.withValues(alpha: 0.6), shape: BoxShape.circle),
              child: Icon(icon, size: 34, color: theme.colorScheme.onPrimaryContainer),
            ),
            const SizedBox(height: Space.lg),
            Text(title, textAlign: TextAlign.center, style: theme.textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w700)),
            if (message != null) ...[
              const SizedBox(height: Space.sm),
              Text(
                message!,
                textAlign: TextAlign.center,
                style: theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant),
              ),
            ],
            if (actionLabel != null && onAction != null) ...[
              const SizedBox(height: Space.xl),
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

/// Placeholder shown while content loads: a soft block the shape of what is coming.
class SkeletonBox extends StatelessWidget {
  const SkeletonBox({super.key, this.height = 16, this.width});

  final double height;
  final double? width;

  @override
  Widget build(BuildContext context) => Container(
        height: height,
        width: width,
        decoration: BoxDecoration(
          color: Theme.of(context).colorScheme.surfaceContainerHighest.withValues(alpha: 0.7),
          borderRadius: BorderRadius.circular(Radii.md),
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
        style: tabular((style ?? const TextStyle(fontWeight: FontWeight.w700)).copyWith(color: credit ? colors.credit : colors.debit)),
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

    String txns(int n) => '$n transaction${n == 1 ? '' : 's'}';

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            MetricTile(label: 'Credit', value: formatInr(summary.credit), sub: txns(summary.creditCount), color: colors.credit),
            const SizedBox(width: Space.md),
            MetricTile(label: 'Debit', value: formatInr(summary.debit), sub: txns(summary.debitCount), color: colors.debit),
            const SizedBox(width: Space.md),
            MetricTile(label: 'Net', value: '${net >= 0 ? '+' : '-'}${formatInr(net.abs())}', sub: 'credit − debit', color: net >= 0 ? colors.credit : colors.debit),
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
