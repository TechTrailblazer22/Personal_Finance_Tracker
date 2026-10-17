/// The permissions the app asks for during first-run onboarding.
enum AppPermission {
  /// Read SMS inbox (history import). Required.
  sms,

  /// Notification access (live UPI / bank alerts). Required.
  notificationAccess,

  /// Android 13+ permission to show our own notifications. Optional.
  postNotifications,

  /// Exempt from battery optimisation so the listener is not killed. Recommended.
  battery,
}

/// How far a permission has got.
enum PermStatus {
  /// Not asked / not checked yet.
  unknown,

  granted,

  /// Refused, but Android will still show the dialog again.
  denied,

  /// Android will not show the dialog: "don't ask again", or the permission is *restricted* for
  /// apps installed outside an app store (Android 13+). Only App Info settings can unblock it.
  blocked,
}

extension AppPermissionInfo on AppPermission {
  /// Name understood by the native side (MainActivity.kt).
  String get nativeName => switch (this) {
        AppPermission.sms => 'sms',
        AppPermission.notificationAccess => 'notification_access',
        AppPermission.postNotifications => 'post_notifications',
        AppPermission.battery => 'battery',
      };

  bool get isRequired => this == AppPermission.sms || this == AppPermission.notificationAccess;
}

/// Snapshot of every permission's status plus the decisions derived from it.
class PermissionSnapshot {
  final Map<AppPermission, PermStatus> statuses;

  /// Notification access can only be switched on in a system screen the app leaves for, so a
  /// refusal cannot be observed directly: it is inferred when the user comes back without it.
  final bool notificationAccessAttempted;

  const PermissionSnapshot(this.statuses, {this.notificationAccessAttempted = false});

  factory PermissionSnapshot.initial() => PermissionSnapshot({
        for (final p in AppPermission.values) p: PermStatus.unknown,
      });

  PermStatus of(AppPermission p) => statuses[p] ?? PermStatus.unknown;

  bool isGranted(AppPermission p) => of(p) == PermStatus.granted;

  /// SMS and notification access are both needed for the app to do its job.
  bool get requiredGranted => AppPermission.values.where((p) => p.isRequired).every(isGranted);

  /// True when a required permission is stuck behind Android's "restricted settings" gate and the
  /// user must open App Info -> menu -> "Allow restricted settings".
  bool get needsRestrictedSettingsHelp =>
      of(AppPermission.sms) == PermStatus.blocked ||
      (notificationAccessAttempted && !isGranted(AppPermission.notificationAccess));

  /// What the user should do next, for the headline of the onboarding screen.
  AppPermission? get nextRequired {
    for (final p in AppPermission.values) {
      if (p.isRequired && !isGranted(p)) return p;
    }
    return null;
  }

  PermissionSnapshot copyWith({
    Map<AppPermission, PermStatus>? statuses,
    bool? notificationAccessAttempted,
  }) =>
      PermissionSnapshot(
        statuses ?? this.statuses,
        notificationAccessAttempted: notificationAccessAttempted ?? this.notificationAccessAttempted,
      );
}
