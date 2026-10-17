import 'package:flutter/material.dart';
import 'package:notification_listener_service/notification_listener_service.dart';

import 'screens/startup_gate.dart';
import 'services/app_services.dart';
import 'services/background_worker.dart';
import 'services/notification_handler.dart';
import 'ui/theme.dart';

void main() async {
  WidgetsFlutterBinding.ensureInitialized();

  // 1. Initialize WorkManager background worker
  try {
    await BackgroundWorkerService.initialize();
    await BackgroundWorkerService.schedulePeriodicQueueSync();
  } catch (e) {
    debugPrint('BackgroundWorker initialization warning: $e');
  }

  // 2. Set up notification listener stream
  final notificationHandler = NotificationHandler();
  try {
    NotificationListenerService.notificationsStream.listen((event) {
      notificationHandler.handleNotification(event);
    });
  } catch (e) {
    debugPrint('NotificationListener stream setup warning: $e');
  }

  runApp(FinanceTrackerApp(services: AppServices.create()));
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
