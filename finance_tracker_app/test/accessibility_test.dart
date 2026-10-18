import 'package:finance_tracker_app/controllers/home_controller.dart';
import 'package:finance_tracker_app/controllers/sms_import_controller.dart';
import 'package:finance_tracker_app/controllers/transactions_controller.dart';
import 'package:finance_tracker_app/models/finance_models.dart';
import 'package:finance_tracker_app/screens/activity_log_screen.dart';
import 'package:finance_tracker_app/screens/advanced_screen.dart';
import 'package:finance_tracker_app/screens/apps_screen.dart';
import 'package:finance_tracker_app/screens/auth_screen.dart';
import 'package:finance_tracker_app/screens/bills_screen.dart';
import 'package:finance_tracker_app/screens/home_screen.dart';
import 'package:finance_tracker_app/screens/import_screen.dart';
import 'package:finance_tracker_app/screens/more_screen.dart';
import 'package:finance_tracker_app/screens/subscriptions_screen.dart';
import 'package:finance_tracker_app/screens/transactions_screen.dart';
import 'package:finance_tracker_app/services/app_services.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'test_support.dart';

final fixedNow = DateTime(2026, 10, 18, 12);

FakeFinanceApi seeded() => FakeFinanceApi(
      txns: [
        txn(1, 'Salary Co', 50000, type: 'credit', date: '2026-10-01', time: null),
        txn(2, 'A merchant with a rather long name that must wrap or truncate gracefully', 300, date: '2026-10-05', category: 'Food'),
        txn(3, 'Zomato', 450, date: '2026-10-06', category: 'Food'),
      ],
      bills: [const BillItem(id: 9, billerName: 'HDFC Card', amountDue: 4200, minimumDue: 200, dueDate: '2026-10-25', status: 'pending')],
      subs: const [SubscriptionItem(id: 1, merchant: 'Netflix', amount: 649, frequency: 'monthly', nextExpectedDate: '2026-11-05', priceHike: true, previousAmount: 499, isActive: true)],
    );

typedef ScreenBuilder = Widget Function(AppServices services);

final Map<String, ScreenBuilder> screens = {
  'Home': (s) => HomeScreen(
        controller: HomeController(s, clock: () => fixedNow),
        onOpenTransactions: ({String? month}) {},
        onOpenImport: () {},
        onFixPermissions: () {},
      ),
  'Transactions': (s) => TransactionsScreen(controller: TransactionsController(s, clock: () => fixedNow)),
  'Transactions search form': (s) => TransactionsScreen(controller: TransactionsController(s, clock: () => fixedNow)),
  'Import': (s) => ImportScreen(controller: SmsImportController(s), onViewTransactions: (_) {}),
  'More': (s) => MoreScreen(onFixPermissions: () {}),
  'Sign in': (s) => const AuthScreen(),
  'Bills': (s) => const BillsScreen(),
  'Subscriptions': (s) => const SubscriptionsScreen(),
  'Payment apps': (s) => const AppsScreen(),
  'Activity': (s) => ActivityLogScreen(db: FakeDatabaseHelper([logEntry('Google Pay', 'sent'), logEntry('Paytm', 'queued')])),
  'Advanced': (s) => const AdvancedScreen(),
};

/// Screen sizes in logical pixels: a small phone, a typical phone, and a tablet.
const sizes = {'small phone 360dp': Size(360, 740), 'phone 412dp': Size(412, 915), 'tablet 800dp': Size(800, 1280)};

Future<void> pumpScreen(WidgetTester tester, String name, {Size size = const Size(412, 915), double textScale = 1, Brightness brightness = Brightness.light}) async {
  tester.view.physicalSize = size * 2.5;
  tester.view.devicePixelRatio = 2.5;
  addTearDown(tester.view.reset);

  resetStorage(secure: signedInSecure(), prefs: signedInPrefs());
  final services = buildServices(api: seeded());
  await services.session.restore();
  await tester.pumpWidget(appHost(
    services,
    MediaQuery(
      data: MediaQueryData(size: size, textScaler: TextScaler.linear(textScale)),
      child: screens[name]!(services),
    ),
    brightness: brightness,
  ));
  await tester.pumpAndSettle();
  if (name == 'Transactions search form') {
    // the unfolded form is the densest screen: check it too
    await tester.tap(find.byKey(const Key('search_toggle')));
    await tester.pumpAndSettle();
  }
}

void main() {
  setUp(resetStorage);

  for (final name in screens.keys) {
    group(name, () {
      testWidgets('every control is labelled for a screen reader', (tester) async {
        final handle = tester.ensureSemantics();
        await pumpScreen(tester, name);
        await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
        handle.dispose();
      });

      testWidgets('tap targets are at least 48dp', (tester) async {
        final handle = tester.ensureSemantics();
        await pumpScreen(tester, name);
        await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
        handle.dispose();
      });

      for (final brightness in Brightness.values) {
        testWidgets('text has enough contrast in ${brightness.name} mode', (tester) async {
          final handle = tester.ensureSemantics();
          await pumpScreen(tester, name, brightness: brightness);
          await expectLater(tester, meetsGuideline(textContrastGuideline));
          handle.dispose();
        });
      }

      for (final entry in sizes.entries) {
        testWidgets('fits a ${entry.key} screen at normal and 1.3x text without overflow', (tester) async {
          for (final scale in [1.0, 1.3]) {
            await pumpScreen(tester, name, size: entry.value, textScale: scale);
            expect(tester.takeException(), isNull, reason: '${entry.key} at ${scale}x');
          }
        });
      }
    });
  }
}
