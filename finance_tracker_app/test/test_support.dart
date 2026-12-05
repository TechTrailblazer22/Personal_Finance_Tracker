import 'package:finance_tracker_app/models/dashboard_data.dart';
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
import 'package:finance_tracker_app/services/google_sign_in_gateway.dart';
import 'package:finance_tracker_app/services/sms_reader.dart';
import 'package:finance_tracker_app/services/storage_service.dart';
import 'package:finance_tracker_app/services/transaction_sync.dart';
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
  String account = '1234',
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
      accountLast4: account,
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

  /// What the server offers at sign-in; Google is off unless a test turns it on.
  AuthConfig config = const AuthConfig();

  @override
  Future<AuthConfig> authConfig() async => config; // not a counted call: it happens on every sign-in screen

  bool passwordRemovedOnGoogleSignIn = false;
  final List<String> googleTokens = [];
  final List<String> resetRequests = [];

  @override
  Future<AuthResult> signInWithGoogle(String idToken) => _run('signInWithGoogle', () {
        googleTokens.add(idToken);
        return AuthResult(
          'jwt-google',
          const SessionUser(sub: 'google|1', email: 'gina@gmail.com', name: 'Gina'),
          passwordRemoved: passwordRemovedOnGoogleSignIn,
        );
      });

  @override
  Future<String> forgotPassword(String email) => _run('forgotPassword', () {
        resetRequests.add(email);
        return 'If an account exists for that email, we have sent a link.';
      });

  @override
  Future<AuthResult> register(String name, String email, String password) => _run('register', () {
        lastEmail = email;
        return AuthResult('jwt-$email', SessionUser(sub: 'local|$email', email: email, name: name.isEmpty ? 'Client' : name));
      });

  /// The server's database id; change it to simulate the server having lost its data.
  String? serverInstance = 'db-1';

  @override
  Future<String?> instanceId() => _run('instanceId', () => serverInstance);

  /// What the next [dashboard] call returns; the sample below when not set.
  DashboardData? dashboardData;

  @override
  Future<DashboardData> dashboard() => _run('dashboard', () => dashboardData ?? sampleDashboard());

  @override
  Future<TransactionPage> transactions(TxnQuery query) => _run('transactions', () {
        queries.add(query);
        final matches = txns.where((t) {
          if (query.month != 'All' && !t.date.startsWith(query.month)) return false;
          if (query.type != 'All' && t.type != query.type) return false;
          if (query.category != 'All' && t.category != query.category) return false;
          if (query.q.isNotEmpty && !t.merchant.toLowerCase().contains(query.q.toLowerCase())) return false;
          if (query.payee.isNotEmpty && t.merchant.trim().toLowerCase() != query.payee.trim().toLowerCase()) return false;
          if (query.merchant.isNotEmpty && !t.merchant.toLowerCase().contains(query.merchant.toLowerCase())) return false;
          if (query.minAmount.isNotEmpty && t.amount < double.parse(query.minAmount)) return false;
          if (query.maxAmount.isNotEmpty && t.amount > double.parse(query.maxAmount)) return false;
          if (query.account.isNotEmpty && t.accountLast4 != query.account) return false;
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

  /// What the website has asked this phone to check; handed over (once) by [pendingPhoneRequests].
  final List<PhoneSyncRequest> phoneRequests = [];

  /// Reports the phone made: (request id, ok, imported, message).
  final List<(int, bool, int, String?)> phoneReports = [];

  @override
  Future<List<PhoneSyncRequest>> pendingPhoneRequests() => _run('pendingPhoneRequests', () {
        final handed = List.of(phoneRequests);
        phoneRequests.clear();
        return handed;
      });

  @override
  Future<void> reportPhoneRequest(int id, {required bool ok, int imported = 0, String? message}) =>
      _run('reportPhoneRequest', () => phoneReports.add((id, ok, imported, message)));

  /// The user's "count credit cards when the bill is paid" choice, as the server would keep it.
  bool cardsCountedAtPayment = false;

  @override
  Future<void> setTransactionCard(int id, bool isCard) => _run('setTransactionCard', () {
        final i = txns.indexWhere((t) => t.id == id);
        if (i >= 0) txns[i] = txns[i].withCard(isCard);
      });

  @override
  Future<bool> cardsAtPayment() => _run('cardsAtPayment', () => cardsCountedAtPayment);

  @override
  Future<bool> setCardsAtPayment(bool atPayment) => _run('setCardsAtPayment', () => cardsCountedAtPayment = atPayment);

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
  SmsReader? smsReader,
  FakeUploads? uploads,
  TransactionSyncService Function(AppServices services)? syncFactory,
  GoogleSignInGateway? googleSignIn,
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
    syncFactory: syncFactory,
    googleSignIn: googleSignIn ?? FakeGoogleSignIn(),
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


/// A realistic `/api/dashboard` body: October 2026, mid-month. Override top-level pieces with [override].
Map<String, dynamic> sampleDashboardJson({Map<String, dynamic> override = const {}}) {
  Map<String, dynamic> flow(num credit, num debit, int cc, int dc) => {
        'credit': credit,
        'debit': debit,
        'net': credit - debit,
        'savings_rate': credit > 0 ? ((credit - debit) / credit * 1000).round() / 10 : null,
        'credit_count': cc,
        'debit_count': dc,
      };
  Map<String, dynamic> month(String key, String label, num credit, num debit) =>
      {'month_key': key, 'label': label, ...flow(credit, debit, credit > 0 ? 1 : 0, debit > 0 ? 2 : 0), 'has_data': credit + debit > 0};

  return {
    'as_of': '2026-10-18',
    'currency': 'INR',
    'ytd': {...flow(95000, 41999, 2, 8), 'label': 'Jan – Oct 2026'},
    'month': {
      ...flow(50000, 20750, 1, 3),
      'key': '2026-10',
      'label': 'October 2026',
      'vs_last_month': {
        'basis': 'first 18 days of September',
        'debit_pct': 2.5,
        'credit_pct': 11.1,
        'net_change': 4500.0,
        'previous_has_data': true,
      },
    },
    'investments': {
      'ytd': {'sip': 10000.0, 'ipo': 14586.0, 'other': 2000.0, 'total': 26586.0, 'sip_count': 2, 'ipo_count': 1, 'other_count': 1},
      'month': {'sip': 5000.0, 'ipo': 14586.0, 'other': 0.0, 'total': 19586.0, 'sip_count': 1, 'ipo_count': 1, 'other_count': 0},
      'allocation': [
        {'kind': 'sip', 'label': 'SIPs & mutual funds', 'amount': 10000.0, 'percentage': 37.6},
        {'kind': 'ipo', 'label': 'IPOs', 'amount': 14586.0, 'percentage': 54.9},
        {'kind': 'other', 'label': 'Other investments', 'amount': 2000.0, 'percentage': 7.5},
      ],
    },
    'trend': [
      month('2025-11', 'Nov 25', 0, 0),
      month('2025-12', 'Dec 25', 0, 111),
      month('2026-01', 'Jan 26', 0, 0),
      month('2026-02', 'Feb 26', 0, 0),
      month('2026-03', 'Mar 26', 0, 0),
      month('2026-04', 'Apr 26', 0, 0),
      month('2026-05', 'May 26', 0, 0),
      month('2026-06', 'Jun 26', 0, 0),
      month('2026-07', 'Jul 26', 0, 0),
      month('2026-08', 'Aug 26', 0, 0),
      month('2026-09', 'Sep 26', 45000, 21249),
      month('2026-10', 'Oct 26', 50000, 20750),
    ],
    'categories': [
      {'category': 'Rent', 'amount': 20000.0, 'count': 1, 'percentage': 96.4},
      {'category': 'Food', 'amount': 750.0, 'count': 2, 'percentage': 3.6},
    ],
    'largest': {
      'debits': [
        {'id': 2, 'date': '2026-10-02', 'merchant': 'Landlord', 'amount': 20000.0, 'type': 'debit', 'category': 'Rent'},
        {'id': 6, 'date': '2026-10-06', 'merchant': 'Zomato', 'amount': 450.0, 'type': 'debit', 'category': 'Food'},
      ],
      'credits': [
        {'id': 1, 'date': '2026-10-01', 'merchant': 'Salary Co', 'amount': 50000.0, 'type': 'credit', 'category': 'Other'},
      ],
    },
    'recurring': {'monthly_total': 749.0, 'count': 2, 'items': []},
    'commitments': {
      'bills': [
        {'id': 7, 'name': 'HDFC Card', 'amount': 4200.0, 'due_date': '2026-10-15', 'days_left': -3, 'state': 'overdue'},
        {'id': 8, 'name': 'Electricity', 'amount': 800.0, 'due_date': '2026-10-22', 'days_left': 4, 'state': 'soon'},
      ],
      'subscriptions': [
        {'name': 'Netflix', 'amount': 649.0, 'days_left': 2},
      ],
    },
    'alerts': [
      {'kind': 'bill_overdue', 'severity': 'high', 'title': 'HDFC Card is overdue', 'detail': '₹4,200.00 was due 3 days ago.'},
    ],
    'recent': [
      {'id': 12, 'date': '2026-10-12', 'merchant': 'Axis Bluechip Fund', 'amount': 5000.0, 'type': 'investment', 'category': 'Investments'},
      {'id': 6, 'date': '2026-10-06', 'merchant': 'Zomato', 'amount': 450.0, 'type': 'debit', 'category': 'Food'},
    ],
    'excluded': {'total': 14500.0, 'transfers': 6500.0, 'transfers_count': 3, 'card_payments': 8000.0, 'card_payments_count': 1},
    'data': {'has_transactions': true, 'months_with_data': 3, 'has_month_data': true},
    'unavailable': [
      {'key': 'balance', 'title': 'Account balance', 'reason': 'Bank balances are not tracked, so a total balance would be a guess.'},
      {'key': 'budget', 'title': 'Budget utilisation', 'reason': 'No budgets have been set up.'},
      {'key': 'investment_performance', 'title': 'Investment returns', 'reason': 'Only amounts invested are known; there is no reliable current value.'},
    ],
    ...override,
  };
}

DashboardData sampleDashboard({Map<String, dynamic> override = const {}}) =>
    DashboardData.fromJson(sampleDashboardJson(override: override));

/// A brand-new account: nothing recorded anywhere.
DashboardData emptyDashboard() => sampleDashboard(override: {
      'ytd': {'credit': 0, 'debit': 0, 'net': 0, 'savings_rate': null, 'credit_count': 0, 'debit_count': 0, 'label': 'Jan – Oct 2026'},
      'month': {
        'credit': 0, 'debit': 0, 'net': 0, 'savings_rate': null, 'credit_count': 0, 'debit_count': 0,
        'key': '2026-10', 'label': 'October 2026',
        'vs_last_month': {'basis': 'first 18 days of September', 'debit_pct': null, 'credit_pct': null, 'net_change': 0, 'previous_has_data': false},
      },
      'investments': {
        'ytd': {'sip': 0, 'ipo': 0, 'other': 0, 'total': 0, 'sip_count': 0, 'ipo_count': 0, 'other_count': 0},
        'month': {'sip': 0, 'ipo': 0, 'other': 0, 'total': 0, 'sip_count': 0, 'ipo_count': 0, 'other_count': 0},
        'allocation': [],
      },
      'categories': [],
      'largest': {'debits': [], 'credits': []},
      'recurring': {'monthly_total': 0, 'count': 0, 'items': []},
      'commitments': {'bills': [], 'subscriptions': []},
      'alerts': [],
      'recent': [],
      'data': {'has_transactions': false, 'months_with_data': 0, 'has_month_data': false},
    });


/// Stands in for Google's account chooser.
class FakeGoogleSignIn implements GoogleSignInGateway {
  FakeGoogleSignIn({this.token = 'google-id-token'});

  String? token; // null = the person closed the chooser
  Object? failWith;
  final List<String> askedFor = [];

  @override
  Future<String?> idToken({required String serverClientId}) async {
    askedFor.add(serverClientId);
    final problem = failWith;
    if (problem != null) throw problem;
    return token;
  }
}
