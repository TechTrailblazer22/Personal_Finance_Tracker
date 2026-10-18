import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:http/http.dart' as http;
import 'storage_service.dart';

/// HTTP Client communicating with the FastAPI backend.
class ApiClient {
  final StorageService _storageService;
  final http.Client _client;

  ApiClient({
    StorageService? storageService,
    http.Client? httpClient,
  })  : _storageService = storageService ?? StorageService(),
        _client = httpClient ?? http.Client();

  /// Health check connection probe for Setup screen
  Future<ConnectionResult> testHealthConnection(String serverUrl) async {
    try {
      var cleanUrl = serverUrl.trim();
      if (cleanUrl.endsWith('/')) {
        cleanUrl = cleanUrl.substring(0, cleanUrl.length - 1);
      }
      final uri = Uri.parse('$cleanUrl/health');

      final response = await _client.get(uri).timeout(const Duration(seconds: 5));

      if (response.statusCode == 200) {
        final data = jsonDecode(response.body) as Map<String, dynamic>;
        final allowlisted = data['allowlisted_apps_count'] ?? 0;
        final dbStatus = data['database'] ?? 'ok';
        return ConnectionResult(
          isSuccess: true,
          message: 'Connected successfully! ($allowlisted apps allowlisted, DB: $dbStatus)',
          details: data,
        );
      } else {
        return ConnectionResult(
          isSuccess: false,
          message: 'Server returned HTTP ${response.statusCode}: ${response.body}',
        );
      }
    } on TimeoutException {
      return ConnectionResult(
        isSuccess: false,
        message: 'Connection timed out after 5s. Verify IP, port, or Tailscale.',
      );
    } on SocketException catch (e) {
      return ConnectionResult(
        isSuccess: false,
        message: 'Network unreachable: ${e.message}. Ensure device is on same network/VPN.',
      );
    } catch (e) {
      return ConnectionResult(
        isSuccess: false,
        message: 'Connection error: $e',
      );
    }
  }

  /// Send captured notification payload to POST /notifications
  Future<ApiResponse> sendNotification(Map<String, dynamic> payload) async {
    try {
      final serverUrl = await _storageService.getServerUrl();
      final token = await _storageService.getIngestToken();

      if (token == null || token.isEmpty) {
        return ApiResponse(
          isSuccess: false,
          statusCode: 401,
          message: 'Not signed in',
        );
      }

      final uri = Uri.parse('$serverUrl/notifications');
      final headers = {
        'Authorization': 'Bearer $token',
        'Content-Type': 'application/json',
      };

      final body = jsonEncode(payload);

      final response = await _client
          .post(uri, headers: headers, body: body)
          .timeout(const Duration(seconds: 8));

      if (response.statusCode == 200) {
        final data = jsonDecode(response.body) as Map<String, dynamic>;
        return ApiResponse(
          isSuccess: true,
          statusCode: 200,
          data: data,
          message: data['status'] == 'processed'
              ? 'Processed'
              : data['status'] == 'duplicate'
                  ? 'Duplicate ignored'
                  : 'Ignored (${data['reason'] ?? 'filter'})',
        );
      } else if (response.statusCode == 401) {
        // Expired or revoked session: keep the data (it is queued) and let the user sign in again
        return ApiResponse(
          isSuccess: false,
          statusCode: 401,
          message: 'Session expired. Please sign in again.',
          isAuthError: true,
        );
      } else {
        return ApiResponse(
          isSuccess: false,
          statusCode: response.statusCode,
          message: 'HTTP ${response.statusCode}: ${response.body}',
        );
      }
    } on TimeoutException {
      return ApiResponse(
        isSuccess: false,
        statusCode: 408,
        message: 'Timeout: Network connection timed out',
        isNetworkError: true,
      );
    } on SocketException catch (e) {
      return ApiResponse(
        isSuccess: false,
        statusCode: 503,
        message: 'Network error: ${e.message}',
        isNetworkError: true,
      );
    } catch (e) {
      return ApiResponse(
        isSuccess: false,
        statusCode: 500,
        message: 'Error sending notification: $e',
        isNetworkError: true,
      );
    }
  }

  /// Wait for the server to answer, up to [max].
  ///
  /// Free hosting puts an idle server to sleep and takes 30-60 seconds to wake it. Doing this before an
  /// import means the first batch is not lost to the wake-up. Returns whether the server answered.
  Future<bool> waitUntilReachable({
    Duration max = const Duration(seconds: 75),
    Duration pollEvery = const Duration(seconds: 3),
  }) async {
    final deadline = DateTime.now().add(max);
    final serverUrl = await _storageService.getServerUrl();
    while (true) {
      try {
        final response = await _client.get(Uri.parse('$serverUrl/api/health')).timeout(const Duration(seconds: 10));
        if (response.statusCode == 200) return true;
      } catch (_) {
        // not up yet: keep waiting
      }
      if (DateTime.now().add(pollEvery).isAfter(deadline)) return false;
      await Future<void>.delayed(pollEvery);
    }
  }

  /// Send historical SMS messages in bulk to POST /sms/bulk
  Future<ApiResponse> bulkImportSms(
    List<Map<String, dynamic>> messages, {
    String? userId,
    Duration timeout = const Duration(seconds: 90),
  }) async {
    try {
      final serverUrl = await _storageService.getServerUrl();
      final token = await _storageService.getIngestToken();

      if (token == null || token.isEmpty) {
        return ApiResponse(
          isSuccess: false,
          statusCode: 401,
          message: 'Not signed in',
          isAuthError: true,
        );
      }

      final uri = Uri.parse('$serverUrl/sms/bulk');
      final headers = {
        'Authorization': 'Bearer $token',
        'Content-Type': 'application/json',
      };

      final body = jsonEncode({
        'messages': messages,
        'user_id': userId ?? 'default_user',
      });

      final response = await _client
          .post(uri, headers: headers, body: body)
          .timeout(timeout);

      if (response.statusCode == 200) {
        final data = jsonDecode(response.body) as Map<String, dynamic>;
        return ApiResponse(
          isSuccess: true,
          statusCode: 200,
          data: data,
          message: data['message'] ?? 'Import complete',
        );
      } else if (response.statusCode == 401) {
        return ApiResponse(
          isSuccess: false,
          statusCode: 401,
          message: 'Session expired. Please sign in again.',
          isAuthError: true,
        );
      } else {
        return ApiResponse(
          isSuccess: false,
          statusCode: response.statusCode,
          message: 'HTTP ${response.statusCode}: ${response.body}',
        );
      }
    } on TimeoutException {
      return ApiResponse(
        isSuccess: false,
        statusCode: 408,
        message: 'Timeout: Network connection timed out',
        isNetworkError: true,
      );
    } on SocketException catch (e) {
      return ApiResponse(
        isSuccess: false,
        statusCode: 503,
        message: 'Network error: ${e.message}',
        isNetworkError: true,
      );
    } catch (e) {
      return ApiResponse(
        isSuccess: false,
        statusCode: 500,
        message: 'Error importing SMS: $e',
        isNetworkError: true,
      );
    }
  }
}

class ConnectionResult {
  final bool isSuccess;
  final String message;
  final Map<String, dynamic>? details;

  ConnectionResult({
    required this.isSuccess,
    required this.message,
    this.details,
  });
}

class ApiResponse {
  final bool isSuccess;
  final int statusCode;
  final String message;
  final Map<String, dynamic>? data;
  final bool isNetworkError;

  /// The server rejected our credentials (401): retry after signing in again, never discard.
  final bool isAuthError;

  ApiResponse({
    required this.isSuccess,
    required this.statusCode,
    required this.message,
    this.data,
    this.isNetworkError = false,
    this.isAuthError = false,
  });
}
