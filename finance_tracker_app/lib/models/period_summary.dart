/// Credit / debit / net totals for a period: a month in the transactions list, or the SMS window just imported.
///
/// Matches the server's `period_summary` / bulk-import `summary` JSON. Definitions are the same on the
/// website: debit = spend (debit + bill), credit = income, net = credit - debit, and investments
/// (IPO / SIP) are tracked separately so they do not distort net. Import batches are added together.
class PeriodSummary {
  final double credit;
  final double debit;
  final double invested;
  final int creditCount;
  final int debitCount;
  final int investedCount;

  /// Part of [debit] / [credit] that the Home dashboard does not count as spending or income: payments to
  /// yourself and credit-card bill payments. Lets this list and Home be reconciled number for number.
  final double excludedDebit;
  final double excludedCredit;
  final int excludedCount;

  /// The user counts credit cards when the bill is paid, so what Home leaves out is card purchases
  /// (rather than card-bill payments).
  final bool cardsAtPayment;

  const PeriodSummary({
    this.cardsAtPayment = false,
    this.credit = 0,
    this.debit = 0,
    this.invested = 0,
    this.creditCount = 0,
    this.debitCount = 0,
    this.investedCount = 0,
    this.excludedDebit = 0,
    this.excludedCredit = 0,
    this.excludedCount = 0,
  });

  static const PeriodSummary empty = PeriodSummary();

  factory PeriodSummary.fromJson(Object? json) {
    if (json is! Map) return empty;
    double d(String k) => (json[k] as num?)?.toDouble() ?? 0;
    int i(String k) => (json[k] as num?)?.toInt() ?? 0;
    final out = json['excluded_from_home'];
    final excluded = out is Map ? out : const {};
    return PeriodSummary(
      cardsAtPayment: json['cards_counted'] == 'at_payment',
      excludedDebit: (excluded['debit'] as num?)?.toDouble() ?? 0,
      excludedCredit: (excluded['credit'] as num?)?.toDouble() ?? 0,
      excludedCount: (excluded['count'] as num?)?.toInt() ?? 0,
      credit: d('total_credit'),
      debit: d('total_debit'),
      invested: d('total_invested'),
      creditCount: i('credit_count'),
      debitCount: i('debit_count'),
      investedCount: i('invested_count'),
    );
  }

  double get net => credit - debit;

  int get count => creditCount + debitCount + investedCount;

  PeriodSummary operator +(PeriodSummary other) => PeriodSummary(
        cardsAtPayment: cardsAtPayment || other.cardsAtPayment,
        credit: credit + other.credit,
        debit: debit + other.debit,
        invested: invested + other.invested,
        creditCount: creditCount + other.creditCount,
        debitCount: debitCount + other.debitCount,
        investedCount: investedCount + other.investedCount,
        excludedDebit: excludedDebit + other.excludedDebit,
        excludedCredit: excludedCredit + other.excludedCredit,
        excludedCount: excludedCount + other.excludedCount,
      );
}
