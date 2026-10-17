import 'package:finance_tracker_app/models/permission_state.dart';
import 'package:finance_tracker_app/services/onboarding_controller.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fake_permission_gateway.dart';

void main() {
  group('first-open sequence', () {
    test('asks for SMS and the notification dialog, but not the settings-screen permissions', () async {
      final gateway = FakePermissionGateway();
      final controller = OnboardingController(gateway);

      await controller.runFirstOpenSequence();

      expect(gateway.requested, [AppPermission.sms, AppPermission.postNotifications]);
      expect(controller.snapshot.isGranted(AppPermission.sms), isTrue);
      expect(controller.snapshot.isGranted(AppPermission.notificationAccess), isFalse);
    });

    test('does not re-ask for permissions that are already granted', () async {
      final gateway = FakePermissionGateway(current: {
        AppPermission.sms: PermStatus.granted,
        AppPermission.postNotifications: PermStatus.granted,
      });
      await OnboardingController(gateway).runFirstOpenSequence();
      expect(gateway.requested, isEmpty);
    });

    test('a refusal is recorded and the sequence still moves on', () async {
      final gateway = FakePermissionGateway(onRequest: {AppPermission.sms: PermStatus.denied});
      final controller = OnboardingController(gateway);

      await controller.runFirstOpenSequence();

      expect(controller.snapshot.of(AppPermission.sms), PermStatus.denied);
      expect(gateway.requested, contains(AppPermission.postNotifications));
      expect(controller.snapshot.needsRestrictedSettingsHelp, isFalse);
    });
  });

  group('Android restricted settings', () {
    test('a blocked SMS permission asks for the App Info walkthrough and stays blocked after a refresh', () async {
      final gateway = FakePermissionGateway(onRequest: {AppPermission.sms: PermStatus.blocked});
      final controller = OnboardingController(gateway);

      await controller.runFirstOpenSequence();
      expect(controller.snapshot.of(AppPermission.sms), PermStatus.blocked);
      expect(controller.snapshot.needsRestrictedSettingsHelp, isTrue);

      await controller.refresh(); // status() alone cannot see "blocked": it must not be forgotten
      expect(controller.snapshot.of(AppPermission.sms), PermStatus.blocked);
      expect(controller.snapshot.needsRestrictedSettingsHelp, isTrue);
    });

    test('coming back from App Info re-asks for SMS automatically and succeeds', () async {
      final gateway = FakePermissionGateway(onRequest: {AppPermission.sms: PermStatus.blocked});
      final controller = OnboardingController(gateway);
      await controller.runFirstOpenSequence();

      await controller.openAppInfo();
      expect(gateway.appInfoOpened, 1);

      gateway.onRequest[AppPermission.sms] = PermStatus.granted; // user allowed restricted settings
      await controller.onAppResumed();

      expect(controller.snapshot.isGranted(AppPermission.sms), isTrue);
      expect(controller.snapshot.needsRestrictedSettingsHelp, isFalse);
      expect(gateway.requested.where((p) => p == AppPermission.sms).length, 2);
    });

    test('resuming without having opened App Info does not trigger a new request', () async {
      final gateway = FakePermissionGateway(onRequest: {AppPermission.sms: PermStatus.blocked});
      final controller = OnboardingController(gateway);
      await controller.runFirstOpenSequence();

      await controller.onAppResumed();

      expect(gateway.requested.where((p) => p == AppPermission.sms).length, 1);
    });

    test('notification access that is still off after the user returns from settings shows the help', () async {
      final gateway = FakePermissionGateway(
        current: {AppPermission.sms: PermStatus.granted},
        onRequest: {AppPermission.notificationAccess: PermStatus.denied},
      );
      final controller = OnboardingController(gateway);
      await controller.refresh();
      expect(controller.snapshot.needsRestrictedSettingsHelp, isFalse);

      await controller.grant(AppPermission.notificationAccess);

      expect(controller.snapshot.needsRestrictedSettingsHelp, isTrue);
      expect(controller.snapshot.requiredGranted, isFalse);
    });
  });

  group('completion', () {
    test('required permissions are SMS and notification access only', () async {
      final gateway = FakePermissionGateway(current: {
        AppPermission.sms: PermStatus.granted,
        AppPermission.notificationAccess: PermStatus.granted,
      });
      final controller = OnboardingController(gateway);
      await controller.refresh();

      expect(controller.snapshot.requiredGranted, isTrue); // battery / post-notifications are optional
      expect(controller.snapshot.nextRequired, isNull);
      expect(controller.snapshot.needsRestrictedSettingsHelp, isFalse);
    });

    test('nextRequired points at the first missing required permission', () async {
      final controller = OnboardingController(FakePermissionGateway());
      await controller.refresh();
      expect(controller.snapshot.nextRequired, AppPermission.sms);
    });

    test('a second grant request while one is in flight is ignored', () async {
      final gateway = FakePermissionGateway();
      final controller = OnboardingController(gateway);
      await Future.wait([controller.grant(AppPermission.sms), controller.grant(AppPermission.sms)]);
      expect(gateway.requested, [AppPermission.sms]);
    });
  });
}
