import 'package:finance_tracker_app/models/permission_state.dart';
import 'package:finance_tracker_app/screens/onboarding_screen.dart';
import 'package:finance_tracker_app/services/onboarding_controller.dart';
import 'package:finance_tracker_app/services/storage_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fake_permission_gateway.dart';
import 'test_support.dart';

Future<void> pumpOnboarding(
  WidgetTester tester,
  FakePermissionGateway gateway, {
  VoidCallback? onFinished,
  bool allowSkip = true,
  bool signedIn = false,
}) async {
  // Phone-sized and tall enough that the lazily built list renders every card
  tester.view.physicalSize = const Size(1080, 3200);
  tester.view.devicePixelRatio = 2.5;
  addTearDown(tester.view.reset);

  final services = buildServices();
  if (signedIn) await services.session.signIn('client@example.com', 'secret1');
  await tester.pumpWidget(appHost(
    services,
    OnboardingScreen(
      controller: OnboardingController(gateway),
      storage: services.storage,
      allowSkip: allowSkip,
      onFinished: onFinished ?? () {},
    ),
  ));
  await tester.pumpAndSettle();
}

void main() {
  setUp(resetStorage);

  testWidgets('opening the screen immediately asks for SMS (and the notification dialog)', (tester) async {
    final gateway = FakePermissionGateway();
    await pumpOnboarding(tester, gateway);

    expect(gateway.requested, [AppPermission.sms, AppPermission.postNotifications]);
    expect(find.text('Read SMS'), findsOneWidget);
    expect(find.text('Notification access'), findsOneWidget);
  });

  testWidgets('shows which account is signed in, with no email to type', (tester) async {
    await pumpOnboarding(tester, FakePermissionGateway(), signedIn: true);

    expect(find.text('Signed in as client@example.com'), findsOneWidget);
    expect(find.byType(TextField), findsNothing);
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

  testWidgets('Continue becomes available once SMS and notification access are granted', (tester) async {
    final gateway = FakePermissionGateway(current: {AppPermission.notificationAccess: PermStatus.granted});
    var finished = 0;
    await pumpOnboarding(tester, gateway, onFinished: () => finished++);

    final continueButton = find.byKey(const Key('continue_button'));
    expect(tester.widget<FilledButton>(continueButton).onPressed, isNotNull); // SMS was granted by the first-open dialog

    await tester.tap(continueButton);
    await tester.pumpAndSettle();

    expect(finished, 1);
    expect(await StorageService().isOnboardingSkipped(), isFalse);
  });

  testWidgets('Continue stays disabled while notification access is missing', (tester) async {
    await pumpOnboarding(tester, FakePermissionGateway());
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
}
