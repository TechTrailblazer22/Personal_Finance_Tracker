import 'dart:convert';

import 'package:finance_tracker_app/models/finance_models.dart';
import 'package:finance_tracker_app/screens/auth_screen.dart';
import 'package:finance_tracker_app/screens/more_screen.dart';
import 'package:finance_tracker_app/services/api_client.dart';
import 'package:finance_tracker_app/services/finance_api.dart';
import 'package:finance_tracker_app/services/storage_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'test_support.dart';

http.Response json(Object body, [int status = 200]) =>
    http.Response(jsonEncode(body), status, headers: {'content-type': 'application/json'});

/// Every kind of address an older version, a typo or a stray tap could have left on a phone.
const poisoned = [
  'https://aditya-finance-backend.onrender.com/api',
  'https://aditya-finance-backend.onrender.com/api/',
  'https://aditya-finance-backend.onrender.com/api/health',
  'https://aditya-finance-backend.onrender.com/notifications',
  'https://aditya-finance-backend.onrender.com/sms/bulk',
  'https://aditya-finance-frontend.onrender.com',
  'http://192.168.1.2:8000',
  'http://10.0.2.2:8000',
  'http://192.168.1.2',
  'aditya-finance-backend.onrender.com/api',
  'not a url at all',
  '   ',
  '',
  'https://',
  'ftp://example.com',
  'https://example.com/some/other/path',
];

void main() {
  group('a client can never end up on a bad server address', () {
    for (final bad in poisoned) {
      test('saved "$bad" is ignored, deleted, and the built-in server is used', () async {
        resetStorage(prefs: {'finance_tracker_server_url': bad});
        final storage = StorageService();

        expect(await storage.getServerUrl(), defaultServerUrl);

        final prefs = await SharedPreferences.getInstance();
        expect(prefs.containsKey('finance_tracker_server_url'), isFalse, reason: 'the stale value is purged for good');
        expect(await storage.getServerUrl(), defaultServerUrl);
      });
    }

    test('the default is the production Render backend', () {
      expect(defaultServerUrl, 'https://aditya-finance-backend.onrender.com');
    });

    test('a fresh install uses the default', () async {
      resetStorage();
      expect(await StorageService().getServerUrl(), defaultServerUrl);
    });

    test('trying to save a custom address as a normal user has no effect', () async {
      resetStorage();
      final storage = StorageService();
      await storage.setServerUrl('http://evil.test');
      expect(await storage.getServerUrl(), defaultServerUrl);
    });

    test('NO endpoint the app calls can ever produce /api/api or a wrong host, whatever was saved', () async {
      for (final bad in poisoned) {
        resetStorage(secure: signedInSecure(), prefs: {'finance_tracker_server_url': bad});
        final storage = StorageService();
        final requested = <Uri>[];
        final client = MockClient((req) async {
          requested.add(req.url);
          if (req.url.path.endsWith('/auth/login') || req.url.path.endsWith('/auth/register')) {
            return json({'token': 't', 'user': {'sub': 'local|a@b.com', 'email': 'a@b.com', 'name': 'A'}});
          }
          if (req.url.path.contains('/transactions') && req.method == 'GET') {
            return json({'items': [], 'total': 0, 'categories': [], 'period_summary': {}});
          }
          if (req.url.path.endsWith('/bills')) return json({'items': [], 'pending_count': 0, 'pending_amount': 0});
          if (req.url.path.endsWith('/subscriptions')) return json({'items': [], 'total_monthly': 0});
          if (req.url.path.endsWith('/imported/sms')) return json({'removed': 0});
          if (req.url.path.endsWith('/sms/bulk')) return json({'imported': 0, 'duplicates': 0, 'ignored': 0});
          if (req.url.path.endsWith('/health')) return json({'status': 'ok'});
          return json({'status': 'ok', 'processed': true});
        });

        final api = HttpFinanceApi(storage, client: client);
        final uploads = ApiClient(storageService: storage, httpClient: client);

        await api.signIn('a@b.com', 'secret1');
        await api.register('A', 'a@b.com', 'secret1');
        await api.transactions(const TxnQuery(month: '2026-09'));
        await api.updateCategory(1, 'Food');
        await api.markNotATransaction(1);
        await api.clearSmsImports();
        await api.addManual(const ManualTxn(date: '2026-09-01', amount: 1, merchant: 'x', type: 'debit'));
        await api.bills();
        await api.payBill(1);
        await api.subscriptions();
        await uploads.bulkImportSms([
          {'sender': 'x', 'body': 'y', 'received_at': 1}
        ]);
        await uploads.sendNotification({'package_name': 'p', 'posted_at': 1});
        await uploads.testHealthConnection(await storage.getServerUrl());

        expect(requested, isNotEmpty);
        for (final uri in requested) {
          expect(uri.host, 'aditya-finance-backend.onrender.com', reason: 'saved "$bad" -> $uri');
          expect(uri.scheme, 'https', reason: '$uri');
          expect(uri.path.contains('/api/api'), isFalse, reason: '$uri');
          expect(uri.path.startsWith('/api/') || uri.path == '/notifications' || uri.path == '/sms/bulk' || uri.path == '/health', isTrue, reason: '$uri');
        }
      }
    });

    test('sign-in works against a server whose previous saved address was broken', () async {
      resetStorage(prefs: {'finance_tracker_server_url': 'https://aditya-finance-backend.onrender.com/api'});
      late Uri requested;
      final api = HttpFinanceApi(StorageService(), client: MockClient((req) async {
        requested = req.url;
        return json({'token': 't', 'user': {'sub': 'local|a@b.com', 'email': 'a@b.com', 'name': 'A'}});
      }));

      await api.signIn('a@b.com', 'secret1');
      expect(requested.toString(), 'https://aditya-finance-backend.onrender.com/api/auth/login');
    });

    test('a client build pins its own address, still ignoring anything saved', () async {
      // The compiled-in value comes from --dart-define; here we check the pinned path through builtInServerUrl
      resetStorage(prefs: {'finance_tracker_server_url': 'https://wrong.test'});
      final storage = StorageService();
      expect(await storage.getServerUrl(), storage.builtInServerUrl);
    });
  });

  group('developer mode (hidden, off for clients)', () {
    test('is off by default', () async {
      resetStorage();
      expect(await StorageService().isDeveloperMode(), isFalse);
    });

    test('lets a developer point at a local server, cleaned of stray paths', () async {
      resetStorage();
      final storage = StorageService();
      await storage.setDeveloperMode(true);
      await storage.setServerUrl('192.168.1.2:8000/api/');
      expect(await storage.getServerUrl(), 'http://192.168.1.2:8000');
    });

    test('turning it off forgets the custom address immediately and for good', () async {
      resetStorage();
      final storage = StorageService();
      await storage.setDeveloperMode(true);
      await storage.setServerUrl('http://192.168.1.2:8000');
      await storage.setDeveloperMode(false);

      expect(await storage.getServerUrl(), defaultServerUrl);
      await storage.setDeveloperMode(true); // even if switched on again later
      expect(await storage.getServerUrl(), defaultServerUrl);
    });

    test('saving the built-in address in developer mode just clears the override', () async {
      resetStorage();
      final storage = StorageService();
      await storage.setDeveloperMode(true);
      await storage.setServerUrl(defaultServerUrl);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.containsKey('finance_tracker_server_url'), isFalse);
    });
  });

  group('normalizeServerUrl (developer overrides)', () {
    test('strips what the app adds itself', () {
      for (final (input, expected) in [
        ('https://x.test/api', 'https://x.test'),
        ('https://x.test/api/', 'https://x.test'),
        ('https://x.test/api/health', 'https://x.test'),
        ('https://x.test/notifications', 'https://x.test'),
        ('https://x.test/sms/bulk', 'https://x.test'),
        ('  https://x.test/api?token=1#top  ', 'https://x.test'),
        ('x.test', 'https://x.test'),
        ('192.168.1.2:8000', 'http://192.168.1.2:8000'),
        ('localhost:8000/api', 'http://localhost:8000'),
        ('https://example.com/finance/api', 'https://example.com/finance'),
        ('   ', ''),
      ]) {
        expect(normalizeServerUrl(input), expected, reason: input);
      }
    });
  });

  group('a missing endpoint is explained without asking the user to fix anything', () {
    test('a bare "Not Found" gives a calm message, flags it, and mentions no settings', () async {
      resetStorage();
      final api = HttpFinanceApi(StorageService(), client: MockClient((_) async => json({'detail': 'Not Found'}, 404)));

      await expectLater(
        api.signIn('a@b.com', 'secret1'),
        throwsA(isA<ApiException>()
            .having((e) => e.addressProblem, 'flagged', isTrue)
            .having((e) => e.message, 'message', allOf(contains('update the app'), isNot(contains('address')), isNot(contains('settings'))))),
      );
    });

    test("the server's own 404 explanations are shown as they are", () async {
      resetStorage();
      final api = HttpFinanceApi(
        StorageService(),
        client: MockClient((_) async => json({'detail': 'No account found with this email. Please sign up.'}, 404)),
      );
      await expectLater(
        api.signIn('a@b.com', 'x'),
        throwsA(isA<ApiException>().having((e) => e.message, 'm', 'No account found with this email. Please sign up.')),
      );
    });
  });

  group('nothing server-related is visible to a client', () {
    void phone(WidgetTester tester) {
      tester.view.physicalSize = const Size(1080, 3200);
      tester.view.devicePixelRatio = 2.5;
      addTearDown(tester.view.reset);
    }

    testWidgets('the sign-in screen has no connection or address controls, also after an error', (tester) async {
      phone(tester);
      resetStorage();
      final api = FakeFinanceApi()
        ..failNext = const ApiException(ApiErrorKind.server, 'The app could not reach its service. Please update the app.', statusCode: 404, addressProblem: true);
      await tester.pumpWidget(appHost(buildServices(api: api), const AuthScreen()));
      await tester.pumpAndSettle();

      Future<void> expectNoServerUi() async {
        for (final text in ['Connection settings', 'Fix address', 'Server address', 'Test', 'Use default']) {
          expect(find.text(text), findsNothing, reason: text);
        }
        expect(find.byKey(const Key('connection_settings')), findsNothing);
      }

      await expectNoServerUi();
      await tester.enterText(find.byKey(const Key('email_field')), 'a@b.com');
      await tester.enterText(find.byKey(const Key('password_field')), 'secret1');
      await tester.tap(find.byKey(const Key('auth_submit')));
      await tester.pumpAndSettle();
      expect(find.textContaining('could not reach its service'), findsOneWidget);
      await expectNoServerUi();
    });

    testWidgets('More shows no server or developer entry for a client', (tester) async {
      phone(tester);
      resetStorage(secure: signedInSecure(), prefs: signedInPrefs());
      final services = buildServices();
      await services.session.restore();
      await tester.pumpWidget(appHost(services, MoreScreen(onFixPermissions: () {})));
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('open_advanced')), findsNothing);
      expect(find.text('Developer options'), findsNothing);
      expect(find.text('Advanced'), findsNothing);
      expect(find.text('Server'), findsNothing);
    });

    testWidgets('six taps on the account picture do nothing; the seventh unlocks developer options', (tester) async {
      phone(tester);
      resetStorage(secure: signedInSecure(), prefs: signedInPrefs());
      final services = buildServices();
      await services.session.restore();
      await tester.pumpWidget(appHost(services, MoreScreen(onFixPermissions: () {})));
      await tester.pumpAndSettle();

      for (var i = 0; i < 6; i++) {
        await tester.tap(find.byKey(const Key('account_avatar')));
        await tester.pump();
      }
      expect(find.byKey(const Key('open_advanced')), findsNothing);
      expect(await services.storage.isDeveloperMode(), isFalse);

      await tester.tap(find.byKey(const Key('account_avatar')));
      await tester.pumpAndSettle();
      expect(find.text('Developer options unlocked'), findsOneWidget);
      // The entry sits at the bottom of a list that is longer than this screen
      await tester.scrollUntilVisible(find.byKey(const Key('open_advanced')), 200, scrollable: find.byType(Scrollable).first);
      expect(find.byKey(const Key('open_advanced')), findsOneWidget);
      expect(await services.storage.isDeveloperMode(), isTrue);
    });

    testWidgets('a single tap on About just shows the app description', (tester) async {
      phone(tester);
      resetStorage(secure: signedInSecure(), prefs: signedInPrefs());
      final services = buildServices();
      await services.session.restore();
      await tester.pumpWidget(appHost(services, MoreScreen(onFixPermissions: () {})));
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(find.byKey(const Key('open_about')), 200, scrollable: find.byType(Scrollable).first);

      await tester.tap(find.byKey(const Key('open_about')));
      await tester.pumpAndSettle();
      expect(find.textContaining('Captures your bank and UPI payments'), findsOneWidget);
    });
  });
}
