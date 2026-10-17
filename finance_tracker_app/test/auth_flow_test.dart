import 'package:finance_tracker_app/models/permission_state.dart';
import 'package:finance_tracker_app/screens/auth_screen.dart';
import 'package:finance_tracker_app/screens/startup_gate.dart';
import 'package:finance_tracker_app/services/app_services.dart';
import 'package:finance_tracker_app/services/finance_api.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fake_permission_gateway.dart';
import 'test_support.dart';

void bigPhone(WidgetTester tester) {
  tester.view.physicalSize = const Size(1080, 3200);
  tester.view.devicePixelRatio = 2.5;
  addTearDown(tester.view.reset);
}

Future<void> pumpAuth(WidgetTester tester, AppServices services) async {
  bigPhone(tester);
  await tester.pumpWidget(appHost(services, const AuthScreen()));
  await tester.pumpAndSettle();
}

void main() {
  setUp(resetStorage);

  group('AuthScreen', () {
    testWidgets('empty form shows what is missing and calls nothing', (tester) async {
      final api = FakeFinanceApi();
      await pumpAuth(tester, buildServices(api: api));

      await tester.tap(find.byKey(const Key('auth_submit')));
      await tester.pump();

      expect(find.text('Enter a valid email address'), findsOneWidget);
      expect(find.text('Enter your password'), findsOneWidget);
      expect(api.calls, isEmpty);
    });

    testWidgets('signs in with a trimmed, lower-cased email', (tester) async {
      final api = FakeFinanceApi();
      final services = buildServices(api: api);
      await pumpAuth(tester, services);

      await tester.enterText(find.byKey(const Key('email_field')), '  Client@Example.COM ');
      await tester.enterText(find.byKey(const Key('password_field')), 'secret1');
      await tester.tap(find.byKey(const Key('auth_submit')));
      await tester.pumpAndSettle();

      expect(api.lastEmail, 'client@example.com');
      expect(services.session.isSignedIn, isTrue);
    });

    testWidgets("shows the server's message when sign-in fails and stays signed out", (tester) async {
      final api = FakeFinanceApi()..failNext = const ApiException(ApiErrorKind.server, 'Incorrect password. Please try again.');
      final services = buildServices(api: api);
      await pumpAuth(tester, services);

      await tester.enterText(find.byKey(const Key('email_field')), 'client@example.com');
      await tester.enterText(find.byKey(const Key('password_field')), 'wrong');
      await tester.tap(find.byKey(const Key('auth_submit')));
      await tester.pumpAndSettle();

      expect(find.text('Incorrect password. Please try again.'), findsOneWidget);
      expect(services.session.isSignedIn, isFalse);

      // Retrying after fixing the password works
      await tester.enterText(find.byKey(const Key('password_field')), 'secret1');
      await tester.tap(find.byKey(const Key('auth_submit')));
      await tester.pumpAndSettle();
      expect(services.session.isSignedIn, isTrue);
    });

    testWidgets('a slow server disables the button and shows progress', (tester) async {
      final api = FakeFinanceApi()..delay = (_) => const Duration(seconds: 2);
      await pumpAuth(tester, buildServices(api: api));

      await tester.enterText(find.byKey(const Key('email_field')), 'client@example.com');
      await tester.enterText(find.byKey(const Key('password_field')), 'secret1');
      await tester.tap(find.byKey(const Key('auth_submit')));
      await tester.pump(const Duration(milliseconds: 100));

      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      expect(tester.widget<FilledButton>(find.byKey(const Key('auth_submit'))).onPressed, isNull);
      await tester.pumpAndSettle(const Duration(seconds: 3));
    });

    testWidgets('create account asks for a name, enforces 6 characters and signs the user in', (tester) async {
      final api = FakeFinanceApi();
      final services = buildServices(api: api);
      await pumpAuth(tester, services);

      await tester.tap(find.text('Create account').first);
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('name_field')), findsOneWidget);
      expect(find.byKey(const Key('google_hint')), findsNothing);

      await tester.enterText(find.byKey(const Key('name_field')), 'Asha');
      await tester.enterText(find.byKey(const Key('email_field')), 'asha@example.com');
      await tester.enterText(find.byKey(const Key('password_field')), 'abc');
      await tester.tap(find.byKey(const Key('auth_submit')));
      await tester.pump();
      expect(find.text('Use at least 6 characters'), findsOneWidget);
      expect(api.calls, isEmpty);

      await tester.enterText(find.byKey(const Key('password_field')), 'abcdef');
      await tester.tap(find.byKey(const Key('auth_submit')));
      await tester.pumpAndSettle();
      expect(api.calls, ['register']);
      expect(services.session.user?.name, 'Asha');
    });

    testWidgets('tells Google / Microsoft users how to get a password', (tester) async {
      await pumpAuth(tester, buildServices());
      expect(find.byKey(const Key('google_hint')), findsOneWidget);
      expect(find.textContaining('Mobile app password'), findsOneWidget);
    });

    testWidgets('the password can be revealed', (tester) async {
      await pumpAuth(tester, buildServices());
      TextField field() => tester.widget<TextField>(find.byKey(const Key('password_field')));
      expect(field().obscureText, isTrue);
      await tester.tap(find.byTooltip('Show password'));
      await tester.pump();
      expect(field().obscureText, isFalse);
    });
  });

  group('StartupGate', () {
    Future<AppServices> pumpGate(
      WidgetTester tester, {
      FakePermissionGateway? gateway,
      Map<String, String>? secure,
      Map<String, Object>? prefs,
    }) async {
      bigPhone(tester);
      resetStorage(secure: secure ?? {}, prefs: prefs ?? {});
      final services = buildServices();
      await tester.pumpWidget(ServicesScope(
        services: services,
        child: MaterialApp(
          home: StartupGate(gateway: gateway ?? FakePermissionGateway(), home: const Scaffold(body: Text('HOME'))),
        ),
      ));
      await tester.pumpAndSettle();
      return services;
    }

    FakePermissionGateway allGranted() => FakePermissionGateway(current: {
          AppPermission.sms: PermStatus.granted,
          AppPermission.notificationAccess: PermStatus.granted,
        });

    testWidgets('a fresh install starts at sign-in', (tester) async {
      await pumpGate(tester);
      expect(find.text('Sign in to see your payments'), findsOneWidget);
      expect(find.text('HOME'), findsNothing);
    });

    testWidgets('a returning, fully set-up user goes straight to the app', (tester) async {
      await pumpGate(tester, gateway: allGranted(), secure: signedInSecure(), prefs: signedInPrefs());
      expect(find.text('HOME'), findsOneWidget);
    });

    testWidgets('a signed-in user missing permissions sees onboarding', (tester) async {
      await pumpGate(tester, secure: signedInSecure(), prefs: signedInPrefs());
      expect(find.text('Set up Finance Tracker'), findsOneWidget);
      expect(find.text('Signed in as client@example.com'), findsOneWidget);
    });

    testWidgets('a user who skipped onboarding is not nagged again', (tester) async {
      await pumpGate(
        tester,
        secure: signedInSecure(),
        prefs: signedInPrefs(more: {'finance_tracker_onboarding_skipped': true}),
      );
      expect(find.text('HOME'), findsOneWidget);
    });

    testWidgets('signing in moves on to onboarding, and signing out comes back to sign-in', (tester) async {
      final services = await pumpGate(tester);

      await tester.enterText(find.byKey(const Key('email_field')), 'client@example.com');
      await tester.enterText(find.byKey(const Key('password_field')), 'secret1');
      await tester.tap(find.byKey(const Key('auth_submit')));
      await tester.pumpAndSettle();
      expect(find.text('Set up Finance Tracker'), findsOneWidget);

      await services.session.signOut();
      await tester.pumpAndSettle();
      expect(find.text('Sign in to see your payments'), findsOneWidget);
    });

    testWidgets('an expired session explains itself on the sign-in screen', (tester) async {
      final services = await pumpGate(tester, gateway: allGranted(), secure: signedInSecure(), prefs: signedInPrefs());
      expect(find.text('HOME'), findsOneWidget);

      await services.session.expire();
      await tester.pumpAndSettle();

      expect(find.text('Sign in to see your payments'), findsOneWidget);
      expect(find.text('Your session expired. Please sign in again.'), findsOneWidget);
    });
  });
}
