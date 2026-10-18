import 'dart:convert';
import '../models/finance_models.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../models/app_entry.dart';

/// The default backend.
const String defaultServerUrl = 'https://aditya-finance-backend.onrender.com';

/// Clean up a server address someone typed or an older version saved.
///
/// Keeps only scheme + host (+ port and any deliberate sub-path), because the app adds `/api/...` itself.
/// A leftover `/api` or endpoint name on the end turns every request into `/api/api/...` and the server
/// answers "Not Found". Returns an empty string for blank input.
String normalizeServerUrl(String raw) {
  var url = raw.trim();
  if (url.isEmpty) return '';
  if (!RegExp(r'^[a-zA-Z][a-zA-Z0-9+.-]*://').hasMatch(url)) {
    // "my-server.onrender.com" -> https; a bare IP / localhost is usually plain http on a LAN
    final local = RegExp(r'^(localhost|\d{1,3}(\.\d{1,3}){3})(:\d+)?(/|$)').hasMatch(url);
    url = '${local ? 'http' : 'https'}://$url';
  }
  url = url.split('?').first.split('#').first;
  url = url.replaceAll(RegExp(r'/+$'), '');
  const suffixes = ['/api/notifications', '/api/sms/bulk', '/api/health', '/notifications', '/sms/bulk', '/health', '/api'];
  var stripped = true;
  while (stripped) {
    stripped = false;
    for (final suffix in suffixes) {
      if (url.toLowerCase().endsWith(suffix)) {
        url = url.substring(0, url.length - suffix.length).replaceAll(RegExp(r'/+$'), '');
        stripped = true;
      }
    }
  }
  return url;
}

/// Service managing secure credentials and app preferences.
class StorageService {
  static const _tokenKey = 'finance_tracker_api_token';
  static const _serverUrlKey = 'finance_tracker_server_url';
  static const _developerModeKey = 'finance_tracker_developer_mode';
  static const _deviceIdKey = 'finance_tracker_device_id';
  static const _allowedAppsKey = 'finance_tracker_allowed_apps';
  static const _userEmailKey = 'finance_tracker_user_email';
  static const _onboardingSkippedKey = 'finance_tracker_onboarding_skipped';
  static const _onboardingShownKey = 'finance_tracker_onboarding_shown';
  static const _sessionTokenKey = 'finance_tracker_session_token';
  static const _sessionUserKey = 'finance_tracker_session_user';
  static const _dashboardCacheKey = 'finance_tracker_dashboard_cache';

  // Values baked into a build with --dart-define, so a client build needs no manual setup
  static const _builtInServerUrl = String.fromEnvironment('SERVER_URL');
  static const _builtInApiToken = String.fromEnvironment('API_TOKEN');
  static const _builtInDashboardUrl = String.fromEnvironment('DASHBOARD_URL');
  static const _dashboardUrlKey = 'finance_tracker_dashboard_url';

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

  /// Session token issued by the server at sign-in (Android Keystore backed)
  Future<String?> getSessionToken() async {
    final token = await _secureStorage.read(key: _sessionTokenKey);
    return (token != null && token.isNotEmpty) ? token : null;
  }

  Future<SessionUser?> getSessionUser() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_sessionUserKey);
    if (raw == null) return null;
    try {
      return SessionUser.fromJson(Map<String, dynamic>.from(jsonDecode(raw) as Map));
    } catch (_) {
      return null;
    }
  }

  Future<void> saveSession(String token, SessionUser user) async {
    await _secureStorage.write(key: _sessionTokenKey, value: token);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_sessionUserKey, jsonEncode(user.toJson()));
    // Keeps the older shared-token upload path pointed at this account too
    await prefs.setString(_userEmailKey, user.email);
  }

  /// Sign out. The offline queue is deliberately untouched so nothing captured is lost.
  Future<void> clearSession() async {
    await _secureStorage.delete(key: _sessionTokenKey);
    await _secureStorage.delete(key: _dashboardCacheKey); // one person's figures never show for the next
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_sessionUserKey);
  }

  /// The last dashboard the server sent, kept (encrypted) so Home can show it at once on the next launch.
  /// Returns null when there is none, it belongs to another account, or it cannot be read.
  Future<({Map<String, dynamic> data, DateTime savedAt})?> getDashboardCache(String account) async {
    try {
      final raw = await _secureStorage.read(key: _dashboardCacheKey);
      if (raw == null) return null;
      final decoded = jsonDecode(raw) as Map;
      if (decoded['account'] != account) return null;
      return (data: Map<String, dynamic>.from(decoded['data'] as Map), savedAt: DateTime.fromMillisecondsSinceEpoch((decoded['saved_at'] as num).toInt()));
    } catch (_) {
      return null;
    }
  }

  Future<void> saveDashboardCache(String account, Map<String, dynamic> data, DateTime savedAt) async {
    try {
      await _secureStorage.write(
        key: _dashboardCacheKey,
        value: jsonEncode({'account': account, 'saved_at': savedAt.millisecondsSinceEpoch, 'data': data}),
      );
    } catch (_) {} // losing the offline copy only costs a slower first paint
  }

  /// Credential for uploading payments: the user's session token, else the older shared API token.
  Future<String?> getIngestToken() async => await getSessionToken() ?? await getApiToken();

  /// Website address for the optional "Open dashboard" shortcut; empty hides the shortcut.
  Future<String> getDashboardUrl() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getString(_dashboardUrlKey) ??
        (_builtInDashboardUrl.isNotEmpty ? _builtInDashboardUrl : 'https://aditya-finance-frontend.onrender.com');
  }

  Future<void> setDashboardUrl(String url) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_dashboardUrlKey, url.trim());
  }

  /// Whether the user chose "Skip for now" on the first-run permission screen
  Future<bool> isOnboardingSkipped() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getBool(_onboardingSkippedKey) ?? false;
  }

  /// Whether the first-run permission screen has already done its asking once. After that the app opens
  /// straight to Home on every launch (Home itself says when a permission is missing), so a refused or
  /// postponed permission can never keep the user out of the app.
  Future<bool> isOnboardingShown() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getBool(_onboardingShownKey) ?? false;
  }

  Future<void> setOnboardingShown(bool shown) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_onboardingShownKey, shown);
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

  /// The built-in backend: the address baked into this build, else the production server.
  String get builtInServerUrl => _builtInServerUrl.isNotEmpty ? normalizeServerUrl(_builtInServerUrl) : defaultServerUrl;

  /// Hidden support / local-testing switch (unlocked from More -> About). Off for every client.
  Future<bool> isDeveloperMode() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getBool(_developerModeKey) ?? false;
  }

  /// Turning it off also forgets any custom address, so nobody is left on a stale one.
  Future<void> setDeveloperMode(bool enabled) async {
    final prefs = await SharedPreferences.getInstance();
    if (enabled) {
      await prefs.setBool(_developerModeKey, true);
    } else {
      await prefs.remove(_developerModeKey);
      await prefs.remove(_serverUrlKey);
    }
  }

  /// The server the app talks to.
  ///
  /// Always the built-in address, so nothing a user typed or an older version saved can break sign-in
  /// again (a saved ".../api" once turned every request into /api/api/... and "Not Found"). A custom
  /// address is honoured only in developer mode. Any leftover saved address is deleted here, once.
  Future<String> getServerUrl() async {
    final prefs = await SharedPreferences.getInstance();
    final developer = prefs.getBool(_developerModeKey) ?? false;
    if (!developer) {
      if (prefs.containsKey(_serverUrlKey)) await prefs.remove(_serverUrlKey);
      return builtInServerUrl;
    }
    final custom = normalizeServerUrl(prefs.getString(_serverUrlKey) ?? '');
    return custom.isNotEmpty ? custom : builtInServerUrl;
  }

  /// Save a custom backend URL (developer mode only; ignored otherwise).
  Future<void> setServerUrl(String url) async {
    final prefs = await SharedPreferences.getInstance();
    if (!(prefs.getBool(_developerModeKey) ?? false)) return;
    final cleanUrl = normalizeServerUrl(url);
    if (cleanUrl.isEmpty || cleanUrl == builtInServerUrl) {
      await prefs.remove(_serverUrlKey);
    } else {
      await prefs.setString(_serverUrlKey, cleanUrl);
    }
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
