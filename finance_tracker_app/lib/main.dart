import 'package:flutter/material.dart';
import 'package:notification_listener_service/notification_listener_service.dart';
import 'screens/startup_gate.dart';
import 'services/background_worker.dart';
import 'services/notification_handler.dart';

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

  runApp(const FinanceTrackerApp());
}

class FinanceTrackerApp extends StatelessWidget {
  const FinanceTrackerApp({super.key});

  @override
  Widget build(BuildContext context) {
    const primaryTeal = Color(0xFF00BFA5);
    const darkBackground = Color(0xFF121212);
    const surfaceDark = Color(0xFF1E1E1E);

    return MaterialApp(
      title: 'Finance Tracker Sync',
      debugShowCheckedModeBanner: false,
      themeMode: ThemeMode.dark,
      darkTheme: ThemeData(
        useMaterial3: true,
        brightness: Brightness.dark,
        scaffoldBackgroundColor: darkBackground,
        colorScheme: ColorScheme.fromSeed(
          seedColor: primaryTeal,
          brightness: Brightness.dark,
          surface: surfaceDark,
        ),
        appBarTheme: const AppBarTheme(
          backgroundColor: surfaceDark,
          foregroundColor: Colors.white,
          elevation: 0,
          centerTitle: false,
        ),
        cardTheme: CardThemeData(
          color: surfaceDark,
          elevation: 1,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
          ),
        ),
        navigationBarTheme: NavigationBarThemeData(
          backgroundColor: surfaceDark,
          indicatorColor: primaryTeal.withValues(alpha: 0.2),
          labelTextStyle: WidgetStateProperty.resolveWith((states) {
            if (states.contains(WidgetState.selected)) {
              return const TextStyle(
                color: primaryTeal,
                fontWeight: FontWeight.bold,
                fontSize: 12,
              );
            }
            return const TextStyle(
              color: Colors.white70,
              fontSize: 12,
            );
          }),
          iconTheme: WidgetStateProperty.resolveWith((states) {
            if (states.contains(WidgetState.selected)) {
              return const IconThemeData(color: primaryTeal);
            }
            return const IconThemeData(color: Colors.white70);
          }),
        ),
      ),
      home: const StartupGate(),
    );
  }
}
