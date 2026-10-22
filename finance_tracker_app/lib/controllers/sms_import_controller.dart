import 'dart:collection';

import 'package:flutter/foundation.dart';

import '../models/finance_models.dart';
import '../models/period_summary.dart';
import '../models/permission_state.dart';
import '../models/sms_time_window.dart';
import '../services/api_client.dart' show ApiResponse;
import '../services/app_services.dart';
import '../services/sms_prefilter.dart';
import '../services/sms_reader.dart';

enum ImportPhase { idle, askingPermission, scanning, uploading, done, failed }

/// What an import found, for the result screen.
class ImportResult {
  const ImportResult({
    required this.windowLabel,
    required this.scanned,
    required this.imported,
    required this.alreadySaved,
    required this.skipped,
    required this.summary,
    required this.items,
    required this.reasons,
    this.unsent = 0,
    this.incompleteReason,
    this.newBills = 0,
  });

  final String windowLabel;

  /// Messages read from the inbox in the window.
  final int scanned;

  /// New transactions saved by this import.
  final int imported;

  /// Payments found that were already saved from an earlier import.
  final int alreadySaved;

  /// Messages that are not payments (ads, OTPs, chats...).
  final int skipped;

  /// Credit / debit / net of every distinct payment found in the window.
  final PeriodSummary summary;

  /// The new transactions, with their delivery times.
  final List<TxnItem> items;

  /// Why messages were skipped: reason -> count.
  final Map<String, int> reasons;

  /// Messages that could not be delivered even after retrying. Everything else was saved.
  final int unsent;

  /// Set when [unsent] > 0. Retrying is safe: nothing is duplicated.
  final String? incompleteReason;

  /// Bills found in statement / due-date reminders (these are not transactions).
  final int newBills;

  /// The month a "View in Transactions" shortcut should open: the newest imported item's month.
  String? get viewMonth {
    if (items.isEmpty) return null;
    final dates = items.map((i) => i.displayDate).where((d) => d.length >= 7).toList()..sort();
    return dates.isEmpty ? null : dates.last.substring(0, 7);
  }
}

/// How long to wait before attempt number [attempt] (1 = before the 2nd try). Replaced in tests.
typedef RetryDelay = Future<void> Function(int attempt);

Future<void> _defaultRetryDelay(int attempt) => Future<void>.delayed(Duration(seconds: attempt == 1 ? 3 : 8));

/// The whole SMS import: permission, scan, on-device screening, resilient batched upload, totals.
///
/// A year of messages is thousands of requests' worth of work over a mobile connection to a server that
/// may have to wake up, so the upload never gives up on the whole import because one request failed:
/// the server is woken first, each batch is retried, a batch that keeps failing is split in half,
/// and whatever still cannot be delivered is kept for a one-tap retry. Uploads are idempotent, so
/// repeating a batch never creates duplicates.
class SmsImportController extends ChangeNotifier {
  SmsImportController(
    this._services, {
    this.batchSize = 150,
    this.minBatchSize = 20,
    this.maxAttempts = 3,
    this.giveUpAfter = 3,
    RetryDelay? retryDelay,
  }) : _retryDelay = retryDelay ?? _defaultRetryDelay;

  final AppServices _services;
  final int batchSize;

  /// A batch is never split below this many messages.
  final int minBatchSize;

  /// Tries per request (the first plus retries) before the batch is split or set aside.
  final int maxAttempts;

  /// After this many batches in a row that could not be delivered, the connection is clearly down:
  /// stop hammering it and keep everything left for a one-tap Retry instead of waiting minutes.
  final int giveUpAfter;
  final RetryDelay _retryDelay;

  SmsTimeWindow window = SmsTimeWindow.preset(SmsWindowKind.lastMonth);
  ImportPhase phase = ImportPhase.idle;

  /// 0..1 while uploading; null while the length of the work is unknown.
  double? progress;
  String statusText = '';

  /// Payments recognised so far, shown while the import runs.
  int foundSoFar = 0;

  String? errorMessage;

  /// The failure is Android's "restricted settings" gate: only App Info can fix it.
  bool permissionBlocked = false;

  /// The failure is "nothing to import" rather than a fault.
  bool nothingFound = false;

  /// SMS access is not granted (and this run was not allowed to ask for it).
  bool permissionDenied = false;

  ImportResult? result;

  // ---- running totals for the import in progress (also what a retry adds to) ----------------------
  int _scanned = 0;
  int _imported = 0;
  int _duplicates = 0;
  int _ignored = 0;
  int _newBills = 0;
  PeriodSummary _summary = PeriodSummary.empty;
  final List<TxnItem> _items = [];
  final Map<String, int> _reasons = {};
  List<List<RawSms>> _unsent = [];
  String _unsentReason = '';
  String _label = '';

  /// New transactions saved so far by the import in progress.
  int get importedSoFar => _imported;

  bool get busy => phase == ImportPhase.askingPermission || phase == ImportPhase.scanning || phase == ImportPhase.uploading;

  void setWindow(SmsTimeWindow next) {
    if (busy) return;
    window = next;
    notifyListeners();
  }

  /// Back to the period picker.
  void reset() {
    if (busy) return;
    phase = ImportPhase.idle;
    result = null;
    errorMessage = null;
    permissionBlocked = false;
    nothingFound = false;
    progress = null;
    _unsent = [];
    notifyListeners();
  }

  Future<void> openAppInfo() => _services.permissions.openAppInfo();

  void _fail(String message, {bool blocked = false, bool empty = false, bool denied = false}) {
    phase = ImportPhase.failed;
    errorMessage = message;
    permissionBlocked = blocked;
    nothingFound = empty;
    permissionDenied = denied;
    progress = null;
    notifyListeners();
  }

  void _step(ImportPhase next, String text, {double? progressValue}) {
    phase = next;
    statusText = text;
    progress = progressValue;
    notifyListeners();
  }

  /// Run the import for [window]. With [askPermission] false (a search syncing quietly in the
  /// background) a missing permission is reported instead of popping up a system dialog.
  Future<void> start({bool askPermission = true}) async {
    if (busy) return;
    result = null;
    errorMessage = null;
    permissionBlocked = false;
    permissionDenied = false;
    nothingFound = false;
    _label = window.label;
    _scanned = _imported = _duplicates = _ignored = _newBills = 0;
    _summary = PeriodSummary.empty;
    _items.clear();
    _reasons.clear();
    _unsent = [];
    foundSoFar = 0;

    try {
      // 1. Permission
      _step(ImportPhase.askingPermission, 'Checking SMS permission…');
      var sms = await _services.permissions.status(AppPermission.sms);
      if (sms != PermStatus.granted && askPermission) sms = await _services.permissions.request(AppPermission.sms);
      if (sms == PermStatus.blocked) {
        _fail(
          'Android is blocking SMS access for this app. Open App info, tap the ⋮ menu, choose "Allow restricted settings", then try again.',
          blocked: true,
        );
        return;
      }
      if (sms != PermStatus.granted) {
        _fail('SMS permission was not allowed. Allow it to import your payment messages.', denied: true);
        return;
      }

      // 2. Read the inbox for the chosen window
      _step(ImportPhase.scanning, 'Reading messages from $_label…');
      final inbox = await _services.smsReader.read(window);
      if (inbox.isEmpty) {
        _fail('No messages found for $_label.', empty: true);
        return;
      }
      _scanned = inbox.length;

      // 3. On-device screen: personal chats and promotional senders never leave the phone
      final candidates = inbox.where((m) => SmsPrefilter.shouldUpload(m.sender, m.body)).toList();
      _ignored = inbox.length - candidates.length;
      if (candidates.isEmpty) {
        _fail('Found ${inbox.length} messages for $_label, but none look like payments.', empty: true);
        return;
      }

      // 4. Make sure the server is awake, then upload
      _step(ImportPhase.uploading, 'Connecting to the server… this can take up to a minute the first time.');
      await _services.uploads.waitUntilReachable();

      final chunks = _chunk(candidates, batchSize);
      final sent = await _upload(chunks, total: candidates.length);
      if (!sent) return; // already reported as failed
      _finish();
    } catch (_) {
      _fail('Something went wrong while importing. Please try again.');
    }
  }

  /// Send again only what could not be delivered. Safe to repeat: the server skips what it already has.
  Future<void> retryUnsent() async {
    if (busy || _unsent.isEmpty || result == null) return;
    final pending = _unsent;
    _unsent = [];
    final total = pending.fold<int>(0, (sum, c) => sum + c.length);
    _step(ImportPhase.uploading, 'Connecting to the server…');
    try {
      await _services.uploads.waitUntilReachable(max: const Duration(seconds: 45));
      final ok = await _upload(pending, total: total);
      if (!ok) return;
      _finish();
    } catch (_) {
      _unsent = pending;
      _finish();
    }
  }

  List<List<RawSms>> _chunk(List<RawSms> all, int size) =>
      [for (var i = 0; i < all.length; i += size) all.sublist(i, (i + size).clamp(0, all.length))];

  /// Upload [chunks]. Returns false only when nothing at all could be delivered and the import was
  /// reported as failed; otherwise partial progress is kept and any leftovers are held for a retry.
  Future<bool> _upload(List<List<RawSms>> chunks, {required int total}) async {
    final queue = Queue<List<RawSms>>.of(chunks);
    final setAside = <List<RawSms>>[];
    var handled = 0;
    var sawSuccess = false;
    var inARow = 0;
    ApiResponse? lastFailure;

    while (queue.isNotEmpty) {
      final chunk = queue.removeFirst();
      _step(
        ImportPhase.uploading,
        'Checking messages ${handled + 1}–${handled + chunk.length} of $total · $foundSoFar payment${foundSoFar == 1 ? '' : 's'} found so far',
        progressValue: total == 0 ? null : handled / total,
      );

      final response = await _sendWithRetries(chunk);
      if (response.isSuccess && response.data != null) {
        sawSuccess = true;
        inARow = 0;
        _absorb(response.data!);
        handled += chunk.length;
        continue;
      }

      lastFailure = response;
      if (response.isAuthError) {
        // The session ended: keep everything not yet sent for after sign-in, and stop
        await _services.session.expire();
        setAside.add(chunk);
        setAside.addAll(queue);
        queue.clear();
        break;
      }
      if (_retryable(response) && chunk.length > minBatchSize) {
        // A big batch that keeps failing is probably just too heavy for the connection: halve it
        final mid = chunk.length ~/ 2;
        queue.addFirst(chunk.sublist(mid));
        queue.addFirst(chunk.sublist(0, mid));
        continue;
      }
      setAside.add(chunk);
      handled += chunk.length;
      if (++inARow >= giveUpAfter) {
        setAside.addAll(queue);
        queue.clear();
      }
    }

    _unsent = setAside;
    if (!sawSuccess && _imported + _duplicates == 0 && _summary.count == 0 && setAside.isNotEmpty && result == null) {
      _fail(_friendly(lastFailure!));
      return false;
    }
    if (setAside.isNotEmpty) _unsentReason = _friendly(lastFailure!);
    return true;
  }

  /// One batch, tried up to [maxAttempts] times for failures that a retry can cure.
  Future<ApiResponse> _sendWithRetries(List<RawSms> chunk) async {
    final payload = [for (final m in chunk) {'sender': m.sender, 'body': m.body, 'received_at': m.date}];
    late ApiResponse response;
    for (var attempt = 1; attempt <= maxAttempts; attempt++) {
      response = await _services.uploads.bulkImportSms(payload);
      if (response.isSuccess || !_retryable(response)) return response;
      if (attempt < maxAttempts) await _retryDelay(attempt);
    }
    return response;
  }

  /// Network trouble, timeouts, throttling and server errors can be cured by trying again;
  /// a sign-in problem or a rejected request cannot.
  bool _retryable(ApiResponse r) => !r.isAuthError && (r.isNetworkError || r.statusCode >= 500 || r.statusCode == 408 || r.statusCode == 429);

  void _absorb(Map<String, dynamic> data) {
    _imported += (data['imported'] as num?)?.toInt() ?? 0;
    _duplicates += (data['duplicates'] as num?)?.toInt() ?? 0;
    _ignored += (data['ignored'] as num?)?.toInt() ?? 0;
    final bills = data['bills'];
    if (bills is Map) _newBills += (bills['new'] as num?)?.toInt() ?? 0;
    _summary = _summary + PeriodSummary.fromJson(data['summary']);
    foundSoFar = _summary.count;
    for (final e in ((data['reasons'] as Map?) ?? const {}).entries) {
      _reasons[e.key.toString()] = (_reasons[e.key.toString()] ?? 0) + (e.value as num).toInt();
    }
    for (final row in (data['items'] as List?) ?? const []) {
      if (row is Map) _items.add(TxnItem.fromJson(Map<String, dynamic>.from(row)));
    }
  }

  void _finish() {
    final unsent = _unsent.fold<int>(0, (sum, c) => sum + c.length);
    result = ImportResult(
      windowLabel: _label,
      scanned: _scanned,
      imported: _imported,
      alreadySaved: _duplicates,
      skipped: _ignored,
      summary: _summary,
      items: List.of(_items),
      reasons: Map.of(_reasons),
      unsent: unsent,
      newBills: _newBills,
      incompleteReason: unsent > 0
          ? '$unsent message${unsent == 1 ? '' : 's'} could not be sent. $_unsentReason Everything else is saved.'
          : null,
    );
    phase = ImportPhase.done;
    progress = 1;
    notifyListeners();
    if (_imported > 0 || _newBills > 0) _services.notifyDataChanged(); // Home and Transactions reload
  }

  String _friendly(ApiResponse response) {
    if (response.isNetworkError) {
      return 'The server could not be reached. Check your connection and try again; nothing is duplicated.';
    }
    if (response.isAuthError) return 'Your session expired. Please sign in again, then retry.';
    if (response.statusCode >= 500) return 'The server is busy right now. Try again in a minute; nothing is duplicated.';
    return response.message;
  }
}
