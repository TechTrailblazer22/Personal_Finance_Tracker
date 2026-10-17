/// Credit / debit / net totals for the SMS found in an import window (e.g. September 2026).
///
/// The server computes these per upload batch from every distinct payment it recognised
/// (already-stored ones included, so re-importing a window shows the same figures); the app
/// adds the batches together. Definitions match the website: debit = spend (debit + bill),
/// credit = income, net = credit - debit, and investments (IPO / SIP) are shown separately.
class SmsImportSummary {
  final double credit;
  final double debit;
  final double invested;
  final int creditCount;
  final int debitCount;
  final int investedCount;

  const SmsImportSummary({
    this.credit = 0,
    this.debit = 0,
    this.invested = 0,
    this.creditCount = 0,
    this.debitCount = 0,
    this.investedCount = 0,
  });

  static const SmsImportSummary empty = SmsImportSummary();

  factory SmsImportSummary.fromJson(Object? json) {
    if (json is! Map) return empty;
    double d(String k) => (json[k] as num?)?.toDouble() ?? 0;
    int i(String k) => (json[k] as num?)?.toInt() ?? 0;
    return SmsImportSummary(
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

  SmsImportSummary operator +(SmsImportSummary other) => SmsImportSummary(
        credit: credit + other.credit,
        debit: debit + other.debit,
        invested: invested + other.invested,
        creditCount: creditCount + other.creditCount,
        debitCount: debitCount + other.debitCount,
        investedCount: investedCount + other.investedCount,
      );
}
