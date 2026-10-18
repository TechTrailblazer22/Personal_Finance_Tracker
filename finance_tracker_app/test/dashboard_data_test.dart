import 'package:finance_tracker_app/models/dashboard_data.dart';
import 'package:flutter_test/flutter_test.dart';

import 'test_support.dart';

void main() {
  test('parses every section of the server response', () {
    final d = sampleDashboard();

    expect(d.month.label, 'October 2026');
    expect([d.month.flow.credit, d.month.flow.debit, d.month.flow.net], [50000, 20750, 29250]);
    expect(d.month.flow.savingsRate, 58.5);
    expect(d.month.versusLast.debitPct, 2.5);
    expect(d.month.versusLast.basis, 'first 18 days of September');
    expect([d.ytd.flow.credit, d.ytd.flow.debit, d.ytd.flow.net], [95000, 41999, 53001]);
    expect(d.ytd.label, 'Jan – Oct 2026');
    expect([d.investments.ytd.sip, d.investments.ytd.ipo, d.investments.ytd.total], [10000, 14586, 26586]);
    expect(d.investments.allocation.map((a) => a.kind), ['sip', 'ipo', 'other']);
    expect(d.trend.length, 12);
    expect(d.trend.last.shortLabel, 'Oct');
    expect(d.trend[3].hasData, isFalse);
    expect(d.categories.first.category, 'Rent');
    expect(d.largestDebits.first.merchant, 'Landlord');
    expect(d.bills.first.state, 'overdue');
    expect(d.bills.first.daysLeft, -3);
    expect(d.alerts.single.severity, 'high');
    expect(d.excluded.total, 14500);
    expect(d.unavailable.map((u) => u.key), ['balance', 'budget', 'investment_performance']);
    expect(d.hasTransactions, isTrue);
    expect(d.hasMonthData, isTrue);
  });

  test('a brand-new account has zeros and no savings rate, never invented numbers', () {
    final d = emptyDashboard();
    expect(d.hasTransactions, isFalse);
    expect(d.hasMonthData, isFalse);
    expect(d.month.flow.savingsRate, isNull);
    expect(d.month.flow.net, 0);
    expect(d.investments.allocation, isEmpty);
    expect(d.recent, isEmpty);
  });

  test('missing or null fields fall back to safe values instead of crashing', () {
    final d = DashboardData.fromJson({});
    expect(d.month.flow.credit, 0);
    expect(d.month.versusLast.debitPct, isNull);
    expect(d.trend, isEmpty);
    expect(d.hasTransactions, isFalse);
    expect(d.unavailable, isEmpty);
  });

  test('integer and decimal JSON numbers are both accepted', () {
    final d = sampleDashboard(override: {
      'ytd': {'credit': 100, 'debit': 40.5, 'net': 59.5, 'savings_rate': 59, 'credit_count': 1, 'debit_count': 2, 'label': 'Jan – Oct 2026'},
    });
    expect(d.ytd.flow.credit, 100.0);
    expect(d.ytd.flow.debit, 40.5);
    expect(d.ytd.flow.savingsRate, 59.0);
  });
}
