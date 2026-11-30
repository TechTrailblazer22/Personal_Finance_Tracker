import 'package:finance_tracker_app/controllers/transactions_controller.dart';
import 'package:finance_tracker_app/models/dashboard_data.dart';
import 'package:finance_tracker_app/models/finance_models.dart';
import 'package:finance_tracker_app/models/period_summary.dart';
import 'package:finance_tracker_app/screens/more_screen.dart';
import 'package:finance_tracker_app/screens/transactions_screen.dart';
import 'package:finance_tracker_app/services/app_services.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'test_support.dart';

final _now = DateTime(2026, 10, 18, 12);

void _phone(WidgetTester tester) {
  tester.view.physicalSize = const Size(1080, 3000);
  tester.view.devicePixelRatio = 2.5;
  addTearDown(tester.view.reset);
}

Future<AppServices> _signedIn(FakeFinanceApi api) async {
  resetStorage(secure: signedInSecure(), prefs: signedInPrefs());
  final services = buildServices(api: api);
  await services.session.restore();
  return services;
}

FakeFinanceApi _ledger() => FakeFinanceApi(txns: [
      txn(1, 'Salary Co', 50000, type: 'credit', date: '2026-10-01', time: null),
      txn(2, 'Swiggy', 300, date: '2026-10-05', category: 'Food'),
      txn(3, 'Electricity', 800, type: 'bill', date: '2026-10-07', category: 'Bills'),
    ]);

void main() {
  group('reading what the server says about credit cards', () {
    test('a row knows whether it was made on a credit card, and keeps that when its category changes', () {
      final json = {'id': 7, 'date': '2026-10-05', 'amount': 300, 'type': 'debit', 'merchant': 'Swiggy', 'category': 'Food', 'is_card': true};
      final item = TxnItem.fromJson(json);
      expect(item.isCard, isTrue);
      expect(item.withCategory('Groceries').isCard, isTrue);
      expect(item.withCard(false).isCard, isFalse);
      expect(item.withCard(false).category, 'Food');
      expect(TxnItem.fromJson({...json}..remove('is_card')).isCard, isFalse); // an older server says nothing
    });

    test('Home reports how cards are counted and the card purchases it left out', () {
      final atPurchase = sampleDashboard();
      expect(atPurchase.cardsAtPayment, isFalse);
      expect(atPurchase.excluded.cardPurchasesCount, 0);

      final atPayment = sampleDashboard(override: {
        'cards_counted': 'at_payment',
        'excluded': {
          'total': 7000.0,
          'transfers': 6000.0,
          'transfers_count': 2,
          'card_payments': 0.0,
          'card_payments_count': 0,
          'card_purchases': 1000.0,
          'card_purchases_count': 1,
        },
      });
      expect(atPayment.cardsAtPayment, isTrue);
      expect((atPayment.excluded.cardPurchases, atPayment.excluded.cardPurchasesCount), (1000.0, 1));
    });

    test('a transactions summary carries the counting mode, and merging keeps it', () {
      final summary = PeriodSummary.fromJson({'total_debit': 100, 'cards_counted': 'at_payment', 'excluded_from_home': {'debit': 40, 'count': 1}});
      expect(summary.cardsAtPayment, isTrue);
      expect((summary + PeriodSummary.empty).cardsAtPayment, isTrue);
      expect(PeriodSummary.fromJson({'total_debit': 100}).cardsAtPayment, isFalse);
    });
  });

  group('marking a payment as a credit-card purchase', () {
    test('updates the row and tells the other tabs to reload', () async {
      final services = await _signedIn(_ledger());
      final c = TransactionsController(services, clock: () => _now);
      await c.refresh();
      var bumps = 0;
      services.dataVersion.addListener(() => bumps++);

      final swiggy = c.items.firstWhere((t) => t.merchant == 'Swiggy');
      expect(swiggy.isCard, isFalse);
      expect(await c.setCard(swiggy, true), isNull);
      expect(c.items.firstWhere((t) => t.id == swiggy.id).isCard, isTrue);
      expect(bumps, 1);
    });

    test('a failed change reports why and leaves the row alone', () async {
      final api = _ledger();
      final services = await _signedIn(api);
      final c = TransactionsController(services, clock: () => _now);
      await c.refresh();
      api.failCalls.add('setTransactionCard');

      final swiggy = c.items.firstWhere((t) => t.merchant == 'Swiggy');
      expect(await c.setCard(swiggy, true), contains('No internet'));
      expect(c.items.firstWhere((t) => t.id == swiggy.id).isCard, isFalse);
    });

    testWidgets('the details sheet has the switch, and a card purchase says so in the list', (tester) async {
      _phone(tester);
      final api = _ledger();
      final services = await _signedIn(api);
      final c = TransactionsController(services, clock: () => _now);
      await tester.pumpWidget(appHost(services, TransactionsScreen(controller: c)));
      await tester.pumpAndSettle();

      expect(find.textContaining('Credit card'), findsNothing);
      await tester.tap(find.text('Swiggy'));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('card_switch')), findsOneWidget);
      await tester.tap(find.byKey(const Key('card_switch')));
      await tester.pumpAndSettle();

      expect(api.calls, contains('setTransactionCard'));
      expect(api.txns.firstWhere((t) => t.id == 2).isCard, isTrue);
      expect(find.textContaining('Credit card'), findsOneWidget);
    });

    testWidgets('a bill statement has no credit-card switch', (tester) async {
      _phone(tester);
      final services = await _signedIn(_ledger());
      final c = TransactionsController(services, clock: () => _now);
      await tester.pumpWidget(appHost(services, TransactionsScreen(controller: c)));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Electricity'));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('card_switch')), findsNothing);
    });
  });

  group('the "count credit cards when I pay the bill" setting', () {
    Future<(AppServices, FakeFinanceApi)> pumpMore(WidgetTester tester, {bool atPayment = false}) async {
      _phone(tester);
      final api = FakeFinanceApi()..cardsCountedAtPayment = atPayment;
      final services = await _signedIn(api);
      await tester.pumpWidget(appHost(services, MoreScreen(onFixPermissions: () {})));
      await tester.pumpAndSettle();
      return (services, api);
    }

    testWidgets('shows the saved choice', (tester) async {
      await pumpMore(tester, atPayment: true);
      expect(tester.widget<SwitchListTile>(find.byKey(const Key('cards_at_payment'))).value, isTrue);
    });

    testWidgets('turning it on is saved on the server and reloads the other screens', (tester) async {
      final (services, api) = await pumpMore(tester);
      var bumps = 0;
      services.dataVersion.addListener(() => bumps++);
      expect(tester.widget<SwitchListTile>(find.byKey(const Key('cards_at_payment'))).value, isFalse);

      await tester.tap(find.byKey(const Key('cards_at_payment')));
      await tester.pumpAndSettle();

      expect(api.cardsCountedAtPayment, isTrue);
      expect(tester.widget<SwitchListTile>(find.byKey(const Key('cards_at_payment'))).value, isTrue);
      expect(bumps, 1);
    });

    testWidgets('a failed save leaves the switch where it was and says why', (tester) async {
      final (_, api) = await pumpMore(tester);
      api.failCalls.add('setCardsAtPayment');

      await tester.tap(find.byKey(const Key('cards_at_payment')));
      await tester.pumpAndSettle();

      expect(api.cardsCountedAtPayment, isFalse);
      expect(tester.widget<SwitchListTile>(find.byKey(const Key('cards_at_payment'))).value, isFalse);
      expect(find.textContaining('No internet'), findsOneWidget);
    });

    testWidgets('offline, the switch is disabled instead of showing a guess', (tester) async {
      _phone(tester);
      final api = FakeFinanceApi()..failCalls.add('cardsAtPayment');
      final services = await _signedIn(api);
      await tester.pumpWidget(appHost(services, MoreScreen(onFixPermissions: () {})));
      await tester.pumpAndSettle();
      expect(tester.widget<SwitchListTile>(find.byKey(const Key('cards_at_payment'))).onChanged, isNull);
    });
  });

  test('DashboardData still parses the older server answer with no card fields', () {
    final json = sampleDashboardJson()..remove('cards_counted');
    expect(DashboardData.fromJson(json).cardsAtPayment, isFalse);
  });
}
