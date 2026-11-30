import 'package:flutter/services.dart';
import 'package:google_sign_in/google_sign_in.dart';

/// Why Google sign-in produced no token, in words for the person using the app.
class GoogleSignInProblem implements Exception {
  const GoogleSignInProblem(this.message);

  final String message;

  @override
  String toString() => message;
}

/// "Sign in with Google" on the phone. An interface so screens are tested without Google.
abstract class GoogleSignInGateway {
  /// Shows Google's account chooser and returns an ID token for [serverClientId] (the web client id).
  /// Returns null when the person closes the chooser. Throws [GoogleSignInProblem] when it cannot work.
  Future<String?> idToken({required String serverClientId});
}

class PlayServicesGoogleSignIn implements GoogleSignInGateway {
  @override
  Future<String?> idToken({required String serverClientId}) async {
    final google = GoogleSignIn(scopes: const ['email'], serverClientId: serverClientId);
    try {
      await google.signOut(); // always offer the account chooser, so a shared phone can pick another account
      final account = await google.signIn();
      if (account == null) return null;
      final auth = await account.authentication;
      final token = auth.idToken;
      if (token == null || token.isEmpty) {
        throw const GoogleSignInProblem('Google did not return a sign-in token. Please try again.');
      }
      return token;
    } on PlatformException catch (e) {
      // 10 = DEVELOPER_ERROR: the app's package name / signing key is not registered with the Google project
      if (e.code == GoogleSignIn.kNetworkError) {
        throw const GoogleSignInProblem('No internet connection. Check your network and try again.');
      }
      if (e.code == GoogleSignIn.kSignInCanceledError) return null;
      throw GoogleSignInProblem(
        e.message?.contains('10') == true || (e.details?.toString().contains('10') ?? false)
            ? 'Google sign-in is not set up for this build of the app yet. Please use email and password.'
            : 'Google sign-in did not work. Please try again or use email and password.',
      );
    }
  }
}
