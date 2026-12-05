import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

import '../models/dashboard_data.dart';
import '../models/finance_models.dart';
import 'storage_service.dart';

enum ApiErrorKind { network, unauthorized, server }

/// A failure the UI can explain in plain words.
class ApiException implements Exception {
  final ApiErrorKind kind;
  final String message;
  final int? statusCode;

  /// The request reached a server but not our API: the saved server address is probably wrong.
  final bool addressProblem;

  const ApiException(this.kind, this.message, {this.statusCode, this.addressProblem = false});

  @override
  String toString() => message;
}

/// Everything the app needs from the server. An interface so screens are tested with a fake.
abstract class FinanceApi {
  Future<AuthResult> signIn(String email, String password);
  Future<AuthResult> register(String name, String email, String password);

  /// Which sign-in options the server offers. Falls back to "email and password only" if it cannot be asked.
  Future<AuthConfig> authConfig();

  /// Exchange the ID token Google gave the app for a session.
  Future<AuthResult> signInWithGoogle(String idToken);

  /// Email a password-reset link. The server answers the same whether or not the address has an account.
  Future<String> forgotPassword(String email);

  /// Every KPI on Home, computed by the server (the website shows the same numbers).
  Future<DashboardData> dashboard();

  /// Identifies the server's database. It changes if the database is recreated (a host that lost its
  /// disk), which tells the app that what it uploaded earlier is gone and must be sent again.
  /// Null when the server cannot be asked (offline) or does not report one.
  Future<String?> instanceId();

  Future<TransactionPage> transactions(TxnQuery query);

  /// Payees matching [q] (any part of the name), best matches first; empty [q] gives the busiest payees.
  Future<PayeeSearchResult> payees(String q, {int limit = 12});
  Future<void> updateCategory(int id, String category);

  /// Deletes the row and blocks look-alike SMS from being imported again.
  Future<void> markNotATransaction(int id);

  /// Removes the user's SMS-imported rows; returns how many were removed.
  Future<int> clearSmsImports();
  Future<void> addManual(ManualTxn txn);

  /// Say whether a payment was made on a credit card (when the app could not tell by itself).
  Future<void> setTransactionCard(int id, bool isCard);

  /// What the website has asked this phone to check. Every call also tells the server the phone is listening.
  Future<List<PhoneSyncRequest>> pendingPhoneRequests();

  /// Tell the website how a request went: how many new transactions came in, or why the check could not finish.
  Future<void> reportPhoneRequest(int id, {required bool ok, int imported = 0, String? message});

  /// Whether credit-card spending counts when the card's bill is paid (true) or when the card is used (false).
  Future<bool> cardsAtPayment();
  Future<bool> setCardsAtPayment(bool atPayment);

  Future<BillsPage> bills();
  Future<void> payBill(int id);
  Future<SubscriptionsPage> subscriptions();
}

/// Called when the server rejects the session token (expired or revoked).
typedef UnauthorizedHandler = void Function();

class HttpFinanceApi implements FinanceApi {
  HttpFinanceApi(this._storage, {http.Client? client, this.timeout = const Duration(seconds: 40)})
      : _client = client ?? http.Client();

  final StorageService _storage;
  final http.Client _client;

  /// Free hosting can take 30+ seconds to wake up, so this is generous.
  final Duration timeout;

  UnauthorizedHandler? onUnauthorized;

  Future<dynamic> _send(
    String method,
    String path, {
    Map<String, String>? query,
    Object? body,
    bool authenticated = true,
  }) async {
    final base = (await _storage.getServerUrl()).replaceAll(RegExp(r'/+$'), '');
    final uri = Uri.parse('$base/api$path').replace(queryParameters: query);
    final headers = <String, String>{'Accept': 'application/json'};
    if (body != null) headers['Content-Type'] = 'application/json';
    if (authenticated) {
      final token = await _storage.getSessionToken();
      if (token != null) headers['Authorization'] = 'Bearer $token';
    }

    http.Response response;
    try {
      final encoded = body == null ? null : jsonEncode(body);
      final request = switch (method) {
        'GET' => _client.get(uri, headers: headers),
        'POST' => _client.post(uri, headers: headers, body: encoded),
        'PUT' => _client.put(uri, headers: headers, body: encoded),
        'DELETE' => _client.delete(uri, headers: headers),
        _ => throw ArgumentError('Unsupported method $method'),
      };
      response = await request.timeout(timeout);
    } on TimeoutException {
      throw const ApiException(
        ApiErrorKind.network,
        'The server is taking too long to respond. It may be waking up: wait a few seconds and try again.',
      );
    } on SocketException {
      throw const ApiException(ApiErrorKind.network, 'No internet connection. Check your network and try again.');
    } on http.ClientException {
      throw const ApiException(ApiErrorKind.network, 'Could not reach the server. Check your connection and try again.');
    }

    final decoded = _decode(response.body);
    if (response.statusCode >= 200 && response.statusCode < 300) return decoded;

    final detail = decoded is Map && decoded['detail'] is String ? decoded['detail'] as String : null;

    // Our own endpoints always explain a 404 ("No account found..."). A bare "Not Found", or a page that
    // is not JSON at all, means the path does not exist on that server: the address is wrong.
    if (response.statusCode == 404 && (detail == null || detail == 'Not Found')) {
      throw const ApiException(
        ApiErrorKind.server,
        'The app could not reach its service. Please update the app, or contact support if this keeps happening.',
        statusCode: 404,
        addressProblem: true,
      );
    }
    if (response.statusCode == 401 && authenticated) {
      onUnauthorized?.call();
      throw const ApiException(
        ApiErrorKind.unauthorized,
        'Your session has expired. Please sign in again.',
        statusCode: 401,
      );
    }
    throw ApiException(
      response.statusCode == 401 ? ApiErrorKind.unauthorized : ApiErrorKind.server,
      detail ?? 'Something went wrong on the server (${response.statusCode}). Please try again.',
      statusCode: response.statusCode,
    );
  }

  dynamic _decode(String body) {
    if (body.isEmpty) return null;
    try {
      return jsonDecode(body);
    } catch (_) {
      return null;
    }
  }

  AuthResult _auth(dynamic json) {
    if (json is! Map || json['token'] is! String || json['user'] is! Map) {
      throw const ApiException(ApiErrorKind.server, 'Unexpected response from the server.');
    }
    return AuthResult(
      json['token'] as String,
      SessionUser.fromJson(Map<String, dynamic>.from(json['user'] as Map)),
      passwordRemoved: json['password_removed'] == true,
    );
  }

  @override
  Future<AuthConfig> authConfig() async {
    try {
      final json = await _send('GET', '/auth/config', authenticated: false);
      return json is Map ? AuthConfig.fromJson(Map<String, dynamic>.from(json)) : const AuthConfig();
    } catch (_) {
      return const AuthConfig(); // cannot ask (offline): email and password still work
    }
  }

  @override
  Future<AuthResult> signInWithGoogle(String idToken) async =>
      _auth(await _send('POST', '/auth/google', body: {'id_token': idToken}, authenticated: false));

  @override
  Future<String> forgotPassword(String email) async {
    final json = await _send('POST', '/auth/forgot-password', body: {'email': email.trim().toLowerCase()}, authenticated: false);
    return json is Map && json['message'] is String ? json['message'] as String : 'If an account exists for that email, a reset link is on its way.';
  }

  @override
  Future<AuthResult> signIn(String email, String password) async =>
      _auth(await _send('POST', '/auth/login', body: {'email': email, 'password': password}, authenticated: false));

  @override
  Future<AuthResult> register(String name, String email, String password) async => _auth(await _send(
        'POST',
        '/auth/register',
        body: {'name': name, 'email': email, 'password': password},
        authenticated: false,
      ));

  Map<String, dynamic> _map(dynamic json) {
    if (json is Map) return Map<String, dynamic>.from(json);
    throw const ApiException(ApiErrorKind.server, 'Unexpected response from the server.');
  }

  @override
  Future<String?> instanceId() async {
    final json = await _send('GET', '/health', authenticated: false);
    final id = json is Map ? json['instance_id'] : null;
    return id is String && id.isNotEmpty ? id : null;
  }

  @override
  Future<DashboardData> dashboard() async => DashboardData.fromJson(_map(await _send('GET', '/dashboard')));

  @override
  Future<TransactionPage> transactions(TxnQuery query) async =>
      TransactionPage.fromJson(_map(await _send('GET', '/transactions', query: query.toParams())));

  @override
  Future<PayeeSearchResult> payees(String q, {int limit = 12}) async => PayeeSearchResult.fromJson(
        _map(await _send('GET', '/payees', query: {if (q.trim().isNotEmpty) 'q': q.trim(), 'limit': '$limit'})),
      );

  @override
  Future<void> updateCategory(int id, String category) async {
    await _send('PUT', '/transactions/$id/category', body: {'category': category});
  }

  @override
  Future<void> markNotATransaction(int id) async {
    await _send('POST', '/transactions/$id/not-a-transaction');
  }

  @override
  Future<int> clearSmsImports() async {
    final json = _map(await _send('DELETE', '/transactions/imported/sms'));
    return (json['removed'] as num?)?.toInt() ?? 0;
  }

  @override
  Future<void> addManual(ManualTxn txn) async {
    await _send('POST', '/transactions/manual', body: txn.toJson());
  }

  @override
  Future<void> setTransactionCard(int id, bool isCard) async {
    await _send('PUT', '/transactions/$id/card', body: {'is_card': isCard});
  }

  @override
  Future<List<PhoneSyncRequest>> pendingPhoneRequests() async {
    final json = _map(await _send('GET', '/phone/sync-requests/pending'));
    final rows = json['requests'];
    return [
      if (rows is List)
        for (final row in rows)
          if (row is Map) PhoneSyncRequest.fromJson(Map<String, dynamic>.from(row)),
    ];
  }

  @override
  Future<void> reportPhoneRequest(int id, {required bool ok, int imported = 0, String? message}) async {
    await _send('POST', '/phone/sync-requests/$id/complete', body: {
      'status': ok ? 'done' : 'failed',
      'imported': imported,
      if (message != null && message.isNotEmpty) 'message': message.length > 200 ? message.substring(0, 200) : message,
    });
  }

  @override
  Future<bool> cardsAtPayment() async => _map(await _send('GET', '/settings'))['count_cards_at_payment'] == true;

  @override
  Future<bool> setCardsAtPayment(bool atPayment) async =>
      _map(await _send('PUT', '/settings', body: {'count_cards_at_payment': atPayment}))['count_cards_at_payment'] == true;

  @override
  Future<BillsPage> bills() async => BillsPage.fromJson(_map(await _send('GET', '/bills')));

  @override
  Future<void> payBill(int id) async {
    await _send('PUT', '/bills/$id/pay');
  }

  @override
  Future<SubscriptionsPage> subscriptions() async =>
      SubscriptionsPage.fromJson(_map(await _send('GET', '/subscriptions')));
}
