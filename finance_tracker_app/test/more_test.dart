import 'package:finance_tracker_app/models/finance_models.dart';
import 'package:finance_tracker_app/screens/activity_log_screen.dart';
import 'package:finance_tracker_app/screens/advanced_screen.dart';
import 'package:finance_tracker_app/screens/apps_screen.dart';
import 'package:finance_tracker_app/screens/bills_screen.dart';
import 'package:finance_tracker_app/screens/more_screen.dart';
import 'package:finance_tracker_app/screens/subscriptions_screen.dart';
import 'package:finance_tracker_app/services/api_client.dart';
import 'package:finance_tracker_app/services/app_services.dart';
import 'package:finance_tracker_app/services/storage_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fake_permission_gateway.dart';
import 'test_support.dart';

void phone(WidgetTester tester) {
  tester.view.physicalSize = const Size(1080, 3000);
  tester.view.devicePixelRatio = 2.5;
  addTearDown(tester.view.reset);
}

Future<AppServices> signedIn({FakeFinanceApi? api, FakePermissionGateway? permissions, List<Uri>? opened, FakeUploads? uploads}) async {
  resetStorage(secure: signedInSecure(), prefs: signedInPrefs());
  final services = buildServices(api: api, permissions: permissions, opened: opened, uploads: uploads);
  await services.session.restore();
  return services;
}

const aBill = BillItem(id: 9, billerName: 'HDFC Card', amountDue: 4200, minimumDue: 200, dueDate: '2026-10-25', status: 'pending');
const paidBill = BillItem(id: 10, billerName: 'Electricity', amountDue: 800, minimumDue: null, dueDate: '2026-10-02', status: 'paid');

void main() {
  group('MoreScreen', () {
    Future<(AppServices, List<String>)> pumpMore(WidgetTester tester, {FakeFinanceApi? api, FakePermissionGateway? permissions, List<Uri>? opened}) async {
      phone(tester);
      final services = await signedIn(api: api, permissions: permissions, opened: opened);
      final events = <String>[];
      await tester.pumpWidget(appHost(services, MoreScreen(onFixPermissions: () => events.add('fix'))));
      await tester.pumpAndSettle();
      return (services, events);
    }

    testWidgets('shows who is signed in', (tester) async {
      await pumpMore(tester);
      expect(find.text('Client'), findsOneWidget);
      expect(find.text('client@example.com'), findsOneWidget);
    });

    testWidgets('sign out asks first, then returns to signed-out', (tester) async {
      final (services, _) = await pumpMore(tester);

      await tester.tap(find.byKey(const Key('sign_out')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(services.session.isSignedIn, isTrue);

      await tester.tap(find.byKey(const Key('sign_out')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('confirm_sign_out')));
      await tester.pumpAndSettle();
      expect(services.session.isSignedIn, isFalse);
    });

    testWidgets('permissions row reports state and offers the fix when something is off', (tester) async {
      final (_, events) = await pumpMore(tester, permissions: FakePermissionGateway());
      expect(find.text('Needs attention'), findsOneWidget);
      expect(find.text('FIX'), findsOneWidget);
      await tester.tap(find.byKey(const Key('open_permissions')));
      expect(events, ['fix']);
    });

    testWidgets('permissions row is calm when everything is allowed', (tester) async {
      await pumpMore(tester);
      expect(find.text('SMS and notification access allowed'), findsOneWidget);
      expect(find.text('FIX'), findsNothing);
    });

    testWidgets('removing imported SMS transactions asks first, then reports how many went and tells other tabs', (tester) async {
      final api = FakeFinanceApi(txns: [txn(1, 'A', 10), txn(2, 'B', 20)]);
      final (services, _) = await pumpMore(tester, api: api);
      var bumps = 0;
      services.dataVersion.addListener(() => bumps++);

      await tester.ensureVisible(find.byKey(const Key('clear_sms'))); // below the fold on this screen
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('clear_sms')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(api.calls, isNot(contains('clearSmsImports')));

      await tester.ensureVisible(find.byKey(const Key('clear_sms'))); // below the fold on this screen
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('clear_sms')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('confirm_clear')));
      await tester.pumpAndSettle();

      expect(find.text('Removed 2 imported transactions'), findsOneWidget);
      expect(bumps, 1);
    });

    testWidgets('a failed removal says why and changes nothing', (tester) async {
      final api = FakeFinanceApi(txns: [txn(1, 'A', 10)])..failCalls.add('clearSmsImports');
      final (services, _) = await pumpMore(tester, api: api);
      var bumps = 0;
      services.dataVersion.addListener(() => bumps++);

      await tester.ensureVisible(find.byKey(const Key('clear_sms'))); // below the fold on this screen
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('clear_sms')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('confirm_clear')));
      await tester.pumpAndSettle();

      expect(find.textContaining('No internet connection'), findsOneWidget);
      expect(bumps, 0);
    });

    testWidgets('the dashboard link opens the website', (tester) async {
      final opened = <Uri>[];
      await pumpMore(tester, opened: opened);
      await tester.scrollUntilVisible(find.byKey(const Key('open_dashboard_more')), 200, scrollable: find.byType(Scrollable).first);
      await tester.ensureVisible(find.byKey(const Key('open_dashboard_more'))); // the list is longer than this screen
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('open_dashboard_more')));
      await tester.pump();
      expect(opened, hasLength(1));
    });

    testWidgets('every destination opens', (tester) async {
      final api = FakeFinanceApi(bills: [aBill]);
      for (final (key, title) in [
        ('open_bills', 'Bills'),
        ('open_subscriptions', 'Subscriptions'),
        ('open_apps', 'Payment apps'),
      ]) {
        final (services, _) = await pumpMore(tester, api: api);
        await tester.scrollUntilVisible(find.byKey(Key(key)), 200, scrollable: find.byType(Scrollable).first);
        await tester.tap(find.byKey(Key(key)));
        await tester.pumpAndSettle();
        expect(find.text(title), findsWidgets, reason: key);
        expect(services, isNotNull);
        await tester.pumpWidget(const SizedBox());
      }
    });
  });

  group('BillsScreen', () {
    Future<FakeFinanceApi> pumpBills(WidgetTester tester, FakeFinanceApi api) async {
      phone(tester);
      await tester.pumpWidget(appHost(await signedIn(api: api), const BillsScreen()));
      await tester.pumpAndSettle();
      return api;
    }

    testWidgets('lists what is due with the total, and what is already paid', (tester) async {
      await pumpBills(tester, FakeFinanceApi(bills: [aBill, paidBill]));
      expect(find.text('To pay · ₹4,200.00'), findsOneWidget);
      expect(find.text('HDFC Card'), findsOneWidget);
      expect(find.text('PAID'), findsOneWidget);
      expect(find.textContaining('minimum ₹200.00'), findsOneWidget);
    });

    testWidgets('mark paid moves the bill to Paid and confirms', (tester) async {
      final api = await pumpBills(tester, FakeFinanceApi(bills: [aBill]));
      await tester.tap(find.byKey(const Key('pay_9')));
      await tester.pumpAndSettle();

      expect(api.calls, contains('payBill'));
      expect(find.text('HDFC Card marked as paid'), findsOneWidget);
      expect(find.text('PAID'), findsOneWidget);
      expect(find.byKey(const Key('pay_9')), findsNothing);
    });

    testWidgets('a failed payment update explains and keeps the bill due', (tester) async {
      final api = await pumpBills(tester, FakeFinanceApi(bills: [aBill]));
      api.failCalls.add('payBill');
      await tester.tap(find.byKey(const Key('pay_9')));
      await tester.pumpAndSettle();
      expect(find.textContaining('No internet connection'), findsOneWidget);
      expect(find.byKey(const Key('pay_9')), findsOneWidget);
    });

    testWidgets('empty and error states are friendly', (tester) async {
      await pumpBills(tester, FakeFinanceApi());
      expect(find.text('No bills yet'), findsOneWidget);

      await tester.pumpWidget(const SizedBox()); // a fresh screen, not the previous one's state
      final offline = FakeFinanceApi(bills: [aBill])..offline = true;
      await pumpBills(tester, offline);
      expect(find.text("Couldn't load this"), findsOneWidget);
      offline.offline = false;
      await tester.tap(find.text('Try again'));
      await tester.pumpAndSettle();
      expect(find.text('HDFC Card'), findsOneWidget);
    });
  });

  group('SubscriptionsScreen', () {
    Future<void> pumpSubs(WidgetTester tester, FakeFinanceApi api) async {
      phone(tester);
      await tester.pumpWidget(appHost(await signedIn(api: api), const SubscriptionsScreen()));
      await tester.pumpAndSettle();
    }

    testWidgets('shows the monthly total, each charge, and price-rise warnings', (tester) async {
      await pumpSubs(
        tester,
        FakeFinanceApi(subs: const [
          SubscriptionItem(id: 1, merchant: 'Netflix', amount: 649, frequency: 'monthly', nextExpectedDate: '2026-11-05', priceHike: true, previousAmount: 499, isActive: true),
          SubscriptionItem(id: 2, merchant: 'Spotify', amount: 119, frequency: 'monthly', nextExpectedDate: '----', priceHike: false, previousAmount: null, isActive: true),
        ]),
      );

      expect(find.byKey(const Key('subs_total')), findsOneWidget);
      expect(find.text('₹768.00'), findsOneWidget);
      expect(find.text('Netflix'), findsOneWidget);
      expect(find.textContaining('UP from ₹499.00'), findsOneWidget);
      expect(find.text('Spotify'), findsOneWidget);
    });

    testWidgets('empty state explains what will appear', (tester) async {
      await pumpSubs(tester, FakeFinanceApi());
      expect(find.text('No subscriptions found'), findsOneWidget);
    });
  });

  group('AppsScreen', () {
    Future<void> pumpApps(WidgetTester tester) async {
      phone(tester);
      resetStorage();
      await tester.pumpWidget(appHost(buildServices(), const AppsScreen()));
      await tester.pumpAndSettle();
    }

    testWidgets('switching an app off is remembered', (tester) async {
      await pumpApps(tester);
      expect(find.text('PhonePe'), findsOneWidget);

      await tester.tap(find.text('PhonePe'));
      await tester.pumpAndSettle();

      final enabled = await StorageService().getEnabledPackageNames();
      expect(enabled, isNot(contains('com.phonepe.app')));
    });

    testWidgets('search narrows the list and says when nothing matches', (tester) async {
      await pumpApps(tester);
      await tester.enterText(find.byKey(const Key('apps_search')), 'phonepe');
      await tester.pumpAndSettle();
      expect(find.text('PhonePe'), findsOneWidget);
      expect(find.text('Paytm'), findsNothing);

      await tester.enterText(find.byKey(const Key('apps_search')), 'zzzz');
      await tester.pumpAndSettle();
      expect(find.text('No apps match'), findsOneWidget);
    });

    testWidgets('a custom app can be added and is watched', (tester) async {
      await pumpApps(tester);
      await tester.tap(find.byKey(const Key('add_custom_app')));
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(const Key('custom_name')), 'Zeta Pay');
      await tester.enterText(find.byKey(const Key('custom_package')), 'in.zeta.pay');
      await tester.tap(find.byKey(const Key('custom_add')));
      await tester.pumpAndSettle();

      // It is appended to a long, lazily built list: find it through search
      await tester.enterText(find.byKey(const Key('apps_search')), 'zeta');
      await tester.pumpAndSettle();
      expect(find.text('Zeta Pay'), findsOneWidget);
      expect(await StorageService().getEnabledPackageNames(), contains('in.zeta.pay'));
    });
  });

  group('ActivityLogScreen', () {
    Future<FakeDatabaseHelper> pumpLog(WidgetTester tester, List<CapturedNotificationLike> _, FakeDatabaseHelper db) async {
      phone(tester);
      resetStorage();
      await tester.pumpWidget(appHost(buildServices(), ActivityLogScreen(db: db)));
      await tester.pumpAndSettle();
      return db;
    }

    testWidgets('ignored notifications are hidden until asked for', (tester) async {
      final db = FakeDatabaseHelper([logEntry('Google Pay', 'sent'), logEntry('Paytm', 'queued'), logEntry('Spam App', 'ignored')]);
      await pumpLog(tester, const [], db);

      expect(find.text('Google Pay'), findsOneWidget);
      expect(find.text('SENT'), findsOneWidget);
      expect(find.text('WAITING'), findsOneWidget);
      expect(find.text('Spam App'), findsNothing);

      await tester.tap(find.byKey(const Key('show_ignored')));
      await tester.pumpAndSettle();
      expect(find.text('Spam App'), findsOneWidget);
      expect(find.text('IGNORED'), findsOneWidget);
    });

    testWidgets('nothing captured shows guidance, and clearing asks first', (tester) async {
      final db = FakeDatabaseHelper([logEntry('Google Pay', 'sent')]);
      await pumpLog(tester, const [], db);

      await tester.tap(find.byKey(const Key('clear_log')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('confirm_clear_log')));
      await tester.pumpAndSettle();

      expect(db.logs, isEmpty);
      expect(find.text('No payments captured yet'), findsOneWidget);
    });

    testWidgets('only-ignored history offers to show it', (tester) async {
      await pumpLog(tester, const [], FakeDatabaseHelper([logEntry('Spam', 'ignored')]));
      expect(find.textContaining('checked and ignored'), findsOneWidget);
      await tester.tap(find.text('Show ignored'));
      await tester.pumpAndSettle();
      expect(find.text('Spam'), findsOneWidget);
    });

    testWidgets('an unreadable database shows a retry', (tester) async {
      final db = FakeDatabaseHelper([])..failReads = true;
      await pumpLog(tester, const [], db);
      expect(find.text("Couldn't load this"), findsOneWidget);
      db.failReads = false;
      await tester.tap(find.text('Try again'));
      await tester.pumpAndSettle();
      expect(find.text('No payments captured yet'), findsOneWidget);
    });
  });

  group('AdvancedScreen', () {
    Future<FakeUploads> pumpAdvanced(WidgetTester tester) async {
      phone(tester);
      resetStorage(secure: signedInSecure(), prefs: signedInPrefs());
      final storage = StorageService();
      final uploads = FakeUploads(storage);
      final services = buildServices(uploads: uploads);
      await services.session.restore();
      await tester.pumpWidget(appHost(services, const AdvancedScreen()));
      await tester.pumpAndSettle();
      return uploads;
    }

    testWidgets('warns it is for support and shows the current server', (tester) async {
      await pumpAdvanced(tester);
      expect(find.textContaining('Developer options'), findsWidgets);
      expect(find.text('https://aditya-finance-backend.onrender.com'), findsOneWidget);
    });

    testWidgets('saving persists the addresses (developer mode)', (tester) async {
      await pumpAdvanced(tester);
      await StorageService().setDeveloperMode(true);
      await tester.enterText(find.byKey(const Key('server_field')), 'https://example.test/');
      await tester.enterText(find.byKey(const Key('dashboard_field')), 'https://web.example.test');
      await tester.tap(find.byKey(const Key('save_advanced')));
      await tester.pumpAndSettle();

      final storage = StorageService();
      expect(await storage.getServerUrl(), 'https://example.test');
      expect(await storage.getDashboardUrl(), 'https://web.example.test');
      expect(find.text('Saved ✓'), findsOneWidget);
    });

    testWidgets('test connection reports success and failure in words', (tester) async {
      final uploads = await pumpAdvanced(tester);
      await tester.tap(find.byKey(const Key('test_connection')));
      await tester.pumpAndSettle();
      expect(find.text('Connected to the server.'), findsOneWidget);
      expect(uploads.testedUrls, isNotEmpty);

      uploads.connection = ConnectionResult(isSuccess: false, message: 'Network unreachable');
      await tester.tap(find.byKey(const Key('test_connection')));
      await tester.pumpAndSettle();
      expect(find.text('Network unreachable'), findsOneWidget);
    });

    testWidgets('the test payment is sent as the signed-in user', (tester) async {
      final uploads = await pumpAdvanced(tester);
      await tester.ensureVisible(find.byKey(const Key('send_test_alert')));
      await tester.tap(find.byKey(const Key('send_test_alert')));
      await tester.pumpAndSettle();

      expect(uploads.alerts.single['user_id'], 'client@example.com');
      expect(uploads.alerts.single['title'], 'Paid ₹250.00');
      expect(find.textContaining('Test payment sent'), findsOneWidget);

      uploads.alertAccepted = false;
      await tester.tap(find.byKey(const Key('send_test_alert')));
      await tester.pumpAndSettle();
      expect(find.textContaining('Failed: HTTP 500'), findsOneWidget);
    });
  });
}

// Placeholder type only so the helper signature above reads naturally; the fake database holds the real entries.
typedef CapturedNotificationLike = Object;
