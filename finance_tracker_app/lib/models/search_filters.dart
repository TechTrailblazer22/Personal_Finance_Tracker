import 'package:intl/intl.dart';

import 'finance_models.dart';
import 'sms_time_window.dart';

/// How the date criterion of a transaction search is chosen.
enum DateMode { all, last1, last2, month, range }

String dateModeLabel(DateMode mode) => switch (mode) {
      DateMode.all => 'All time',
      DateMode.last1 => 'Last 1 Month',
      DateMode.last2 => 'Last 2 Months',
      DateMode.month => 'Specific Month',
      DateMode.range => 'Custom Date Range',
    };

String _pad(int n) => n.toString().padLeft(2, '0');

/// 'YYYY-MM-DD' for a local calendar day (never routed through UTC, which would shift the day).
String isoDay(DateTime d) => '${d.year}-${_pad(d.month)}-${_pad(d.day)}';

/// The same day-of-month [months] earlier, clamped to the end of a shorter month (31 Mar -> 28 Feb).
DateTime monthsBefore(DateTime today, int months) {
  final first = DateTime(today.year, today.month - months, 1);
  final lastDay = DateTime(first.year, first.month + 1, 0).day;
  return DateTime(first.year, first.month, today.day < lastDay ? today.day : lastDay);
}

bool _isRealDay(String text) {
  if (!RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(text)) return false;
  final p = text.split('-').map(int.parse).toList();
  final d = DateTime(p[0], p[1], p[2]);
  return d.year == p[0] && d.month == p[1] && d.day == p[2];
}

String _digits(String text) => text.replaceAll(RegExp(r'\D'), '');

/// Everything the search form can say, as typed. Searching turns it into a [TxnQuery]; all criteria apply together.
///
/// Date semantics (identical on the website):
///  * Last 1 / 2 Months are ROLLING: from the same day-of-month 1 / 2 months ago through today, both included.
///  * Specific Month is a CALENDAR month chosen by month AND year, so history is reachable.
///  * Custom Date Range is from / to inclusive; either end may be left open.
class SearchFilters {
  const SearchFilters({
    this.dateMode = DateMode.all,
    this.month,
    this.year,
    this.from = '',
    this.to = '',
    this.merchant = '',
    this.type = 'All',
    this.category = 'All',
    this.source = 'All',
    this.account = '',
    this.minAmount = '',
    this.maxAmount = '',
  });

  final DateMode dateMode;
  final int? month; // 1..12
  final int? year;
  final String from; // YYYY-MM-DD or ''
  final String to;
  final String merchant;
  final String type;
  final String category;
  final String source;
  final String account;
  final String minAmount;
  final String maxAmount;

  static const none = SearchFilters();

  /// A "Specific Month" search for 'YYYY-MM'.
  factory SearchFilters.forMonth(String yyyyMm) {
    final parts = yyyyMm.split('-');
    return SearchFilters(dateMode: DateMode.month, year: int.tryParse(parts.first), month: parts.length > 1 ? int.tryParse(parts[1]) : null);
  }

  SearchFilters copyWith({
    DateMode? dateMode,
    int? month,
    int? year,
    String? from,
    String? to,
    String? merchant,
    String? type,
    String? category,
    String? source,
    String? account,
    String? minAmount,
    String? maxAmount,
    bool clearMonth = false,
  }) =>
      SearchFilters(
        dateMode: dateMode ?? this.dateMode,
        month: clearMonth ? null : (month ?? this.month),
        year: clearMonth ? null : (year ?? this.year),
        from: from ?? this.from,
        to: to ?? this.to,
        merchant: merchant ?? this.merchant,
        type: type ?? this.type,
        category: category ?? this.category,
        source: source ?? this.source,
        account: account ?? this.account,
        minAmount: minAmount ?? this.minAmount,
        maxAmount: maxAmount ?? this.maxAmount,
      );

  @override
  bool operator ==(Object other) =>
      other is SearchFilters &&
      other.dateMode == dateMode &&
      other.month == month &&
      other.year == year &&
      other.from == from &&
      other.to == to &&
      other.merchant == merchant &&
      other.type == type &&
      other.category == category &&
      other.source == source &&
      other.account == account &&
      other.minAmount == minAmount &&
      other.maxAmount == maxAmount;

  @override
  int get hashCode => Object.hash(dateMode, month, year, from, to, merchant, type, category, source, account, minAmount, maxAmount);

  /// Anything other than the untouched form (the date counts: "Last 1 Month" is a narrowing).
  bool get isActive => this != none;

  /// Criteria other than the date, for the badge on the filters button.
  int get extraCount => [
        merchant.trim().isNotEmpty,
        type != 'All',
        category != 'All',
        source != 'All',
        account.trim().isNotEmpty,
        minAmount.trim().isNotEmpty,
        maxAmount.trim().isNotEmpty,
      ].where((x) => x).length;

  /// { field: message } for everything wrong; empty when the form can be searched.
  Map<String, String> validate(DateTime today) {
    final errors = <String, String>{};

    if (dateMode == DateMode.month) {
      if (month == null) errors['month'] = 'Choose a month.';
      if (year == null) errors['year'] = 'Choose a year.';
      if (month != null && year != null && (year! > today.year || (year! == today.year && month! > today.month))) {
        errors['month'] = 'That month has not happened yet.';
      }
    }

    if (dateMode == DateMode.range) {
      if (from.isNotEmpty && !_isRealDay(from)) errors['from'] = 'Use a real date.';
      if (to.isNotEmpty && !_isRealDay(to)) errors['to'] = 'Use a real date.';
      if (!errors.containsKey('from') && !errors.containsKey('to')) {
        if (from.isEmpty && to.isEmpty) {
          errors['from'] = 'Pick a start or an end date.';
        } else if (from.isNotEmpty && to.isNotEmpty && to.compareTo(from) < 0) {
          errors['to'] = 'The end date is before the start date.';
        }
      }
    }

    final min = minAmount.trim().isEmpty ? null : double.tryParse(minAmount.trim());
    final max = maxAmount.trim().isEmpty ? null : double.tryParse(maxAmount.trim());
    if (minAmount.trim().isNotEmpty && (min == null || min < 0)) errors['minAmount'] = 'Enter an amount of 0 or more.';
    if (maxAmount.trim().isNotEmpty && (max == null || max < 0)) errors['maxAmount'] = 'Enter an amount of 0 or more.';
    if (!errors.containsKey('minAmount') && !errors.containsKey('maxAmount') && min != null && max != null && max < min) {
      errors['maxAmount'] = 'Maximum is below the minimum.';
    }

    if (account.trim().isNotEmpty && _digits(account).length != 4) errors['account'] = 'Enter the last 4 digits.';

    return errors;
  }

  /// The request for these filters. [base] carries things the form does not edit (payee, paging).
  TxnQuery toQuery(DateTime today, {TxnQuery base = const TxnQuery()}) {
    var monthKey = 'All';
    var start = '';
    var end = '';
    switch (dateMode) {
      case DateMode.all:
        break;
      case DateMode.last1:
      case DateMode.last2:
        start = isoDay(monthsBefore(today, dateMode == DateMode.last1 ? 1 : 2));
        end = isoDay(today);
      case DateMode.month:
        if (month != null && year != null) monthKey = '$year-${_pad(month!)}';
      case DateMode.range:
        start = from;
        end = to;
    }

    return base.copyWith(
      month: monthKey,
      startDate: start,
      endDate: end,
      merchant: merchant.trim(),
      type: type,
      category: category,
      source: source,
      account: _digits(account),
      minAmount: minAmount.trim(),
      maxAmount: maxAmount.trim(),
      offset: 0,
    );
  }

  /// The part of the phone's message inbox that corresponds to this search, so a search can bring in
  /// any payments that have not been uploaded yet. Same boundaries as [toQuery].
  SmsTimeWindow smsWindow(DateTime today) {
    DateTime day(String iso) => DateTime.parse(iso);
    final tomorrow = DateTime(today.year, today.month, today.day + 1);
    switch (dateMode) {
      case DateMode.all:
        return SmsTimeWindow.preset(SmsWindowKind.allTime);
      case DateMode.last1:
      case DateMode.last2:
        return SmsTimeWindow.between(monthsBefore(today, dateMode == DateMode.last1 ? 1 : 2), tomorrow);
      case DateMode.month:
        return month != null && year != null ? SmsTimeWindow.month(year!, month!) : SmsTimeWindow.preset(SmsWindowKind.allTime);
      case DateMode.range:
        final start = from.isEmpty ? null : day(from);
        final endDay = to.isEmpty ? null : day(to);
        return SmsTimeWindow.between(start, endDay == null ? null : DateTime(endDay.year, endDay.month, endDay.day + 1));
    }
  }

  /// 'Last 1 Month (18 Sep 2026 – 18 Oct 2026)', 'September 2025', 'Since 1 Sep 2026', or 'All time'.
  String describeDate(DateTime today) {
    final fmt = DateFormat('d MMM yyyy');
    String show(String iso) => fmt.format(DateTime.parse(iso));
    switch (dateMode) {
      case DateMode.all:
        return 'All time';
      case DateMode.last1:
      case DateMode.last2:
        final start = monthsBefore(today, dateMode == DateMode.last1 ? 1 : 2);
        return '${dateModeLabel(dateMode)} (${fmt.format(start)} – ${fmt.format(today)})';
      case DateMode.month:
        return month != null && year != null ? DateFormat('MMMM yyyy').format(DateTime(year!, month!)) : 'Specific month';
      case DateMode.range:
        if (from.isNotEmpty && to.isNotEmpty) return '${show(from)} – ${show(to)}';
        if (from.isNotEmpty) return 'Since ${show(from)}';
        if (to.isNotEmpty) return 'Until ${show(to)}';
        return 'All time';
    }
  }

  /// The active criteria as short labels; the date is always first so the scope is explicit.
  List<String> chips(DateTime today) => [
        describeDate(today),
        if (merchant.trim().isNotEmpty) 'Merchant contains “${merchant.trim()}”',
        if (type != 'All') 'Type: $type',
        if (category != 'All') 'Category: $category',
        if (source != 'All') 'Source: $source',
        if (account.trim().isNotEmpty) 'Account ••${_digits(account)}',
        if (minAmount.trim().isNotEmpty && maxAmount.trim().isNotEmpty)
          '₹${minAmount.trim()} – ₹${maxAmount.trim()}'
        else if (minAmount.trim().isNotEmpty)
          'At least ₹${minAmount.trim()}'
        else if (maxAmount.trim().isNotEmpty)
          'At most ₹${maxAmount.trim()}',
      ];
}
