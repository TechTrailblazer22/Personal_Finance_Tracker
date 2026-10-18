import 'package:flutter/services.dart';

import '../models/permission_state.dart';

/// Everything the onboarding flow needs from the operating system.
///
/// An interface so the flow can be tested with a fake instead of a real phone.
abstract class PermissionGateway {
  /// Current status without showing any dialog.
  Future<PermStatus> status(AppPermission permission);

  /// Show the system dialog for [permission] (SMS, post-notifications) and report the outcome.
  /// For notification access / battery this opens the matching settings screen instead.
  Future<PermStatus> request(AppPermission permission);

  /// App Info page, where "Allow restricted settings" lives (menu in the top-right corner).
  Future<void> openAppInfo();
}

class AndroidPermissionGateway implements PermissionGateway {
  static const MethodChannel _channel = MethodChannel('finance_tracker/sms_channel');

  PermStatus _parse(String? raw) => switch (raw) {
        'granted' => PermStatus.granted,
        'blocked' => PermStatus.blocked,
        _ => PermStatus.denied,
      };

  /// A permission check is a quick read; if the platform does not answer, say "not granted" rather than hang.
  static const _readTimeout = Duration(seconds: 5);

  @override
  Future<PermStatus> status(AppPermission permission) async {
    try {
      final raw = await _channel
          .invokeMethod<String>('permissionStatus', {'name': permission.nativeName})
          .timeout(_readTimeout);
      return _parse(raw);
    } catch (_) {
      return PermStatus.denied;
    }
  }

  @override
  Future<PermStatus> request(AppPermission permission) async {
    try {
      switch (permission) {
        case AppPermission.notificationAccess:
          // Opens the system "Notification access" list and returns at once. The user's choice is read
          // back when the app resumes. (The listener plugin's own requestPermission waits for an Activity
          // result and answers the same call twice, which crashed the app when the user pressed Back.)
          await _channel.invokeMethod<bool>('openNotificationAccessSettings');
          return await status(permission);
        case AppPermission.battery:
          await _channel.invokeMethod<bool>('requestIgnoreBatteryOptimizations');
          return await status(permission);
        case AppPermission.sms:
        case AppPermission.postNotifications:
          final raw = await _channel.invokeMethod<String>('requestPermission', {'name': permission.nativeName});
          return _parse(raw);
      }
    } on PlatformException {
      // "Another request is in progress", no such settings screen, ...: report the current state
      return status(permission);
    }
  }

  @override
  Future<void> openAppInfo() async {
    try {
      await _channel.invokeMethod<bool>('openAppSettings');
    } on PlatformException {
      // nothing more can be done from here
    }
  }
}
