import 'package:finance_tracker_app/models/sms_import_summary.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('parses the server summary', () {
    final s = SmsImportSummary.fromJson({
      'total_credit': 5000.0,
      'total_debit': 750,
      'total_invested': 14586.0,
      'credit_count': 1,
      'debit_count': 2,
      'invested_count': 1,
    });
    expect(s.credit, 5000.0);
    expect(s.debit, 750.0);
    expect(s.net, 4250.0);
    expect(s.invested, 14586.0);
    expect(s.count, 4);
  });

  test('net is negative when spending exceeds income', () {
    final s = SmsImportSummary.fromJson({'total_credit': 100, 'total_debit': 350.5});
    expect(s.net, -250.5);
  });

  test('batches add up', () {
    final a = SmsImportSummary.fromJson({'total_credit': 1000, 'credit_count': 1, 'total_debit': 200, 'debit_count': 1});
    final b = SmsImportSummary.fromJson({'total_credit': 500, 'credit_count': 2, 'total_debit': 50, 'debit_count': 1});
    final total = a + b;
    expect((total.credit, total.debit, total.net), (1500.0, 250.0, 1250.0));
    expect((total.creditCount, total.debitCount), (3, 2));
  });

  test('missing or malformed summaries are treated as empty', () {
    for (final bad in [null, 'x', 42, <String, dynamic>{}]) {
      final s = SmsImportSummary.fromJson(bad);
      expect((s.credit, s.debit, s.net, s.count), (0.0, 0.0, 0.0, 0));
    }
  });
}
