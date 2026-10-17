import 'package:finance_tracker_app/models/permission_state.dart';
import 'package:finance_tracker_app/screens/onboarding_screen.dart';
import 'package:finance_tracker_app/screens/startup_gate.dart';
import 'package:finance_tracker_app/services/onboarding_controller.dart';
import 'package:finance_tracker_app/services/storage_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'fake_permission_gateway.dart';

Future<void> pumpOnboarding(
  WidgetTester tester,
  FakePermissionGateway gateway, {
  VoidCallback? onFinished,
  bool allowSkip = true,
}) async {
  // Phone-sized and tall enough that the lazily built list renders every card
  tester.view.physicalSize = const Size(1080, 3200);
  tester.view.devicePixelRatio = 2.5;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(MaterialApp(
    home: OnboardingScreen(
      controller: OnboardingController(gateway),
      storage: StorageService(),
      allowSkip: allowSkip,
      onFinished: onFinished ?? () {},
    ),
  ));
  await tester.pumpAndSettle();
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets('opening the screen immediately asks for SMS (and the notification dialog)', (tester) async {
    final gateway = FakePermissionGateway();
    await pumpOnboarding(tester, gateway);

    expect(gateway.requested, [AppPermission.sms, AppPermission.postNotifications]);
    expect(find.text('Read SMS'), findsOneWidget);
    expect(find.text('Notification access'), findsOneWidget);
  });

  testWidgets('Android restricted settings: shows the walkthrough and opens App Info', (tester) async {
    final gateway = FakePermissionGateway(onRequest: {AppPermission.sms: PermStatus.blocked});
    await pumpOnboarding(tester, gateway);

    expect(find.byKey(const Key('restricted_help')), findsOneWidget);
    expect(find.textContaining('Allow restricted settings'), findsOneWidget);
    expect(find.text('BLOCKED'), findsOneWidget);

    await tester.ensureVisible(find.byKey(const Key('open_app_info')));
    await tester.tap(find.byKey(const Key('open_app_info')));
    await tester.pump();
    expect(gateway.appInfoOpened, 1);
  });

  testWidgets('returning from App Info continues automatically and the walkthrough disappears', (tester) async {
    final gateway = FakePermissionGateway(onRequest: {AppPermission.sms: PermStatus.blocked});
    await pumpOnboarding(tester, gateway);

    await tester.ensureVisible(find.byKey(const Key('open_app_info')));
    await tester.tap(find.byKey(const Key('open_app_info')));
    await tester.pump();

    gateway.onRequest[AppPermission.sms] = PermStatus.granted;
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('restricted_help')), findsNothing);
    expect(gateway.current[AppPermission.sms], PermStatus.granted);
  });

  testWidgets('Continue needs both the required permissions and a valid email', (tester) async {
    final gateway = FakePermissionGateway(current: {AppPermission.notificationAccess: PermStatus.granted});
    var finished = 0;
    await pumpOnboarding(tester, gateway, onFinished: () => finished++);

    FilledButton continueButton() => tester.widget<FilledButton>(find.byKey(const Key('continue_button')));
    expect(continueButton().onPressed, isNull); // permissions done, but no email yet

    await tester.enterText(find.byKey(const Key('email_field')), 'not-an-email');
    await tester.pump();
    expect(continueButton().onPressed, isNull);
    expect(find.text('Enter a valid email address'), findsOneWidget);

    await tester.enterText(find.byKey(const Key('email_field')), '  Client@Example.com ');
    await tester.pump();
    expect(continueButton().onPressed, isNotNull);

    await tester.tap(find.byKey(const Key('continue_button')));
    await tester.pumpAndSettle();

    expect(finished, 1);
    expect(await StorageService().getUserEmail(), 'client@example.com'); // trimmed + lower-cased
    expect(await StorageService().isOnboardingSkipped(), isFalse);
  });

  testWidgets('Continue stays disabled while notification access is missing', (tester) async {
    final gateway = FakePermissionGateway();
    await pumpOnboarding(tester, gateway);
    await tester.enterText(find.byKey(const Key('email_field')), 'client@example.com');
    await tester.pump();

    expect(tester.widget<FilledButton>(find.byKey(const Key('continue_button'))).onPressed, isNull);
  });

  testWidgets('Skip for now remembers the choice and finishes', (tester) async {
    var finished = 0;
    await pumpOnboarding(tester, FakePermissionGateway(), onFinished: () => finished++);

    await tester.tap(find.byKey(const Key('skip_button')));
    await tester.pumpAndSettle();

    expect(finished, 1);
    expect(await StorageService().isOnboardingSkipped(), isTrue);
  });

  testWidgets('no skip button when opened later from settings', (tester) async {
    await pumpOnboarding(tester, FakePermissionGateway(), allowSkip: false);
    expect(find.byKey(const Key('skip_button')), findsNothing);
  });

  group('StartupGate', () {
    Future<void> pumpGate(WidgetTester tester, FakePermissionGateway gateway) async {
      await tester.pumpWidget(MaterialApp(
        home: StartupGate(
          gateway: gateway,
          storage: StorageService(),
          home: const Scaffold(body: Text('HOME')),
        ),
      ));
      await tester.pumpAndSettle();
    }

    testWidgets('fresh install shows onboarding', (tester) async {
      await pumpGate(tester, FakePermissionGateway());
      expect(find.text('Set up Finance Tracker'), findsOneWidget);
      expect(find.text('HOME'), findsNothing);
    });

    testWidgets('everything granted and email saved goes straight to home', (tester) async {
      SharedPreferences.setMockInitialValues({'finance_tracker_user_email': 'client@example.com'});
      await pumpGate(
        tester,
        FakePermissionGateway(current: {
          AppPermission.sms: PermStatus.granted,
          AppPermission.notificationAccess: PermStatus.granted,
        }),
      );
      expect(find.text('HOME'), findsOneWidget);
    });

    testWidgets('permissions granted but no email still shows onboarding', (tester) async {
      await pumpGate(
        tester,
        FakePermissionGateway(current: {
          AppPermission.sms: PermStatus.granted,
          AppPermission.notificationAccess: PermStatus.granted,
        }),
      );
      expect(find.text('Set up Finance Tracker'), findsOneWidget);
    });

    testWidgets('a user who skipped is not nagged again', (tester) async {
      SharedPreferences.setMockInitialValues({'finance_tracker_onboarding_skipped': true});
      await pumpGate(tester, FakePermissionGateway());
      expect(find.text('HOME'), findsOneWidget);
    });
  });
}
