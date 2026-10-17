import 'dart:convert';

import 'package:finance_tracker_app/screens/auth_screen.dart';
import 'package:finance_tracker_app/services/finance_api.dart';
import 'package:finance_tracker_app/services/storage_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'test_support.dart';

http.Response json(Object body, [int status = 200]) =>
    http.Response(jsonEncode(body), status, headers: {'content-type': 'application/json'});

void main() {
  group('normalizeServerUrl', () {
    test('strips what the app adds itself, which is what caused "Not Found"', () {
      for (final (input, expected) in [
        ('https://aditya-finance-backend.onrender.com', 'https://aditya-finance-backend.onrender.com'),
        ('https://aditya-finance-backend.onrender.com/', 'https://aditya-finance-backend.onrender.com'),
        ('https://aditya-finance-backend.onrender.com/api', 'https://aditya-finance-backend.onrender.com'),
        ('https://aditya-finance-backend.onrender.com/api/', 'https://aditya-finance-backend.onrender.com'),
        ('https://aditya-finance-backend.onrender.com/health', 'https://aditya-finance-backend.onrender.com'),
        ('https://aditya-finance-backend.onrender.com/api/health', 'https://aditya-finance-backend.onrender.com'),
        ('https://aditya-finance-backend.onrender.com/notifications', 'https://aditya-finance-backend.onrender.com'),
        ('https://aditya-finance-backend.onrender.com/sms/bulk', 'https://aditya-finance-backend.onrender.com'),
        ('https://aditya-finance-backend.onrender.com/api/sms/bulk', 'https://aditya-finance-backend.onrender.com'),
        ('  https://x.test/api?token=1#top  ', 'https://x.test'),
      ]) {
        expect(normalizeServerUrl(input), expected, reason: input);
      }
    });

    test('adds a scheme when it is missing', () {
      expect(normalizeServerUrl('aditya-finance-backend.onrender.com'), 'https://aditya-finance-backend.onrender.com');
      expect(normalizeServerUrl('192.168.1.2:8000'), 'http://192.168.1.2:8000');
      expect(normalizeServerUrl('localhost:8000/api'), 'http://localhost:8000');
    });

    test('keeps ports and deliberate sub-paths, and blank stays blank', () {
      expect(normalizeServerUrl('http://10.0.2.2:8000'), 'http://10.0.2.2:8000');
      expect(normalizeServerUrl('https://example.com/finance'), 'https://example.com/finance');
      expect(normalizeServerUrl('https://example.com/finance/api'), 'https://example.com/finance');
      expect(normalizeServerUrl('   '), '');
    });
  });

  group('StorageService', () {
    test('an address saved by an older version heals itself on read', () async {
      resetStorage(prefs: {'finance_tracker_server_url': 'https://aditya-finance-backend.onrender.com/api/'});
      expect(await StorageService().getServerUrl(), 'https://aditya-finance-backend.onrender.com');
    });

    test('saving cleans the address; saving blank, or resetting, returns to the default', () async {
      resetStorage();
      final storage = StorageService();
      await storage.setServerUrl('my.server.test/api');
      expect(await storage.getServerUrl(), 'https://my.server.test');

      await storage.setServerUrl('  ');
      expect(await storage.getServerUrl(), defaultServerUrl);

      await storage.setServerUrl('https://other.test');
      await storage.resetServerUrl();
      expect(await storage.getServerUrl(), defaultServerUrl);
    });
  });

  group('a wrong address is reported as one', () {
    test('a bare "Not Found" from the server becomes a clear address problem', () async {
      resetStorage(prefs: {'finance_tracker_server_url': 'https://srv.test'});
      final api = HttpFinanceApi(StorageService(), client: MockClient((_) async => json({'detail': 'Not Found'}, 404)));

      await expectLater(
        api.signIn('a@b.com', 'secret1'),
        throwsA(isA<ApiException>()
            .having((e) => e.addressProblem, 'addressProblem', isTrue)
            .having((e) => e.message, 'message', allOf(contains('srv.test'), contains('address')))),
      );
    });

    test('a non-JSON 404 page (wrong site entirely) is also an address problem', () async {
      resetStorage(prefs: {'finance_tracker_server_url': 'https://srv.test'});
      final api = HttpFinanceApi(StorageService(), client: MockClient((_) async => http.Response('<html>404</html>', 404)));
      await expectLater(api.signIn('a@b.com', 'x'), throwsA(isA<ApiException>().having((e) => e.addressProblem, 'p', isTrue)));
    });

    test('the server\'s own 404 explanations are NOT mistaken for a wrong address', () async {
      resetStorage(prefs: {'finance_tracker_server_url': 'https://srv.test'});
      final api = HttpFinanceApi(
        StorageService(),
        client: MockClient((_) async => json({'detail': 'No account found with this email. Please sign up.'}, 404)),
      );
      await expectLater(
        api.signIn('a@b.com', 'x'),
        throwsA(isA<ApiException>()
            .having((e) => e.addressProblem, 'p', isFalse)
            .having((e) => e.message, 'm', 'No account found with this email. Please sign up.')),
      );
    });

    test('a stale saved address ending in /api no longer breaks sign-in at all', () async {
      resetStorage(prefs: {'finance_tracker_server_url': 'https://srv.test/api'});
      late Uri requested;
      final api = HttpFinanceApi(StorageService(), client: MockClient((req) async {
        requested = req.url;
        return json({'token': 't', 'user': {'sub': 'local|a@b.com', 'email': 'a@b.com', 'name': 'A'}});
      }));

      await api.signIn('a@b.com', 'secret1');
      expect(requested.toString(), 'https://srv.test/api/auth/login'); // not /api/api/auth/login
    });
  });

  group('fixing it from the sign-in screen', () {
    Future<FakeUploads> pumpAuth(WidgetTester tester, FakeFinanceApi api, {Map<String, Object> prefs = const {}}) async {
      tester.view.physicalSize = const Size(1080, 3200);
      tester.view.devicePixelRatio = 2.5;
      addTearDown(tester.view.reset);
      resetStorage(prefs: prefs);
      final uploads = FakeUploads(StorageService());
      await tester.pumpWidget(appHost(buildServices(api: api, uploads: uploads), const AuthScreen()));
      await tester.pumpAndSettle();
      return uploads;
    }

    testWidgets('a wrong-address failure offers "Fix address", which opens the settings', (tester) async {
      final api = FakeFinanceApi()
        ..failNext = const ApiException(ApiErrorKind.server, "Can't find the Finance Tracker service at old.test.", statusCode: 404, addressProblem: true);
      await pumpAuth(tester, api);

      await tester.enterText(find.byKey(const Key('email_field')), 'a@b.com');
      await tester.enterText(find.byKey(const Key('password_field')), 'secret1');
      await tester.tap(find.byKey(const Key('auth_submit')));
      await tester.pumpAndSettle();

      expect(find.textContaining("Can't find the Finance Tracker service"), findsOneWidget);
      await tester.tap(find.text('Fix address'));
      await tester.pumpAndSettle();
      expect(find.text('Connection settings'), findsWidgets);
      expect(find.byKey(const Key('server_address_field')), findsOneWidget);
    });

    testWidgets('other errors do not show the address action', (tester) async {
      final api = FakeFinanceApi()..failNext = const ApiException(ApiErrorKind.server, 'Incorrect password. Please try again.');
      await pumpAuth(tester, api);
      await tester.enterText(find.byKey(const Key('email_field')), 'a@b.com');
      await tester.enterText(find.byKey(const Key('password_field')), 'x');
      await tester.tap(find.byKey(const Key('auth_submit')));
      await tester.pumpAndSettle();
      expect(find.text('Fix address'), findsNothing);
    });

    testWidgets('the dialog shows the cleaned current address, previews changes, and saves them', (tester) async {
      await pumpAuth(tester, FakeFinanceApi(), prefs: {'finance_tracker_server_url': 'https://old.test/api'});

      await tester.tap(find.byKey(const Key('connection_settings')));
      await tester.pumpAndSettle();
      expect(find.widgetWithText(TextField, 'https://old.test'), findsOneWidget); // healed on read

      await tester.enterText(find.byKey(const Key('server_address_field')), 'new.test/api/');
      await tester.pump();
      expect(find.text('Will be saved as https://new.test'), findsOneWidget);

      await tester.tap(find.byKey(const Key('address_save')));
      await tester.pumpAndSettle();
      expect(await StorageService().getServerUrl(), 'https://new.test');
    });

    testWidgets('Test reports whether the address works', (tester) async {
      final uploads = await pumpAuth(tester, FakeFinanceApi());
      await tester.tap(find.byKey(const Key('connection_settings')));
      await tester.pumpAndSettle();

      await tester.enterText(find.byKey(const Key('server_address_field')), 'https://good.test');
      await tester.tap(find.byKey(const Key('address_test')));
      await tester.pumpAndSettle();
      expect(find.text('Connected. This address works.'), findsOneWidget);
      expect(uploads.testedUrls.last, 'https://good.test');
    });

    testWidgets('Use default puts the built-in address back', (tester) async {
      await pumpAuth(tester, FakeFinanceApi(), prefs: {'finance_tracker_server_url': 'https://wrong.test'});
      await tester.tap(find.byKey(const Key('connection_settings')));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('address_default')));
      await tester.pumpAndSettle();
      expect(find.widgetWithText(TextField, defaultServerUrl), findsOneWidget);
      await tester.tap(find.byKey(const Key('address_save')));
      await tester.pumpAndSettle();
      expect(await StorageService().getServerUrl(), defaultServerUrl);
    });
  });
}
