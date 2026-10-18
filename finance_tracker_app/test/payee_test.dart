import 'package:finance_tracker_app/controllers/home_controller.dart' show LoadStatus;
import 'package:finance_tracker_app/controllers/payee_controller.dart';
import 'package:finance_tracker_app/screens/payee_screen.dart';
import 'package:finance_tracker_app/screens/transactions_screen.dart';
import 'package:finance_tracker_app/services/app_services.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'test_support.dart';

final fixedNow = DateTime(2026, 10, 18, 12);

FakeFinanceApi ledger() => FakeFinanceApi(txns: [
      txn(1, 'Swiggy', 300, date: '2026-09-05', category: 'Food'),
      txn(2, 'SWIGGY', 200, date: '2026-09-20', category: 'Food'),
      txn(3, 'Swiggy', 100, date: '2026-10-02', category: 'Food'),
      txn(4, 'Swiggy Instamart', 700, date: '2026-10-10'),
      txn(5, 'Rahul Sharma', 1000, type: 'credit', date: '2026-09-15', time: null),
      txn(6, 'Rahul Sharma', 250, date: '2026-09-30'),
      txn(7, 'Rahul Sharma', 400, date: '2026-10-01'),
      txn(8, 'Rahul Verma', 90, date: '2026-08-30'),
      txn(9, 'Zomato', 450, date: '2026-10-06'),
    ]);

AppServices servicesWith(FakeFinanceApi api) {
  resetStorage(secure: signedInSecure(), prefs: signedInPrefs());
  return buildServices(api: api);
}

PayeeController controllerFor(AppServices s, {String? payee}) =>
    PayeeController(s, initialPayee: payee, debounce: Duration.zero, clock: () => fixedNow);

void phone(WidgetTester tester) {
  tester.view.physicalSize = const Size(1080, 3000);
  tester.view.devicePixelRatio = 2.5;
  addTearDown(tester.view.reset);
}

void main() {
  group('PayeeController', () {
    test('typing searches the server and lists matches with their counts and totals', () async {
      final c = controllerFor(servicesWith(ledger()));
      c.setText('swiggy');
      await pumpEventQueue();

      expect(c.suggestionsOpen, isTrue);
      expect(c.suggestions.map((s) => s.name), ['Swiggy', 'Swiggy Instamart']);
      final swiggy = c.suggestions.first;
      expect((swiggy.count, swiggy.totalDebit), (3, 600.0)); // three spellings, one payee
      expect(c.searching, isFalse);
    });

    test('only the answer for the latest text is used', () async {
      final api = ledger();
      var n = 0;
      api.delay = (call) => call == 'payees' && n++ == 0 ? const Duration(milliseconds: 80) : const Duration(milliseconds: 5);
      final c = controllerFor(servicesWith(api));

      c.setText('rahul'); // slow answer
      await Future<void>.delayed(const Duration(milliseconds: 10));
      c.setText('zomato'); // fast answer, typed later
      await Future<void>.delayed(const Duration(milliseconds: 200));

      expect(c.suggestions.map((s) => s.name), ['Zomato']);
    });

    test('a failed search says why and can be retried', () async {
      final api = ledger()..failCalls.add('payees');
      final c = controllerFor(servicesWith(api));
      c.setText('swi');
      await pumpEventQueue();
      expect(c.searchError, contains('No internet'));
      expect(c.suggestions, isEmpty);

      api.failCalls.clear();
      await c.retrySearch();
      expect(c.searchError, isNull);
      expect(c.suggestions, isNotEmpty);
    });

    test('choosing a payee loads all their transactions and whole-payee totals', () async {
      final c = controllerFor(servicesWith(ledger()));
      c.selectPayee('Rahul Sharma');
      await pumpEventQueue();

      expect(c.hasPayee, isTrue);
      expect(c.suggestionsOpen, isFalse);
      expect(c.ledger.items.map((t) => t.amount).toList()..sort(), [250.0, 400.0, 1000.0]);
      expect(c.ledger.total, 3);
      final s = c.ledger.summary;
      expect((s.credit, s.debit, s.net), (1000.0, 650.0, 350.0));
    });

    test('all spelling variants belong to the payee, but a longer name is a different payee', () async {
      final c = controllerFor(servicesWith(ledger()));
      c.selectPayee('swiggy');
      await pumpEventQueue();
      expect(c.ledger.total, 3);
      expect(c.ledger.items.any((t) => t.merchant == 'Swiggy Instamart'), isFalse);
    });

    test('a month narrows the payee, and switching back to all time restores everything', () async {
      final api = ledger();
      final c = controllerFor(servicesWith(api));
      c.selectPayee('Rahul Sharma');
      await pumpEventQueue();

      c.setMonth('2026-09');
      await pumpEventQueue();
      expect(c.mode, PeriodMode.month);
      expect((c.ledger.summary.credit, c.ledger.summary.debit, c.ledger.summary.net), (1000.0, 250.0, 750.0));
      expect(c.periodLabel, 'September 2026');

      c.setMode(PeriodMode.all);
      await pumpEventQueue();
      expect(c.ledger.total, 3);
      expect(c.periodLabel, 'All time');
    });

    test('a custom duration spanning months is inclusive at both ends', () async {
      final c = controllerFor(servicesWith(ledger()));
      c.selectPayee('Rahul Sharma');
      await pumpEventQueue();

      c.setFrom('2026-09-30');
      c.setTo('2026-10-01');
      await pumpEventQueue();

      expect(c.ledger.items.map((t) => t.amount).toList()..sort(), [250.0, 400.0]);
      expect(c.ledger.summary.debit, 650.0);
      expect(c.ledger.query.startDate, '2026-09-30');
      expect(c.ledger.query.endDate, '2026-10-01');
      expect(c.ledger.query.month, 'All'); // a duration replaces the month
    });

    test('open-ended durations work', () async {
      final c = controllerFor(servicesWith(ledger()));
      c.selectPayee('Rahul Sharma');
      c.setFrom('2026-09-20');
      await pumpEventQueue();
      expect(c.ledger.total, 2);
      expect(c.periodLabel, startsWith('Since '));
    });

    test('an end date before the start date is refused and nothing is requested', () async {
      final api = ledger();
      final c = controllerFor(servicesWith(api));
      c.selectPayee('Rahul Sharma');
      await pumpEventQueue();
      c.setFrom('2026-10-10');
      await pumpEventQueue();
      final requests = api.queries.length;

      c.setTo('2026-10-01');
      await pumpEventQueue();

      expect(c.rangeError, 'The end date is before the start date.');
      expect(api.queries.length, requests);
    });

    test('picking another payee keeps the chosen period and loads once', () async {
      final api = ledger();
      final c = controllerFor(servicesWith(api));
      c.selectPayee('Rahul Sharma');
      c.setMonth('2026-09');
      await pumpEventQueue();
      api.queries.clear();

      c.selectPayee('Zomato');
      await pumpEventQueue();

      expect(api.queries.length, 1, reason: 'payee and period are applied together');
      expect(api.queries.single.payee, 'Zomato');
      expect(api.queries.single.month, '2026-09');
      expect(c.ledger.total, 0); // no Zomato in September
    });

    test('clearing the payee hides the results and keeps the search usable', () async {
      final c = controllerFor(servicesWith(ledger()));
      c.selectPayee('Zomato');
      await pumpEventQueue();
      c.clearPayee();
      expect(c.hasPayee, isFalse);
      c.setText('rahul');
      await pumpEventQueue();
      expect(c.suggestions, hasLength(2));
    });

    test('an initial payee (from a transaction) is loaded straight away', () async {
      final api = ledger();
      final c = controllerFor(servicesWith(api), payee: 'Zomato');
      await pumpEventQueue();
      expect(c.payee, 'Zomato');
      expect(api.queries.single.payee, 'Zomato');
    });

    test('a failed load shows an error with the old rows kept off screen, and recovers', () async {
      final api = ledger();
      final c = controllerFor(servicesWith(api));
      api.offline = true;
      c.selectPayee('Zomato');
      await pumpEventQueue();
      expect(c.ledger.status, LoadStatus.error);

      api.offline = false;
      await c.ledger.refresh();
      expect(c.ledger.status, LoadStatus.ready);
    });

    test('long histories page in and the totals still cover everything', () async {
      final api = FakeFinanceApi(txns: [for (var i = 1; i <= 75; i++) txn(i, 'Big Payee', 10, date: '2026-09-${(i % 28 + 1).toString().padLeft(2, '0')}')]);
      final c = controllerFor(servicesWith(api));
      c.selectPayee('Big Payee');
      await pumpEventQueue();

      expect(c.ledger.items.length, 30);
      expect(c.ledger.total, 75);
      expect(c.ledger.summary.debit, 750); // all 75, not the 30 on screen
      await c.ledger.loadMore();
      await c.ledger.loadMore();
      expect(c.ledger.items.length, 75);
    });
  });

  group('PayeeScreen', () {
    Future<({AppServices services, FakeFinanceApi api})> pump(WidgetTester tester, {FakeFinanceApi? api, String? payee, double textScale = 1, Brightness brightness = Brightness.light}) async {
      phone(tester);
      final fake = api ?? ledger();
      final services = servicesWith(fake);
      await tester.pumpWidget(appHost(
        services,
        MediaQuery(
          data: MediaQueryData(textScaler: TextScaler.linear(textScale), size: const Size(432, 960)),
          child: PayeeScreen(controller: controllerFor(services, payee: payee)),
        ),
        brightness: brightness,
      ));
      await tester.pumpAndSettle();
      return (services: services, api: fake);
    }

    testWidgets('starts with guidance, not an empty page', (tester) async {
      await pump(tester);
      expect(find.text('Find everything with one payee'), findsOneWidget);
    });

    testWidgets('type a name, pick it from the dropdown, see credit / debit / net and every transaction', (tester) async {
      await pump(tester);

      await tester.tap(find.byKey(const Key('payee_search')));
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(const Key('payee_search')), 'sharma');
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('suggestion_Rahul Sharma')), findsOneWidget);
      expect(find.byKey(const Key('suggestion_Zomato')), findsNothing);
      expect(find.textContaining('3 transactions'), findsOneWidget);

      await tester.tap(find.byKey(const Key('suggestion_Rahul Sharma')));
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('selected_payee')), findsOneWidget);
      expect(find.text('Rahul Sharma · All time'), findsOneWidget);
      expect(find.text('₹1,000.00'), findsOneWidget); // credit
      expect(find.text('₹650.00'), findsOneWidget); // debit
      expect(find.text('+₹350.00'), findsOneWidget); // net
      expect(find.text('3 transactions'), findsOneWidget);
      expect(find.byKey(const Key('suggestions')), findsNothing);
    });

    testWidgets('no match says so', (tester) async {
      await pump(tester);
      await tester.tap(find.byKey(const Key('payee_search')));
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(const Key('payee_search')), 'zzzz');
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('no_payee_match')), findsOneWidget);
      expect(find.textContaining('No payee matches "zzzz"'), findsOneWidget);
    });

    testWidgets('focusing the empty box offers the busiest payees', (tester) async {
      await pump(tester);
      await tester.tap(find.byKey(const Key('payee_search')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('suggestion_Swiggy')), findsOneWidget);
    });

    testWidgets('choosing a month recalculates the totals for that month', (tester) async {
      await pump(tester, payee: 'Rahul Sharma');

      await tester.tap(find.text('Month'));
      await tester.pumpAndSettle();
      await tester.tap(find.byType(DropdownButtonFormField<String>));
      await tester.pumpAndSettle();
      await tester.tap(find.text('September 2026').last);
      await tester.pumpAndSettle();

      expect(find.text('Rahul Sharma · September 2026'), findsOneWidget);
      expect(find.text('₹250.00'), findsOneWidget);
      expect(find.text('+₹750.00'), findsOneWidget);
      expect(find.text('2 transactions'), findsOneWidget);
    });

    testWidgets('the Custom period offers From and To date pickers', (tester) async {
      final c = await pump(tester, payee: 'Rahul Sharma');
      await tester.tap(find.text('Custom'));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('range_from')), findsOneWidget);
      expect(find.byKey(const Key('range_to')), findsOneWidget);
      expect(c.api.queries, isNotEmpty);
    });

    testWidgets('coming from a transaction opens straight on that payee', (tester) async {
      await pump(tester, payee: 'Zomato');
      expect(find.text('Zomato · All time'), findsOneWidget);
      expect(find.text('₹450.00'), findsWidgets);
    });

    testWidgets('a payee with nothing in the period explains it', (tester) async {
      await pump(tester, payee: 'Zomato');
      await tester.tap(find.text('Month'));
      await tester.pumpAndSettle();
      await tester.tap(find.byType(DropdownButtonFormField<String>));
      await tester.pumpAndSettle();
      await tester.tap(find.text('March 2026').last);
      await tester.pumpAndSettle();
      expect(find.text('No transactions with Zomato'), findsOneWidget);
      expect(find.text('₹0.00'), findsWidgets);
    });

    testWidgets('the selected payee can be cleared to search again', (tester) async {
      await pump(tester, payee: 'Zomato');
      await tester.tap(find.byTooltip('Clear Zomato'));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('selected_payee')), findsNothing);
      expect(find.text('Find everything with one payee'), findsOneWidget);
    });

    testWidgets('a failed load offers a retry that works', (tester) async {
      final api = ledger()..offline = true;
      await pump(tester, api: api, payee: 'Zomato');
      expect(find.text("Couldn't load this"), findsOneWidget);
      api.offline = false;
      await tester.tap(find.text('Try again'));
      await tester.pumpAndSettle();
      expect(find.text('Zomato · All time'), findsOneWidget);
    });

    testWidgets('renders in dark mode and at 1.3x text without overflowing', (tester) async {
      await pump(tester, payee: 'Rahul Sharma', brightness: Brightness.dark, textScale: 1.3);
      expect(tester.takeException(), isNull);
      expect(find.text('Rahul Sharma · All time'), findsOneWidget);
    });
  });

  group('reaching it from Transactions', () {
    Future<void> pumpTxns(WidgetTester tester) async {
      phone(tester);
      await tester.pumpWidget(appHost(servicesWith(ledger()), const TransactionsScreen(initialMonth: 'All')));
      await tester.pumpAndSettle();
    }

    testWidgets('the app bar search icon opens the payee search', (tester) async {
      await pumpTxns(tester);
      await tester.tap(find.byKey(const Key('open_payees')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('payee_search')), findsOneWidget);
    });

    testWidgets('a transaction offers "all transactions with" that payee', (tester) async {
      await pumpTxns(tester);
      await tester.tap(find.text('Zomato').first);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('see_payee')));
      await tester.pumpAndSettle();

      expect(find.text('Zomato · All time'), findsOneWidget);
    });
  });
}
