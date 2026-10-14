/// Model representing captured notification events and queue items.
///
/// PRIVACY GUARANTEE:
/// The activity log displays ONLY appName, postedAt, and status.
/// Full notification text is NEVER displayed or stored in activity history.
class CapturedNotification {
  final int? id;
  final String packageName;
  final String appName;
  final int postedAt;
  final String status; // 'sent', 'queued', 'failed', 'ignored'
  final String notificationKey;
  final String deviceId;
  final int retryCount;
  final String? payloadJson; // Only populated temporarily in offline queue table

  CapturedNotification({
    this.id,
    required this.packageName,
    required this.appName,
    required this.postedAt,
    required this.status,
    required this.notificationKey,
    required this.deviceId,
    this.retryCount = 0,
    this.payloadJson,
  });

  Map<String, dynamic> toMap() {
    return {
      'id': id,
      'package_name': packageName,
      'app_name': appName,
      'posted_at': postedAt,
      'status': status,
      'notification_key': notificationKey,
      'device_id': deviceId,
      'retry_count': retryCount,
      'payload_json': payloadJson,
    };
  }

  factory CapturedNotification.fromMap(Map<String, dynamic> map) {
    return CapturedNotification(
      id: map['id'] as int?,
      packageName: map['package_name'] as String? ?? '',
      appName: map['app_name'] as String? ?? 'Payment App',
      postedAt: map['posted_at'] as int? ?? DateTime.now().millisecondsSinceEpoch,
      status: map['status'] as String? ?? 'ignored',
      notificationKey: map['notification_key'] as String? ?? '',
      deviceId: map['device_id'] as String? ?? '',
      retryCount: map['retry_count'] as int? ?? 0,
      payloadJson: map['payload_json'] as String?,
    );
  }

  CapturedNotification copyWith({
    int? id,
    String? packageName,
    String? appName,
    int? postedAt,
    String? status,
    String? notificationKey,
    String? deviceId,
    int? retryCount,
    String? payloadJson,
  }) {
    return CapturedNotification(
      id: id ?? this.id,
      packageName: packageName ?? this.packageName,
      appName: appName ?? this.appName,
      postedAt: postedAt ?? this.postedAt,
      status: status ?? this.status,
      notificationKey: notificationKey ?? this.notificationKey,
      deviceId: deviceId ?? this.deviceId,
      retryCount: retryCount ?? this.retryCount,
      payloadJson: payloadJson ?? this.payloadJson,
    );
  }
}
