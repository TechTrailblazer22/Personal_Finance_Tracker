import 'dart:convert';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../models/app_entry.dart';

/// Service managing secure credentials and app preferences.
class StorageService {
  static const _tokenKey = 'finance_tracker_api_token';
  static const _serverUrlKey = 'finance_tracker_server_url';
  static const _deviceIdKey = 'finance_tracker_device_id';
  static const _allowedAppsKey = 'finance_tracker_allowed_apps';
  static const _userEmailKey = 'finance_tracker_user_email';
  static const _onboardingSkippedKey = 'finance_tracker_onboarding_skipped';

  // Values baked into a build with --dart-define, so a client build needs no manual setup
  static const _builtInServerUrl = String.fromEnvironment('SERVER_URL');
  static const _builtInApiToken = String.fromEnvironment('API_TOKEN');

  final FlutterSecureStorage _secureStorage = const FlutterSecureStorage(
    aOptions: AndroidOptions(
      encryptedSharedPreferences: true,
    ),
  );

  /// Get user account email linking alerts to web dashboard account
  Future<String> getUserEmail() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getString(_userEmailKey) ?? '';
  }

  /// Save user account email
  Future<void> setUserEmail(String email) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_userEmailKey, email.trim());
  }

  /// Whether the user chose "Skip for now" on the first-run permission screen
  Future<bool> isOnboardingSkipped() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getBool(_onboardingSkippedKey) ?? false;
  }

  Future<void> setOnboardingSkipped(bool skipped) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_onboardingSkippedKey, skipped);
  }

  /// Fetch API token from Android Keystore backed secure storage
  Future<String?> getApiToken() async {
    final token = await _secureStorage.read(key: _tokenKey);
    if (token != null && token.isNotEmpty) return token;
    return _builtInApiToken.isNotEmpty ? _builtInApiToken : null;
  }

  /// Persist API token securely
  Future<void> setApiToken(String token) async {
    await _secureStorage.write(key: _tokenKey, value: token.trim());
  }

  /// Get configured backend URL (e.g. Tailscale MagicDNS, LAN IP, or Cloudflare Tunnel)
  Future<String> getServerUrl() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getString(_serverUrlKey) ??
        (_builtInServerUrl.isNotEmpty ? _builtInServerUrl : 'https://aditya-finance-backend.onrender.com');
  }

  /// Save configured backend URL
  Future<void> setServerUrl(String url) async {
    final prefs = await SharedPreferences.getInstance();
    var cleanUrl = url.trim();
    if (cleanUrl.endsWith('/')) {
      cleanUrl = cleanUrl.substring(0, cleanUrl.length - 1);
    }
    await prefs.setString(_serverUrlKey, cleanUrl);
  }

  /// Get or generate unique random device ID
  Future<String> getDeviceId() async {
    final prefs = await SharedPreferences.getInstance();
    var id = prefs.getString(_deviceIdKey);
    if (id == null) {
      id = 'android_${DateTime.now().millisecondsSinceEpoch}_${(1000 + (DateTime.now().microsecond % 9000))}';
      await prefs.setString(_deviceIdKey, id);
    }
    return id;
  }

  /// Load enabled payment applications with saved toggles
  Future<List<AppEntry>> loadAppList() async {
    final prefs = await SharedPreferences.getInstance();
    final jsonString = prefs.getString(_allowedAppsKey);

    if (jsonString == null) {
      final defaultList = AppEntry.getDefaultApps();
      await saveAppList(defaultList);
      return defaultList;
    }

    try {
      final List<dynamic> list = jsonDecode(jsonString);
      return list.map((item) => AppEntry.fromJson(item)).toList();
    } catch (_) {
      final defaultList = AppEntry.getDefaultApps();
      return defaultList;
    }
  }

  /// Save allowed payment apps and custom entries
  Future<void> saveAppList(List<AppEntry> apps) async {
    final prefs = await SharedPreferences.getInstance();
    final jsonString = jsonEncode(apps.map((e) => e.toJson()).toList());
    await prefs.setString(_allowedAppsKey, jsonString);
  }

  /// Get set of currently enabled package names for ultra-fast filtering
  Future<Set<String>> getEnabledPackageNames() async {
    final apps = await loadAppList();
    return apps.where((app) => app.isEnabled).map((app) => app.packageName.trim()).toSet();
  }
}
