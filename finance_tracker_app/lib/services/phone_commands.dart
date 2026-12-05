import 'dart:async';

import 'package:flutter/widgets.dart';

import '../models/finance_models.dart';
import 'app_services.dart';
import 'transaction_sync.dart';

/// Lets the website ask this phone to check its messages.
///
/// A website cannot reach into a phone, so this asks the server instead: every few seconds while the app is
/// running (and the moment it comes back to the foreground) it fetches the requests the website left, runs the
/// same message sync a search in the app runs, and reports how it went. The website then reloads its results.
///
/// It only works while the app's process is alive. A closed app cannot be woken without a push service, so a
/// request made then waits on the server (for up to half an hour) and is picked up the next time the app opens.
class PhoneCommandService with WidgetsBindingObserver {
  PhoneCommandService(this._services, {this.interval = const Duration(seconds: 6), this.maxBackoff = const Duration(seconds: 60)});

  final AppServices _services;

  /// How often to ask while everything works.
  final Duration interval;

  /// The longest wait between asks when the server cannot be reached (it is also never asked more than this often).
  final Duration maxBackoff;

  Timer? _timer;
  bool _started = false;
  bool _busy = false;
  int _failures = 0;

  bool get running => _started;

  void start() {
    if (_started) return;
    _started = true;
    WidgetsBinding.instance.addObserver(this);
    _schedule(Duration.zero); // ask straight away: a request may already be waiting
  }

  void stop() {
    if (!_started) return;
    _started = false;
    _timer?.cancel();
    _timer = null;
    WidgetsBinding.instance.removeObserver(this);
  }

  bool _wasInBackground = false;

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      // Back from another app: a search made on the website while this was in the background is waiting.
      // (Only after really having been away: "inactive" is a momentary state, such as a permission dialog.)
      if (_started && _wasInBackground) {
        _failures = 0;
        _schedule(Duration.zero);
      }
      _wasInBackground = false;
    } else if (state == AppLifecycleState.paused || state == AppLifecycleState.hidden || state == AppLifecycleState.detached) {
      _wasInBackground = true;
    }
  }

  Duration _nextDelay() {
    if (_failures == 0) return interval;
    final backoff = interval * (1 << (_failures > 4 ? 4 : _failures));
    return backoff > maxBackoff ? maxBackoff : backoff;
  }

  void _schedule(Duration delay) {
    _timer?.cancel();
    // One-shot timers chained one after another: a slow sync can never overlap the next ask
    _timer = Timer(delay, () async {
      await pollOnce();
      if (_started) _schedule(_nextDelay());
    });
  }

  /// Fetch what the website asked for and do it. Returns how many requests were handled.
  Future<int> pollOnce() async {
    if (_busy || !_services.session.isSignedIn) return 0;
    _busy = true;
    try {
      final requests = await _services.api.pendingPhoneRequests();
      _failures = 0;
      for (final request in requests) {
        await _handle(request);
      }
      return requests.length;
    } catch (_) {
      // Offline, or an older server without this feature: stay quiet and ask again later, more slowly
      _failures++;
      return 0;
    } finally {
      _busy = false;
    }
  }

  Future<void> _handle(PhoneSyncRequest request) async {
    SyncOutcome outcome;
    try {
      // Its own topic: two requests for different periods must each get their own answer
      outcome = await _services.sync.syncForResult(request.window, topic: 'web:${request.id}');
    } catch (_) {
      outcome = const SyncOutcome(SyncPhase.failed, message: 'Something went wrong while checking your messages.');
    }
    try {
      await _services.api.reportPhoneRequest(
        request.id,
        ok: outcome.ok,
        imported: outcome.added,
        message: outcome.ok ? null : outcome.message,
      );
    } catch (_) {
      // Not reported: the server offers the request again after a few minutes, and a repeat is harmless
    }
  }
}
