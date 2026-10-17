import 'package:finance_tracker_app/models/sms_time_window.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final now = DateTime(2026, 10, 17, 15, 30);

  group('presets', () {
    test('1 week starts 7 days back at midnight and is open-ended', () {
      final w = SmsTimeWindow.preset(SmsWindowKind.lastWeek, now: now);
      expect(w.start, DateTime(2026, 10, 10));
      expect(w.end, isNull);
      expect(w.untilMs, 0);
    });

    test('1 month / 3 months / 6 months / 1 year', () {
      expect(SmsTimeWindow.preset(SmsWindowKind.lastMonth, now: now).start, DateTime(2026, 9, 17));
      expect(SmsTimeWindow.preset(SmsWindowKind.last3Months, now: now).start, DateTime(2026, 7, 17));
      expect(SmsTimeWindow.preset(SmsWindowKind.last6Months, now: now).start, DateTime(2026, 4, 17));
      expect(SmsTimeWindow.preset(SmsWindowKind.lastYear, now: now).start, DateTime(2025, 10, 17));
    });

    test('month arithmetic crosses years and clamps the day', () {
      expect(SmsTimeWindow.monthsAgo(DateTime(2026, 1, 15), 2), DateTime(2025, 11, 15));
      expect(SmsTimeWindow.monthsAgo(DateTime(2026, 3, 31), 1), DateTime(2026, 2, 28));
      expect(SmsTimeWindow.monthsAgo(DateTime(2024, 3, 31), 1), DateTime(2024, 2, 29));
    });

    test('all time has no bounds', () {
      final w = SmsTimeWindow.preset(SmsWindowKind.allTime, now: now);
      expect([w.sinceMs, w.untilMs], [0, 0]);
      expect(w.contains(DateTime(2001, 1, 1)), isTrue);
    });

    test('month and custom cannot be built as presets', () {
      expect(() => SmsTimeWindow.preset(SmsWindowKind.month), throwsArgumentError);
      expect(() => SmsTimeWindow.preset(SmsWindowKind.custom), throwsArgumentError);
    });
  });

  group('specific month', () {
    test('October covers 1 Oct up to but excluding 1 Nov', () {
      final w = SmsTimeWindow.month(2026, 10);
      expect(w.contains(DateTime(2026, 10, 1)), isTrue);
      expect(w.contains(DateTime(2026, 10, 31, 23, 59, 59)), isTrue);
      expect(w.contains(DateTime(2026, 9, 30, 23, 59, 59)), isFalse);
      expect(w.contains(DateTime(2026, 11, 1)), isFalse);
      expect(w.label, 'October 2026');
    });

    test('December rolls into the next year', () {
      final w = SmsTimeWindow.month(2026, 12);
      expect(w.end, DateTime(2027, 1, 1));
      expect(w.contains(DateTime(2026, 12, 31, 23, 59)), isTrue);
    });

    test('recentMonths lists newest first across a year boundary', () {
      final months = SmsTimeWindow.recentMonths(DateTime(2026, 2, 10), count: 4);
      expect(months, [DateTime(2026, 2, 1), DateTime(2026, 1, 1), DateTime(2025, 12, 1), DateTime(2025, 11, 1)]);
    });
  });

  group('custom range', () {
    test('includes the whole last day', () {
      final w = SmsTimeWindow.custom(DateTime(2026, 9, 5, 14), DateTime(2026, 9, 20, 9));
      expect(w.start, DateTime(2026, 9, 5));
      expect(w.contains(DateTime(2026, 9, 20, 23, 59)), isTrue);
      expect(w.contains(DateTime(2026, 9, 21)), isFalse);
      expect(w.contains(DateTime(2026, 9, 4, 23, 59)), isFalse);
    });

    test('single day range is valid, reversed range is rejected', () {
      expect(SmsTimeWindow.custom(DateTime(2026, 9, 5), DateTime(2026, 9, 5)).end, DateTime(2026, 9, 6));
      expect(() => SmsTimeWindow.custom(DateTime(2026, 9, 6), DateTime(2026, 9, 5)), throwsArgumentError);
    });
  });

  test('millisecond bounds match the DateTime bounds', () {
    final w = SmsTimeWindow.month(2026, 10);
    expect(w.sinceMs, DateTime(2026, 10, 1).millisecondsSinceEpoch);
    expect(w.untilMs, DateTime(2026, 11, 1).millisecondsSinceEpoch);
  });
}
