import 'package:flutter/material.dart';

import '../models/finance_models.dart';
import 'format.dart';
import 'widgets.dart';

/// One transaction as a list row: direction icon, merchant, when and what category, and the amount.
class TxnTile extends StatelessWidget {
  const TxnTile({super.key, required this.item, this.onTap, this.onLongPress, this.showDay = true});

  final TxnItem item;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;

  /// Day-grouped lists already show the day in a header, so they hide it here.
  final bool showDay;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final credit = item.isCredit;
    final when = [
      if (showDay) friendlyDay(item.displayDate),
      if (item.time != null) item.time!,
      item.category,
      if (item.isCard) 'Credit card',
    ].join(' · ');

    return Semantics(
      label: '${item.merchant}, ${credit ? 'credit' : 'debit'} ${formatInr(item.amount)}, $when',
      button: onTap != null,
      excludeSemantics: true,
      child: ListTile(
        onTap: onTap,
        onLongPress: onLongPress,
        contentPadding: EdgeInsets.zero,
        minVerticalPadding: 8,
        leading: CircleAvatar(
          backgroundColor: toneColor(context, credit ? Tone.good : Tone.bad).withValues(alpha: 0.14),
          child: Icon(
            credit ? Icons.south_west : Icons.north_east,
            size: 20,
            color: toneColor(context, credit ? Tone.good : Tone.bad),
          ),
        ),
        title: Text(item.merchant, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w600)),
        subtitle: Text(when, maxLines: 1, overflow: TextOverflow.ellipsis, style: theme.textTheme.bodySmall),
        trailing: AmountText(item.amount, credit: credit),
      ),
    );
  }
}
