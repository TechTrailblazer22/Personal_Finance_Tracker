import 'package:flutter/services.dart';
import 'package:notification_listener_service/notification_listener_service.dart';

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

  @override
  Future<PermStatus> status(AppPermission permission) async {
    if (permission == AppPermission.notificationAccess) {
      return await NotificationListenerService.isPermissionGranted() ? PermStatus.granted : PermStatus.denied;
    }
    final raw = await _channel.invokeMethod<String>('permissionStatus', {'name': permission.nativeName});
    return _parse(raw);
  }

  @override
  Future<PermStatus> request(AppPermission permission) async {
    switch (permission) {
      case AppPermission.notificationAccess:
        // Opens the system "Notification access" list; the result is read when the user returns
        await NotificationListenerService.requestPermission();
        return status(permission);
      case AppPermission.battery:
        await _channel.invokeMethod<bool>('requestIgnoreBatteryOptimizations');
        return status(permission);
      case AppPermission.sms:
      case AppPermission.postNotifications:
        final raw = await _channel.invokeMethod<String>('requestPermission', {'name': permission.nativeName});
        return _parse(raw);
    }
  }

  @override
  Future<void> openAppInfo() async {
    await _channel.invokeMethod<bool>('openAppSettings');
  }
}
