import 'package:flutter/foundation.dart';
import 'package:workmanager/workmanager.dart';
import 'notification_handler.dart';

const String flushQueueTaskKey = 'com.financetracker.flushQueueTask';
const String periodicSyncTaskKey = 'com.financetracker.periodicQueueSync';

/// Top-level callback dispatcher required by WorkManager for background execution
@pragma('vm:entry-point')
void callbackDispatcher() {
  Workmanager().executeTask((task, inputData) async {
    try {
      final handler = NotificationHandler();
      await handler.flushOfflineQueue();
      return true;
    } catch (e) {
      if (kDebugMode) {
        print('Background workmanager task error: $e');
      }
      return false;
    }
  });
}

/// Service managing background periodic retries with exponential backoff
class BackgroundWorkerService {
  static Future<void> initialize() async {
    await Workmanager().initialize(callbackDispatcher);
  }

  /// Schedule periodic background flush (minimum interval 15 mins allowed by Android OS)
  static Future<void> schedulePeriodicQueueSync() async {
    await Workmanager().registerPeriodicTask(
      periodicSyncTaskKey,
      flushQueueTaskKey,
      frequency: const Duration(minutes: 15),
      constraints: Constraints(
        networkType: NetworkType.connected,
      ),
      existingWorkPolicy: ExistingPeriodicWorkPolicy.keep,
      backoffPolicy: BackoffPolicy.exponential,
      backoffPolicyDelay: const Duration(minutes: 1),
    );
  }

  /// Trigger one-off queue flush when new offline notification is enqueued
  static Future<void> triggerImmediateQueueFlush() async {
    await Workmanager().registerOneOffTask(
      '${flushQueueTaskKey}_${DateTime.now().millisecondsSinceEpoch}',
      flushQueueTaskKey,
      constraints: Constraints(
        networkType: NetworkType.connected,
      ),
      backoffPolicy: BackoffPolicy.exponential,
      backoffPolicyDelay: const Duration(seconds: 30),
    );
  }
}
