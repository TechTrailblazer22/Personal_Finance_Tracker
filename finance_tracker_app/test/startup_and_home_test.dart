import 'dart:async';

import 'package:finance_tracker_app/controllers/home_controller.dart';
import 'package:finance_tracker_app/controllers/transactions_controller.dart';
import 'package:finance_tracker_app/models/permission_state.dart';
import 'package:finance_tracker_app/models/search_filters.dart';
import 'package:finance_tracker_app/screens/home_screen.dart';
import 'package:finance_tracker_app/screens/main_shell.dart';
import 'package:finance_tracker_app/screens/onboarding_screen.dart';
import 'package:finance_tracker_app/screens/startup_gate.dart';
import 'package:finance_tracker_app/services/app_services.dart';
import 'package:finance_tracker_app/services/auth_session.dart';
import 'package:finance_tracker_app/services/onboarding_controller.dart';
import 'package:finance_tracker_app/services/permission_service.dart';
import 'package:finance_tracker_app/services/sms_reader.dart';
import 'package:finance_tracker_app/services/storage_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fake_permission_gateway.dart';
import 'test_support.dart';

// The start-up path and the Home screen: what happens when permissions are refused, when the app comes
// back from system settings, and when Home opens without Transactions ever having been visited.

final fixedNow = DateTime(2026, 10, 18, 12);

void phone(WidgetTester tester) {
  tester.view.physicalSize = const Size(1080, 2400);
  tester.view.devicePixelRatio = 2.5;
  addTearDown(tester.view.reset);
}

/// A phone that never answers a permission question.
class _SilentGateway implements PermissionGateway {
  @override
  Future<PermStatus> status(AppPermission permission) => Completer<PermStatus>().future;

  @override
  Future<PermStatus> request(AppPermission permission) => Completer<PermStatus>().future;

  @override
  Future<void> openAppInfo() async {}
}

/// Counts how often statuses are read and requests are made.
class _CountingGateway extends FakePermissionGateway {
  _CountingGateway({super.current});

  int statusReads = 0;
  Duration latency = Duration.zero;

  @override
  Future<PermStatus> status(AppPermission permission) async {
    statusReads++;
    if (latency > Duration.zero) await Future<void>.delayed(latency);
    return super.status(permission);
  }
}

class _ThrowingStorage extends StorageService {
  @override
  Future<String?> getSessionToken() async => throw StateError('Keystore could not be read');
}

void main() {
  setUp(resetStorage);

  const smsChannel = MethodChannel('finance_tracker/sms_channel');
  const pluginChannel = MethodChannel('x-slayer/notifications_channel');

  group('AndroidPermissionGateway (the notification-settings crash)', () {
    late List<String> smsCalls;
    late List<String> pluginCalls;

    setUp(() {
      TestWidgetsFlutterBinding.ensureInitialized();
      smsCalls = [];
      pluginCalls = [];
      final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(pluginChannel, (call) async {
        pluginCalls.add(call.method);
        return null;
      });
    });

    tearDown(() {
      final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(smsChannel, null);
      messenger.setMockMethodCallHandler(pluginChannel, null);
    });

    void answerWith(Future<Object?> Function(MethodCall call) handler) {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(smsChannel, (call) async {
        smsCalls.add(call.method);
        return handler(call);
      });
    }

    test('opening Notification access uses the app\'s own screen-opener and never the plugin that answered twice', () async {
      answerWith((call) async => call.method == 'permissionStatus' ? 'denied' : true);
      final result = await AndroidPermissionGateway().request(AppPermission.notificationAccess);

      expect(result, PermStatus.denied); // read back later, when the app resumes
      expect(smsCalls, ['openNotificationAccessSettings', 'permissionStatus']);
      expect(pluginCalls, isEmpty);
    });

    test('whether Notification access is on is a plain read from the system', () async {
      answerWith((call) async => (call.arguments as Map)['name'] == 'notification_access' ? 'granted' : 'denied');
      expect(await AndroidPermissionGateway().status(AppPermission.notificationAccess), PermStatus.granted);
      expect(pluginCalls, isEmpty);
    });

    test('a phone without that settings screen does not throw into the app', () async {
      answerWith((call) async {
        if (call.method == 'openNotificationAccessSettings') throw PlatformException(code: 'NO_ACTIVITY');
        return 'denied';
      });
      expect(await AndroidPermissionGateway().request(AppPermission.notificationAccess), PermStatus.denied);
    });

    test('a refused runtime permission is reported as refused or blocked, not an error', () async {
      answerWith((call) async => call.method == 'requestPermission' ? 'blocked' : 'denied');
      expect(await AndroidPermissionGateway().request(AppPermission.postNotifications), PermStatus.blocked);
    });

    testWidgets('a status read that is never answered ends as "not granted" instead of hanging', (tester) async {
      answerWith((call) => Completer<Object?>().future);
      PermStatus? got;
      AndroidPermissionGateway().status(AppPermission.sms).then((v) => got = v);
      await tester.pump(const Duration(seconds: 6));
      expect(got, PermStatus.denied);
    });
  });

  group('OnboardingController', () {
    test('coming back from settings repeatedly never piles up work: overlapping resumes share one read', () async {
      final gateway = _CountingGateway()..latency = const Duration(milliseconds: 5);
      final c = OnboardingController(gateway);
      await Future.wait([for (var i = 0; i < 8; i++) c.onAppResumed()]);
      expect(gateway.statusReads, lessThanOrEqualTo(2 * AppPermission.values.length));
      c.dispose();
    });

    test('the first-open sequence runs once, however often the screen is rebuilt or revisited', () async {
      final gateway = FakePermissionGateway();
      final c = OnboardingController(gateway);
      await c.runFirstOpenSequence();
      await c.runFirstOpenSequence();
      await c.runFirstOpenSequence();
      expect(gateway.requested, [AppPermission.sms, AppPermission.postNotifications]);
      c.dispose();
    });

    test('a permission Android has refused for good is not asked again in a loop', () async {
      final gateway = FakePermissionGateway(onRequest: {AppPermission.sms: PermStatus.blocked});
      final c = OnboardingController(gateway);
      await c.runFirstOpenSequence();
      await c.onAppResumed();
      await c.onAppResumed();
      expect(gateway.requested.where((p) => p == AppPermission.sms).length, 1);
      c.dispose();
    });

    test('a request that blows up leaves the screen usable and still remembers the attempt', () async {
      final c = OnboardingController(_ThrowingRequests());
      await c.grant(AppPermission.notificationAccess);
      expect(c.busy, isFalse);
      expect(c.snapshot.notificationAccessAttempted, isTrue);
      expect(c.snapshot.of(AppPermission.notificationAccess), PermStatus.denied);
      await c.grant(AppPermission.postNotifications); // not wedged: another request still works
      c.dispose();
    });

    test('granting in Settings and pressing Back is noticed on resume, without asking again', () async {
      final gateway = FakePermissionGateway(current: {AppPermission.sms: PermStatus.granted});
      final c = OnboardingController(gateway);
      await c.grant(AppPermission.notificationAccess); // opens settings; still off
      expect(c.snapshot.requiredGranted, isFalse);

      gateway.current[AppPermission.notificationAccess] = PermStatus.granted; // the user switched it on
      await c.onAppResumed();
      expect(c.snapshot.requiredGranted, isTrue);
      expect(gateway.requested, [AppPermission.notificationAccess]);
      c.dispose();
    });

    test('a controller disposed while a system screen is open ignores the late answer', () async {
      final gateway = _CountingGateway()..latency = const Duration(milliseconds: 20);
      final c = OnboardingController(gateway);
      final pending = c.refresh();
      c.dispose();
      await pending; // no "notifyListeners after dispose"
    });
  });

  group('start-up', () {
    test('an unreadable saved session ends signed out, not on a spinner forever', () async {
      final storage = _ThrowingStorage();
      final session = AuthSession(storage, FakeFinanceApi());
      await session.restore();
      expect(session.status, SessionStatus.signedOut);
    });

    Future<AppServices> pumpGate(
      WidgetTester tester, {
      PermissionGateway? gateway,
      Map<String, Object> prefs = const {},
    }) async {
      phone(tester);
      resetStorage(secure: signedInSecure(), prefs: signedInPrefs(more: prefs));
      final services = buildServices();
      await tester.pumpWidget(ServicesScope(
        services: services,
        child: MaterialApp(home: StartupGate(gateway: gateway, home: const Scaffold(body: Text('HOME')))),
      ));
      return services;
    }

    testWidgets('permissions that never answer do not hold the user on a spinner: Home opens', (tester) async {
      await pumpGate(tester, gateway: _SilentGateway());
      await tester.pump();
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      await tester.pump(const Duration(seconds: 12));
      await tester.pumpAndSettle();
      expect(find.text('HOME'), findsOneWidget);
    });

    testWidgets('after the first-run screen has asked once, later launches open Home even with everything refused', (tester) async {
      await pumpGate(tester, gateway: FakePermissionGateway(), prefs: {'finance_tracker_onboarding_shown': true});
      await tester.pumpAndSettle();
      expect(find.text('HOME'), findsOneWidget);
      expect(find.text('Set up Finance Tracker'), findsNothing);
    });

    testWidgets('the first launch shows the permission screen, and remembers that it has asked', (tester) async {
      final services = await pumpGate(tester, gateway: FakePermissionGateway());
      await tester.pumpAndSettle();
      expect(find.text('Set up Finance Tracker'), findsOneWidget);
      expect(await services.storage.isOnboardingShown(), isTrue);
    });

    testWidgets('returning from notification settings over and over leaves the screen steady and asks nothing again', (tester) async {
      final gateway = FakePermissionGateway(current: {AppPermission.sms: PermStatus.granted});
      await pumpGate(tester, gateway: gateway);
      await tester.pumpAndSettle();
      final askedAtStart = List.of(gateway.requested);

      for (var i = 0; i < 6; i++) {
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        await tester.pumpAndSettle();
      }
      expect(tester.takeException(), isNull);
      expect(find.text('Set up Finance Tracker'), findsOneWidget); // same screen, no duplicates
      expect(find.byType(OnboardingScreen), findsOneWidget);
      expect(gateway.requested, askedAtStart);
    });

    testWidgets('switching Notification access on in Settings and pressing Back enables Continue, and Home follows', (tester) async {
      final gateway = FakePermissionGateway(current: {AppPermission.sms: PermStatus.granted});
      await pumpGate(tester, gateway: gateway);
      await tester.pumpAndSettle();
      expect(tester.widget<FilledButton>(find.byKey(const Key('continue_button'))).onPressed, isNull);

      gateway.current[AppPermission.notificationAccess] = PermStatus.granted;
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(tester.widget<FilledButton>(find.byKey(const Key('continue_button'))).onPressed, isNotNull);

      await tester.tap(find.byKey(const Key('continue_button')));
      await tester.pumpAndSettle();
      expect(find.text('HOME'), findsOneWidget);
    });

    testWidgets('notification access refused: Skip still leads straight to Home', (tester) async {
      await pumpGate(tester, gateway: FakePermissionGateway());
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('skip_button')));
      await tester.pumpAndSettle();
      expect(find.text('HOME'), findsOneWidget);
    });
  });

  group('Home on its own', () {
    FakeFinanceApi api0() => FakeFinanceApi();

    Future<({AppServices services, FakeFinanceApi api, FakeSmsReader reader, HomeController controller})> pumpHome(
      WidgetTester tester, {
      FakeFinanceApi? api,
      PermissionGateway? gateway,
      Map<String, String>? secure,
      Map<String, Object>? prefs,
      HomeController Function(AppServices)? make,
      List<RawSms>? inbox,
    }) async {
      phone(tester);
      resetStorage(secure: secure ?? signedInSecure(), prefs: prefs ?? signedInPrefs());
      final fake = api ?? api0();
      final reader = FakeSmsReader(inbox ?? []);
      final services = buildServices(api: fake, permissions: gateway is FakePermissionGateway ? gateway : null, smsReader: reader);
      await services.session.restore();
      final controller = (make ?? (s) => HomeController(s, clock: () => fixedNow))(services);
      await tester.pumpWidget(appHost(
        services,
        MediaQuery(
          data: const MediaQueryData(size: Size(432, 960)),
          child: HomeScreen(
            controller: controller,
            onOpenTransactions: ({String? month}) {},
            onFixPermissions: () {},
          ),
        ),
      ));
      return (services: services, api: fake, reader: reader, controller: controller);
    }

    testWidgets('opening Home loads the figures by itself, with no Transactions screen anywhere', (tester) async {
      final r = await pumpHome(tester);
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('month_card')), findsOneWidget);
      expect(r.api.calls, contains('dashboard'));
      expect(r.api.calls, isNot(contains('transactions')));
    });

    testWidgets('Home starts its own message sync for the period it shows (12 months), no dialogs', (tester) async {
      final r = await pumpHome(tester, inbox: []);
      await tester.pumpAndSettle();
      expect(r.reader.reads, 1);
      expect(r.reader.lastWindow!.start, DateTime(2025, 11, 1)); // 12 months ending with October 2026
      expect(r.reader.lastWindow!.end, isNull);
      expect(r.services.sync.topic, 'home');
    });

    testWidgets('when that sync finds payments Home refreshes itself', (tester) async {
      final reader = [RawSms(sender: 'VM-HDFCBK-S', body: 'Rs 100.00 debited from A/c XX1234 to Shop. UPI Ref 412345678901.', date: DateTime(2026, 10, 5).millisecondsSinceEpoch)];
      phone(tester);
      resetStorage(secure: signedInSecure(), prefs: signedInPrefs());
      final api = FakeFinanceApi();
      final uploads = FakeUploads(StorageService(), responder: (batch, call) => importOk(imported: 1, summary: {'total_credit': 0, 'total_debit': 100.0, 'credit_count': 0, 'debit_count': 1}));
      final services = buildServices(api: api, smsReader: FakeSmsReader(reader), uploads: uploads);
      await services.session.restore();
      await tester.pumpWidget(appHost(
        services,
        HomeScreen(
          controller: HomeController(services, clock: () => fixedNow),
          onOpenTransactions: ({String? month}) {},
          onFixPermissions: () {},
        ),
      ));
      await tester.pumpAndSettle();
      expect(api.calls.where((c) => c == 'dashboard').length, greaterThanOrEqualTo(2));
    });

    testWidgets('SMS access refused: Home still loads, and says what is missing', (tester) async {
      final r = await pumpHome(tester, gateway: FakePermissionGateway());
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('month_card')), findsOneWidget);
      expect(find.byKey(const Key('status_needsPermission')), findsOneWidget);
      expect(r.services.sync.phase, SyncPhase.unavailable);
      expect(r.services.permissions is FakePermissionGateway, isTrue);
    });

    testWidgets('the last saved figures show at once while the server is slow, then give way to fresh ones', (tester) async {
      phone(tester);
      resetStorage(secure: signedInSecure(), prefs: signedInPrefs());
      final storage = StorageService();
      await storage.saveDashboardCache('local|client@example.com', sampleDashboardJson(), fixedNow.subtract(const Duration(hours: 3)));

      final api = FakeFinanceApi()..delay = (call) => call == 'dashboard' ? const Duration(seconds: 4) : Duration.zero;
      final services = buildServices(api: api);
      await services.session.restore();
      await tester.pumpWidget(appHost(
        services,
        HomeScreen(controller: HomeController(services, clock: () => fixedNow), onOpenTransactions: ({String? month}) {}, onFixPermissions: () {}),
      ));
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pump(const Duration(milliseconds: 100));

      expect(find.byKey(const Key('month_card')), findsOneWidget); // numbers already on screen
      expect(find.byKey(const Key('cached_banner')), findsOneWidget);
      expect(find.textContaining('saved'), findsWidgets);

      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('cached_banner')), findsNothing);
      expect(find.byKey(const Key('month_card')), findsOneWidget);
    });

    testWidgets('a saved copy from another account is never shown', (tester) async {
      phone(tester);
      resetStorage(secure: signedInSecure(), prefs: signedInPrefs());
      await StorageService().saveDashboardCache('local|someone.else@example.com', sampleDashboardJson(), fixedNow);
      final api = FakeFinanceApi()..delay = (call) => call == 'dashboard' ? const Duration(seconds: 3) : Duration.zero;
      final services = buildServices(api: api);
      await services.session.restore();
      await tester.pumpWidget(appHost(
        services,
        HomeScreen(controller: HomeController(services, clock: () => fixedNow), onOpenTransactions: ({String? month}) {}, onFixPermissions: () {}),
      ));
      await tester.pump(const Duration(milliseconds: 200));
      expect(find.byKey(const Key('month_card')), findsNothing);
      expect(find.byKey(const Key('home_loading')), findsOneWidget);
      await tester.pump(const Duration(seconds: 4));
      await tester.pumpAndSettle();
    });

    testWidgets('signing out removes the saved copy', (tester) async {
      resetStorage(secure: signedInSecure(), prefs: signedInPrefs());
      final storage = StorageService();
      await storage.saveDashboardCache('local|client@example.com', sampleDashboardJson(), fixedNow);
      expect(await storage.getDashboardCache('local|client@example.com'), isNotNull);
      await storage.clearSession();
      expect(await storage.getDashboardCache('local|client@example.com'), isNull);
    });

    testWidgets('server down with a saved copy: the figures stay, flagged as possibly old', (tester) async {
      phone(tester);
      resetStorage(secure: signedInSecure(), prefs: signedInPrefs());
      await StorageService().saveDashboardCache('local|client@example.com', sampleDashboardJson(), fixedNow);
      final api = FakeFinanceApi()..offline = true;
      final services = buildServices(api: api);
      await services.session.restore();
      await tester.pumpWidget(appHost(
        services,
        HomeScreen(controller: HomeController(services, clock: () => fixedNow), onOpenTransactions: ({String? month}) {}, onFixPermissions: () {}),
      ));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('month_card')), findsOneWidget);
      expect(find.byKey(const Key('stale_banner')), findsOneWidget);
      expect(find.byKey(const Key('status_offline')), findsOneWidget);
    });

    testWidgets('server down and nothing saved: an error with Retry, never an endless spinner', (tester) async {
      final api = FakeFinanceApi()..offline = true;
      await pumpHome(tester, api: api);
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('home_loading')), findsNothing);
      expect(find.text("Couldn't load this"), findsOneWidget);
      api.offline = false;
      await tester.tap(find.text('Try again'));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('month_card')), findsOneWidget);
    });

    testWidgets('a server that never answers ends in an error after the time limit', (tester) async {
      final api = FakeFinanceApi()..delay = (call) => call == 'dashboard' ? const Duration(minutes: 10) : Duration.zero;
      await pumpHome(tester, api: api, make: (s) => HomeController(s, clock: () => fixedNow, dashboardTimeout: const Duration(seconds: 3)));
      await tester.pump(const Duration(seconds: 1));
      expect(find.byKey(const Key('home_loading')), findsOneWidget);
      await tester.pump(const Duration(seconds: 4));
      expect(find.byKey(const Key('home_loading')), findsNothing);
      expect(find.textContaining('taking too long'), findsOneWidget);
      await tester.pump(const Duration(minutes: 11)); // let the abandoned request's timer run out
    });

    testWidgets('a permission check that never answers does not hold the figures back', (tester) async {
      phone(tester);
      resetStorage(secure: signedInSecure(), prefs: signedInPrefs());
      final services = AppServices(
        storage: StorageService(),
        api: FakeFinanceApi(),
        session: AuthSession(StorageService(), FakeFinanceApi()),
        uploads: FakeUploads(StorageService()),
        permissions: _SilentGateway(),
        captureLog: FakeCaptureLog(),
        smsReader: FakeSmsReader(),
      );
      await services.session.restore();
      await tester.pumpWidget(appHost(
        services,
        HomeScreen(controller: HomeController(services, clock: () => fixedNow), onOpenTransactions: ({String? month}) {}, onFixPermissions: () {}),
      ));
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.byKey(const Key('month_card')), findsOneWidget);
      await tester.pump(const Duration(seconds: 12)); // the time-boxed checks end
    });

    testWidgets('a brand-new account sees the empty state, not an endless loader', (tester) async {
      final api = FakeFinanceApi()..dashboardData = emptyDashboard();
      await pumpHome(tester, api: api);
      await tester.pumpAndSettle();
      expect(find.text('Your dashboard is waiting for data'), findsOneWidget);
      expect(find.byKey(const Key('home_loading')), findsNothing);
    });

    testWidgets('coming back to the app refreshes stale figures only, and re-reads permissions', (tester) async {
      final gateway = _CountingGateway(current: {AppPermission.sms: PermStatus.granted, AppPermission.notificationAccess: PermStatus.granted});
      var clock = fixedNow;
      phone(tester);
      resetStorage(secure: signedInSecure(), prefs: signedInPrefs());
      final api = FakeFinanceApi();
      final services = buildServices(api: api, permissions: gateway);
      await services.session.restore();
      final controller = HomeController(services, clock: () => clock);
      await tester.pumpWidget(appHost(services, HomeScreen(controller: controller, onOpenTransactions: ({String? month}) {}, onFixPermissions: () {})));
      await tester.pumpAndSettle();
      final first = api.calls.where((c) => c == 'dashboard').length;
      final reads = gateway.statusReads;

      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(api.calls.where((c) => c == 'dashboard').length, first); // fresh enough: no new request
      expect(gateway.statusReads, greaterThan(reads)); // but permissions were looked at again

      clock = clock.add(const Duration(minutes: 5));
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(api.calls.where((c) => c == 'dashboard').length, first + 1);
    });

    testWidgets('permissions granted from Settings clear the warning when the app resumes', (tester) async {
      final gateway = FakePermissionGateway();
      await pumpHome(tester, gateway: gateway);
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('status_needsPermission')), findsOneWidget);

      gateway.current[AppPermission.sms] = PermStatus.granted;
      gateway.current[AppPermission.notificationAccess] = PermStatus.granted;
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('status_needsPermission')), findsNothing);
    });

    testWidgets('Transactions can be opened, searched and cleared without changing what Home shows', (tester) async {
      final r = await pumpHome(tester);
      await tester.pumpAndSettle();
      final dashboardCalls = r.api.calls.where((c) => c == 'dashboard').length;
      final before = r.controller.data;

      final tx = TransactionsController(r.services, initialMonth: '2026-10', clock: () => fixedNow);
      tx.refresh();
      await tester.pumpAndSettle();
      tx.applyFilters(const SearchFilters(merchant: 'x'));
      await tester.pumpAndSettle();
      tx.clearResults();
      await tester.pumpAndSettle();

      expect(r.controller.data, same(before));
      expect(find.byKey(const Key('month_card')), findsOneWidget);
      expect(r.api.calls.where((c) => c == 'dashboard').length, dashboardCalls); // nothing there made Home reload
    });

    testWidgets('the shell opens on Home and Home loads although Transactions was never visited', (tester) async {
      phone(tester);
      resetStorage(secure: signedInSecure(), prefs: signedInPrefs());
      final api = FakeFinanceApi();
      final services = buildServices(api: api);
      await services.session.restore();
      await tester.pumpWidget(appHost(services, const MainShell()));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('month_card')), findsOneWidget);
      expect(api.calls, isNot(contains('transactions')));
    });
  });
}

class _ThrowingRequests extends FakePermissionGateway {
  @override
  Future<PermStatus> request(AppPermission permission) async {
    if (permission == AppPermission.notificationAccess) throw PlatformException(code: 'ACTIVITY_NOT_FOUND');
    return super.request(permission);
  }
}
