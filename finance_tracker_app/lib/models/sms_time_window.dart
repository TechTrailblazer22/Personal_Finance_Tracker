import 'package:intl/intl.dart';

/// The ways a user can describe which SMS to import.
enum SmsWindowKind {
  lastWeek,
  lastMonth,
  last3Months,
  last6Months,
  lastYear,
  allTime,
  month,
  custom,
}

/// A half-open local-time window `[start, end)` over SMS delivery time.
///
/// `start == null` means "from the beginning of the inbox", `end == null` means "up to now".
class SmsTimeWindow {
  final SmsWindowKind kind;
  final DateTime? start;
  final DateTime? end;

  const SmsTimeWindow._(this.kind, this.start, this.end);

  /// Rolling presets, anchored to the start of the day so "1 month" is stable within a day.
  factory SmsTimeWindow.preset(SmsWindowKind kind, {DateTime? now}) {
    final today = _startOfDay(now ?? DateTime.now());
    switch (kind) {
      case SmsWindowKind.lastWeek:
        return SmsTimeWindow._(kind, DateTime(today.year, today.month, today.day - 7), null);
      case SmsWindowKind.lastMonth:
        return SmsTimeWindow._(kind, monthsAgo(today, 1), null);
      case SmsWindowKind.last3Months:
        return SmsTimeWindow._(kind, monthsAgo(today, 3), null);
      case SmsWindowKind.last6Months:
        return SmsTimeWindow._(kind, monthsAgo(today, 6), null);
      case SmsWindowKind.lastYear:
        return SmsTimeWindow._(kind, monthsAgo(today, 12), null);
      case SmsWindowKind.allTime:
        return const SmsTimeWindow._(SmsWindowKind.allTime, null, null);
      case SmsWindowKind.month:
      case SmsWindowKind.custom:
        throw ArgumentError('Use SmsTimeWindow.month / .custom for $kind');
    }
  }

  /// A whole calendar month, e.g. October 2026.
  factory SmsTimeWindow.month(int year, int month) {
    return SmsTimeWindow._(SmsWindowKind.month, DateTime(year, month, 1), DateTime(year, month + 1, 1));
  }

  /// An inclusive date range; [toInclusive] is the last day to include.
  factory SmsTimeWindow.custom(DateTime from, DateTime toInclusive) {
    final start = _startOfDay(from);
    final end = DateTime(toInclusive.year, toInclusive.month, toInclusive.day + 1);
    if (!end.isAfter(start)) {
      throw ArgumentError('End date must not be before start date');
    }
    return SmsTimeWindow._(SmsWindowKind.custom, start, end);
  }

  /// Any span: [start] inclusive and [end] exclusive, either of which may be open (null).
  factory SmsTimeWindow.between(DateTime? start, DateTime? end) {
    if (start != null && end != null && !end.isAfter(start)) {
      throw ArgumentError('End must be after start');
    }
    return SmsTimeWindow._(SmsWindowKind.custom, start, end);
  }

  /// Lower bound (inclusive) in epoch ms, or 0 for "no lower bound".
  int get sinceMs => start?.millisecondsSinceEpoch ?? 0;

  /// Upper bound (exclusive) in epoch ms, or 0 for "no upper bound".
  int get untilMs => end?.millisecondsSinceEpoch ?? 0;

  bool contains(DateTime t) {
    if (start != null && t.isBefore(start!)) return false;
    if (end != null && !t.isBefore(end!)) return false;
    return true;
  }

  /// Human-readable description used in progress and result messages.
  String get label {
    final day = DateFormat('d MMM yyyy');
    switch (kind) {
      case SmsWindowKind.lastWeek:
        return 'last 1 week (since ${day.format(start!)})';
      case SmsWindowKind.lastMonth:
        return 'last 1 month (since ${day.format(start!)})';
      case SmsWindowKind.last3Months:
        return 'last 3 months (since ${day.format(start!)})';
      case SmsWindowKind.last6Months:
        return 'last 6 months (since ${day.format(start!)})';
      case SmsWindowKind.lastYear:
        return 'last 1 year (since ${day.format(start!)})';
      case SmsWindowKind.allTime:
        return 'all time';
      case SmsWindowKind.month:
        return DateFormat('MMMM yyyy').format(start!);
      case SmsWindowKind.custom:
        if (start == null && end == null) return 'all time';
        if (end == null) return 'since ${day.format(start!)}';
        final last = end!.subtract(const Duration(days: 1));
        if (start == null) return 'until ${day.format(last)}';
        return '${day.format(start!)} – ${day.format(last)}';
    }
  }

  /// [months] calendar months before [from], clamping the day (31 Mar - 1 month = 28/29 Feb).
  static DateTime monthsAgo(DateTime from, int months) {
    final total = from.year * 12 + (from.month - 1) - months;
    final year = total ~/ 12;
    final month = total % 12 + 1;
    final lastDay = DateTime(year, month + 1, 0).day;
    return DateTime(year, month, from.day > lastDay ? lastDay : from.day);
  }

  /// The most recent [count] calendar months (newest first), starting with the current one.
  static List<DateTime> recentMonths(DateTime now, {int count = 24}) {
    return List.generate(count, (i) => DateTime(now.year, now.month - i, 1));
  }

  static DateTime _startOfDay(DateTime d) => DateTime(d.year, d.month, d.day);
}
