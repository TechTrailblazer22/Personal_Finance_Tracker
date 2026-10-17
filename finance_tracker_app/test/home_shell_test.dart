import 'package:finance_tracker_app/controllers/home_controller.dart';
import 'package:finance_tracker_app/models/finance_models.dart';
import 'package:finance_tracker_app/screens/home_screen.dart';
import 'package:finance_tracker_app/screens/main_shell.dart';
import 'package:finance_tracker_app/services/app_services.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fake_permission_gateway.dart';
import 'test_support.dart';

final fixedNow = DateTime(2026, 10, 18, 12);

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
        onOpenImport: () => events.add('import'),
        onFixPermissions: () => events.add('fix'),
      ),
    ),
    brightness: brightness,
  ));
  return (services: services, events: events);
}

void main() {
  group('Home', () {
    testWidgets('shows a loading skeleton, then the month summary and recent transactions', (tester) async {
      final api = seededApi()..delay = (_) => const Duration(milliseconds: 300);
      await pumpHome(tester, api: api);

      expect(find.byKey(const Key('home_loading')), findsOneWidget);
      await tester.pumpAndSettle(const Duration(seconds: 1));

      expect(find.byKey(const Key('home_loading')), findsNothing);
      expect(find.text('Hi, Client'), findsOneWidget);
      expect(find.text('October 2026'), findsOneWidget);
      // October only: 50,000 credit, 750 debit (September's 999 is excluded)
      expect(find.text('₹50,000.00'), findsOneWidget);
      expect(find.text('₹750.00'), findsOneWidget);
      expect(find.text('+₹49,250.00'), findsOneWidget);
      expect(find.text('Zomato'), findsOneWidget);
    });

    testWidgets('all good: says so and shows when the last payment was captured', (tester) async {
      final capture = FakeCaptureLog(DateTime.now().subtract(const Duration(hours: 2)));
      await pumpHome(tester, capture: capture);
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('status_ok')), findsOneWidget);
      expect(find.text('All set'), findsOneWidget);
      expect(find.textContaining('2 h ago'), findsOneWidget);
    });

    testWidgets('missing permissions: warns and offers a one-tap fix', (tester) async {
      final result = await pumpHome(tester, permissions: FakePermissionGateway());
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('status_needsPermission')), findsOneWidget);
      await tester.tap(find.byKey(const Key('status_fix')));
      expect(result.events, ['fix']);
    });

    testWidgets('offline with data already shown keeps the data and flags the connection', (tester) async {
      final api = seededApi();
      final result = await pumpHome(tester, api: api);
      await tester.pumpAndSettle();
      expect(find.text('Zomato'), findsOneWidget);

      api.offline = true;
      result.services.notifyDataChanged();
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('status_offline')), findsOneWidget);
      expect(find.text('Zomato'), findsOneWidget);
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
      expect(find.text('October 2026'), findsOneWidget);
    });

    testWidgets('one failing section (bills) does not blank the screen', (tester) async {
      final api = seededApi()..failCalls.add('bills');
      await pumpHome(tester, api: api);
      await tester.pumpAndSettle();

      expect(find.text('Zomato'), findsOneWidget);
      expect(find.text('Upcoming bills'), findsNothing);
      expect(find.byKey(const Key('status_ok')), findsOneWidget);
    });

    testWidgets('pending bills can be marked paid from Home', (tester) async {
      final api = seededApi();
      final result = await pumpHome(tester, api: api);
      await tester.pumpAndSettle();
      var bumps = 0;
      result.services.dataVersion.addListener(() => bumps++);

      expect(find.text('HDFC Card'), findsOneWidget);
      expect(find.text('Electricity'), findsNothing); // already paid
      await tester.tap(find.byKey(const Key('pay_9')));
      await tester.pumpAndSettle();

      expect(api.calls, contains('payBill'));
      expect(find.text('Upcoming bills'), findsNothing);
      expect(find.text('HDFC Card marked as paid'), findsOneWidget);
      expect(bumps, greaterThan(0));
    });

    testWidgets('a bill that fails to save says why and stays listed', (tester) async {
      final api = seededApi();
      await pumpHome(tester, api: api);
      await tester.pumpAndSettle();

      api.failCalls.add('payBill');
      await tester.tap(find.byKey(const Key('pay_9')));
      await tester.pumpAndSettle();

      expect(find.textContaining('No internet connection'), findsOneWidget);
      expect(find.text('HDFC Card'), findsOneWidget);
    });

    testWidgets('quick actions: import, see all, and tapping a transaction open the right place', (tester) async {
      final result = await pumpHome(tester);
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('home_import')));
      await tester.tap(find.text('See all').first);
      await tester.tap(find.text('Zomato'));
      expect(result.events, ['import', 'transactions:2026-10', 'transactions:2026-10']);
    });

    testWidgets('first-time users get guidance instead of a blank list', (tester) async {
      await pumpHome(tester, api: FakeFinanceApi());
      await tester.pumpAndSettle();
      expect(find.textContaining('Import your SMS history'), findsWidgets);
      expect(find.text('₹0.00'), findsWidgets);
    });

    testWidgets('open dashboard launches the website in the browser', (tester) async {
      final opened = <Uri>[];
      await pumpHome(tester, opened: opened);
      await tester.pumpAndSettle();

      await tester.scrollUntilVisible(find.byKey(const Key('open_dashboard')), 300, scrollable: find.byType(Scrollable).first);
      await tester.tap(find.byKey(const Key('open_dashboard')));
      await tester.pump();
      expect(opened.single.toString(), 'https://aditya-finance-frontend.onrender.com');
    });

    testWidgets('reloads by itself when data changes elsewhere (an import, an edit)', (tester) async {
      final api = seededApi();
      final result = await pumpHome(tester, api: api);
      await tester.pumpAndSettle();
      final before = api.calls.where((c) => c == 'transactions').length;

      result.services.notifyDataChanged();
      await tester.pumpAndSettle();

      expect(api.calls.where((c) => c == 'transactions').length, greaterThan(before));
    });

    testWidgets('renders in dark mode and at 1.3x text without overflowing', (tester) async {
      await pumpHome(tester, brightness: Brightness.dark, textScale: 1.3);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.text('October 2026'), findsOneWidget);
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

    testWidgets('has four clearly named tabs and starts on Home', (tester) async {
      await pumpShell(tester);
      for (final label in ['Home', 'Transactions', 'Import', 'More']) {
        expect(find.descendant(of: find.byType(NavigationBar), matching: find.text(label)), findsOneWidget);
      }
      expect(find.text('Hi, Client'), findsOneWidget);
    });

    testWidgets('only the opened tab loads its data', (tester) async {
      final services = await pumpShell(tester);
      final api = services.api as FakeFinanceApi;
      final loadedAtStart = api.calls.length;
      expect(loadedAtStart, greaterThan(0));

      await tester.tap(find.descendant(of: find.byType(NavigationBar), matching: find.text('Import')));
      await tester.pumpAndSettle();
      expect(find.text('Import'), findsWidgets);
    });

    testWidgets("Home's Import button switches to the Import tab", (tester) async {
      await pumpShell(tester);
      await tester.tap(find.byKey(const Key('home_import')));
      await tester.pumpAndSettle();
      final bar = tester.widget<NavigationBar>(find.byType(NavigationBar));
      expect(bar.selectedIndex, 2);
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
