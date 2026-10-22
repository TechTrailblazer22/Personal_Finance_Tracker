import 'package:finance_tracker_app/controllers/home_controller.dart' show LoadStatus;
import 'package:finance_tracker_app/controllers/transactions_controller.dart';
import 'package:finance_tracker_app/models/finance_models.dart';
import 'package:finance_tracker_app/models/search_filters.dart';
import 'package:finance_tracker_app/screens/main_shell.dart';
import 'package:finance_tracker_app/screens/transactions_screen.dart';
import 'package:finance_tracker_app/services/app_services.dart';
import 'package:finance_tracker_app/services/finance_api.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'test_support.dart';

final fixedNow = DateTime(2026, 10, 18, 12);

FakeFinanceApi ledger() => FakeFinanceApi(txns: [
      txn(1, 'Salary Co', 50000, type: 'credit', date: '2026-10-01', time: null),
      txn(2, 'Swiggy', 300, date: '2026-10-05', category: 'Food'),
      txn(3, 'Zomato', 450, date: '2026-10-05', time: '21:10', category: 'Food'),
      txn(4, 'Electricity', 800, type: 'bill', date: '2026-10-07', category: 'Bills'),
      txn(5, 'Old shop', 999, date: '2026-09-02'),
      txn(6, 'Sept income', 1200, type: 'credit', date: '2026-09-20'),
    ]);

TransactionsController controllerFor(AppServices s, {String? month, int pageSize = 30}) =>
    TransactionsController(s, initialMonth: month, clock: () => fixedNow, pageSize: pageSize);

AppServices servicesWith(FakeFinanceApi api) {
  resetStorage(secure: signedInSecure(), prefs: signedInPrefs());
  return buildServices(api: api);
}

void phone(WidgetTester tester) {
  tester.view.physicalSize = const Size(1080, 2400);
  tester.view.devicePixelRatio = 2.5;
  addTearDown(tester.view.reset);
}

void main() {
  group('TransactionsController', () {
    test('opens on the current month with server-computed totals', () async {
      final c = controllerFor(servicesWith(ledger()));
      await c.refresh();

      expect(c.query.month, '2026-10');
      expect(c.status, LoadStatus.ready);
      expect(c.items.map((t) => t.merchant), ['Electricity', 'Swiggy', 'Zomato', 'Salary Co']);
      expect(c.summary.credit, 50000);
      expect(c.summary.debit, 1550); // debit + bill
      expect(c.summary.net, 48450);
    });

    test('totals cover every match even when only the first page is loaded, and paging completes the list', () async {
      final api = FakeFinanceApi(txns: [for (var i = 1; i <= 70; i++) txn(i, 'Shop $i', 10, date: '2026-10-${(i % 28 + 1).toString().padLeft(2, '0')}')]);
      final c = controllerFor(servicesWith(api), pageSize: 30);

      await c.refresh();
      expect(c.items.length, 30);
      expect(c.total, 70);
      expect(c.summary.debit, 700); // all 70, not just the 30 shown
      expect(c.hasMore, isTrue);

      await c.loadMore();
      expect(c.items.length, 60);
      await c.loadMore();
      expect(c.items.length, 70);
      expect(c.hasMore, isFalse);
      await c.loadMore(); // nothing left: no further request
      expect(api.queries.length, 3);
    });

    test('switching month shows that month only', () async {
      final c = controllerFor(servicesWith(ledger()));
      await c.refresh();
      c.setMonth('2026-09');
      await pumpEventQueue();

      expect(c.items.map((t) => t.merchant), ['Sept income', 'Old shop']);
      expect(c.summary.credit, 1200);
      expect(c.summary.debit, 999);
    });

    test('a slow answer for the old month never overwrites the new one', () async {
      final api = ledger();
      var n = 0;
      api.delay = (call) => call == 'transactions' && n++ == 0 ? const Duration(milliseconds: 80) : const Duration(milliseconds: 5);
      final c = controllerFor(servicesWith(api));

      final slowOctober = c.refresh(); // first request: slow
      c.setMonth('2026-09'); // second request: fast
      await Future.wait([slowOctober, Future<void>.delayed(const Duration(milliseconds: 150))]);

      expect(c.query.month, '2026-09');
      expect(c.items.map((t) => t.merchant), ['Sept income', 'Old shop']);
    });

    test('type and category filters narrow the list and the totals, and clear returns to everything', () async {
      final c = controllerFor(servicesWith(ledger()));
      await c.refresh();

      c.setType('credit');
      await pumpEventQueue();
      expect(c.items.map((t) => t.merchant), ['Salary Co']);
      expect(c.summary.debit, 0);

      c.clearFilters();
      await pumpEventQueue();
      expect(c.filters, SearchFilters.none);
      expect(c.query.month, 'All');
      expect(c.total, 6); // all time, nothing else

      c.setCategory('Food');
      await pumpEventQueue();
      expect(c.items.map((t) => t.merchant), ['Swiggy', 'Zomato']);
      expect(c.filtersActive, isTrue);
    });

    group('searching with every criterion at once', () {
      test('merchant is a partial, case-insensitive match combined with the date', () async {
        final c = controllerFor(servicesWith(ledger()));
        await c.refresh();

        expect(c.applyFilters(SearchFilters.forMonth('2026-10').copyWith(merchant: '  ZOM ')), isTrue);
        await pumpEventQueue();
        expect(c.items.single.merchant, 'Zomato');
        expect(c.query.merchant, 'ZOM');
        expect(c.query.month, '2026-10');

        // same text, another month: nothing, because the date still applies
        expect(c.applyFilters(SearchFilters.forMonth('2026-09').copyWith(merchant: 'zom')), isTrue);
        await pumpEventQueue();
        expect(c.items, isEmpty);
        expect(c.total, 0);
        expect(c.summary.debit, 0);
      });

      test('Last 1 Month is a rolling window ending today, Last 2 Months reaches further back', () async {
        final api = ledger();
        final c = controllerFor(servicesWith(api)); // today is 18 Oct 2026
        await c.refresh();

        c.applyFilters(const SearchFilters(dateMode: DateMode.last1));
        await pumpEventQueue();
        expect(api.queries.last.startDate, '2026-09-18');
        expect(api.queries.last.endDate, '2026-10-18');
        expect(api.queries.last.month, 'All');
        expect(c.items.map((t) => t.merchant), ['Electricity', 'Swiggy', 'Zomato', 'Salary Co', 'Sept income']); // Sept 2 is before the window

        c.applyFilters(const SearchFilters(dateMode: DateMode.last2));
        await pumpEventQueue();
        expect(api.queries.last.startDate, '2026-08-18');
        expect(c.total, 6);
      });

      test('Specific Month reaches historical months by month and year', () async {
        final api = FakeFinanceApi(txns: [txn(1, 'Old', 10, date: '2024-03-09'), txn(2, 'New', 20, date: '2026-10-09')]);
        final c = controllerFor(servicesWith(api));
        await c.refresh();

        c.applyFilters(const SearchFilters(dateMode: DateMode.month, month: 3, year: 2024));
        await pumpEventQueue();
        expect(api.queries.last.month, '2024-03');
        expect(c.items.single.merchant, 'Old');
        expect(c.periodLabel, 'March 2024');
      });

      test('custom range, type, amount range and account are all sent together', () async {
        final api = FakeFinanceApi(txns: [
          txn(1, 'Swiggy', 300, date: '2026-10-05', account: '1234'),
          txn(2, 'Swiggy', 900, date: '2026-10-06', account: '1234'),
          txn(3, 'Swiggy', 400, date: '2026-10-07', account: '9999'),
          txn(4, 'Swiggy', 400, date: '2026-09-01', account: '1234'),
          txn(5, 'Salary', 400, type: 'credit', date: '2026-10-07', account: '1234'),
        ]);
        final c = controllerFor(servicesWith(api));
        await c.refresh();

        const search = SearchFilters(
          dateMode: DateMode.range,
          from: '2026-10-01',
          to: '2026-10-31',
          merchant: 'swig',
          type: 'debit',
          minAmount: '350',
          maxAmount: '1000',
          account: 'XX1234',
        );
        expect(c.applyFilters(search), isTrue);
        await pumpEventQueue();

        final q = api.queries.last;
        expect([q.startDate, q.endDate, q.merchant, q.type, q.minAmount, q.maxAmount, q.account], ['2026-10-01', '2026-10-31', 'swig', 'debit', '350', '1000', '1234']);
        expect(c.items.map((t) => t.id), [2]);
        expect(c.total, 1);
        expect(c.summary.debit, 900);
      });

      test('an invalid search is refused and does not touch the list or call the server', () async {
        final api = ledger();
        final c = controllerFor(servicesWith(api));
        await c.refresh();
        final before = api.queries.length;
        final shown = c.items.length;

        expect(c.applyFilters(const SearchFilters(dateMode: DateMode.range, from: '2026-10-10', to: '2026-10-01')), isFalse);
        expect(c.applyFilters(const SearchFilters(minAmount: '500', maxAmount: '100')), isFalse);
        expect(c.applyFilters(const SearchFilters(dateMode: DateMode.month, month: 12, year: 2026)), isFalse); // future
        expect(c.applyFilters(const SearchFilters(account: '12')), isFalse);
        await pumpEventQueue();

        expect(api.queries.length, before);
        expect(c.items.length, shown);
        expect(c.validate(const SearchFilters(dateMode: DateMode.month)).keys, containsAll(['month', 'year']));
      });

      test('a search that changes nothing does not hit the server again', () async {
        final api = ledger();
        final c = controllerFor(servicesWith(api));
        await c.refresh();
        final before = api.queries.length;
        c.applyFilters(c.filters);
        await pumpEventQueue();
        expect(api.queries.length, before);
      });

      test('jumping to a month from elsewhere re-points the form (filtersVersion changes)', () async {
        final c = controllerFor(servicesWith(ledger()));
        await c.refresh();
        final version = c.filtersVersion;
        c.setMonth('2026-09');
        await pumpEventQueue();
        expect(c.filtersVersion, greaterThan(version));
        expect(c.filters.month, 9);
        expect(c.filters.year, 2026);
      });

      test('empty and error outcomes are reported, not hidden', () async {
        final api = ledger();
        final c = controllerFor(servicesWith(api));
        await c.refresh();

        c.applyFilters(const SearchFilters(merchant: 'nothing like this'));
        await pumpEventQueue();
        expect(c.status, LoadStatus.ready);
        expect(c.total, 0);
        expect(c.filtersActive, isTrue);

        api.offline = true;
        c.applyFilters(const SearchFilters(merchant: 'zomato'));
        await pumpEventQueue();
        expect(c.error, contains('No internet'));
      });
    });

    test('rows are grouped by day', () async {
      final c = controllerFor(servicesWith(ledger()));
      await c.refresh();
      expect(c.days.map((d) => d.day), ['2026-10-07', '2026-10-05', '2026-10-01']);
      expect(c.days[1].items.map((t) => t.merchant), ['Swiggy', 'Zomato']);
    });

    test('a failed first load is an error; a failed refresh keeps the rows already shown', () async {
      final api = ledger();
      final c = controllerFor(servicesWith(api));
      api.offline = true;
      await c.refresh();
      expect(c.status, LoadStatus.error);
      expect(c.error, contains('No internet'));

      api.offline = false;
      await c.refresh();
      expect(c.status, LoadStatus.ready);

      api.offline = true;
      await c.refresh();
      expect(c.status, LoadStatus.ready);
      expect(c.items, isNotEmpty);
      expect(c.error, isNotNull);
    });

    test('changing a category updates the row, and tells other tabs', () async {
      final services = servicesWith(ledger());
      final c = controllerFor(services);
      await c.refresh();
      var bumps = 0;
      services.dataVersion.addListener(() => bumps++);

      final swiggy = c.items.firstWhere((t) => t.merchant == 'Swiggy');
      expect(await c.changeCategory(swiggy, 'Groceries'), isNull);
      expect(c.items.firstWhere((t) => t.id == swiggy.id).category, 'Groceries');
      expect(bumps, 1);
    });

    test('a failed category change reports why and leaves the row alone', () async {
      final api = ledger();
      final c = controllerFor(servicesWith(api));
      await c.refresh();
      api.failCalls.add('updateCategory');

      final swiggy = c.items.firstWhere((t) => t.merchant == 'Swiggy');
      expect(await c.changeCategory(swiggy, 'Groceries'), contains('No internet'));
      expect(c.items.firstWhere((t) => t.id == swiggy.id).category, 'Food');
    });

    test('"not a transaction" removes the row and its amount from the totals once reloaded', () async {
      final services = servicesWith(ledger());
      final c = controllerFor(services);
      await c.refresh();

      final zomato = c.items.firstWhere((t) => t.merchant == 'Zomato');
      expect(await c.markNotATransaction(zomato), isNull);
      expect(c.items.any((t) => t.id == zomato.id), isFalse);
      await c.refresh();
      expect(c.summary.debit, 1100);
      expect(c.total, 3);
    });

    test('adding a manual entry saves it and reloads', () async {
      final api = ledger();
      final services = servicesWith(api);
      final c = controllerFor(services);
      await c.refresh();

      expect(await c.addManual(const ManualTxn(date: '2026-10-10', amount: 120, merchant: 'Chai Point', type: 'debit')), isNull);
      await c.refresh();
      expect(c.items.any((t) => t.merchant == 'Chai Point'), isTrue);
      expect(c.summary.debit, 1670);
    });

    test('an expired session error carries a readable message', () async {
      final api = ledger();
      final c = controllerFor(servicesWith(api));
      await c.refresh();
      api.failNext = const ApiException(ApiErrorKind.unauthorized, 'Your session has expired. Please sign in again.');
      expect(await c.addManual(const ManualTxn(date: '2026-10-10', amount: 1, merchant: 'x', type: 'debit')), contains('session has expired'));
    });
  });

  group('TransactionsScreen', () {
    Future<({AppServices services, FakeFinanceApi api})> pumpScreen(
      WidgetTester tester, {
      FakeFinanceApi? api,
      String? month,
      int pageSize = 30,
      Brightness brightness = Brightness.light,
      double textScale = 1,
    }) async {
      phone(tester);
      final fake = api ?? ledger();
      final services = servicesWith(fake);
      await tester.pumpWidget(appHost(
        services,
        MediaQuery(
          data: MediaQueryData(textScaler: TextScaler.linear(textScale), size: const Size(432, 960)),
          child: TransactionsScreen(controller: controllerFor(services, month: month, pageSize: pageSize)),
        ),
        brightness: brightness,
      ));
      await tester.pumpAndSettle();
      return (services: services, api: fake);
    }

    testWidgets('shows the month summary, day headers, times and amounts', (tester) async {
      await pumpScreen(tester);

      expect(find.text('Summary · October 2026'), findsOneWidget);
      expect(find.text('₹50,000.00'), findsOneWidget);
      expect(find.text('₹1,550.00'), findsOneWidget);
      expect(find.text('+₹48,450.00'), findsOneWidget);
      expect(find.text('Zomato'), findsOneWidget);
      expect(find.textContaining('21:10'), findsOneWidget);
      expect(find.text('-₹450.00'), findsOneWidget);
      expect(find.text('+₹50,000.00'), findsOneWidget);
    });

    Future<void> openSearch(WidgetTester tester) async {
      await tester.tap(find.byKey(const Key('search_toggle')));
      await tester.pumpAndSettle();
    }

    Future<void> chooseOption(WidgetTester tester, Finder dropdown, String label) async {
      await tester.ensureVisible(dropdown);
      await tester.tap(dropdown);
      await tester.pumpAndSettle();
      await tester.tap(find.text(label).last);
      await tester.pumpAndSettle();
    }

    /// Types into the merchant box under the summary and waits for the pause that applies it.
    Future<void> typeMerchant(WidgetTester tester, String text) async {
      await tester.enterText(find.byKey(const Key('merchant_field')), text);
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pumpAndSettle();
    }

    Future<void> pressSearch(WidgetTester tester) async {
      await tester.ensureVisible(find.byKey(const Key('search_button')));
      await tester.tap(find.byKey(const Key('search_button')));
      await tester.pumpAndSettle();
    }

    testWidgets('the search button is labelled exactly "Search Transactions"; there is no separate import button', (tester) async {
      await pumpScreen(tester);
      expect(find.byKey(const Key('import_transactions')), findsNothing);
      expect(find.text('Import Transactions'), findsNothing);
      expect(find.byKey(const Key('search_button')), findsNothing); // form is folded away until opened

      await openSearch(tester);
      expect(find.text('Search Transactions'), findsOneWidget);
      expect(find.text('Clear filters'), findsOneWidget);
    });

    testWidgets('the merchant box narrows the list after a pause in typing, partial and case-insensitive', (tester) async {
      final result = await pumpScreen(tester);
      final before = result.api.queries.length;

      await tester.enterText(find.byKey(const Key('merchant_field')), 'ZOM');
      await tester.pump(const Duration(milliseconds: 100));
      expect(result.api.queries.length, before); // still typing: no request yet
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pumpAndSettle();

      expect(result.api.queries.last.merchant, 'ZOM');
      expect(find.text('Zomato'), findsOneWidget);
      expect(find.text('Swiggy'), findsNothing);
      expect(result.api.txns.length, 6); // searching changes nothing that is stored
      expect(result.api.calls, isNot(contains('markNotATransaction')));
    });

    testWidgets('a merchant with no match shows an empty result, and emptying the box restores the list', (tester) async {
      await pumpScreen(tester);
      await typeMerchant(tester, 'qqqq');
      expect(find.text('No matches'), findsOneWidget);
      expect(tester.widget<Text>(find.byKey(const Key('match_count'))).data, '0 matching transactions');

      await typeMerchant(tester, '');
      expect(tester.widget<Text>(find.byKey(const Key('match_count'))).data, '4 matching transactions');
    });

    testWidgets('shows the match count and the credit / debit / net of exactly the searched rows', (tester) async {
      await pumpScreen(tester);
      expect(find.byKey(const Key('match_count')), findsOneWidget);
      expect(tester.widget<Text>(find.byKey(const Key('match_count'))).data, '4 matching transactions');

      await typeMerchant(tester, 'zomato');
      expect(tester.widget<Text>(find.byKey(const Key('match_count'))).data, '1 matching transaction');
      expect(find.text('₹450.00'), findsWidgets);
      expect(find.text('Summary · October 2026'), findsOneWidget);
    });

    testWidgets('picking a specific month and year reloads that month and its totals', (tester) async {
      await pumpScreen(tester);
      await openSearch(tester);

      await chooseOption(tester, find.byType(DropdownButtonFormField<DateMode>), 'Specific Month');
      await chooseOption(tester, find.byKey(const ValueKey('month_pick_10')), 'September');
      await pressSearch(tester);

      expect(find.text('Summary · September 2026'), findsOneWidget);
      expect(find.text('Old shop'), findsOneWidget);
      expect(find.text('Zomato'), findsNothing);
      expect(find.text('₹1,200.00'), findsOneWidget);
    });

    testWidgets('Last 1 Month searches a rolling window and says which dates', (tester) async {
      final result = await pumpScreen(tester);
      await openSearch(tester);

      await chooseOption(tester, find.byType(DropdownButtonFormField<DateMode>), 'Last 1 Month');
      expect(find.textContaining('Rolling window: 18 Sep 2026 – 18 Oct 2026'), findsOneWidget);
      await pressSearch(tester);

      expect(result.api.queries.last.startDate, '2026-09-18');
      expect(result.api.queries.last.endDate, '2026-10-18');
      expect(find.text('Summary · Last 1 Month (18 Sep 2026 – 18 Oct 2026)'), findsOneWidget);
    });

    testWidgets('type, amount range and merchant combine; the filter count shows on the button', (tester) async {
      final result = await pumpScreen(tester);
      await openSearch(tester);

      await chooseOption(tester, find.byKey(const ValueKey('type_All')), 'Debit');
      await tester.enterText(find.byKey(const Key('min_amount')), '400');
      await tester.enterText(find.byKey(const Key('max_amount')), '500');
      await pressSearch(tester);

      final q = result.api.queries.last;
      expect([q.type, q.minAmount, q.maxAmount], ['debit', '400', '500']);
      expect(find.text('Zomato'), findsOneWidget);
      expect(find.text('Swiggy'), findsNothing);
      expect(find.text('Type: debit'), findsOneWidget);
      expect(find.text('At least ₹400'), findsNothing);
      expect(find.text('₹400 – ₹500'), findsOneWidget);
    });

    testWidgets('invalid input is explained next to the field and nothing is searched', (tester) async {
      final result = await pumpScreen(tester);
      final before = result.api.queries.length;
      await openSearch(tester);

      await tester.enterText(find.byKey(const Key('min_amount')), '900');
      await tester.enterText(find.byKey(const Key('max_amount')), '100');
      await tester.enterText(find.byKey(const Key('account_field')), '12');
      await pressSearch(tester);

      expect(find.text('Maximum is below the minimum.'), findsOneWidget);
      expect(find.text('Enter the last 4 digits.'), findsOneWidget);
      expect(find.byKey(const Key('search_form')), findsOneWidget); // stays open
      expect(result.api.queries.length, before);

      // fixing a field clears just its message
      await tester.enterText(find.byKey(const Key('account_field')), '1234');
      await tester.pump();
      expect(find.text('Enter the last 4 digits.'), findsNothing);
      expect(find.text('Maximum is below the minimum.'), findsOneWidget);
    });

    testWidgets('a custom range needs a start or an end', (tester) async {
      await pumpScreen(tester);
      await openSearch(tester);
      await chooseOption(tester, find.byType(DropdownButtonFormField<DateMode>), 'Custom Date Range');
      expect(find.byKey(const Key('range_from')), findsOneWidget);
      await pressSearch(tester);
      expect(find.text('Pick a start or an end date.'), findsOneWidget);
    });

    testWidgets('Clear filters returns to all time and every transaction', (tester) async {
      final result = await pumpScreen(tester);
      await typeMerchant(tester, 'zomato');
      expect(find.text('Swiggy'), findsNothing);

      await openSearch(tester);
      await tester.ensureVisible(find.byKey(const Key('clear_filters_button')));
      await tester.tap(find.byKey(const Key('clear_filters_button')));
      await tester.pumpAndSettle();

      expect(result.api.queries.last.month, 'All');
      expect(result.api.queries.last.merchant, '');
      expect(find.text('Summary · All time'), findsOneWidget);
      expect(tester.widget<Text>(find.byKey(const Key('match_count'))).data, '6 matching transactions');
    });

    testWidgets('the form follows the list when another tab changes the month', (tester) async {
      phone(tester);
      final services = servicesWith(ledger());
      final controller = controllerFor(services);
      await tester.pumpWidget(appHost(services, MediaQuery(data: const MediaQueryData(size: Size(432, 960)), child: TransactionsScreen(controller: controller))));
      await tester.pumpAndSettle();
      await openSearch(tester);

      controller.setMonth('2026-09');
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('month_pick_9')), findsOneWidget);
    });

    testWidgets('an empty month explains itself and says how to get transactions in', (tester) async {
      await pumpScreen(tester, month: '2025-01');
      expect(find.text('No transactions for January 2025'), findsOneWidget);
      expect(find.textContaining('Search again to check your messages'), findsOneWidget);
      expect(find.text('Import Transactions'), findsNothing);
    });

    testWidgets('a search with no matches offers to clear', (tester) async {
      await pumpScreen(tester);
      await typeMerchant(tester, 'zzzz');

      expect(find.text('No matches'), findsOneWidget);
      expect(tester.widget<Text>(find.byKey(const Key('match_count'))).data, '0 matching transactions');
      final clear = find.widgetWithText(FilledButton, 'Clear filters');
      await tester.ensureVisible(clear);
      await tester.tap(clear);
      await tester.pumpAndSettle();
      expect(tester.widget<Text>(find.byKey(const Key('match_count'))).data, '6 matching transactions');
    });

    testWidgets('the summary says how its totals relate to Home', (tester) async {
      await pumpScreen(tester);
      expect(find.byKey(const Key('reconcile_note')), findsOneWidget);
      expect(tester.widget<Text>(find.byKey(const Key('reconcile_note'))).data, contains('Nothing here is left out'));
    });

    testWidgets('layout: summary box, then the merchant search with Clear to its right, then the list', (tester) async {
      await pumpScreen(tester);
      final summary = tester.getTopLeft(find.byKey(const Key('match_count'))).dy;
      final field = find.byKey(const Key('merchant_field'));
      final clear = find.byKey(const Key('clear_results_button'));
      final firstRow = tester.getTopLeft(find.text('Electricity')).dy;

      expect(find.text('Clear'), findsOneWidget);
      expect(summary, lessThan(tester.getTopLeft(field).dy));
      expect(tester.getTopLeft(field).dy, lessThan(firstRow));
      // Clear is on the same row as the field, to its right
      expect(tester.getTopLeft(clear).dx, greaterThan(tester.getTopRight(field).dx));
      expect((tester.getCenter(clear).dy - tester.getCenter(field).dy).abs(), lessThan(8));
    });

    group('Clear', () {
      testWidgets('empties the screen: no rows, zero totals, empty search; the controls stay', (tester) async {
        final result = await pumpScreen(tester);
        await typeMerchant(tester, 'zom');
        final queriesBefore = result.api.queries.length;

        await tester.tap(find.byKey(const Key('clear_results_button')));
        await tester.pumpAndSettle();

        expect(find.text('Zomato'), findsNothing);
        expect(find.byKey(const Key('cleared_state')), findsOneWidget);
        expect(find.text('Results cleared'), findsOneWidget);
        expect(tester.widget<Text>(find.byKey(const Key('match_count'))).data, '0 matching transactions');
        expect(find.text('₹0.00'), findsWidgets);
        expect(tester.widget<TextField>(find.byKey(const Key('merchant_field'))).controller!.text, '');
        expect(find.byKey(const Key('clear_results_button')), findsOneWidget);
        expect(find.byKey(const Key('search_toggle')), findsOneWidget);
        expect(result.api.queries.length, queriesBefore); // nothing was fetched to do this
      });

      testWidgets('does not delete anything: the stored transactions are untouched', (tester) async {
        final result = await pumpScreen(tester);
        final stored = result.api.txns.map((t) => t.id).toList();

        await tester.tap(find.byKey(const Key('clear_results_button')));
        await tester.pumpAndSettle();

        expect(result.api.txns.map((t) => t.id), stored);
        for (final call in ['markNotATransaction', 'clearSmsImports', 'updateCategory']) {
          expect(result.api.calls, isNot(contains(call)));
        }
        expect(find.textContaining('none of your transactions were deleted'), findsOneWidget);
      });

      testWidgets('the list stays empty when other things change; only a new search refills it', (tester) async {
        final result = await pumpScreen(tester);
        await tester.tap(find.byKey(const Key('clear_results_button')));
        await tester.pumpAndSettle();
        final queries = result.api.queries.length;

        result.services.notifyDataChanged(); // a sync finished, a bill was paid...
        await tester.pumpAndSettle();
        expect(find.text('Zomato'), findsNothing);
        expect(result.api.queries.length, queries);
      });

      testWidgets('Search Transactions brings the transactions back afterwards, from the form', (tester) async {
        final result = await pumpScreen(tester);
        await tester.tap(find.byKey(const Key('clear_results_button')));
        await tester.pumpAndSettle();

        await openSearch(tester);
        await pressSearch(tester);

        expect(find.byKey(const Key('cleared_state')), findsNothing);
        expect(tester.widget<Text>(find.byKey(const Key('match_count'))).data, '6 matching transactions');
        expect(result.api.txns.length, 6); // still exactly the same records: nothing was duplicated
      });

      testWidgets('the one-tap Search Transactions in the cleared state works too', (tester) async {
        await pumpScreen(tester);
        await tester.tap(find.byKey(const Key('clear_results_button')));
        await tester.pumpAndSettle();

        await tester.tap(find.widgetWithText(FilledButton, 'Search Transactions'));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('cleared_state')), findsNothing);
        expect(tester.widget<Text>(find.byKey(const Key('match_count'))).data, '6 matching transactions');
      });

      testWidgets('typing a merchant after clearing is a new search', (tester) async {
        await pumpScreen(tester);
        await tester.tap(find.byKey(const Key('clear_results_button')));
        await tester.pumpAndSettle();
        await typeMerchant(tester, 'zomato');
        expect(find.text('Zomato'), findsOneWidget);
        expect(find.byKey(const Key('cleared_state')), findsNothing);
      });

      testWidgets('pulling down to refresh also brings results back', (tester) async {
        final result = await pumpScreen(tester);
        await tester.tap(find.byKey(const Key('clear_results_button')));
        await tester.pumpAndSettle();
        await tester.fling(find.byType(Scrollable).first, const Offset(0, 400), 1000);
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('cleared_state')), findsNothing);
        expect(result.api.queries.length, greaterThan(1));
      });

      testWidgets('an answer still on its way when Clear is pressed does not refill the screen', (tester) async {
        final api = ledger()..delay = (call) => call == 'transactions' ? const Duration(milliseconds: 300) : Duration.zero;
        await pumpScreen(tester, api: api);
        await tester.enterText(find.byKey(const Key('merchant_field')), 'zom');
        await tester.pump(const Duration(milliseconds: 400)); // the request goes out...
        await tester.tap(find.byKey(const Key('clear_results_button'))); // ...and Clear comes first
        await tester.pump(const Duration(milliseconds: 600));
        await tester.pumpAndSettle();
        expect(find.text('Zomato'), findsNothing);
        expect(find.byKey(const Key('cleared_state')), findsOneWidget);
      });
    });

    testWidgets('a connection failure shows a retry that works', (tester) async {
      final api = ledger()..offline = true;
      await pumpScreen(tester, api: api);
      expect(find.text("Couldn't load this"), findsOneWidget);

      api.offline = false;
      await tester.tap(find.text('Try again'));
      await tester.pumpAndSettle();
      expect(find.text('Zomato'), findsOneWidget);
    });

    testWidgets('tapping a row opens details; choosing a category saves it and says so', (tester) async {
      final result = await pumpScreen(tester);

      await tester.tap(find.text('Swiggy'));
      await tester.pumpAndSettle();
      expect(find.text('This is not a transaction'), findsOneWidget);

      await tester.tap(find.byKey(const Key('category_Groceries')));
      await tester.pumpAndSettle();

      expect(find.text('Category changed to Groceries'), findsOneWidget);
      expect(find.textContaining('Groceries'), findsWidgets);
      expect(result.api.calls, contains('updateCategory'));
    });

    testWidgets('"not a transaction" asks first, then removes the row and refreshes the totals', (tester) async {
      final result = await pumpScreen(tester);

      await tester.tap(find.text('Zomato'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('not_a_transaction')));
      await tester.pumpAndSettle();
      expect(find.text('Not a transaction?'), findsOneWidget);

      await tester.tap(find.text('Remove'));
      await tester.pumpAndSettle();

      expect(find.text('Zomato'), findsNothing);
      expect(find.text('₹1,100.00'), findsOneWidget); // debit total recomputed by the server
      expect(result.api.calls, contains('markNotATransaction'));
    });

    testWidgets('cancelling the confirmation keeps the row', (tester) async {
      final result = await pumpScreen(tester);
      await tester.tap(find.text('Zomato'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('not_a_transaction')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();

      expect(find.text('Zomato'), findsOneWidget);
      expect(result.api.calls, isNot(contains('markNotATransaction')));
    });

    testWidgets('adding a transaction validates, saves, closes the sheet and shows it', (tester) async {
      final result = await pumpScreen(tester);

      await tester.tap(find.byKey(const Key('add_transaction')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('add_save')));
      await tester.pump();
      expect(find.text('Enter an amount above 0'), findsOneWidget);
      expect(find.text('Who was it with?'), findsOneWidget);
      expect(result.api.calls, isNot(contains('addManual')));

      await tester.enterText(find.byKey(const Key('add_amount')), '1,250.50');
      await tester.enterText(find.byKey(const Key('add_merchant')), 'Chai Point');
      await tester.tap(find.byKey(const Key('add_save')));
      await tester.pumpAndSettle();

      expect(result.api.calls, contains('addManual'));
      expect(result.api.txns.last.amount, 1250.5);
      expect(result.api.txns.last.type, 'debit');
      expect(find.text('Add a transaction'), findsNothing);
      expect(find.text('Transaction added'), findsOneWidget);
    });

    testWidgets('a failed save keeps the sheet open with the reason', (tester) async {
      final api = ledger();
      await pumpScreen(tester, api: api);
      await tester.tap(find.byKey(const Key('add_transaction')));
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(const Key('add_amount')), '50');
      await tester.enterText(find.byKey(const Key('add_merchant')), 'Chai');
      api.failCalls.add('addManual');
      await tester.tap(find.byKey(const Key('add_save')));
      await tester.pumpAndSettle();

      expect(find.text('Add a transaction'), findsOneWidget);
      expect(find.textContaining('No internet connection'), findsWidgets);
    });

    testWidgets('scrolling to the end loads the next page', (tester) async {
      final api = FakeFinanceApi(txns: [for (var i = 1; i <= 45; i++) txn(i, 'Shop $i', 10, date: '2026-10-${(i % 28 + 1).toString().padLeft(2, '0')}')]);
      await pumpScreen(tester, api: api, pageSize: 20);
      expect(api.queries.length, 1);

      await tester.drag(find.byType(Scrollable).first, const Offset(0, -6000));
      await tester.pumpAndSettle();

      expect(api.queries.length, greaterThan(1));
      expect(api.queries[1].offset, 20);
    });

    testWidgets('reloads by itself when another tab changes data', (tester) async {
      final result = await pumpScreen(tester);
      result.api.txns.add(txn(77, 'Fresh import', 60, date: '2026-10-08'));
      result.services.notifyDataChanged();
      await tester.pumpAndSettle();
      expect(find.text('Fresh import'), findsOneWidget);
    });

    testWidgets('renders in dark mode and at 1.3x text without overflowing', (tester) async {
      await pumpScreen(tester, brightness: Brightness.dark, textScale: 1.3);
      expect(tester.takeException(), isNull);
      expect(find.text('Summary · October 2026'), findsOneWidget);
    });
  });

  group('jumping to a month from Home', () {
    testWidgets('"See all" on Home opens Transactions on that month', (tester) async {
      phone(tester);
      final services = servicesWith(ledger());
      await services.session.restore();
      await tester.pumpWidget(appHost(services, const MainShell()));
      await tester.pumpAndSettle();

      await tester.scrollUntilVisible(find.text('See all'), 300, scrollable: find.byType(Scrollable).first);
      await tester.ensureVisible(find.text('See all'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('See all'));
      await tester.pumpAndSettle();

      expect(tester.widget<NavigationBar>(find.byType(NavigationBar)).selectedIndex, 1);
      expect(find.textContaining('Summary ·'), findsOneWidget);
    });
  });
}
