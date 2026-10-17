import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../models/captured_notification.dart';
import '../services/database_helper.dart';
import '../ui/widgets.dart';

/// What the phone captured and what happened to it. Message text and amounts are never kept here.
class ActivityLogScreen extends StatefulWidget {
  const ActivityLogScreen({super.key, this.db});

  /// Injected by tests; defaults to the on-device database.
  final DatabaseHelper? db;

  @override
  State<ActivityLogScreen> createState() => _ActivityLogScreenState();
}

class _ActivityLogScreenState extends State<ActivityLogScreen> {
  late final DatabaseHelper _db = widget.db ?? DatabaseHelper();
  List<CapturedNotification> _logs = [];
  bool _loading = true;
  bool _showIgnored = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final list = await _db.getRecentActivityLogs(limit: 100);
      if (!mounted) return;
      setState(() {
        _logs = list;
        _loading = false;
        _error = null;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = 'Could not read the activity on this phone.';
      });
    }
  }

  Future<void> _clear() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Clear this list?'),
        content: const Text('Only this history is cleared. Payments waiting to be sent are not affected.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(key: const Key('confirm_clear_log'), onPressed: () => Navigator.pop(ctx, true), child: const Text('Clear')),
        ],
      ),
    );
    if (ok != true) return;
    await _db.clearActivityLogs();
    await _load();
  }

  (Tone, IconData, String) _describe(String status) => switch (status.toLowerCase()) {
        'sent' => (Tone.good, Icons.check_circle_outline, 'SENT'),
        'queued' => (Tone.warn, Icons.hourglass_top_outlined, 'WAITING'),
        'failed' => (Tone.bad, Icons.error_outline, 'FAILED'),
        _ => (Tone.neutral, Icons.visibility_off_outlined, 'IGNORED'),
      };

  String _when(int epochMs) {
    if (epochMs <= 0) return 'Just now';
    final dt = DateTime.fromMillisecondsSinceEpoch(epochMs);
    final diff = DateTime.now().difference(dt);
    if (diff.inMinutes < 1) return 'Just now';
    if (diff.inHours < 1) return '${diff.inMinutes} min ago';
    if (diff.inDays < 1) return DateFormat('h:mm a').format(dt);
    return DateFormat('d MMM, h:mm a').format(dt);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final visible = _showIgnored ? _logs : _logs.where((l) => l.status.toLowerCase() != 'ignored').toList();
    final hiddenCount = _logs.length - visible.length;

    return Scaffold(
      appBar: AppBar(
        title: const Text('Activity'),
        actions: [
          IconButton(
            key: const Key('clear_log'),
            icon: const Icon(Icons.delete_outline),
            tooltip: 'Clear list',
            onPressed: _logs.isEmpty ? null : _clear,
          ),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _error != null
              ? ErrorState(message: _error!, onRetry: _load)
              : RefreshIndicator(
                  onRefresh: _load,
                  child: visible.isEmpty
                      ? ListView(children: [
                          SizedBox(
                            height: 420,
                            child: EmptyState(
                              icon: Icons.inbox_outlined,
                              title: 'No payments captured yet',
                              message: hiddenCount > 0
                                  ? '$hiddenCount other notification${hiddenCount == 1 ? ' was' : 's were'} checked and ignored.'
                                  : 'Payment alerts from your watched apps will show up here as they arrive.',
                              actionLabel: hiddenCount > 0 ? 'Show ignored' : null,
                              onAction: hiddenCount > 0 ? () => setState(() => _showIgnored = true) : null,
                            ),
                          ),
                        ])
                      : ListView(
                          padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
                          children: [
                            const InfoBanner(
                              icon: Icons.lock_outline,
                              message: 'Only the app name, time and status are kept here, never message text or amounts.',
                            ),
                            const SizedBox(height: 8),
                            Align(
                              alignment: Alignment.centerLeft,
                              child: FilterChip(
                                key: const Key('show_ignored'),
                                label: Text('Show ignored${hiddenCount > 0 ? ' ($hiddenCount)' : ''}'),
                                selected: _showIgnored,
                                onSelected: (v) => setState(() => _showIgnored = v),
                              ),
                            ),
                            for (final log in visible)
                              Builder(builder: (context) {
                                final (tone, icon, label) = _describe(log.status);
                                final color = toneColor(context, tone);
                                return ListTile(
                                  contentPadding: EdgeInsets.zero,
                                  leading: CircleAvatar(backgroundColor: color.withValues(alpha: 0.14), child: Icon(icon, color: color, size: 20)),
                                  title: Text(log.appName, style: const TextStyle(fontWeight: FontWeight.w600)),
                                  subtitle: Text(_when(log.postedAt), style: theme.textTheme.bodySmall),
                                  trailing: StatusPill(label, tone: tone),
                                );
                              }),
                          ],
                        ),
                ),
    );
  }
}
