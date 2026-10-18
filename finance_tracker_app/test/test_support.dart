import 'package:finance_tracker_app/models/finance_models.dart';
import 'package:finance_tracker_app/models/permission_state.dart';
import 'package:finance_tracker_app/models/period_summary.dart';
import 'package:finance_tracker_app/services/api_client.dart';
import 'package:finance_tracker_app/services/app_services.dart';
import 'package:finance_tracker_app/models/captured_notification.dart';
import 'package:finance_tracker_app/services/auth_session.dart';
import 'package:finance_tracker_app/services/database_helper.dart';
import 'package:finance_tracker_app/models/sms_time_window.dart';
import 'package:finance_tracker_app/services/finance_api.dart';
import 'package:finance_tracker_app/services/sms_reader.dart';
import 'package:finance_tracker_app/services/storage_service.dart';
import 'package:finance_tracker_app/ui/theme.dart';
import 'fake_permission_gateway.dart';
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Empty secure storage + preferences, optionally pre-seeded (a signed-in user, a saved flag, ...).
void resetStorage({Map<String, String> secure = const {}, Map<String, Object> prefs = const {}}) {
  FlutterSecureStorage.setMockInitialValues(Map<String, String>.of(secure));
  SharedPreferences.setMockInitialValues(Map<String, Object>.of(prefs));
}

/// A session already signed in as [email] (what a returning user has on disk).
Map<String, String> signedInSecure() => {'finance_tracker_session_token': 'test-token'};

Map<String, Object> signedInPrefs({String email = 'client@example.com', Map<String, Object> more = const {}}) => {
      'finance_tracker_session_user': '{"sub":"local|$email","email":"$email","name":"Client"}',
      ...more,
    };

TxnItem txn(
  int id,
  String merchant,
  double amount, {
  String type = 'debit',
  String date = '2026-09-05',
  String? time = '14:32',
  String category = 'Other',
}) =>
    TxnItem(
      id: id,
      date: date,
      displayDate: date,
      time: time,
      amount: amount,
      type: type,
      merchant: merchant,
      category: category,
      accountLast4: '1234',
      sourceBadge: 'SMS',
      upiRef: '----',
    );

/// Behaves like the server for the calls the app makes: filters by month / type / search, pages the
/// results, and computes the same credit / debit / net totals over *every* match.
class FakeFinanceApi implements FinanceApi {
  FakeFinanceApi({List<TxnItem>? txns, List<BillItem>? bills, List<SubscriptionItem>? subs})
      : txns = txns ?? [],
        billItems = bills ?? [],
        subItems = subs ?? [];

  final List<TxnItem> txns;
  final List<BillItem> billItems;
  final List<SubscriptionItem> subItems;

  /// Throw this from the next call (then it clears), to test error states.
  ApiException? failNext;

  /// Every call fails as if the phone had no connection.
  bool offline = false;

  /// Calls (by name, e.g. 'bills') that always fail, while the rest keep working.
  final Set<String> failCalls = {};

  /// Delay per call, to test loading states and out-of-order responses.
  Duration Function(String call)? delay;

  final List<String> calls = [];
  final List<TxnQuery> queries = [];
  String? lastEmail;
  List<String> categories = const ['Food', 'Groceries', 'Travel', 'Shopping', 'Bills', 'Other'];

  Future<T> _run<T>(String call, T Function() body) async {
    calls.add(call);
    if (offline || failCalls.contains(call)) {
      throw const ApiException(ApiErrorKind.network, 'No internet connection. Check your network and try again.');
    }
    final wait = delay?.call(call);
    if (wait != null) await Future<void>.delayed(wait);
    final error = failNext;
    if (error != null) {
      failNext = null;
      throw error;
    }
    return body();
  }

  @override
  Future<AuthResult> signIn(String email, String password) => _run('signIn', () {
        lastEmail = email;
        return AuthResult('jwt-$email', SessionUser(sub: 'local|$email', email: email, name: 'Client'));
      });

  @override
  Future<AuthResult> register(String name, String email, String password) => _run('register', () {
        lastEmail = email;
        return AuthResult('jwt-$email', SessionUser(sub: 'local|$email', email: email, name: name.isEmpty ? 'Client' : name));
      });

  @override
  Future<TransactionPage> transactions(TxnQuery query) => _run('transactions', () {
        queries.add(query);
        final matches = txns.where((t) {
          if (query.month != 'All' && !t.date.startsWith(query.month)) return false;
          if (query.type != 'All' && t.type != query.type) return false;
          if (query.category != 'All' && t.category != query.category) return false;
          if (query.q.isNotEmpty && !t.merchant.toLowerCase().contains(query.q.toLowerCase())) return false;
          if (query.payee.isNotEmpty && t.merchant.trim().toLowerCase() != query.payee.trim().toLowerCase()) return false;
          final day = t.date.length >= 10 ? t.date.substring(0, 10) : t.date;
          if (query.startDate.isNotEmpty && day.compareTo(query.startDate) < 0) return false;
          if (query.endDate.isNotEmpty && day.compareTo(query.endDate) > 0) return false;
          return true;
        }).toList()
          ..sort((a, b) => b.date.compareTo(a.date));

        var summary = PeriodSummary.empty;
        for (final t in matches) {
          summary = summary +
              PeriodSummary(
                credit: t.type == 'credit' ? t.amount : 0,
                debit: (t.type == 'debit' || t.type == 'bill') ? t.amount : 0,
                invested: t.type == 'investment' ? t.amount : 0,
                creditCount: t.type == 'credit' ? 1 : 0,
                debitCount: (t.type == 'debit' || t.type == 'bill') ? 1 : 0,
                investedCount: t.type == 'investment' ? 1 : 0,
              );
        }
        final page = matches.skip(query.offset).take(query.limit).toList();
        return TransactionPage(items: page, total: matches.length, categories: categories, summary: summary);
      });

  final List<String> payeeQueries = [];

  @override
  Future<PayeeSearchResult> payees(String q, {int limit = 12}) => _run('payees', () {
        payeeQueries.add(q);
        final groups = <String, List<TxnItem>>{};
        for (final t in txns) {
          final key = t.merchant.trim().toLowerCase();
          if (key.isEmpty || (q.trim().isNotEmpty && !key.contains(q.trim().toLowerCase()))) continue;
          groups.putIfAbsent(key, () => []).add(t);
        }
        final needle = q.trim().toLowerCase();
        final ranked = groups.entries.toList()
          ..sort((a, b) {
            final aStarts = needle.isNotEmpty && a.key.startsWith(needle) ? 0 : 1;
            final bStarts = needle.isNotEmpty && b.key.startsWith(needle) ? 0 : 1;
            if (aStarts != bStarts) return aStarts - bStarts;
            if (a.value.length != b.value.length) return b.value.length - a.value.length;
            return a.key.compareTo(b.key);
          });
        final items = [
          for (final e in ranked.take(limit))
            PayeeSuggestion(
              name: e.value.first.merchant.trim(),
              count: e.value.length,
              totalDebit: e.value.where((t) => t.type == 'debit' || t.type == 'bill').fold(0.0, (s, t) => s + t.amount),
              totalCredit: e.value.where((t) => t.type == 'credit').fold(0.0, (s, t) => s + t.amount),
              lastDate: e.value.map((t) => t.date).reduce((a, b) => a.compareTo(b) >= 0 ? a : b),
            ),
        ];
        return PayeeSearchResult(items: items, total: ranked.length);
      });

  @override
  Future<void> updateCategory(int id, String category) => _run('updateCategory', () {
        final i = txns.indexWhere((t) => t.id == id);
        if (i >= 0) txns[i] = txns[i].withCategory(category);
      });

  @override
  Future<void> markNotATransaction(int id) => _run('markNotATransaction', () => txns.removeWhere((t) => t.id == id));

  @override
  Future<int> clearSmsImports() => _run('clearSmsImports', () {
        final n = txns.length;
        txns.clear();
        return n;
      });

  @override
  Future<void> addManual(ManualTxn m) => _run('addManual', () {
        txns.add(txn(1000 + txns.length, m.merchant, m.amount, type: m.type, date: m.date, time: null, category: m.category));
      });

  @override
  Future<BillsPage> bills() => _run('bills', () {
        final pending = billItems.where((b) => !b.isPaid).toList();
        return BillsPage(
          items: List.of(billItems),
          pendingCount: pending.length,
          pendingAmount: pending.fold(0.0, (sum, b) => sum + b.amountDue),
        );
      });

  @override
  Future<void> payBill(int id) => _run('payBill', () {
        final i = billItems.indexWhere((b) => b.id == id);
        if (i >= 0) {
          final b = billItems[i];
          billItems[i] = BillItem(
            id: b.id,
            billerName: b.billerName,
            amountDue: b.amountDue,
            minimumDue: b.minimumDue,
            dueDate: b.dueDate,
            status: 'paid',
          );
        }
      });

  @override
  Future<SubscriptionsPage> subscriptions() => _run('subscriptions', () => SubscriptionsPage(
        items: List.of(subItems),
        totalMonthly: subItems.where((s) => s.isActive).fold(0.0, (sum, s) => sum + s.amount),
      ));
}

class FakeSmsReader implements SmsReader {
  FakeSmsReader([List<RawSms>? messages]) : messages = messages ?? [];

  final List<RawSms> messages;
  SmsTimeWindow? lastWindow;
  int reads = 0;

  @override
  Future<List<RawSms>> read(SmsTimeWindow window) async {
    reads++;
    lastWindow = window;
    return List.of(messages);
  }
}

/// Records every SMS batch and answers like the server, via [responder].
class FakeUploads extends ApiClient {
  FakeUploads(StorageService storage, {ApiResponse Function(List<Map<String, dynamic>> batch, int call)? responder})
      : responder = responder ?? ((batch, _) => importOk()),
        super(storageService: storage);

  ApiResponse Function(List<Map<String, dynamic>> batch, int call) responder;
  final List<List<Map<String, dynamic>>> batches = [];

  /// How many times the import asked the server to wake up, and whether it answers.
  int wakeCalls = 0;
  bool reachable = true;

  @override
  Future<bool> waitUntilReachable({Duration max = const Duration(seconds: 75), Duration pollEvery = const Duration(seconds: 3)}) async {
    wakeCalls++;
    return reachable;
  }

  /// What "Test connection" answers.
  ConnectionResult connection = ConnectionResult(isSuccess: true, message: 'Connected');
  final List<String> testedUrls = [];

  /// What "Send a test payment" answers, and the payloads it received.
  bool alertAccepted = true;
  final List<Map<String, dynamic>> alerts = [];

  @override
  Future<ConnectionResult> testHealthConnection(String serverUrl) async {
    testedUrls.add(serverUrl);
    return connection;
  }

  @override
  Future<ApiResponse> sendNotification(Map<String, dynamic> payload) async {
    alerts.add(payload);
    return alertAccepted
        ? ApiResponse(isSuccess: true, statusCode: 200, message: 'Processed')
        : ApiResponse(isSuccess: false, statusCode: 500, message: 'HTTP 500', isNetworkError: false);
  }

  @override
  Future<ApiResponse> bulkImportSms(List<Map<String, dynamic>> messages, {String? userId, Duration timeout = const Duration(seconds: 90)}) async {
    batches.add(messages);
    return responder(messages, batches.length);
  }
}

/// A successful bulk-import answer in the server's shape.
ApiResponse importOk({
  int imported = 0,
  int duplicates = 0,
  int ignored = 0,
  Map<String, dynamic>? summary,
  List<Map<String, dynamic>> items = const [],
  Map<String, int> reasons = const {},
}) =>
    ApiResponse(
      isSuccess: true,
      statusCode: 200,
      message: 'ok',
      data: {
        'imported': imported,
        'duplicates': duplicates,
        'ignored': ignored,
        'summary': summary ?? {'total_credit': 0, 'total_debit': 0, 'credit_count': 0, 'debit_count': 0},
        'items': items,
        'reasons': reasons,
      },
    );

ApiResponse importFailed(String message, {bool network = false, bool auth = false}) => ApiResponse(
      isSuccess: false,
      statusCode: auth ? 401 : (network ? 503 : 500),
      message: message,
      isNetworkError: network,
      isAuthError: auth,
    );

class FakeCaptureLog implements CaptureLog {
  FakeCaptureLog([this.last]);

  DateTime? last;

  @override
  Future<DateTime?> lastDelivered() async => last;
}

/// Real storage + session over a fake server, fake permissions, fake capture log and a recording URL opener.
AppServices buildServices({
  FakeFinanceApi? api,
  FakePermissionGateway? permissions,
  FakeCaptureLog? captureLog,
  List<Uri>? opened,
  FakeSmsReader? smsReader,
  FakeUploads? uploads,
}) {
  final storage = StorageService();
  final fake = api ?? FakeFinanceApi();
  return AppServices(
    storage: storage,
    api: fake,
    session: AuthSession(storage, fake),
    uploads: uploads ?? FakeUploads(storage),
    permissions: permissions ??
        FakePermissionGateway(current: {
          AppPermission.sms: PermStatus.granted,
          AppPermission.notificationAccess: PermStatus.granted,
        }),
    captureLog: captureLog ?? FakeCaptureLog(),
    smsReader: smsReader ?? FakeSmsReader(),
    openUrl: (url) async {
      opened?.add(url);
      return true;
    },
  );
}

/// Wraps [child] in the app's theme and services, the way main.dart does.
Widget appHost(AppServices services, Widget child, {Brightness brightness = Brightness.light}) => ServicesScope(
      services: services,
      child: MaterialApp(theme: buildAppTheme(brightness), home: child),
    );


/// In-memory stand-in for the on-device activity database.
class FakeDatabaseHelper extends DatabaseHelper {
  FakeDatabaseHelper(this.logs);

  List<CapturedNotification> logs;
  bool failReads = false;

  @override
  Future<List<CapturedNotification>> getRecentActivityLogs({int limit = 50}) async {
    if (failReads) throw StateError('db down');
    return List.of(logs);
  }

  @override
  Future<void> clearActivityLogs() async => logs = [];
}

CapturedNotification logEntry(String app, String status, {int minutesAgo = 5}) => CapturedNotification(
      packageName: 'pkg.$app',
      appName: app,
      postedAt: DateTime.now().subtract(Duration(minutes: minutesAgo)).millisecondsSinceEpoch,
      status: status,
      notificationKey: 'k',
      deviceId: 'd',
    );
