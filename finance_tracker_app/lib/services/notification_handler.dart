import 'dart:convert';
import 'package:notification_listener_service/notification_event.dart';
import '../models/captured_notification.dart';
import 'api_client.dart';
import 'database_helper.dart';
import 'storage_service.dart';

/// Core filter and dispatch coordinator for captured Android notifications.
class NotificationHandler {
  final StorageService _storageService;
  final DatabaseHelper _databaseHelper;
  final ApiClient _apiClient;

  // Regex to detect Indian currency indicators (₹, Rs, INR, debited, paid)
  static final RegExp _currencyRegex = RegExp(
    r'(?:₹|rs\.?|inr)\s*[\d,]+|[\d,]+\s*(?:₹|rs\.?|inr)|(?:paid|debited|spent|transferred|credited|received)\s+(?:for\s+)?(?:₹|rs\.?|inr)?\s*[\d,]+',
    caseSensitive: false,
  );

  NotificationHandler({
    StorageService? storageService,
    DatabaseHelper? databaseHelper,
    ApiClient? apiClient,
  })  : _storageService = storageService ?? StorageService(),
        _databaseHelper = databaseHelper ?? DatabaseHelper(),
        _apiClient = apiClient ?? ApiClient();

  /// Map raw Android package name to user-friendly app name
  String getAppDisplayName(String packageName) {
    if (packageName.contains('paisa.user')) return 'Google Pay';
    if (packageName.contains('phonepe')) return 'PhonePe';
    if (packageName.contains('paytm')) return 'Paytm';
    if (packageName.contains('dreamplug')) return 'CRED';
    if (packageName.contains('npci.upiapp')) return 'BHIM';
    if (packageName.contains('amazon')) return 'Amazon Pay';
    if (packageName.contains('snapwork.hdfc') || packageName.contains('wibmo.hdfc')) return 'HDFC Bank';
    if (packageName.contains('sbi')) return 'SBI';
    if (packageName.contains('icici')) return 'ICICI Bank';
    if (packageName.contains('axis')) return 'Axis Bank';
    if (packageName.contains('kbank')) return 'Kotak Bank';
    if (packageName.contains('idfc')) return 'IDFC Bank';
    if (packageName.contains('onecard')) return 'OneCard';
    if (packageName.contains('messaging')) return 'Messages (SMS)';
    return packageName.split('.').last;
  }

  /// Process incoming system notification event
  Future<void> handleNotification(ServiceNotificationEvent event) async {
    final pkg = event.packageName?.trim();
    if (pkg == null || pkg.isEmpty) return;

    // 1. ON-DEVICE FILTER: Check if app is in active allowlist
    final enabledPackages = await _storageService.getEnabledPackageNames();
    if (!enabledPackages.contains(pkg)) {
      // NEVER read, inspect, or log notifications from non-allowlisted apps
      return;
    }

    // 2. Skip ongoing notifications (e.g. active call, media player) or dismissed ones
    if (event.hasRemoved == true || event.onGoing == true) {
      return;
    }

    final title = (event.title ?? '').trim();
    final content = (event.content ?? '').trim();
    final combinedText = '$title $content';
    final appName = getAppDisplayName(pkg);
    final postedAt = DateTime.now().millisecondsSinceEpoch;

    // 3. CURRENCY FILTER: Skip messages without financial amounts (₹, Rs, INR)
    if (!_currencyRegex.hasMatch(combinedText)) {
      // Non-transactional notification from allowed app (e.g. promo/announcement without amount)
      await _databaseHelper.addActivityLog(
        appName: appName,
        packageName: pkg,
        postedAt: postedAt,
        status: 'ignored',
      );
      return;
    }

    final notifKey = '${event.id ?? postedAt}';
    final deviceId = await _storageService.getDeviceId();
    final userEmail = await _storageService.getUserEmail();

    final payload = {
      'package_name': pkg,
      'title': title,
      'text': content,
      'big_text': null,
      'posted_at': postedAt,
      'notification_key': notifKey,
      'device_id': deviceId,
      'user_id': userEmail.isNotEmpty ? userEmail : 'default_user',
    };

    // 4. Attempt immediate dispatch to FastAPI backend
    final response = await _apiClient.sendNotification(payload);

    if (response.isSuccess) {
      // Successfully sent and processed
      await _databaseHelper.addActivityLog(
        appName: appName,
        packageName: pkg,
        postedAt: postedAt,
        status: 'sent',
      );
    } else if (response.isNetworkError || response.isAuthError) {
      // Network unreachable, timeout, or an expired session -> Enqueue in local SQLite for background retry
      final queueItem = CapturedNotification(
        packageName: pkg,
        appName: appName,
        postedAt: postedAt,
        status: 'queued',
        notificationKey: notifKey,
        deviceId: deviceId,
        payloadJson: jsonEncode(payload),
      );
      await _databaseHelper.enqueue(queueItem);

      await _databaseHelper.addActivityLog(
        appName: appName,
        packageName: pkg,
        postedAt: postedAt,
        status: 'queued',
      );
    } else {
      // Fatal rejection (e.g. 401 Unauthorized or 400 Bad Request)
      await _databaseHelper.addActivityLog(
        appName: appName,
        packageName: pkg,
        postedAt: postedAt,
        status: 'failed',
      );
    }
  }

  /// Flush pending offline queue items in FIFO order
  Future<void> flushOfflineQueue() async {
    final pendingItems = await _databaseHelper.getPendingQueue(limit: 20);
    if (pendingItems.isEmpty) return;

    for (final item in pendingItems) {
      if (item.payloadJson == null) {
        if (item.id != null) await _databaseHelper.removeFromQueue(item.id!);
        continue;
      }

      try {
        final payload = jsonDecode(item.payloadJson!) as Map<String, dynamic>;
        final response = await _apiClient.sendNotification(payload);

        if (response.isSuccess) {
          // Delivered successfully -> remove from queue and update log
          if (item.id != null) await _databaseHelper.removeFromQueue(item.id!);
          await _databaseHelper.addActivityLog(
            appName: item.appName,
            packageName: item.packageName,
            postedAt: item.postedAt,
            status: 'sent',
          );
        } else if (response.isNetworkError || response.isAuthError) {
          // Still offline or signed out -> increment retry count and back off
          if (item.id != null) await _databaseHelper.incrementRetry(item.id!, item.retryCount);
          break; // Stop loop and retry in next background cycle
        } else {
          // Rejected by server -> drop from queue
          if (item.id != null) await _databaseHelper.removeFromQueue(item.id!);
          await _databaseHelper.addActivityLog(
            appName: item.appName,
            packageName: item.packageName,
            postedAt: item.postedAt,
            status: 'failed',
          );
        }
      } catch (_) {
        break;
      }
    }
  }
}
