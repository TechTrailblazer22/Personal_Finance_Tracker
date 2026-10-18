import 'package:flutter/foundation.dart';

import '../models/finance_models.dart';
import 'finance_api.dart';
import 'storage_service.dart';

enum SessionStatus { loading, signedOut, signedIn }

/// Who is signed in. Owns sign-in, registration, sign-out and expiry handling.
class AuthSession extends ChangeNotifier {
  AuthSession(this._storage, this._api);

  final StorageService _storage;
  final FinanceApi _api;

  SessionStatus _status = SessionStatus.loading;
  SessionUser? _user;

  /// Shown once on the sign-in screen after a session was cut short (expired token).
  String? notice;

  SessionStatus get status => _status;
  SessionUser? get user => _user;
  bool get isSignedIn => _status == SessionStatus.signedIn;

  /// Read the saved session at app start.
  ///
  /// Whatever happens, this ends in "signed in" or "signed out": a storage that cannot be read (a
  /// Keystore error after a restore or reinstall, a platform call that never answers) must not leave
  /// the app on its start-up spinner forever.
  Future<void> restore() async {
    SessionUser? user;
    String? token;
    try {
      token = await _storage.getSessionToken().timeout(const Duration(seconds: 8));
      user = await _storage.getSessionUser().timeout(const Duration(seconds: 8));
    } catch (_) {
      token = null;
      user = null;
    }
    if (token != null && user != null) {
      _user = user;
      _status = SessionStatus.signedIn;
    } else {
      _status = SessionStatus.signedOut;
    }
    notifyListeners();
  }

  Future<void> signIn(String email, String password) async =>
      _adopt(await _api.signIn(email.trim().toLowerCase(), password));

  Future<void> register(String name, String email, String password) async =>
      _adopt(await _api.register(name.trim(), email.trim().toLowerCase(), password));

  Future<void> _adopt(AuthResult result) async {
    await _storage.saveSession(result.token, result.user);
    _user = result.user;
    _status = SessionStatus.signedIn;
    notice = null;
    notifyListeners();
  }

  Future<void> signOut() async {
    await _storage.clearSession();
    _user = null;
    _status = SessionStatus.signedOut;
    notifyListeners();
  }

  /// The server refused our token. Go back to sign-in, keeping everything captured offline.
  Future<void> expire() async {
    if (_status != SessionStatus.signedIn) return;
    notice = 'Your session expired. Please sign in again.';
    await signOut();
  }
}
