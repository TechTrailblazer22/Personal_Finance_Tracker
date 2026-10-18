import 'package:finance_tracker_app/models/finance_models.dart';
import 'package:finance_tracker_app/models/search_filters.dart';
import 'package:flutter_test/flutter_test.dart';

// Mirrors frontend/src/utils/searchFilters.test.js: the website and the app must agree on every case.
final today = DateTime(2026, 10, 18);

void main() {
  group('dates', () {
    test('are formatted as local calendar days', () {
      expect(isoDay(DateTime(2026, 1, 1, 0, 5)), '2026-01-01');
      expect(isoDay(DateTime(2026, 12, 31, 23, 55)), '2026-12-31');
    });

    test('rolling windows start on the same day-of-month, clamped for short months', () {
      expect(isoDay(monthsBefore(today, 1)), '2026-09-18');
      expect(isoDay(monthsBefore(today, 2)), '2026-08-18');
      expect(isoDay(monthsBefore(DateTime(2026, 3, 31), 1)), '2026-02-28');
      expect(isoDay(monthsBefore(DateTime(2024, 3, 31), 1)), '2024-02-29');
      expect(isoDay(monthsBefore(DateTime(2026, 1, 15), 2)), '2025-11-15');
    });
  });

  group('toQuery', () {
    test('Last 1 Month and Last 2 Months become inclusive start / end dates', () {
      final one = const SearchFilters(dateMode: DateMode.last1).toQuery(today);
      expect([one.startDate, one.endDate, one.month], ['2026-09-18', '2026-10-18', 'All']);
      final two = const SearchFilters(dateMode: DateMode.last2).toQuery(today);
      expect([two.startDate, two.endDate], ['2026-08-18', '2026-10-18']);
    });

    test('a specific month needs month and year, and can be historical', () {
      expect(const SearchFilters(dateMode: DateMode.month, month: 9, year: 2025).toQuery(today).month, '2025-09');
      expect(const SearchFilters(dateMode: DateMode.month, month: 12, year: 2024).toQuery(today).month, '2024-12');
      expect(SearchFilters.forMonth('2026-03').toQuery(today).month, '2026-03');
    });

    test('custom ranges may leave one end open', () {
      final both = const SearchFilters(dateMode: DateMode.range, from: '2026-09-01', to: '2026-09-30').toQuery(today);
      expect([both.startDate, both.endDate, both.month], ['2026-09-01', '2026-09-30', 'All']);
      final open = const SearchFilters(dateMode: DateMode.range, from: '2026-09-01').toQuery(today);
      expect([open.startDate, open.endDate], ['2026-09-01', '']);
    });

    test('every criterion is sent together', () {
      final q = const SearchFilters(
        dateMode: DateMode.last1,
        merchant: '  swiggy ',
        type: 'debit',
        category: 'Food',
        source: 'sms',
        account: 'XX1234',
        minAmount: '200',
        maxAmount: '1500',
      ).toQuery(today);
      expect(q.toParams(), {
        'category': 'Food',
        'type': 'debit',
        'source': 'sms',
        'start_date': '2026-09-18',
        'end_date': '2026-10-18',
        'merchant': 'swiggy',
        'min_amount': '200',
        'max_amount': '1500',
        'account': '1234',
        'limit': '50',
        'offset': '0',
      });
    });

    test('untouched filters send only paging', () {
      expect(SearchFilters.none.toQuery(today).toParams(), {'limit': '50', 'offset': '0'});
    });

    test('settings the form does not edit (payee, page size) are kept', () {
      final q = const SearchFilters(merchant: 'x').toQuery(today, base: const TxnQuery(payee: 'Zomato', limit: 30));
      expect([q.payee, q.limit], ['Zomato', 30]);
    });
  });

  group('validate', () {
    test('a month needs both parts and must not be in the future', () {
      expect(const SearchFilters(dateMode: DateMode.month, year: 2025).validate(today).keys, ['month']);
      expect(const SearchFilters(dateMode: DateMode.month, month: 9).validate(today).keys, ['year']);
      expect(const SearchFilters(dateMode: DateMode.month, month: 11, year: 2026).validate(today)['month'], isNotNull);
      expect(const SearchFilters(dateMode: DateMode.month, month: 1, year: 2027).validate(today)['month'], isNotNull);
      expect(const SearchFilters(dateMode: DateMode.month, month: 10, year: 2026).validate(today), isEmpty);
    });

    test('a custom range: open ends fine; inverted, unreal or empty refused; one day fine', () {
      expect(const SearchFilters(dateMode: DateMode.range, from: '2026-09-01').validate(today), isEmpty);
      expect(const SearchFilters(dateMode: DateMode.range, to: '2026-09-30').validate(today), isEmpty);
      expect(const SearchFilters(dateMode: DateMode.range, from: '2026-09-30', to: '2026-09-01').validate(today)['to'], isNotNull);
      expect(const SearchFilters(dateMode: DateMode.range, from: '2026-02-30').validate(today)['from'], isNotNull);
      expect(const SearchFilters(dateMode: DateMode.range).validate(today)['from'], isNotNull);
      expect(const SearchFilters(dateMode: DateMode.range, from: '2026-09-05', to: '2026-09-05').validate(today), isEmpty);
    });

    test('amount range', () {
      expect(const SearchFilters(minAmount: '0', maxAmount: '0').validate(today), isEmpty);
      expect(const SearchFilters(minAmount: '100', maxAmount: '100').validate(today), isEmpty);
      expect(const SearchFilters(minAmount: '500', maxAmount: '100').validate(today)['maxAmount'], isNotNull);
      expect(const SearchFilters(minAmount: '-5').validate(today)['minAmount'], isNotNull);
      expect(const SearchFilters(maxAmount: 'abc').validate(today)['maxAmount'], isNotNull);
    });

    test('account must be four digits once decoration is removed', () {
      expect(const SearchFilters(account: '1234').validate(today), isEmpty);
      expect(const SearchFilters(account: 'XX 5678').validate(today), isEmpty);
      expect(const SearchFilters(account: '12').validate(today)['account'], isNotNull);
      expect(const SearchFilters(account: '12345').validate(today)['account'], isNotNull);
    });

    test('a date mode other than the selected one never produces errors', () {
      expect(const SearchFilters(dateMode: DateMode.all, from: 'garbage', month: 13).validate(today), isEmpty);
    });
  });

  group('description', () {
    test('the date is always the first chip so the scope is explicit', () {
      expect(SearchFilters.none.chips(today).first, 'All time');
      expect(const SearchFilters(dateMode: DateMode.last1).describeDate(today), 'Last 1 Month (18 Sep 2026 – 18 Oct 2026)');
      expect(const SearchFilters(dateMode: DateMode.month, month: 9, year: 2025).describeDate(today), 'September 2025');
      expect(const SearchFilters(dateMode: DateMode.range, from: '2026-09-01').describeDate(today), 'Since 1 Sep 2026');
      expect(const SearchFilters(dateMode: DateMode.range, to: '2026-09-30').describeDate(today), 'Until 30 Sep 2026');
    });

    test('other criteria add chips', () {
      final chips = const SearchFilters(merchant: 'zomato', minAmount: '100').chips(today);
      expect(chips, ['All time', 'Merchant contains “zomato”', 'At least ₹100']);
      expect(const SearchFilters(minAmount: '100', maxAmount: '500').chips(today).last, '₹100 – ₹500');
    });

    test('active-state and the filter count', () {
      expect(SearchFilters.none.isActive, isFalse);
      expect(const SearchFilters(dateMode: DateMode.last1).isActive, isTrue);
      expect(const SearchFilters(dateMode: DateMode.last1).extraCount, 0); // the date alone is not an "extra" filter
      expect(const SearchFilters(merchant: 'x', type: 'debit', account: '1234').extraCount, 3);
    });

    test('equal filters compare equal (so unchanged searches can be skipped)', () {
      expect(const SearchFilters(merchant: 'a'), const SearchFilters(merchant: 'a'));
      expect(const SearchFilters(merchant: 'a') == const SearchFilters(merchant: 'b'), isFalse);
    });
  });
}
