import 'package:intl/intl.dart';

final NumberFormat _inr = NumberFormat.currency(locale: 'en_IN', symbol: '₹', decimalDigits: 2);

/// 1234567.5 -> "₹12,34,567.50" (Indian digit grouping).
String formatInr(num amount) => _inr.format(amount);

/// "+₹500.00" / "-₹500.00" by direction.
String formatSignedInr(num amount, {required bool credit}) => '${credit ? '+' : '-'}${formatInr(amount.abs())}';

/// "2026-10-17" -> "Today" / "Yesterday" / "Sat, 17 Oct 2026". Anything unparsable is returned unchanged.
String friendlyDay(String isoDate, {DateTime? now}) {
  final parsed = DateTime.tryParse(isoDate.length >= 10 ? isoDate.substring(0, 10) : isoDate);
  if (parsed == null) return isoDate;
  final today = now ?? DateTime.now();
  final days = DateTime(today.year, today.month, today.day).difference(DateTime(parsed.year, parsed.month, parsed.day)).inDays;
  if (days == 0) return 'Today';
  if (days == 1) return 'Yesterday';
  return DateFormat('EEE, d MMM yyyy').format(parsed);
}

/// "2026-10" -> "October 2026".
String monthLabel(String yyyyMm) {
  final parts = yyyyMm.split('-');
  if (parts.length != 2) return yyyyMm;
  final year = int.tryParse(parts[0]);
  final month = int.tryParse(parts[1]);
  if (year == null || month == null) return yyyyMm;
  return DateFormat('MMMM yyyy').format(DateTime(year, month));
}

/// The last [count] months as 'YYYY-MM', newest first (the same list the website offers).
List<String> recentMonthKeys(DateTime now, {int count = 24}) => List.generate(count, (i) {
      final d = DateTime(now.year, now.month - i, 1);
      return '${d.year}-${d.month.toString().padLeft(2, '0')}';
    });

/// "just now", "5 min ago", "3 h ago", "2 days ago", then a plain date.
String timeAgo(DateTime then, {DateTime? now}) {
  final diff = (now ?? DateTime.now()).difference(then);
  if (diff.inSeconds < 60) return 'just now';
  if (diff.inMinutes < 60) return '${diff.inMinutes} min ago';
  if (diff.inHours < 24) return '${diff.inHours} h ago';
  if (diff.inDays < 7) return '${diff.inDays} day${diff.inDays == 1 ? '' : 's'} ago';
  return DateFormat('d MMM yyyy').format(then);
}
