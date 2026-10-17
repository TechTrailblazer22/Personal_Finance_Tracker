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
    this.incompleteReason,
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

  /// Set when the upload stopped part-way (network, expired session). Retrying is safe: nothing is duplicated.
  final String? incompleteReason;

  /// The month a "View in Transactions" shortcut should open: the newest imported item's month.
  String? get viewMonth {
    if (items.isEmpty) return null;
    final dates = items.map((i) => i.displayDate).where((d) => d.length >= 7).toList()..sort();
    return dates.isEmpty ? null : dates.last.substring(0, 7);
  }
}

/// The whole SMS import: permission, scan, on-device screening, batched upload, totals.
class SmsImportController extends ChangeNotifier {
  SmsImportController(this._services, {this.batchSize = 150});

  final AppServices _services;
  final int batchSize;

  SmsTimeWindow window = SmsTimeWindow.preset(SmsWindowKind.lastMonth);
  ImportPhase phase = ImportPhase.idle;

  /// 0..1 while uploading; null while the length of the work is unknown.
  double? progress;
  String statusText = '';

  String? errorMessage;

  /// The failure is Android's "restricted settings" gate: only App Info can fix it.
  bool permissionBlocked = false;

  /// The failure is "nothing to import" rather than a fault.
  bool nothingFound = false;

  ImportResult? result;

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
    notifyListeners();
  }

  Future<void> openAppInfo() => _services.permissions.openAppInfo();

  void _fail(String message, {bool blocked = false, bool empty = false}) {
    phase = ImportPhase.failed;
    errorMessage = message;
    permissionBlocked = blocked;
    nothingFound = empty;
    progress = null;
    notifyListeners();
  }

  void _step(ImportPhase next, String text, {double? progressValue}) {
    phase = next;
    statusText = text;
    progress = progressValue;
    notifyListeners();
  }

  Future<void> start() async {
    if (busy) return;
    result = null;
    errorMessage = null;
    permissionBlocked = false;
    nothingFound = false;
    final label = window.label;

    try {
      // 1. Permission
      _step(ImportPhase.askingPermission, 'Checking SMS permission…');
      var sms = await _services.permissions.status(AppPermission.sms);
      if (sms != PermStatus.granted) sms = await _services.permissions.request(AppPermission.sms);
      if (sms == PermStatus.blocked) {
        _fail(
          'Android is blocking SMS access for this app. Open App info, tap the ⋮ menu, choose "Allow restricted settings", then try again.',
          blocked: true,
        );
        return;
      }
      if (sms != PermStatus.granted) {
        _fail('SMS permission was not allowed. Allow it to import your payment messages.');
        return;
      }

      // 2. Read the inbox for the chosen window
      _step(ImportPhase.scanning, 'Reading messages from $label…');
      final inbox = await _services.smsReader.read(window);
      if (inbox.isEmpty) {
        _fail('No messages found for $label.', empty: true);
        return;
      }

      // 3. On-device screen: personal chats and promotional senders never leave the phone
      final candidates = inbox.where((m) => SmsPrefilter.shouldUpload(m.sender, m.body)).toList();
      if (candidates.isEmpty) {
        _fail('Found ${inbox.length} messages for $label, but none look like payments.', empty: true);
        return;
      }

      // 4. Upload in batches; the server decides what is a real payment
      var imported = 0, duplicates = 0, ignored = inbox.length - candidates.length;
      var summary = PeriodSummary.empty;
      final items = <TxnItem>[];
      final reasons = <String, int>{};
      String? incomplete;
      final batches = (candidates.length / batchSize).ceil();

      for (var i = 0; i < batches; i++) {
        final chunk = candidates.sublist(i * batchSize, ((i + 1) * batchSize).clamp(0, candidates.length));
        _step(
          ImportPhase.uploading,
          'Checking messages ${i * batchSize + 1}–${i * batchSize + chunk.length} of ${candidates.length}…',
          progressValue: i / batches,
        );

        final response = await _services.uploads.bulkImportSms([for (final m in chunk) _payload(m)]);
        if (!response.isSuccess || response.data == null) {
          if (response.isAuthError) await _services.session.expire();
          if (i == 0) {
            _fail(_friendly(response));
            return;
          }
          incomplete = _friendly(response);
          break;
        }
        final data = response.data!;
        imported += (data['imported'] as num?)?.toInt() ?? 0;
        duplicates += (data['duplicates'] as num?)?.toInt() ?? 0;
        ignored += (data['ignored'] as num?)?.toInt() ?? 0;
        summary = summary + PeriodSummary.fromJson(data['summary']);
        for (final e in ((data['reasons'] as Map?) ?? const {}).entries) {
          reasons[e.key.toString()] = (reasons[e.key.toString()] ?? 0) + (e.value as num).toInt();
        }
        for (final row in (data['items'] as List?) ?? const []) {
          if (row is Map) items.add(TxnItem.fromJson(Map<String, dynamic>.from(row)));
        }
      }

      result = ImportResult(
        windowLabel: label,
        scanned: inbox.length,
        imported: imported,
        alreadySaved: duplicates,
        skipped: ignored,
        summary: summary,
        items: items,
        reasons: reasons,
        incompleteReason: incomplete,
      );
      phase = ImportPhase.done;
      progress = 1;
      notifyListeners();
      if (imported > 0) _services.notifyDataChanged(); // Home and Transactions reload
    } catch (_) {
      _fail('Something went wrong while importing. Please try again.');
    }
  }

  Map<String, dynamic> _payload(RawSms m) => {'sender': m.sender, 'body': m.body, 'received_at': m.date};

  String _friendly(ApiResponse response) {
    if (response.isNetworkError) {
      return 'The server could not be reached. Check your connection and try again; nothing is duplicated.';
    }
    if (response.isAuthError) return 'Your session expired. Please sign in again, then retry.';
    return response.message;
  }
}
