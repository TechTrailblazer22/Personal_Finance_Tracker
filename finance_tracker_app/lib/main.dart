import 'package:flutter/material.dart';
import 'package:notification_listener_service/notification_listener_service.dart';

import 'screens/startup_gate.dart';
import 'services/app_services.dart';
import 'services/background_worker.dart';
import 'services/notification_handler.dart';
import 'ui/theme.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();

  // The first screen must never wait on optional machinery: draw the app first, then bring the
  // background features up. A failure or a slow start in either is logged and the app carries on.
  runApp(FinanceTrackerApp(services: AppServices.create()));
  _startBackgroundFeatures();
}

Future<void> _startBackgroundFeatures() async {
  // 1. WorkManager: retries uploads that were queued offline
  try {
    await BackgroundWorkerService.initialize().timeout(const Duration(seconds: 15));
    await BackgroundWorkerService.schedulePeriodicQueueSync().timeout(const Duration(seconds: 15));
  } catch (e) {
    debugPrint('BackgroundWorker initialization warning: $e');
  }

  // 2. Live payment alerts. Only subscribes; it does not need the permission to be granted yet
  final notificationHandler = NotificationHandler();
  try {
    NotificationListenerService.notificationsStream.listen(
      (event) {
        notificationHandler.handleNotification(event);
      },
      onError: (Object e) => debugPrint('Notification stream warning: $e'),
    );
  } catch (e) {
    debugPrint('NotificationListener stream setup warning: $e');
  }
}

class FinanceTrackerApp extends StatelessWidget {
  const FinanceTrackerApp({super.key, required this.services});

  final AppServices services;

  @override
  Widget build(BuildContext context) {
    return ServicesScope(
      services: services,
      child: MaterialApp(
        title: 'Finance Tracker',
        debugShowCheckedModeBanner: false,
        // Follows the phone's light / dark setting
        themeMode: ThemeMode.system,
        theme: buildAppTheme(Brightness.light),
        darkTheme: buildAppTheme(Brightness.dark),
        home: const StartupGate(),
      ),
    );
  }
}
