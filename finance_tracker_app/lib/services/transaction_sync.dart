import 'dart:async';

import 'package:flutter/foundation.dart';

import '../controllers/sms_import_controller.dart';
import '../models/sms_time_window.dart';
import 'app_services.dart';
import 'sms_sync_ledger.dart';

/// Where a background "look for new transactions" run stands.
enum SyncPhase { idle, syncing, done, unavailable, failed }

/// How one request for a sync ended, for a caller that needs to report it (the website's "check my phone").
class SyncOutcome {
  const SyncOutcome(this.phase, {this.added = 0, this.message, this.upToDate = false});

  /// [SyncPhase.done], [SyncPhase.unavailable] (SMS access is off) or [SyncPhase.failed].
  final SyncPhase phase;

  /// New transactions (and bills) this run brought in.
  final int added;

  /// Why it could not finish, in words for the user.
  final String? message;

  /// The window had already been synced, so nothing was scanned.
  final bool upToDate;

  bool get ok => phase == SyncPhase.done;
}

class _Request {
  _Request(this.window, this.askPermission);

  final SmsTimeWindow window;
  bool askPermission;

  /// Callers waiting to hear how this request ended (see [TransactionSyncService.syncForResult]).
  final List<Completer<SyncOutcome>> waiters = [];
}

/// Brings payments from the phone's message inbox to the server, for any screen that wants fresh data.
///
/// One instance is shared by the whole app (`AppServices.sync`), so Home and Transactions use the same
/// guards and the same record of what was already synced, and neither depends on the other:
///
/// * Home asks for the period its figures cover as soon as it opens;
/// * Transactions asks for the period of each search.
///
/// Only one run happens at a time. A request made meanwhile waits its turn, and a newer request from the
/// same [topic] replaces an older waiting one (the user searched again), so nothing runs twice or in
/// parallel. Windows that are already up to date are skipped (see [SmsSyncLedger]). The server ignores
/// payments it already has, so repeating a run never duplicates anything.
class TransactionSyncService extends ChangeNotifier {
  TransactionSyncService(
    this._services, {
    SmsImportController? importer,
    SmsSyncLedger? ledger,
    DateTime Function()? clock,
  })  : _clock = clock ?? DateTime.now,
        _importer = importer ?? SmsImportController(_services),
        _ledger = ledger ?? SmsSyncLedger(clock: clock) {
    _importer.addListener(_onImporterChanged);
  }

  final AppServices _services;
  final DateTime Function() _clock;
  final SmsImportController _importer;
  final SmsSyncLedger _ledger;
  bool _disposed = false;

  SyncPhase phase = SyncPhase.idle;

  /// Which kind of request the current / last run belonged to ('home', 'search').
  String? topic;

  /// Why the run could not start or finish (shown next to the saved results).
  String? message;

  /// New transactions (and bills) the last run brought in.
  int added = 0;

  /// SMS access is not granted, so the inbox cannot be read.
  bool needsPermission = false;

  /// ...because Android's "restricted settings" gate blocks it: only App Info can fix it.
  bool permissionBlocked = false;

  bool _running = false;
  final Map<String, _Request> _waiting = {};

  bool get syncing => phase == SyncPhase.syncing;

  /// Live progress text while syncing ("Checking messages 1–150 of 600...").
  String get progress => _importer.statusText;

  /// Ask for [window] to be synced. Completes when this request (or a newer one replacing it) has been dealt with.
  Future<void> sync(SmsTimeWindow window, {String topic = 'search', bool askPermission = false}) async {
    _enqueue(window, topic, askPermission);
    await _drain();
  }

  /// Like [sync], but completes with how *this* request ended, even if it has to wait for a run already under
  /// way. Used when someone else is waiting on the answer (the website asked the phone to check).
  Future<SyncOutcome> syncForResult(SmsTimeWindow window, {String topic = 'web', bool askPermission = false}) {
    final waiter = Completer<SyncOutcome>();
    _enqueue(window, topic, askPermission, waiter: waiter);
    unawaited(_drain());
    return waiter.future;
  }

  void _enqueue(SmsTimeWindow window, String topic, bool askPermission, {Completer<SyncOutcome>? waiter}) {
    final existing = _waiting[topic];
    final request = _Request(window, askPermission || (existing?.askPermission ?? false));
    // A newer request replaces an older waiting one, and answers whoever was waiting on it too
    if (existing != null) request.waiters.addAll(existing.waiters);
    if (waiter != null) request.waiters.add(waiter);
    _waiting[topic] = request;
  }

  Future<void> _drain() async {
    if (_running) return;

    _running = true;
    try {
      while (_waiting.isNotEmpty && !_disposed) {
        final key = _waiting.keys.first;
        final request = _waiting.remove(key)!;
        final SyncOutcome outcome;
        try {
          outcome = await _runOne(key, request);
        } catch (_) {
          for (final w in request.waiters) {
            if (!w.isCompleted) w.complete(const SyncOutcome(SyncPhase.failed, message: 'Something went wrong while checking your messages.'));
          }
          rethrow;
        }
        for (final w in request.waiters) {
          if (!w.isCompleted) w.complete(outcome);
        }
      }
    } finally {
      _running = false;
    }
  }

  void _set(SyncPhase next, {String? message, int added = 0, bool needsPermission = false, bool blocked = false}) {
    phase = next;
    this.message = message;
    this.added = added;
    this.needsPermission = needsPermission;
    permissionBlocked = blocked;
    if (!_disposed) notifyListeners();
  }

  Future<SyncOutcome> _runOne(String forTopic, _Request request) async {
    topic = forTopic;
    final account = _services.session.user?.sub ?? '';

    // If the server lost its data (its database was recreated), what we uploaded before is gone: forget
    // which windows were synced so they are uploaded again. Asking also wakes a sleeping server.
    try {
      final serverId = await _services.api.instanceId().timeout(const Duration(seconds: 45));
      if (serverId != null) await _ledger.forgetIfServerChanged(serverId);
    } catch (_) {
      // cannot ask right now: carry on with what is remembered
    }

    SmsTimeWindow? planned;
    try {
      planned = await _ledger.plan(account, request.window);
    } catch (_) {
      planned = request.window;
    }
    if (planned == null) {
      if (phase == SyncPhase.syncing) _set(SyncPhase.idle);
      return const SyncOutcome(SyncPhase.done, upToDate: true); // already up to date
    }

    final startedAt = _clock();
    _liveRefreshedAt = _clock();
    _liveRefreshedCount = 0;
    _set(SyncPhase.syncing);
    _importer.setWindow(planned);
    try {
      await _importer.start(askPermission: request.askPermission);
    } catch (_) {
      const message = 'Something went wrong while checking your messages.';
      _set(SyncPhase.failed, message: message);
      _importer.reset();
      return const SyncOutcome(SyncPhase.failed, message: message);
    }

    final SyncOutcome outcome;
    if (_importer.phase == ImportPhase.done) {
      final result = _importer.result!;
      if (result.unsent > 0) {
        _set(SyncPhase.failed, message: result.incompleteReason);
        outcome = SyncOutcome(SyncPhase.failed, message: result.incompleteReason);
      } else {
        await _markSynced(account, request.window, startedAt);
        final added = result.imported + result.newBills;
        _set(SyncPhase.done, added: added);
        outcome = SyncOutcome(SyncPhase.done, added: added);
      }
    } else if (_importer.permissionBlocked || _importer.permissionDenied) {
      final message = _importer.permissionBlocked
          ? 'Android is blocking SMS access for this app, so transactions from your messages cannot be checked.'
          : 'SMS access is off, so transactions from your messages are not being checked.';
      _set(SyncPhase.unavailable, message: message, needsPermission: true, blocked: _importer.permissionBlocked);
      outcome = SyncOutcome(SyncPhase.unavailable, message: message);
    } else if (_importer.nothingFound) {
      await _markSynced(account, request.window, startedAt); // an empty inbox for the window is a complete answer
      _set(SyncPhase.done);
      outcome = const SyncOutcome(SyncPhase.done);
    } else {
      final message = _importer.errorMessage ?? 'Something went wrong.';
      _set(SyncPhase.failed, message: message);
      outcome = SyncOutcome(SyncPhase.failed, message: message);
    }
    _importer.reset();
    return outcome;
  }

  Future<void> _markSynced(String account, SmsTimeWindow requested, DateTime startedAt) async {
    try {
      await _ledger.markSynced(account, requested, startedAt);
    } catch (_) {} // not remembering costs one repeat sync, nothing more
  }

  /// Opens Android's App Info page (for the restricted-settings case).
  Future<void> openAppInfo() => _services.permissions.openAppInfo();

  DateTime _liveRefreshedAt = DateTime.fromMillisecondsSinceEpoch(0);
  int _liveRefreshedCount = 0;

  /// A long sync (a year of messages) takes minutes. Tell the open screens now and then that new
  /// transactions have landed, so lists and totals fill in as it goes instead of only at the end.
  static const _liveRefreshEvery = Duration(seconds: 8);

  void _onImporterChanged() {
    if (!syncing || _disposed) return;
    notifyListeners(); // progress text
    final saved = _importer.importedSoFar;
    if (saved > _liveRefreshedCount && _clock().difference(_liveRefreshedAt) >= _liveRefreshEvery) {
      _liveRefreshedAt = _clock();
      _liveRefreshedCount = saved;
      _services.notifyDataChanged();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    for (final request in _waiting.values) {
      for (final w in request.waiters) {
        if (!w.isCompleted) w.complete(const SyncOutcome(SyncPhase.failed, message: 'The app was closed before the check finished.'));
      }
    }
    _importer.removeListener(_onImporterChanged);
    _importer.dispose();
    super.dispose();
  }
}
