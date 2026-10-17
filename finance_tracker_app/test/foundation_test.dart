import 'dart:async';
import 'dart:convert';

import 'package:finance_tracker_app/models/finance_models.dart';
import 'package:finance_tracker_app/models/period_summary.dart';
import 'package:finance_tracker_app/services/auth_session.dart';
import 'package:finance_tracker_app/services/finance_api.dart';
import 'package:finance_tracker_app/services/latest_request.dart';
import 'package:finance_tracker_app/services/storage_service.dart';
import 'package:finance_tracker_app/ui/format.dart';
import 'package:finance_tracker_app/ui/theme.dart';
import 'package:finance_tracker_app/ui/widgets.dart';
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

void resetStorage({Map<String, String> secure = const {}, Map<String, Object> prefs = const {}}) {
  FlutterSecureStorage.setMockInitialValues(Map<String, String>.of(secure));
  SharedPreferences.setMockInitialValues(Map<String, Object>.of(prefs));
}

http.Response json(Object body, [int status = 200]) =>
    http.Response(jsonEncode(body), status, headers: {'content-type': 'application/json'});

void main() {
  group('formatting', () {
    test('rupees use Indian digit grouping', () {
      expect(formatInr(1234567.5), '₹12,34,567.50');
      expect(formatInr(0), '₹0.00');
      expect(formatSignedInr(500, credit: true), '+₹500.00');
      expect(formatSignedInr(500, credit: false), '-₹500.00');
    });

    test('days read naturally', () {
      final now = DateTime(2026, 10, 18);
      expect(friendlyDay('2026-10-18', now: now), 'Today');
      expect(friendlyDay('2026-10-17', now: now), 'Yesterday');
      expect(friendlyDay('2026-09-05', now: now), 'Sat, 5 Sep 2026');
      expect(friendlyDay('garbage', now: now), 'garbage');
    });

    test('months', () {
      expect(monthLabel('2026-09'), 'September 2026');
      expect(recentMonthKeys(DateTime(2026, 2, 10), count: 4), ['2026-02', '2026-01', '2025-12', '2025-11']);
    });
  });

  group('latest request gate', () {
    test('a slow old response cannot win over a newer one', () async {
      final gate = LatestGate();
      var shown = '';
      Future<void> load(String month, int ms) async {
        final id = gate.begin();
        await Future<void>.delayed(Duration(milliseconds: ms));
        if (gate.isLatest(id)) shown = month;
      }

      await Future.wait([load('october', 40), load('september', 5)]);
      expect(shown, 'september');
    });
  });

  group('FinanceApi', () {
    late StorageService storage;
    setUp(() {
      resetStorage(secure: {'finance_tracker_session_token': 'tok123'}, prefs: {'finance_tracker_server_url': 'https://srv.test'});
      storage = StorageService();
    });

    test('sends the session token and only the filters that are set', () async {
      late http.Request seen;
      final api = HttpFinanceApi(storage, client: MockClient((req) async {
        seen = req;
        return json({
          'total': 1,
          'categories': ['Food', 'Other'],
          'items': [
            {'id': 7, 'date': '2026-09-05', 'display_date': '2026-09-05', 'time': '14:32', 'amount': 300.0, 'type': 'debit', 'merchant': 'Swiggy', 'category': 'Food'}
          ],
          'period_summary': {'total_credit': 0, 'total_debit': 300.0, 'net': -300.0, 'credit_count': 0, 'debit_count': 1},
        });
      }));

      final page = await api.transactions(const TxnQuery(month: '2026-09', q: ' swiggy ', limit: 20));

      expect(seen.url.path, '/api/transactions');
      expect(seen.url.queryParameters, {'month': '2026-09', 'q': 'swiggy', 'limit': '20', 'offset': '0'});
      expect(seen.headers['Authorization'], 'Bearer tok123');
      expect(page.items.single.time, '14:32');
      expect(page.categories, ['Food', 'Other']);
      expect(page.summary.debit, 300.0);
      expect(page.summary.net, -300.0);
    });

    test('an expired session signs the user out and explains it', () async {
      var signedOut = 0;
      final api = HttpFinanceApi(storage, client: MockClient((_) async => json({'detail': 'Token has expired'}, 401)))
        ..onUnauthorized = () => signedOut++;

      await expectLater(
        api.bills(),
        throwsA(isA<ApiException>().having((e) => e.kind, 'kind', ApiErrorKind.unauthorized).having((e) => e.message, 'message', contains('sign in again'))),
      );
      expect(signedOut, 1);
    });

    test('a wrong password shows the server message and does not trigger sign-out', () async {
      var signedOut = 0;
      final api = HttpFinanceApi(storage, client: MockClient((_) async => json({'detail': 'Incorrect password. Please try again.'}, 401)))
        ..onUnauthorized = () => signedOut++;

      await expectLater(api.signIn('a@b.com', 'x'), throwsA(isA<ApiException>().having((e) => e.message, 'message', 'Incorrect password. Please try again.')));
      expect(signedOut, 0);
    });

    test('slow or unreachable servers become friendly network errors', () async {
      final slow = HttpFinanceApi(storage, timeout: const Duration(milliseconds: 20), client: MockClient((_) => Completer<http.Response>().future));
      await expectLater(slow.bills(), throwsA(isA<ApiException>().having((e) => e.kind, 'kind', ApiErrorKind.network).having((e) => e.message, 'm', contains('waking up'))));

      final down = HttpFinanceApi(storage, client: MockClient((_) async => throw http.ClientException('boom')));
      await expectLater(down.bills(), throwsA(isA<ApiException>().having((e) => e.kind, 'kind', ApiErrorKind.network)));
    });

    test('server errors without a body still produce a readable message', () async {
      final api = HttpFinanceApi(storage, client: MockClient((_) async => http.Response('<html>', 502)));
      await expectLater(api.bills(), throwsA(isA<ApiException>().having((e) => e.message, 'm', contains('502'))));
    });

    test('write calls hit the right endpoints', () async {
      final calls = <String>[];
      final api = HttpFinanceApi(storage, client: MockClient((req) async {
        calls.add('${req.method} ${req.url.path}');
        return json(req.url.path.endsWith('/sms') ? {'removed': 8} : {'status': 'ok'});
      }));

      await api.updateCategory(5, 'Food');
      await api.markNotATransaction(6);
      await api.payBill(7);
      expect(await api.clearSmsImports(), 8);
      await api.addManual(const ManualTxn(date: '2026-10-18', amount: 50, merchant: 'Chai', type: 'debit'));

      expect(calls, [
        'PUT /api/transactions/5/category',
        'POST /api/transactions/6/not-a-transaction',
        'PUT /api/bills/7/pay',
        'DELETE /api/transactions/imported/sms',
        'POST /api/transactions/manual',
      ]);
    });
  });

  group('AuthSession', () {
    late StorageService storage;
    late _FakeAuthApi api;
    late AuthSession session;
    setUp(() {
      resetStorage();
      storage = StorageService();
      api = _FakeAuthApi();
      session = AuthSession(storage, api);
    });

    test('starts signed out on a fresh install', () async {
      await session.restore();
      expect(session.status, SessionStatus.signedOut);
    });

    test('sign-in is remembered across launches and normalises the email', () async {
      await session.restore();
      await session.signIn('  Client@Example.COM ', 'secret1');
      expect(api.lastEmail, 'client@example.com');
      expect(session.isSignedIn, isTrue);

      final relaunched = AuthSession(StorageService(), api);
      await relaunched.restore();
      expect(relaunched.isSignedIn, isTrue);
      expect(relaunched.user?.email, 'client@example.com');
      expect(await storage.getIngestToken(), 'jwt-token'); // uploads use the same session
    });

    test('a failed sign-in leaves the user signed out', () async {
      api.fail = true;
      await session.restore();
      await expectLater(session.signIn('a@b.com', 'bad'), throwsA(isA<ApiException>()));
      expect(session.isSignedIn, isFalse);
    });

    test('an expired session returns to sign-in with an explanation', () async {
      await session.signIn('a@b.com', 'secret1');
      await session.expire();
      expect(session.status, SessionStatus.signedOut);
      expect(session.notice, contains('expired'));
      expect(await storage.getSessionToken(), isNull);

      await session.signIn('a@b.com', 'secret1');
      expect(session.notice, isNull);
    });

    test('registering signs the new user in', () async {
      await session.register(' Asha ', 'asha@example.com', 'secret1');
      expect(session.user?.email, 'asha@example.com');
      expect(session.isSignedIn, isTrue);
    });
  });

  group('shared widgets', () {
    Widget host(Widget child, [Brightness b = Brightness.light]) => MaterialApp(theme: buildAppTheme(b), home: Scaffold(body: child));

    testWidgets('SummaryRow shows credit, debit and net with rupee grouping', (tester) async {
      const summary = PeriodSummary(credit: 150000, debit: 500.5, creditCount: 2, debitCount: 1);
      await tester.pumpWidget(host(const SummaryRow(summary: summary)));

      expect(find.text('₹1,50,000.00'), findsOneWidget);
      expect(find.text('₹500.50'), findsOneWidget);
      expect(find.text('+₹1,49,499.50'), findsOneWidget);
      expect(find.text('2 transactions'), findsOneWidget);
      expect(find.text('1 transaction'), findsOneWidget);
    });

    testWidgets('SummaryRow mentions investments separately and signs negative net', (tester) async {
      const summary = PeriodSummary(credit: 100, debit: 350, invested: 14586);
      await tester.pumpWidget(host(const SummaryRow(summary: summary)));
      expect(find.text('-₹250.00'), findsOneWidget);
      expect(find.textContaining('Invested'), findsOneWidget);
    });

    testWidgets('ErrorState offers a working retry', (tester) async {
      var retries = 0;
      await tester.pumpWidget(host(ErrorState(message: 'No internet', onRetry: () => retries++)));
      await tester.tap(find.text('Try again'));
      expect(retries, 1);
      expect(find.text('No internet'), findsOneWidget);
    });

    testWidgets('AmountText exposes a spoken label', (tester) async {
      await tester.pumpWidget(host(const AmountText(250, credit: false)));
      expect(find.bySemanticsLabel('Debit ₹250.00'), findsOneWidget);
    });

    test('status colours keep at least 4.5:1 contrast on their surfaces in both themes', () {
      double contrast(Color a, Color b) {
        final l1 = a.computeLuminance(), l2 = b.computeLuminance();
        final hi = l1 > l2 ? l1 : l2, lo = l1 > l2 ? l2 : l1;
        return (hi + 0.05) / (lo + 0.05);
      }

      for (final brightness in Brightness.values) {
        final scheme = buildAppTheme(brightness).colorScheme;
        final colors = brightness == Brightness.dark
            ? [const Color(0xFF6FD6A0), const Color(0xFFFF8A80), const Color(0xFFFFCA6B), const Color(0xFF8AB4F8)]
            : [const Color(0xFF1B7F4B), const Color(0xFFC62828), const Color(0xFF8A5A00), const Color(0xFF1A56B8)];
        for (final c in colors) {
          expect(contrast(c, scheme.surface), greaterThanOrEqualTo(4.5), reason: '$brightness $c on surface');
          expect(contrast(c, scheme.surfaceContainerLow), greaterThanOrEqualTo(4.5), reason: '$brightness $c on card');
        }
      }
    });
  });
}

class _FakeAuthApi implements FinanceApi {
  bool fail = false;
  String? lastEmail;

  AuthResult _result(String email) {
    lastEmail = email;
    if (fail) throw const ApiException(ApiErrorKind.server, 'Incorrect password. Please try again.');
    return AuthResult('jwt-token', SessionUser(sub: 'local|$email', email: email, name: 'Client'));
  }

  @override
  Future<AuthResult> signIn(String email, String password) async => _result(email);

  @override
  Future<AuthResult> register(String name, String email, String password) async => _result(email);

  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError();
}
