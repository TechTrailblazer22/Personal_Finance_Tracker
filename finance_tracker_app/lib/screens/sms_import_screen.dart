import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import '../models/sms_import_summary.dart';
import '../models/sms_time_window.dart';
import '../services/api_client.dart';
import '../services/sms_prefilter.dart';

class SmsImportScreen extends StatefulWidget {
  const SmsImportScreen({super.key});

  @override
  State<SmsImportScreen> createState() => _SmsImportScreenState();
}

class _SmsImportScreenState extends State<SmsImportScreen> {
  static const MethodChannel _smsChannel = MethodChannel('finance_tracker/sms_channel');
  final ApiClient _apiClient = ApiClient();

  bool _isLoading = false;
  String _statusText = '';
  SmsTimeWindow _window = SmsTimeWindow.preset(SmsWindowKind.lastMonth);
  final TextEditingController _userIdController = TextEditingController(text: 'default_user');

  // Results
  Map<String, dynamic>? _importResult;
  String? _errorMessage;

  static const Map<SmsWindowKind, String> _presetChips = {
    SmsWindowKind.lastWeek: '1 week',
    SmsWindowKind.lastMonth: '1 month',
    SmsWindowKind.last3Months: '3 months',
    SmsWindowKind.last6Months: '6 months',
    SmsWindowKind.lastYear: '1 year',
    SmsWindowKind.allTime: 'All time',
  };

  Future<void> _pickCustomRange() async {
    final now = DateTime.now();
    final current = _window;
    final picked = await showDateRangePicker(
      context: context,
      firstDate: DateTime(2015),
      lastDate: now,
      initialDateRange: current.kind == SmsWindowKind.custom && current.start != null
          ? DateTimeRange(
              start: current.start!,
              end: current.end!.subtract(const Duration(days: 1)),
            )
          : DateTimeRange(start: SmsTimeWindow.monthsAgo(now, 1), end: now),
    );
    if (picked != null && mounted) {
      setState(() => _window = SmsTimeWindow.custom(picked.start, picked.end));
    }
  }

  @override
  void dispose() {
    _userIdController.dispose();
    super.dispose();
  }

  Future<void> _startSmsImport() async {
    setState(() {
      _isLoading = true;
      _statusText = 'Checking SMS permissions...';
      _errorMessage = null;
      _importResult = null;
    });

    try {
      // 1. Check or request permission
      final bool hasPermission = await _smsChannel.invokeMethod<bool>('hasSmsPermission') ?? false;
      if (!hasPermission) {
        setState(() => _statusText = 'Requesting SMS read permission...');
        final bool granted = await _smsChannel.invokeMethod<bool>('requestSmsPermission') ?? false;
        if (!granted) {
          throw Exception('SMS read permission was denied. Please allow SMS permission in Android settings.');
        }
      }

      // 2. Query SMS messages via native ContentResolver
      final window = _window;
      setState(() => _statusText = 'Scanning SMS from ${window.label}...');
      final List<dynamic>? rawMessages = await _smsChannel.invokeMethod<List<dynamic>>(
        'getSmsMessages',
        {'since_ms': window.sinceMs, 'until_ms': window.untilMs},
      );

      if (rawMessages == null || rawMessages.isEmpty) {
        throw Exception('No SMS messages found for ${window.label}.');
      }

      setState(() => _statusText = 'Found ${rawMessages.length} SMS. Filtering financial alerts...');

      // 3. On-device screen: personal chats and promotional senders never leave the phone.
      // The server makes the real "is this a payment?" decision (see SmsPrefilter).
      final List<Map<String, dynamic>> financialMessages = [];
      for (final item in rawMessages) {
        if (item is Map) {
          final sender = item['sender']?.toString() ?? '';
          final body = item['body']?.toString() ?? '';
          final date = item['date'] is int ? item['date'] as int : DateTime.now().millisecondsSinceEpoch;

          if (SmsPrefilter.shouldUpload(sender, body)) {
            financialMessages.add({
              'sender': sender,
              'body': body,
              'received_at': date,
            });
          }
        }
      }

      if (financialMessages.isEmpty) {
        throw Exception('No payment-like messages found in the ${rawMessages.length} SMS from ${window.label}.');
      }

      // 4. Batch upload in safe chunks of 150 messages
      const int batchSize = 150;
      final int totalBatches = (financialMessages.length / batchSize).ceil();
      final userId = _userIdController.text.trim().isEmpty ? 'default_user' : _userIdController.text.trim();

      int cumulativeImported = 0;
      int cumulativeDuplicates = 0;
      int cumulativeIgnored = rawMessages.length - financialMessages.length;
      final List<Map<String, dynamic>> importedItems = [];
      final Map<String, int> skippedReasons = {};
      var windowSummary = SmsImportSummary.empty;

      for (int i = 0; i < totalBatches; i++) {
        final start = i * batchSize;
        final end = (start + batchSize > financialMessages.length) ? financialMessages.length : start + batchSize;
        final chunk = financialMessages.sublist(start, end);

        setState(() => _statusText = 'Uploading batch ${i + 1} of $totalBatches (${chunk.length} transactions)...');

        final res = await _apiClient.bulkImportSms(chunk, userId: userId);
        if (res.isSuccess && res.data != null) {
          cumulativeImported += (res.data!['imported'] as int? ?? 0);
          cumulativeDuplicates += (res.data!['duplicates'] as int? ?? 0);
          cumulativeIgnored += (res.data!['ignored'] as int? ?? 0);
          windowSummary = windowSummary + SmsImportSummary.fromJson(res.data!['summary']);
          for (final entry in ((res.data!['reasons'] as Map?) ?? {}).entries) {
            skippedReasons[entry.key.toString()] = (skippedReasons[entry.key.toString()] ?? 0) + (entry.value as int);
          }
          for (final item in ((res.data!['items'] as List?) ?? [])) {
            if (item is Map) importedItems.add(Map<String, dynamic>.from(item));
          }
        } else {
          if (cumulativeImported == 0 && i == 0) {
            throw Exception(res.message);
          }
        }
      }

      setState(() {
        _importResult = {
          'status': 'ok',
          'total': rawMessages.length,
          'imported': cumulativeImported,
          'duplicates': cumulativeDuplicates,
          'ignored': cumulativeIgnored,
          'items': importedItems,
          'reasons': skippedReasons,
          'summary': windowSummary,
          'window': window.label,
          'message': 'Scanned ${rawMessages.length} messages from ${window.label} (${financialMessages.length} financial alerts). Successfully imported $cumulativeImported transactions.',
        };
        _statusText = 'Import complete!';
      });
    } catch (e) {
      setState(() {
        _errorMessage = e.toString().replaceFirst('Exception: ', '');
      });
    } finally {
      if (mounted) {
        setState(() {
          _isLoading = false;
        });
      }
    }
  }

  static const Map<String, String> _reasonLabels = {
    'promotional_offer': 'offers & ads',
    'loan_or_card_offer': 'loan / card offers',
    'plan_expiry_notice': 'plan-expiry notices',
    'statement_or_due_reminder': 'statements & due reminders',
    'market_tips': 'stock / IPO tips',
    'scheduled_future_payment': 'upcoming payments',
    'otp': 'OTPs',
    'failed_transaction': 'failed payments',
    'payment_request': 'payment requests',
    'card_bill_payment_ack': 'card-bill acknowledgements',
    'no_transaction_event': 'not payments',
    'promotional_sender': 'promotional senders',
    'blocked_by_user': 'marked "not a transaction"',
    'blocked_by_llm': 'known ads',
    'ambiguous_unverified': 'unclear (not imported)',
  };

  /// Total credit, total debit and net for the scanned window (e.g. "September 2026").
  List<Widget> _buildPeriodSummary(ThemeData theme) {
    final summary = _importResult?['summary'];
    if (summary is! SmsImportSummary || summary.count == 0) return const [];
    final money = NumberFormat('#,##0.00', 'en_IN');
    final netColor = summary.net >= 0 ? Colors.green : Colors.redAccent;

    Widget stat(String label, String value, String sub, Color? color) => Expanded(
          child: Column(
            children: [
              Text(label, style: theme.textTheme.labelSmall?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
              const SizedBox(height: 4),
              FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(value, style: TextStyle(fontSize: 17, fontWeight: FontWeight.bold, color: color)),
              ),
              const SizedBox(height: 2),
              Text(sub, style: theme.textTheme.labelSmall?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
            ],
          ),
        );

    return [
      const Divider(height: 28),
      Text(
        'Summary · ${_importResult?['window'] ?? ''}',
        style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.bold),
      ),
      const SizedBox(height: 12),
      Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          stat('Total credit', '₹${money.format(summary.credit)}', '${summary.creditCount} txns', Colors.green),
          stat('Total debit', '₹${money.format(summary.debit)}', '${summary.debitCount} txns', Colors.redAccent),
          stat(
            'Net',
            '${summary.net >= 0 ? '+' : '-'}₹${money.format(summary.net.abs())}',
            'credit − debit',
            netColor,
          ),
        ],
      ),
      if (summary.invested > 0) ...[
        const SizedBox(height: 8),
        Text(
          'Invested (IPO / SIP, not in net): ₹${money.format(summary.invested)}',
          style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
        ),
      ],
    ];
  }

  List<Widget> _buildSkippedSummary(ThemeData theme) {
    final reasons = (_importResult?['reasons'] as Map?) ?? {};
    if (reasons.isEmpty) return const [];
    final parts = reasons.entries
        .map((e) => '${e.value} ${_reasonLabels[e.key] ?? e.key.toString().replaceAll('_', ' ')}')
        .join(' · ');
    return [
      const SizedBox(height: 12),
      Text(
        'Skipped: $parts',
        textAlign: TextAlign.center,
        style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
      ),
    ];
  }

  /// Every extracted transaction with its date and time of day, newest first as returned by the server.
  List<Widget> _buildImportedList(ThemeData theme) {
    final items = (_importResult?['items'] as List?) ?? const [];
    if (items.isEmpty) return const [];
    const maxShown = 200;
    final money = NumberFormat('#,##0.00', 'en_IN');
    final dateFmt = DateFormat('d MMM yyyy');

    String when(Map item) {
      final raw = item['date']?.toString() ?? '';
      final parsed = DateTime.tryParse(raw.length >= 10 ? raw.substring(0, 10) : raw);
      final day = parsed != null ? dateFmt.format(parsed) : raw;
      final time = item['time']?.toString();
      return time == null || time.isEmpty ? day : '$day · $time';
    }

    return [
      const Divider(height: 28),
      Align(
        alignment: Alignment.centerLeft,
        child: Text('Extracted messages (${items.length})', style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.bold)),
      ),
      const SizedBox(height: 8),
      for (final raw in items.take(maxShown))
        if (raw is Map)
          ListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            leading: Icon(
              raw['type'] == 'credit' ? Icons.south_west : Icons.north_east,
              color: raw['type'] == 'credit' ? Colors.green : Colors.redAccent,
              size: 20,
            ),
            title: Text(raw['merchant']?.toString() ?? '', maxLines: 1, overflow: TextOverflow.ellipsis),
            subtitle: Text(when(raw)),
            trailing: Text(
              '${raw['type'] == 'credit' ? '+' : '-'}₹${money.format((raw['amount'] as num?) ?? 0)}',
              style: TextStyle(
                fontWeight: FontWeight.bold,
                color: raw['type'] == 'credit' ? Colors.green : null,
              ),
            ),
          ),
      if (items.length > maxShown)
        Padding(
          padding: const EdgeInsets.only(top: 6),
          child: Text('+ ${items.length - maxShown} more on the web dashboard', style: theme.textTheme.bodySmall),
        ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return Scaffold(
      appBar: AppBar(
        title: const Text('Import Past Transactions'),
        elevation: 0,
      ),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(20.0),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // Header Card
            Card(
              elevation: 0,
              color: theme.colorScheme.primaryContainer.withAlpha(100),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(16),
                side: BorderSide(color: theme.colorScheme.primary.withAlpha(50)),
              ),
              child: Padding(
                padding: const EdgeInsets.all(16.0),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Container(
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: theme.colorScheme.primary,
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: const Icon(Icons.history_edu, color: Colors.white, size: 28),
                    ),
                    const SizedBox(width: 16),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Retroactive SMS Import',
                            style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.bold),
                          ),
                          const SizedBox(height: 6),
                          Text(
                            'Scan past bank and UPI messages (HDFC, SBI, ICICI, Axis, GPay, Paytm, PhonePe) received before installing the app.',
                            style: theme.textTheme.bodyMedium?.copyWith(
                              color: theme.colorScheme.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 20),

            // Privacy Guarantee Box
            Container(
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: Colors.green.withAlpha(20),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: Colors.green.withAlpha(60)),
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Icon(Icons.security, color: Colors.green, size: 22),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text(
                          'Zero-Log Privacy Guarantee',
                          style: TextStyle(fontWeight: FontWeight.w600, color: Colors.green),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          'Only financial amounts & merchant names are extracted. Personal chats, OTPs, and full SMS text are NEVER stored on any server.',
                          style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 24),

            // Configuration Options
            Text(
              'SCAN CONFIGURATION',
              style: theme.textTheme.labelMedium?.copyWith(
                fontWeight: FontWeight.bold,
                color: theme.colorScheme.primary,
                letterSpacing: 1.1,
              ),
            ),
            const SizedBox(height: 12),

            // User Email / ID
            TextField(
              controller: _userIdController,
              decoration: InputDecoration(
                labelText: 'Account / User Identifier',
                hintText: 'e.g. adityabansalgwl@gmail.com or default_user',
                prefixIcon: const Icon(Icons.person_outline),
                border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
                helperText: 'Links imported transactions to your dashboard account',
              ),
            ),
            const SizedBox(height: 16),

            // Time window to import
            Text('Import messages from', style: theme.textTheme.labelLarge),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 4,
              children: [
                for (final entry in _presetChips.entries)
                  ChoiceChip(
                    label: Text(entry.value),
                    selected: _window.kind == entry.key,
                    onSelected: _isLoading
                        ? null
                        : (_) => setState(() => _window = SmsTimeWindow.preset(entry.key)),
                  ),
                ChoiceChip(
                  label: const Text('Specific month'),
                  selected: _window.kind == SmsWindowKind.month,
                  onSelected: _isLoading
                      ? null
                      : (_) {
                          final now = DateTime.now();
                          setState(() => _window = SmsTimeWindow.month(now.year, now.month));
                        },
                ),
                ChoiceChip(
                  label: const Text('Custom range'),
                  selected: _window.kind == SmsWindowKind.custom,
                  onSelected: _isLoading ? null : (_) => _pickCustomRange(),
                ),
              ],
            ),
            const SizedBox(height: 12),
            if (_window.kind == SmsWindowKind.month)
              DropdownButtonFormField<DateTime>(
                key: ValueKey(_window.start),
                initialValue: _window.start,
                decoration: InputDecoration(
                  labelText: 'Month',
                  prefixIcon: const Icon(Icons.calendar_month),
                  border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
                ),
                items: [
                  for (final m in SmsTimeWindow.recentMonths(DateTime.now()))
                    DropdownMenuItem(value: m, child: Text(DateFormat('MMMM yyyy').format(m))),
                ],
                onChanged: _isLoading
                    ? null
                    : (m) {
                        if (m != null) setState(() => _window = SmsTimeWindow.month(m.year, m.month));
                      },
              ),
            if (_window.kind == SmsWindowKind.custom)
              OutlinedButton.icon(
                onPressed: _isLoading ? null : _pickCustomRange,
                icon: const Icon(Icons.date_range),
                label: Text(_window.label),
                style: OutlinedButton.styleFrom(
                  padding: const EdgeInsets.symmetric(vertical: 14),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                ),
              ),
            const SizedBox(height: 8),
            Text(
              'Selected: ${_window.label}',
              style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
            ),
            const SizedBox(height: 24),

            // Action Button
            ElevatedButton(
              onPressed: _isLoading ? null : _startSmsImport,
              style: ElevatedButton.styleFrom(
                padding: const EdgeInsets.symmetric(vertical: 16),
                backgroundColor: theme.colorScheme.primary,
                foregroundColor: Colors.white,
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                elevation: 2,
              ),
              child: _isLoading
                  ? Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        const SizedBox(
                          width: 20,
                          height: 20,
                          child: CircularProgressIndicator(strokeWidth: 2.5, color: Colors.white),
                        ),
                        const SizedBox(width: 14),
                        Text(_statusText.isNotEmpty ? _statusText : 'Processing...', style: const TextStyle(fontSize: 15)),
                      ],
                    )
                  : const Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Icon(Icons.sync),
                        SizedBox(width: 10),
                        Text('Scan SMS & Import History', style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
                      ],
                    ),
            ),

            if (_errorMessage != null) ...[
              const SizedBox(height: 20),
              Container(
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: Colors.red.withAlpha(20),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: Colors.red.withAlpha(70)),
                ),
                child: Row(
                  children: [
                    const Icon(Icons.error_outline, color: Colors.red),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Text(
                        _errorMessage!,
                        style: const TextStyle(color: Colors.red),
                      ),
                    ),
                  ],
                ),
              ),
            ],

            // Success Results Card
            if (_importResult != null) ...[
              const SizedBox(height: 24),
              Card(
                elevation: 1,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(16),
                  side: const BorderSide(color: Colors.green, width: 1.5),
                ),
                child: Padding(
                  padding: const EdgeInsets.all(20.0),
                  child: Column(
                    children: [
                      const Icon(Icons.check_circle, color: Colors.green, size: 48),
                      const SizedBox(height: 10),
                      Text(
                        'Import Completed Successfully!',
                        style: theme.textTheme.titleMedium?.copyWith(
                          fontWeight: FontWeight.bold,
                          color: Colors.green.shade800,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        _importResult!['message']?.toString() ?? '',
                        textAlign: TextAlign.center,
                        style: theme.textTheme.bodyMedium,
                      ),
                      const Divider(height: 28),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceAround,
                        children: [
                          _StatColumn(
                            label: 'Imported',
                            count: _importResult!['imported'] ?? 0,
                            color: Colors.green,
                          ),
                          _StatColumn(
                            label: 'Duplicates',
                            count: _importResult!['duplicates'] ?? 0,
                            color: Colors.amber.shade800,
                          ),
                          _StatColumn(
                            label: 'Skipped',
                            count: _importResult!['ignored'] ?? 0,
                            color: Colors.grey,
                          ),
                        ],
                      ),
                      ..._buildPeriodSummary(theme),
                      ..._buildSkippedSummary(theme),
                      ..._buildImportedList(theme),
                      const SizedBox(height: 16),
                      Text(
                        'All new transactions are now visible on your Web Dashboard at https://aditya-finance-frontend.onrender.com',
                        textAlign: TextAlign.center,
                        style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _StatColumn extends StatelessWidget {
  final String label;
  final dynamic count;
  final Color color;

  const _StatColumn({
    required this.label,
    required this.count,
    required this.color,
  });

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        Text(
          '$count',
          style: TextStyle(
            fontSize: 24,
            fontWeight: FontWeight.bold,
            color: color,
          ),
        ),
        const SizedBox(height: 2),
        Text(
          label,
          style: const TextStyle(fontSize: 12, color: Colors.black54),
        ),
      ],
    );
  }
}
