import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../models/sms_time_window.dart';

/// Remembers which message windows have already been synced, so searching again does not read and
/// re-upload the same messages every time.
///
/// * A window that lies entirely in the past cannot receive new messages: once synced, never again.
/// * A window that includes today is re-synced, but only from just before the last sync (a day of
///   margin), and not more than once every [minInterval].
///
/// The server skips payments it already has, so being asked twice is harmless; this only saves work.
/// Entries are kept per account, so signing in as someone else never skips their first sync.
class SmsSyncLedger {
  SmsSyncLedger({
    DateTime Function()? clock,
    this.minInterval = const Duration(minutes: 5),
    this.margin = const Duration(days: 1),
  }) : _clock = clock ?? DateTime.now;

  static const _prefsKey = 'finance_tracker_sms_sync_ledger';
  static const _maxEntries = 60;

  final DateTime Function() _clock;
  final Duration minInterval;
  final Duration margin;

  Future<Map<String, int>> _load() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_prefsKey);
    if (raw == null) return {};
    try {
      return {for (final e in (jsonDecode(raw) as Map).entries) e.key.toString(): (e.value as num).toInt()};
    } catch (_) {
      return {}; // unreadable: start over (costs one repeat sync, nothing else)
    }
  }

  static const _serverKey = 'finance_tracker_sms_sync_server';

  /// The server's database is not the one these records were made against (it was recreated and has lost
  /// what we uploaded): forget which windows were synced, so everything is uploaded again.
  /// Returns true when it had to forget.
  Future<bool> forgetIfServerChanged(String serverId) async {
    final prefs = await SharedPreferences.getInstance();
    final known = prefs.getString(_serverKey);
    if (known == serverId) return false;
    await prefs.setString(_serverKey, serverId);
    // Also when no id was ever recorded: records made by an earlier version cannot be trusted either, and
    // scanning once more costs nothing (the server skips what it has)
    await prefs.remove(_prefsKey);
    return true;
  }

  String _key(String account, SmsTimeWindow w) => '$account|${w.sinceMs}|${w.untilMs}';

  /// What still needs scanning for [requested]: the whole window, only its newer part, or null for
  /// "nothing to do".
  Future<SmsTimeWindow?> plan(String account, SmsTimeWindow requested) async {
    final now = _clock();
    final last = (await _load())[_key(account, requested)];
    if (last == null) return requested;

    final syncedAt = DateTime.fromMillisecondsSinceEpoch(last);
    final todayStart = DateTime(now.year, now.month, now.day);
    final closed = requested.end != null && !requested.end!.isAfter(todayStart);
    if (closed) return null;
    if (now.difference(syncedAt) < minInterval) return null;

    var from = syncedAt.subtract(margin);
    if (requested.start != null && from.isBefore(requested.start!)) from = requested.start!;
    return SmsTimeWindow.between(from, requested.end);
  }

  /// Record a finished sync of [requested] that began at [startedAt].
  Future<void> markSynced(String account, SmsTimeWindow requested, DateTime startedAt) async {
    final entries = await _load();
    entries[_key(account, requested)] = startedAt.millisecondsSinceEpoch;
    if (entries.length > _maxEntries) {
      final oldest = entries.entries.toList()..sort((a, b) => a.value.compareTo(b.value));
      for (final e in oldest.take(entries.length - _maxEntries)) {
        entries.remove(e.key);
      }
    }
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_prefsKey, jsonEncode(entries));
  }
}
