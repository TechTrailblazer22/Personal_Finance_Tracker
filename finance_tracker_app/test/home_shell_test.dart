import 'package:finance_tracker_app/controllers/home_controller.dart';
import 'package:finance_tracker_app/models/finance_models.dart';
import 'package:finance_tracker_app/screens/import_screen.dart';
import 'package:finance_tracker_app/screens/home_screen.dart';
import 'package:finance_tracker_app/screens/main_shell.dart';
import 'package:finance_tracker_app/services/app_services.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fake_permission_gateway.dart';
import 'test_support.dart';

final fixedNow = DateTime(2026, 10, 18, 12);

/// Scrolls a lazily built list until [finder] is built, then until it is fully on screen.
Future<void> reveal(WidgetTester tester, Finder finder) async {
  await tester.scrollUntilVisible(finder, 300, scrollable: find.byType(Scrollable).first);
  await tester.ensureVisible(finder);
  await tester.pumpAndSettle();
}

void phone(WidgetTester tester, {double width = 1080, double height = 2400}) {
  tester.view.physicalSize = Size(width, height);
  tester.view.devicePixelRatio = 2.5;
  addTearDown(tester.view.reset);
}

FakeFinanceApi seededApi() => FakeFinanceApi(
      txns: [
        txn(1, 'Salary Co', 50000, type: 'credit', date: '2026-10-01', time: null),
        txn(2, 'Swiggy', 300, date: '2026-10-05', category: 'Food'),
        txn(3, 'Zomato', 450, date: '2026-10-06', category: 'Food'),
        txn(4, 'Old shop', 999, date: '2026-09-02'),
      ],
      bills: [
        const BillItem(id: 9, billerName: 'HDFC Card', amountDue: 4200, minimumDue: 200, dueDate: '2026-10-25', status: 'pending'),
        const BillItem(id: 10, billerName: 'Electricity', amountDue: 800, minimumDue: null, dueDate: '2026-10-02', status: 'paid'),
      ],
    );

Future<({AppServices services, List<String> events})> pumpHome(
  WidgetTester tester, {
  FakeFinanceApi? api,
  FakePermissionGateway? permissions,
  FakeCaptureLog? capture,
  List<Uri>? opened,
  Brightness brightness = Brightness.light,
  double textScale = 1.0,
}) async {
  phone(tester);
  resetStorage(secure: signedInSecure(), prefs: signedInPrefs());
  final services = buildServices(api: api ?? seededApi(), permissions: permissions, captureLog: capture, opened: opened);
  await services.session.restore();
  final events = <String>[];
  await tester.pumpWidget(appHost(
    services,
    MediaQuery(
      data: MediaQueryData(textScaler: TextScaler.linear(textScale), size: const Size(432, 960)),
      child: HomeScreen(
        controller: HomeController(services, clock: () => fixedNow),
        onOpenTransactions: ({String? month}) => events.add('transactions:${month ?? 'any'}'),
        onFixPermissions: () => events.add('fix'),
      ),
    ),
    brightness: brightness,
  ));
  return (services: services, events: events);
}

void main() {
  group('Home', () {
    testWidgets('shows a loading skeleton, then the dashboard', (tester) async {
      final api = seededApi()..delay = (_) => const Duration(milliseconds: 300);
      await pumpHome(tester, api: api);

      expect(find.byKey(const Key('home_loading')), findsOneWidget);
      await tester.pumpAndSettle(const Duration(seconds: 1));

      expect(find.byKey(const Key('home_loading')), findsNothing);
      expect(find.text('Hi, Client'), findsOneWidget);
      expect(find.byKey(const Key('month_card')), findsOneWidget);
    });

    testWidgets('KPIs appear on their own as soon as Home opens, with no button to press', (tester) async {
      final api = seededApi();
      await pumpHome(tester, api: api);
      await tester.pumpAndSettle();
      expect(api.calls, contains('dashboard'));
      expect(find.byKey(const Key('month_card')), findsOneWidget);
      expect(find.byKey(const Key('ytd_card')), findsOneWidget);
      expect(find.widgetWithText(FilledButton, 'Load'), findsNothing);
    });

    testWidgets('the net-cash-flow box and the all-set box are gone', (tester) async {
      await pumpHome(tester, capture: FakeCaptureLog(null));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('health_hero')), findsNothing);
      expect(find.textContaining('net cash flow so far'), findsNothing);
      expect(find.byKey(const Key('status_ok')), findsNothing);
      expect(find.text('All set'), findsNothing);
      expect(find.textContaining('Waiting for your first payment alert'), findsNothing);
      // the Cash flow section is right at the top instead
      expect(find.text('CASH FLOW'), findsOneWidget);
      expect(find.byKey(const Key('month_card')), findsOneWidget);
    });

    testWidgets('no Import button on Home', (tester) async {
      await pumpHome(tester);
      await tester.pumpAndSettle();
      await reveal(tester, find.byKey(const Key('open_dashboard')));
      expect(find.byKey(const Key('home_import')), findsNothing);
      expect(find.text('Import Transactions'), findsNothing);
    });

    testWidgets('one server call feeds the whole screen', (tester) async {
      final api = seededApi();
      await pumpHome(tester, api: api);
      await tester.pumpAndSettle();
      expect(api.calls.where((c) => c == 'dashboard').length, 1);
      expect(api.calls.where((c) => c == 'transactions'), isEmpty);
      expect(api.calls.where((c) => c == 'bills'), isEmpty);
    });

    testWidgets('month and year-to-date show credit, debit and net', (tester) async {
      await pumpHome(tester);
      await tester.pumpAndSettle();

      final month = find.byKey(const Key('month_card'));
      expect(find.descendant(of: month, matching: find.text('This month · October 2026')), findsOneWidget);
      expect(find.descendant(of: month, matching: find.text('₹50,000.00')), findsOneWidget);
      expect(find.descendant(of: month, matching: find.text('₹20,750.00')), findsOneWidget);
      expect(find.descendant(of: month, matching: find.text('+₹29,250.00')), findsOneWidget);

      await reveal(tester, find.byKey(const Key('ytd_card')));
      final ytd = find.byKey(const Key('ytd_card'));
      expect(find.descendant(of: ytd, matching: find.text('Year to date · Jan – Oct 2026')), findsOneWidget);
      expect(find.descendant(of: ytd, matching: find.text('₹95,000.00')), findsOneWidget);
      expect(find.descendant(of: ytd, matching: find.text('₹41,999.00')), findsOneWidget);
      expect(find.descendant(of: ytd, matching: find.text('+₹53,001.00')), findsOneWidget);
    });

    testWidgets('the month is compared with the same days of last month, and says so', (tester) async {
      await pumpHome(tester);
      await tester.pumpAndSettle();
      expect(find.text('+11.1% vs last month'), findsOneWidget); // credit
      expect(find.text('+2.5% vs last month'), findsOneWidget); // debit
      expect(find.textContaining('versus the first 18 days of September'), findsOneWidget); // net change, in the month card
    });

    testWidgets('savings rate sits in the month card as a percentage of income kept', (tester) async {
      await pumpHome(tester);
      await tester.pumpAndSettle();
      expect(find.descendant(of: find.byKey(const Key('month_card')), matching: find.text('58.5%')), findsOneWidget);
      expect(find.descendant(of: find.byKey(const Key('ytd_card')), matching: find.byKey(const Key('savings_rate'))), findsNothing);
    });

    testWidgets('savings rate is blank when there was no income', (tester) async {
      final noIncome = sampleDashboard(override: {
        'month': {
          ...(sampleDashboardJson()['month'] as Map<String, dynamic>),
          'credit': 0, 'credit_count': 0, 'net': -20750, 'savings_rate': null,
        },
      });
      final api = seededApi()..dashboardData = noIncome;
      await pumpHome(tester, api: api);
      await tester.pumpAndSettle();
      expect(find.descendant(of: find.byKey(const Key('month_card')), matching: find.text('—')), findsOneWidget);
      expect(find.textContaining('No income recorded this month'), findsOneWidget);
    });

    testWidgets('investments show SIP and IPO separately, outside cash flow', (tester) async {
      await pumpHome(tester);
      await tester.pumpAndSettle();
      await reveal(tester, find.byKey(const Key('investments_card')));

      final card = find.byKey(const Key('investments_card'));
      expect(find.descendant(of: card, matching: find.text('Total SIP')), findsOneWidget);
      expect(find.descendant(of: card, matching: find.text('₹10,000.00')), findsOneWidget);
      expect(find.descendant(of: card, matching: find.text('Total IPO')), findsOneWidget);
      expect(find.descendant(of: card, matching: find.text('₹14,586.00')), findsOneWidget);
      expect(find.descendant(of: card, matching: find.textContaining('Not part of credit, debit or net')), findsOneWidget);
    });

    testWidgets('the trend chart marks empty months and reveals a month on tap', (tester) async {
      await pumpHome(tester);
      await tester.pumpAndSettle();
      await reveal(tester, find.byKey(const Key('trend_card')));

      await tester.tap(find.byKey(const Key('trend_bar_11')));
      await tester.pump();
      expect(find.textContaining('Oct 26 · Credit ₹50,000.00 · Debit ₹20,750.00 · Net +₹29,250.00'), findsOneWidget);

      await tester.tap(find.byKey(const Key('trend_bar_7')));
      await tester.pump();
      expect(find.textContaining('Jun 26 · no transactions'), findsOneWidget);
    });

    testWidgets('categories, largest transactions, alerts and the explanation are all there', (tester) async {
      await pumpHome(tester);
      await tester.pumpAndSettle();
      for (final key in ['categories_card', 'largest_card', 'commitments_card', 'alerts_card', 'how_calculated']) {
        await reveal(tester, find.byKey(Key(key)));
        expect(find.byKey(Key(key)), findsOneWidget, reason: key);
      }
      await tester.scrollUntilVisible(find.byKey(const Key('alerts_card')), -300, scrollable: find.byType(Scrollable).first);
      expect(find.textContaining('HDFC Card is overdue'), findsOneWidget);
    });

    testWidgets('what the app cannot know is stated, not invented', (tester) async {
      await pumpHome(tester);
      await tester.pumpAndSettle();
      await reveal(tester, find.byKey(const Key('how_calculated')));
      await tester.tap(find.byKey(const Key('how_calculated')));
      await tester.pumpAndSettle();
      expect(find.textContaining('Account balance.', skipOffstage: false), findsOneWidget);
      expect(find.textContaining('Budget utilisation.', skipOffstage: false), findsOneWidget);
      expect(find.textContaining('Investment returns.', skipOffstage: false), findsOneWidget);
      expect(find.textContaining('₹14,500.00', skipOffstage: false), findsOneWidget); // transfers and card payments left out, reported
    });

    testWidgets('a healthy phone shows no status box at all', (tester) async {
      await pumpHome(tester, capture: FakeCaptureLog(DateTime.now().subtract(const Duration(hours: 2))));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('status_ok')), findsNothing);
      expect(find.byKey(const Key('status_needsPermission')), findsNothing);
      expect(find.byKey(const Key('status_offline')), findsNothing);
    });

    testWidgets('missing permissions: warns and offers a one-tap fix', (tester) async {
      final result = await pumpHome(tester, permissions: FakePermissionGateway());
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('status_needsPermission')), findsOneWidget);
      await tester.tap(find.byKey(const Key('status_fix')));
      expect(result.events, ['fix']);
    });

    testWidgets('offline with data already shown keeps the numbers and says they may be old', (tester) async {
      final api = seededApi();
      final result = await pumpHome(tester, api: api);
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('month_card')), findsOneWidget);

      api.offline = true;
      result.services.notifyDataChanged();
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('status_offline')), findsOneWidget);
      expect(find.byKey(const Key('month_card')), findsOneWidget);
      expect(find.byKey(const Key('stale_banner')), findsOneWidget);
      expect(find.textContaining('may be slightly out of date'), findsOneWidget);
    });

    testWidgets('a first load with no connection shows a retry that recovers', (tester) async {
      final api = seededApi()..offline = true;
      await pumpHome(tester, api: api);
      await tester.pumpAndSettle();

      expect(find.text("Couldn't load this"), findsOneWidget);
      expect(find.textContaining('No internet connection'), findsOneWidget);

      api.offline = false;
      await tester.tap(find.text('Try again'));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('month_card')), findsOneWidget);
    });

    testWidgets('a month with no transactions says so instead of implying a zero', (tester) async {
      final quiet = sampleDashboard(override: {
        'month': {
          'credit': 0, 'debit': 0, 'net': 0, 'savings_rate': null, 'credit_count': 0, 'debit_count': 0,
          'key': '2026-10', 'label': 'October 2026',
          'vs_last_month': {'basis': 'first 1 day of September', 'debit_pct': null, 'credit_pct': null, 'net_change': 0, 'previous_has_data': false},
        },
        'data': {'has_transactions': true, 'months_with_data': 3, 'has_month_data': false},
      });
      await pumpHome(tester, api: seededApi()..dashboardData = quiet);
      await tester.pumpAndSettle();
      expect(find.textContaining('Nothing has been recorded for October 2026'), findsOneWidget);
    });

    testWidgets('pending bills can be marked paid from Home', (tester) async {
      final api = seededApi();
      final result = await pumpHome(tester, api: api);
      await tester.pumpAndSettle();
      var bumps = 0;
      result.services.dataVersion.addListener(() => bumps++);

      await reveal(tester, find.byKey(const Key('pay_7')));
      await tester.tap(find.byKey(const Key('pay_7')));
      await tester.pumpAndSettle();

      expect(api.calls, contains('payBill'));
      expect(find.text('HDFC Card marked as paid'), findsOneWidget);
      expect(bumps, greaterThan(0));
      expect(api.calls.where((c) => c == 'dashboard').length, greaterThan(1)); // refreshed afterwards
    });

    testWidgets('a bill that fails to save says why and stays listed', (tester) async {
      final api = seededApi();
      await pumpHome(tester, api: api);
      await tester.pumpAndSettle();

      api.failCalls.add('payBill');
      await reveal(tester, find.byKey(const Key('pay_7')));
      await tester.tap(find.byKey(const Key('pay_7')));
      await tester.pumpAndSettle();

      expect(find.textContaining('No internet connection'), findsOneWidget);
      expect(find.byKey(const Key('pay_7')), findsOneWidget);
    });

    testWidgets('quick actions: see all and tapping a transaction open the right place', (tester) async {
      final result = await pumpHome(tester);
      await tester.pumpAndSettle();

      await reveal(tester, find.text('See all'));
      await tester.tap(find.text('See all'));
      await tester.tap(find.text('Axis Bluechip Fund').first);
      expect(result.events, ['transactions:any', 'transactions:2026-10']);
    });

    testWidgets('first-time users are pointed at Transactions, not at a separate import', (tester) async {
      final result = await pumpHome(tester, api: FakeFinanceApi()..dashboardData = emptyDashboard());
      await tester.pumpAndSettle();
      expect(find.text('Your dashboard is waiting for data'), findsOneWidget);
      expect(find.byKey(const Key('month_card')), findsNothing); // no invented zeros
      expect(find.text('Import Transactions'), findsNothing);

      await tester.tap(find.text('Go to Transactions'));
      expect(result.events, ['transactions:any']);
    });

    testWidgets('open dashboard launches the website in the browser', (tester) async {
      final opened = <Uri>[];
      await pumpHome(tester, opened: opened);
      await tester.pumpAndSettle();

      await reveal(tester, find.byKey(const Key('open_dashboard')));
      await tester.tap(find.byKey(const Key('open_dashboard')));
      await tester.pump();
      expect(opened.single.toString(), 'https://aditya-finance-frontend.onrender.com');
    });

    testWidgets('reloads by itself when data changes elsewhere (an import, an edit)', (tester) async {
      final api = seededApi();
      final result = await pumpHome(tester, api: api);
      await tester.pumpAndSettle();
      final before = api.calls.where((c) => c == 'dashboard').length;

      result.services.notifyDataChanged();
      await tester.pumpAndSettle();

      expect(api.calls.where((c) => c == 'dashboard').length, greaterThan(before));
    });

    testWidgets('renders in dark mode and at 1.3x text without overflowing', (tester) async {
      await pumpHome(tester, brightness: Brightness.dark, textScale: 1.3);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.byKey(const Key('month_card')), findsOneWidget);
    });
  });

  group('MainShell', () {
    Future<AppServices> pumpShell(WidgetTester tester) async {
      phone(tester);
      resetStorage(secure: signedInSecure(), prefs: signedInPrefs());
      final services = buildServices(api: seededApi());
      await services.session.restore();
      await tester.pumpWidget(appHost(services, const MainShell()));
      await tester.pumpAndSettle();
      return services;
    }

    testWidgets('has three tabs, with Import merged into Transactions, and starts on Home', (tester) async {
      await pumpShell(tester);
      for (final label in ['Home', 'Transactions', 'More']) {
        expect(find.descendant(of: find.byType(NavigationBar), matching: find.text(label)), findsOneWidget);
      }
      expect(find.descendant(of: find.byType(NavigationBar), matching: find.text('Import')), findsNothing);
      expect(find.text('Hi, Client'), findsOneWidget);
    });

    testWidgets('only the opened tab loads its data', (tester) async {
      final services = await pumpShell(tester);
      final api = services.api as FakeFinanceApi;
      expect(api.calls, contains('dashboard'));
      expect(api.calls, isNot(contains('transactions')));

      await tester.tap(find.descendant(of: find.byType(NavigationBar), matching: find.text('Transactions')));
      await tester.pumpAndSettle();
      expect(api.calls, contains('transactions'));
    });

    testWidgets('Import history is a tool under More, not part of Transactions or Home', (tester) async {
      await pumpShell(tester);
      await tester.tap(find.descendant(of: find.byType(NavigationBar), matching: find.text('More')));
      await tester.pumpAndSettle();
      await reveal(tester, find.byKey(const Key('open_import_history')));
      await tester.tap(find.byKey(const Key('open_import_history')));
      await tester.pumpAndSettle();
      expect(find.byType(ImportScreen), findsOneWidget);
    });

    testWidgets('fixing permissions from Home opens the permission screen and comes back', (tester) async {
      phone(tester);
      resetStorage(secure: signedInSecure(), prefs: signedInPrefs());
      final services = buildServices(api: seededApi(), permissions: FakePermissionGateway());
      await services.session.restore();
      await tester.pumpWidget(appHost(services, const MainShell()));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('status_fix')));
      await tester.pumpAndSettle();
      expect(find.text('Set up Finance Tracker'), findsOneWidget);
      expect(find.byKey(const Key('skip_button')), findsNothing); // reopened from the app: no skip
      expect(services.permissions.runtimeType, FakePermissionGateway);
    });
  });
}
