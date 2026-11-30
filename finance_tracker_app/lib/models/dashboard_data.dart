// What `GET /api/dashboard` returns. Every figure is computed on the server (the website shows the same
// numbers), so the app only formats and lays them out.

double _d(dynamic v) => (v as num?)?.toDouble() ?? 0;
int _i(dynamic v) => (v as num?)?.toInt() ?? 0;
String _s(dynamic v) => (v ?? '').toString();
Map<String, dynamic> _m(dynamic v) => v is Map ? Map<String, dynamic>.from(v) : const {};
List<Map<String, dynamic>> _list(dynamic v) =>
    ((v as List?) ?? const []).whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList();

/// Real credit / debit / net for a period (transfers, card payments and investments already left out).
class CashFlow {
  const CashFlow({
    required this.credit,
    required this.debit,
    required this.net,
    required this.savingsRate,
    required this.creditCount,
    required this.debitCount,
  });

  final double credit;
  final double debit;
  final double net;

  /// Percent of income kept; null when there was no income, so a rate would mean nothing.
  final double? savingsRate;
  final int creditCount;
  final int debitCount;

  bool get hasData => creditCount + debitCount > 0;

  static const empty = CashFlow(credit: 0, debit: 0, net: 0, savingsRate: null, creditCount: 0, debitCount: 0);

  factory CashFlow.fromJson(dynamic json) {
    final j = _m(json);
    return CashFlow(
      credit: _d(j['credit']),
      debit: _d(j['debit']),
      net: _d(j['net']),
      savingsRate: (j['savings_rate'] as num?)?.toDouble(),
      creditCount: _i(j['credit_count']),
      debitCount: _i(j['debit_count']),
    );
  }
}

/// This month compared with the same elapsed days of last month.
class MonthComparison {
  const MonthComparison({
    required this.basis,
    required this.debitPct,
    required this.creditPct,
    required this.netChange,
    required this.previousHasData,
  });

  final String basis; // "first 18 days of September"
  final double? debitPct;
  final double? creditPct;
  final double netChange;
  final bool previousHasData;

  factory MonthComparison.fromJson(dynamic json) {
    final j = _m(json);
    return MonthComparison(
      basis: _s(j['basis']),
      debitPct: (j['debit_pct'] as num?)?.toDouble(),
      creditPct: (j['credit_pct'] as num?)?.toDouble(),
      netChange: _d(j['net_change']),
      previousHasData: j['previous_has_data'] == true,
    );
  }
}

class MonthFlow {
  const MonthFlow({required this.flow, required this.key, required this.label, required this.versusLast});

  final CashFlow flow;
  final String key; // YYYY-MM
  final String label; // October 2026
  final MonthComparison versusLast;

  factory MonthFlow.fromJson(dynamic json) {
    final j = _m(json);
    return MonthFlow(
      flow: CashFlow.fromJson(j),
      key: _s(j['key']),
      label: _s(j['label']),
      versusLast: MonthComparison.fromJson(j['vs_last_month']),
    );
  }
}

class YearFlow {
  const YearFlow({required this.flow, required this.label});

  final CashFlow flow;
  final String label; // Jan – Oct 2026

  factory YearFlow.fromJson(dynamic json) => YearFlow(flow: CashFlow.fromJson(json), label: _s(_m(json)['label']));
}

/// Money invested. SIP and IPO are the two the user asked for; "other" is anything else.
class InvestmentTotals {
  const InvestmentTotals({
    required this.sip,
    required this.ipo,
    required this.other,
    required this.total,
    required this.sipCount,
    required this.ipoCount,
  });

  final double sip;
  final double ipo;
  final double other;
  final double total;
  final int sipCount;
  final int ipoCount;

  static const empty = InvestmentTotals(sip: 0, ipo: 0, other: 0, total: 0, sipCount: 0, ipoCount: 0);

  factory InvestmentTotals.fromJson(dynamic json) {
    final j = _m(json);
    return InvestmentTotals(
      sip: _d(j['sip']),
      ipo: _d(j['ipo']),
      other: _d(j['other']),
      total: _d(j['total']),
      sipCount: _i(j['sip_count']),
      ipoCount: _i(j['ipo_count']),
    );
  }
}

class AllocationSlice {
  const AllocationSlice({required this.kind, required this.label, required this.amount, required this.percentage});

  final String kind; // sip | ipo | other
  final String label;
  final double amount;
  final double percentage;
}

class InvestmentSummary {
  const InvestmentSummary({required this.ytd, required this.month, required this.allocation});

  final InvestmentTotals ytd;
  final InvestmentTotals month;
  final List<AllocationSlice> allocation;

  factory InvestmentSummary.fromJson(dynamic json) {
    final j = _m(json);
    return InvestmentSummary(
      ytd: InvestmentTotals.fromJson(j['ytd']),
      month: InvestmentTotals.fromJson(j['month']),
      allocation: _list(j['allocation'])
          .map((a) => AllocationSlice(kind: _s(a['kind']), label: _s(a['label']), amount: _d(a['amount']), percentage: _d(a['percentage'])))
          .toList(),
    );
  }
}

class TrendMonth {
  const TrendMonth({required this.monthKey, required this.label, required this.flow, required this.hasData});

  final String monthKey;
  final String label; // "Oct 26"
  final CashFlow flow;
  final bool hasData;

  String get shortLabel => label.split(' ').first;
}

class CategorySlice {
  const CategorySlice({required this.category, required this.amount, required this.count, required this.percentage});

  final String category;
  final double amount;
  final int count;
  final double percentage;
}

class DashTxn {
  const DashTxn({required this.id, required this.date, required this.merchant, required this.amount, required this.type, required this.category});

  final int id;
  final String date; // YYYY-MM-DD
  final String merchant;
  final double amount;
  final String type;
  final String category;

  bool get isCredit => type == 'credit';

  factory DashTxn.fromJson(Map<String, dynamic> j) => DashTxn(
        id: _i(j['id']),
        date: _s(j['date']),
        merchant: _s(j['merchant']),
        amount: _d(j['amount']),
        type: _s(j['type']),
        category: _s(j['category']),
      );
}

class DueBill {
  const DueBill({required this.id, required this.name, required this.amount, required this.dueDate, required this.daysLeft, required this.state});

  final int id;
  final String name;
  final double amount;
  final String dueDate;
  final int daysLeft; // negative = overdue
  final String state; // overdue | soon | later
}

class UpcomingSubscription {
  const UpcomingSubscription({required this.name, required this.amount, required this.daysLeft});

  final String name;
  final double amount;
  final int daysLeft;
}

class DashAlert {
  const DashAlert({required this.kind, required this.severity, required this.title, required this.detail});

  final String kind;
  final String severity; // high | medium
  final String title;
  final String detail;
}

class ExcludedMoney {
  const ExcludedMoney({
    required this.total,
    required this.transfers,
    required this.transfersCount,
    required this.cardPayments,
    required this.cardPaymentsCount,
    this.cardPurchases = 0,
    this.cardPurchasesCount = 0,
  });

  final double total;
  final double transfers;
  final int transfersCount;
  final double cardPayments;
  final int cardPaymentsCount;

  /// Purchases made on a credit card, left out when the user counts cards at bill payment.
  final double cardPurchases;
  final int cardPurchasesCount;
}

class UnavailableKpi {
  const UnavailableKpi({required this.key, required this.title, required this.reason});

  final String key;
  final String title;
  final String reason;
}

class DashboardData {
  const DashboardData({
    required this.asOf,
    required this.ytd,
    required this.month,
    required this.investments,
    required this.trend,
    required this.categories,
    required this.largestDebits,
    required this.largestCredits,
    required this.recurringMonthly,
    required this.recurringCount,
    required this.bills,
    required this.subscriptions,
    required this.alerts,
    required this.recent,
    required this.excluded,
    required this.hasTransactions,
    required this.unavailable,
    this.cardsAtPayment = false,
    this.raw = const {},
  });

  /// The user counts credit cards when the bill is paid, not when the card is used.
  final bool cardsAtPayment;

  /// The server's answer as received, kept so a copy can be saved and shown again before the next refresh.
  final Map<String, dynamic> raw;

  final String asOf;
  final YearFlow ytd;
  final MonthFlow month;
  final InvestmentSummary investments;
  final List<TrendMonth> trend;
  final List<CategorySlice> categories;
  final List<DashTxn> largestDebits;
  final List<DashTxn> largestCredits;
  final double recurringMonthly;
  final int recurringCount;
  final List<DueBill> bills;
  final List<UpcomingSubscription> subscriptions;
  final List<DashAlert> alerts;
  final List<DashTxn> recent;
  final ExcludedMoney excluded;
  final bool hasTransactions;
  final List<UnavailableKpi> unavailable;

  bool get hasMonthData => month.flow.hasData;

  factory DashboardData.fromJson(Map<String, dynamic> j) {
    final recurring = _m(j['recurring']);
    final commitments = _m(j['commitments']);
    final largest = _m(j['largest']);
    final excluded = _m(j['excluded']);
    final data = _m(j['data']);

    return DashboardData(
      raw: j,
      asOf: _s(j['as_of']),
      ytd: YearFlow.fromJson(j['ytd']),
      month: MonthFlow.fromJson(j['month']),
      investments: InvestmentSummary.fromJson(j['investments']),
      trend: _list(j['trend'])
          .map((t) => TrendMonth(monthKey: _s(t['month_key']), label: _s(t['label']), flow: CashFlow.fromJson(t), hasData: t['has_data'] == true))
          .toList(),
      categories: _list(j['categories'])
          .map((c) => CategorySlice(category: _s(c['category']), amount: _d(c['amount']), count: _i(c['count']), percentage: _d(c['percentage'])))
          .toList(),
      largestDebits: _list(largest['debits']).map(DashTxn.fromJson).toList(),
      largestCredits: _list(largest['credits']).map(DashTxn.fromJson).toList(),
      recurringMonthly: _d(recurring['monthly_total']),
      recurringCount: _i(recurring['count']),
      bills: _list(commitments['bills'])
          .map((b) => DueBill(id: _i(b['id']), name: _s(b['name']), amount: _d(b['amount']), dueDate: _s(b['due_date']), daysLeft: _i(b['days_left']), state: _s(b['state'])))
          .toList(),
      subscriptions: _list(commitments['subscriptions'])
          .map((s) => UpcomingSubscription(name: _s(s['name']), amount: _d(s['amount']), daysLeft: _i(s['days_left'])))
          .toList(),
      alerts: _list(j['alerts'])
          .map((a) => DashAlert(kind: _s(a['kind']), severity: _s(a['severity']), title: _s(a['title']), detail: _s(a['detail'])))
          .toList(),
      recent: _list(j['recent']).map(DashTxn.fromJson).toList(),
      excluded: ExcludedMoney(
        total: _d(excluded['total']),
        transfers: _d(excluded['transfers']),
        transfersCount: _i(excluded['transfers_count']),
        cardPayments: _d(excluded['card_payments']),
        cardPaymentsCount: _i(excluded['card_payments_count']),
        cardPurchases: _d(excluded['card_purchases']),
        cardPurchasesCount: _i(excluded['card_purchases_count']),
      ),
      cardsAtPayment: j['cards_counted'] == 'at_payment',
      hasTransactions: data['has_transactions'] == true,
      unavailable: _list(j['unavailable'])
          .map((u) => UnavailableKpi(key: _s(u['key']), title: _s(u['title']), reason: _s(u['reason'])))
          .toList(),
    );
  }
}
