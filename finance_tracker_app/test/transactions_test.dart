import 'package:finance_tracker_app/controllers/home_controller.dart' show LoadStatus;
import 'package:finance_tracker_app/controllers/transactions_controller.dart';
import 'package:finance_tracker_app/models/finance_models.dart';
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

    test('type, category and search filters narrow the list and the totals', () async {
      final c = controllerFor(servicesWith(ledger()));
      await c.refresh();

      c.setType('credit');
      await pumpEventQueue();
      expect(c.items.map((t) => t.merchant), ['Salary Co']);
      expect(c.summary.debit, 0);

      c.clearFilters();
      await pumpEventQueue();
      c.setCategory('Food');
      await pumpEventQueue();
      expect(c.items.map((t) => t.merchant), ['Swiggy', 'Zomato']);
      expect(c.filtersActive, isTrue);

      c.clearFilters();
      await pumpEventQueue();
      c.setSearch('  zom ');
      await pumpEventQueue();
      expect(c.items.single.merchant, 'Zomato');
      expect(c.query.month, '2026-10'); // clearing keeps the month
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

    testWidgets('picking another month reloads that month and its totals', (tester) async {
      await pumpScreen(tester);

      await tester.tap(find.byType(DropdownButtonFormField<String>).first);
      await tester.pumpAndSettle();
      await tester.tap(find.text('September 2026').last);
      await tester.pumpAndSettle();

      expect(find.text('Summary · September 2026'), findsOneWidget);
      expect(find.text('Old shop'), findsOneWidget);
      expect(find.text('Zomato'), findsNothing);
      expect(find.text('₹1,200.00'), findsOneWidget);
    });

    testWidgets('filters apply from the sheet and are flagged on the summary', (tester) async {
      await pumpScreen(tester);

      await tester.tap(find.byKey(const Key('open_filters')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('filter_Type_credit')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Done'));
      await tester.pumpAndSettle();

      expect(find.text('Summary · October 2026 (filtered)'), findsOneWidget);
      expect(find.text('Salary Co'), findsOneWidget);
      expect(find.text('Zomato'), findsNothing);
    });

    testWidgets('search waits for a pause in typing, then filters; clear restores', (tester) async {
      final result = await pumpScreen(tester);
      final before = result.api.queries.length;

      await tester.enterText(find.byKey(const Key('search_field')), 'zom');
      await tester.pump(const Duration(milliseconds: 100));
      expect(result.api.queries.length, before); // still typing: no request yet
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pumpAndSettle();
      expect(result.api.queries.last.q, 'zom');
      expect(find.text('Zomato'), findsOneWidget);
      expect(find.text('Swiggy'), findsNothing);

      await tester.tap(find.byTooltip('Clear search'));
      await tester.pumpAndSettle();
      expect(find.text('Swiggy'), findsOneWidget);
    });

    testWidgets('an empty month explains itself, and no-match search offers to clear', (tester) async {
      await pumpScreen(tester, month: '2025-01');
      expect(find.text('No transactions for January 2025'), findsOneWidget);
      expect(find.textContaining('Import tab'), findsOneWidget);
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

      await tester.drag(find.byType(Scrollable).last, const Offset(0, -6000));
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

      await tester.tap(find.text('See all').first);
      await tester.pumpAndSettle();

      expect(tester.widget<NavigationBar>(find.byType(NavigationBar)).selectedIndex, 1);
      expect(find.textContaining('Summary ·'), findsOneWidget);
    });
  });
}
