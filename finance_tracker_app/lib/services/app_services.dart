import 'package:flutter/widgets.dart';
import 'package:url_launcher/url_launcher.dart';

import '../models/captured_notification.dart';
import 'api_client.dart';
import 'auth_session.dart';
import 'database_helper.dart';
import 'finance_api.dart';
import 'google_sign_in_gateway.dart';
import 'permission_service.dart';
import 'phone_commands.dart';
import 'sms_reader.dart';
import 'storage_service.dart';
import 'transaction_sync.dart';

/// When the phone last delivered a payment alert (from the on-device activity log).
abstract class CaptureLog {
  Future<DateTime?> lastDelivered();
}

class DatabaseCaptureLog implements CaptureLog {
  DatabaseCaptureLog(this._db);

  final DatabaseHelper _db;

  @override
  Future<DateTime?> lastDelivered() async {
    final List<CapturedNotification> logs = await _db.getRecentActivityLogs(limit: 50);
    for (final log in logs) {
      if (log.status == 'sent' && log.postedAt > 0) return DateTime.fromMillisecondsSinceEpoch(log.postedAt);
    }
    return null;
  }
}

/// Opens a web page in the browser (replaced in tests).
typedef UrlOpener = Future<bool> Function(Uri url);

Future<bool> _launchExternally(Uri url) => launchUrl(url, mode: LaunchMode.externalApplication);

/// The app's long-lived collaborators, created once and shared through [ServicesScope]
/// so screens stop constructing their own copies (and tests can swap in fakes).
class AppServices {
  AppServices({
    required this.storage,
    required this.api,
    required this.session,
    required this.uploads,
    required this.permissions,
    required this.captureLog,
    required this.smsReader,
    GoogleSignInGateway? googleSignIn,
    this.openUrl = _launchExternally,
    TransactionSyncService Function(AppServices services)? syncFactory,
  })  : googleSignIn = googleSignIn ?? PlayServicesGoogleSignIn(),
        _syncFactory = syncFactory;

  /// "Sign in with Google" (replaced in tests).
  final GoogleSignInGateway googleSignIn;

  final TransactionSyncService Function(AppServices services)? _syncFactory;

  /// Brings new payments from the phone's inbox to the server. Shared by Home and Transactions, which
  /// each ask for what they need and neither waits for the other.
  late final TransactionSyncService sync = _syncFactory?.call(this) ?? TransactionSyncService(this);

  final StorageService storage;
  final FinanceApi api;
  final AuthSession session;

  /// Phone -> server uploads (live notifications and SMS import).
  final ApiClient uploads;

  final PermissionGateway permissions;
  final CaptureLog captureLog;
  final SmsReader smsReader;
  final UrlOpener openUrl;

  /// Listens for "check your messages" requests from the website. Null in tests, which have no timers to leak.
  PhoneCommandService? phoneCommands;

  /// Bumped whenever data changes (an import, an edit, a new manual entry) so open screens reload.
  final ValueNotifier<int> dataVersion = ValueNotifier<int>(0);

  void notifyDataChanged() => dataVersion.value++;

  factory AppServices.create() {
    final storage = StorageService();
    final api = HttpFinanceApi(storage);
    final session = AuthSession(storage, api);
    api.onUnauthorized = () => session.expire();
    final services = AppServices(
      storage: storage,
      api: api,
      session: session,
      uploads: ApiClient(storageService: storage),
      permissions: AndroidPermissionGateway(),
      captureLog: DatabaseCaptureLog(DatabaseHelper()),
      smsReader: AndroidSmsReader(),
    );
    services.phoneCommands = PhoneCommandService(services);
    return services;
  }
}

class ServicesScope extends InheritedWidget {
  const ServicesScope({super.key, required this.services, required super.child});

  final AppServices services;

  /// Null when no scope is present (isolated widget tests).
  static AppServices? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<ServicesScope>()?.services;

  static AppServices of(BuildContext context) {
    final scope = context.dependOnInheritedWidgetOfExactType<ServicesScope>();
    assert(scope != null, 'ServicesScope missing above this widget');
    return scope!.services;
  }

  @override
  bool updateShouldNotify(ServicesScope oldWidget) => services != oldWidget.services;
}
