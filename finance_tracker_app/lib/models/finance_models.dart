import 'period_summary.dart';
import 'sms_time_window.dart';

/// The signed-in account, as returned by the login / register endpoints.
class SessionUser {
  final String sub;
  final String email;
  final String name;

  const SessionUser({required this.sub, required this.email, required this.name});

  factory SessionUser.fromJson(Map<String, dynamic> json) {
    final email = (json['email'] ?? '').toString();
    final name = (json['name'] ?? '').toString();
    return SessionUser(
      sub: (json['sub'] ?? '').toString(),
      email: email,
      name: name.isNotEmpty ? name : (email.contains('@') ? email.split('@').first : 'You'),
    );
  }

  Map<String, dynamic> toJson() => {'sub': sub, 'email': email, 'name': name};
}

class AuthResult {
  final String token;
  final SessionUser user;

  /// Google sign-in took over an account whose password could not be trusted (it was never verified):
  /// the person should set a new one with "Forgot password" if they want to use it again.
  final bool passwordRemoved;

  const AuthResult(this.token, this.user, {this.passwordRemoved = false});
}

/// What the server offers at sign-in (never a secret).
class AuthConfig {
  final bool googleEnabled;

  /// The web OAuth client id; the app passes it to Google as the server client id to get an ID token.
  final String googleClientId;
  final bool passwordResetAvailable;
  final int minPasswordLength;

  const AuthConfig({
    this.googleEnabled = false,
    this.googleClientId = '',
    this.passwordResetAvailable = true,
    this.minPasswordLength = 8,
  });

  factory AuthConfig.fromJson(Map<String, dynamic> j) => AuthConfig(
        googleEnabled: j['googleEnabled'] == true && (j['googleClientId'] ?? '').toString().isNotEmpty,
        googleClientId: (j['googleClientId'] ?? '').toString(),
        passwordResetAvailable: j['passwordResetAvailable'] != false,
        minPasswordLength: (j['minPasswordLength'] as num?)?.toInt() ?? 8,
      );
}

/// The website asking this phone to check its messages for a period.
class PhoneSyncRequest {
  const PhoneSyncRequest({required this.id, this.start, this.endInclusive});

  final int id;

  /// First day to check, or null for "from the beginning".
  final DateTime? start;

  /// Last day to check (included), or null for "up to now".
  final DateTime? endInclusive;

  static DateTime? _day(Object? raw) {
    final text = raw?.toString() ?? '';
    return text.length >= 10 ? DateTime.tryParse(text.substring(0, 10)) : null;
  }

  factory PhoneSyncRequest.fromJson(Map<String, dynamic> j) => PhoneSyncRequest(
        id: (j['id'] as num).toInt(),
        start: _day(j['start_date']),
        endInclusive: _day(j['end_date']),
      );

  /// The messages to read: [start] up to the end of [endInclusive].
  SmsTimeWindow get window {
    final last = endInclusive;
    final end = last == null ? null : DateTime(last.year, last.month, last.day + 1);
    // A reversed range cannot come from the website, but never let a bad request crash the poller
    return (start != null && end != null && !end.isAfter(start!)) ? SmsTimeWindow.between(start, null) : SmsTimeWindow.between(start, end);
  }
}

/// One row of the transaction ledger.
class TxnItem {
  final int id;
  final String date; // as stored
  final String displayDate; // YYYY-MM-DD in Indian time
  final String? time; // HH:MM, null for date-only sources
  final double amount;
  final String type; // debit | credit | bill | investment
  final String merchant;
  final String category;
  final String accountLast4;
  final String sourceBadge;
  final String upiRef;

  /// Made on a credit card. When the user counts cards at bill payment, such rows are left out of spending.
  final bool isCard;

  const TxnItem({
    required this.id,
    required this.date,
    required this.displayDate,
    required this.time,
    required this.amount,
    required this.type,
    required this.merchant,
    required this.category,
    required this.accountLast4,
    required this.sourceBadge,
    required this.upiRef,
    this.isCard = false,
  });

  bool get isCredit => type == 'credit';

  factory TxnItem.fromJson(Map<String, dynamic> j) => TxnItem(
        id: (j['id'] as num).toInt(),
        date: (j['date'] ?? '').toString(),
        displayDate: (j['display_date'] ?? j['date'] ?? '').toString(),
        time: j['time']?.toString(),
        amount: (j['amount'] as num?)?.toDouble() ?? 0,
        type: (j['type'] ?? 'debit').toString(),
        merchant: (j['merchant'] ?? '').toString(),
        category: (j['category'] ?? 'Other').toString(),
        accountLast4: (j['account_last4'] ?? '----').toString(),
        sourceBadge: (j['source_badge'] ?? '').toString(),
        upiRef: (j['upi_ref'] ?? '----').toString(),
        isCard: j['is_card'] == true,
      );

  TxnItem withCategory(String category) => _copy(category: category, isCard: isCard);

  TxnItem withCard(bool isCard) => _copy(category: category, isCard: isCard);

  TxnItem _copy({required String category, required bool isCard}) => TxnItem(
        id: id,
        date: date,
        displayDate: displayDate,
        time: time,
        amount: amount,
        type: type,
        merchant: merchant,
        category: category,
        accountLast4: accountLast4,
        sourceBadge: sourceBadge,
        upiRef: upiRef,
        isCard: isCard,
      );
}

/// Filters for the ledger; empty / 'All' values are omitted from the request.
class TxnQuery {
  final String q;
  final String category;
  final String type;
  final String source;
  final String month; // YYYY-MM or 'All'

  /// Exact payee name (case-insensitive on the server); '' means any payee.
  final String payee;

  /// Custom duration, inclusive, as YYYY-MM-DD; '' means open-ended.
  final String startDate;
  final String endDate;

  /// Part of a merchant name (case-insensitive); '' means any merchant.
  final String merchant;

  /// Inclusive amount bounds as typed ('' = no bound); account is the card / account's last 4 digits.
  final String minAmount;
  final String maxAmount;
  final String account;

  final int limit;
  final int offset;

  const TxnQuery({
    this.q = '',
    this.category = 'All',
    this.type = 'All',
    this.source = 'All',
    this.month = 'All',
    this.payee = '',
    this.startDate = '',
    this.endDate = '',
    this.merchant = '',
    this.minAmount = '',
    this.maxAmount = '',
    this.account = '',
    this.limit = 50,
    this.offset = 0,
  });

  TxnQuery copyWith({
    String? q,
    String? category,
    String? type,
    String? source,
    String? month,
    String? payee,
    String? startDate,
    String? endDate,
    String? merchant,
    String? minAmount,
    String? maxAmount,
    String? account,
    int? limit,
    int? offset,
  }) =>
      TxnQuery(
        q: q ?? this.q,
        category: category ?? this.category,
        type: type ?? this.type,
        source: source ?? this.source,
        month: month ?? this.month,
        payee: payee ?? this.payee,
        startDate: startDate ?? this.startDate,
        endDate: endDate ?? this.endDate,
        merchant: merchant ?? this.merchant,
        minAmount: minAmount ?? this.minAmount,
        maxAmount: maxAmount ?? this.maxAmount,
        account: account ?? this.account,
        limit: limit ?? this.limit,
        offset: offset ?? this.offset,
      );

  bool get hasFilters =>
      q.isNotEmpty ||
      category != 'All' ||
      type != 'All' ||
      source != 'All' ||
      merchant.isNotEmpty ||
      minAmount.isNotEmpty ||
      maxAmount.isNotEmpty ||
      account.isNotEmpty;

  bool get hasRange => startDate.isNotEmpty || endDate.isNotEmpty;

  Map<String, String> toParams() => {
        if (q.trim().isNotEmpty) 'q': q.trim(),
        if (category != 'All') 'category': category,
        if (type != 'All') 'type': type,
        if (source != 'All') 'source': source,
        if (month != 'All') 'month': month,
        if (payee.trim().isNotEmpty) 'payee': payee.trim(),
        if (startDate.isNotEmpty) 'start_date': startDate,
        if (endDate.isNotEmpty) 'end_date': endDate,
        if (merchant.trim().isNotEmpty) 'merchant': merchant.trim(),
        if (minAmount.trim().isNotEmpty) 'min_amount': minAmount.trim(),
        if (maxAmount.trim().isNotEmpty) 'max_amount': maxAmount.trim(),
        if (account.trim().isNotEmpty) 'account': account.trim(),
        'limit': '$limit',
        'offset': '$offset',
      };
}

/// One entry in the payee search dropdown.
class PayeeSuggestion {
  final String name;
  final int count;
  final double totalDebit;
  final double totalCredit;
  final String lastDate;

  const PayeeSuggestion({
    required this.name,
    required this.count,
    required this.totalDebit,
    required this.totalCredit,
    required this.lastDate,
  });

  factory PayeeSuggestion.fromJson(Map<String, dynamic> j) => PayeeSuggestion(
        name: (j['name'] ?? '').toString(),
        count: (j['count'] as num?)?.toInt() ?? 0,
        totalDebit: (j['total_debit'] as num?)?.toDouble() ?? 0,
        totalCredit: (j['total_credit'] as num?)?.toDouble() ?? 0,
        lastDate: (j['last_date'] ?? '').toString(),
      );
}

class PayeeSearchResult {
  final List<PayeeSuggestion> items;

  /// How many payees matched in all (more than [items] when the list was capped).
  final int total;

  const PayeeSearchResult({required this.items, required this.total});

  factory PayeeSearchResult.fromJson(Map<String, dynamic> j) => PayeeSearchResult(
        items: ((j['items'] as List?) ?? const [])
            .whereType<Map>()
            .map((e) => PayeeSuggestion.fromJson(Map<String, dynamic>.from(e)))
            .toList(),
        total: (j['total'] as num?)?.toInt() ?? 0,
      );
}

class TransactionPage {
  final List<TxnItem> items;
  final int total;
  final List<String> categories;
  final PeriodSummary summary;

  const TransactionPage({
    required this.items,
    required this.total,
    required this.categories,
    required this.summary,
  });

  factory TransactionPage.fromJson(Map<String, dynamic> j) => TransactionPage(
        items: ((j['items'] as List?) ?? const [])
            .whereType<Map>()
            .map((e) => TxnItem.fromJson(Map<String, dynamic>.from(e)))
            .toList(),
        total: (j['total'] as num?)?.toInt() ?? 0,
        categories: ((j['categories'] as List?) ?? const []).map((e) => e.toString()).toList(),
        summary: PeriodSummary.fromJson(j['period_summary']),
      );
}

/// A transaction entered by hand (cash, ATM, anything the phone cannot see).
class ManualTxn {
  final String date; // YYYY-MM-DD
  final double amount;
  final String merchant;
  final String type; // debit | credit
  final String category;
  final String? note;

  const ManualTxn({
    required this.date,
    required this.amount,
    required this.merchant,
    required this.type,
    this.category = 'Other',
    this.note,
  });

  Map<String, dynamic> toJson() => {
        'date': date,
        'amount': amount,
        'merchant': merchant,
        'type': type,
        'category': category,
        if (note != null && note!.isNotEmpty) 'note': note,
      };
}

class BillItem {
  final int id;
  final String billerName;
  final double amountDue;
  final double? minimumDue;
  final String dueDate;
  final String status; // pending | paid | overdue

  const BillItem({
    required this.id,
    required this.billerName,
    required this.amountDue,
    required this.minimumDue,
    required this.dueDate,
    required this.status,
  });

  bool get isPaid => status == 'paid';

  factory BillItem.fromJson(Map<String, dynamic> j) => BillItem(
        id: (j['id'] as num).toInt(),
        billerName: (j['biller_name'] ?? '').toString(),
        amountDue: (j['amount_due'] as num?)?.toDouble() ?? 0,
        minimumDue: (j['minimum_due'] as num?)?.toDouble(),
        dueDate: (j['due_date'] ?? '').toString(),
        status: (j['status'] ?? 'pending').toString(),
      );
}

class BillsPage {
  final List<BillItem> items;
  final int pendingCount;
  final double pendingAmount;

  const BillsPage({required this.items, required this.pendingCount, required this.pendingAmount});

  factory BillsPage.fromJson(Map<String, dynamic> j) => BillsPage(
        items: ((j['items'] as List?) ?? const [])
            .whereType<Map>()
            .map((e) => BillItem.fromJson(Map<String, dynamic>.from(e)))
            .toList(),
        pendingCount: (j['pending_count'] as num?)?.toInt() ?? 0,
        pendingAmount: (j['pending_amount'] as num?)?.toDouble() ?? 0,
      );
}

class SubscriptionItem {
  final int id;
  final String merchant;
  final double amount;
  final String frequency;
  final String nextExpectedDate;
  final bool priceHike;
  final double? previousAmount;
  final bool isActive;

  const SubscriptionItem({
    required this.id,
    required this.merchant,
    required this.amount,
    required this.frequency,
    required this.nextExpectedDate,
    required this.priceHike,
    required this.previousAmount,
    required this.isActive,
  });

  factory SubscriptionItem.fromJson(Map<String, dynamic> j) => SubscriptionItem(
        id: (j['id'] as num).toInt(),
        merchant: (j['merchant'] ?? '').toString(),
        amount: (j['amount'] as num?)?.toDouble() ?? 0,
        frequency: (j['frequency'] ?? 'monthly').toString(),
        nextExpectedDate: (j['next_expected_date'] ?? '').toString(),
        priceHike: j['price_hike_detected'] == true,
        previousAmount: (j['previous_amount'] as num?)?.toDouble(),
        isActive: j['is_active'] != false,
      );
}

class SubscriptionsPage {
  final List<SubscriptionItem> items;
  final double totalMonthly;

  const SubscriptionsPage({required this.items, required this.totalMonthly});

  factory SubscriptionsPage.fromJson(Map<String, dynamic> j) => SubscriptionsPage(
        items: ((j['items'] as List?) ?? const [])
            .whereType<Map>()
            .map((e) => SubscriptionItem.fromJson(Map<String, dynamic>.from(e)))
            .toList(),
        totalMonthly: (j['total_monthly'] as num?)?.toDouble() ?? 0,
      );
}
