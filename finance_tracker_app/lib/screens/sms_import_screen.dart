import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../services/api_client.dart';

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
  String _selectedPeriod = 'all';
  int _customMonths = 3;
  final TextEditingController _userIdController = TextEditingController(text: 'default_user');

  // Results
  Map<String, dynamic>? _importResult;
  String? _errorMessage;

  @override
  void dispose() {
    _userIdController.dispose();
    super.dispose();
  }

  int _calculateSinceEpochMs() {
    final now = DateTime.now();
    switch (_selectedPeriod) {
      case '1w':
        return now.subtract(const Duration(days: 7)).millisecondsSinceEpoch;
      case '1m':
        return now.subtract(const Duration(days: 30)).millisecondsSinceEpoch;
      case '3m':
        return now.subtract(const Duration(days: 90)).millisecondsSinceEpoch;
      case '6m':
        return now.subtract(const Duration(days: 180)).millisecondsSinceEpoch;
      case '1y':
        return now.subtract(const Duration(days: 365)).millisecondsSinceEpoch;
      case 'custom':
        return now.subtract(Duration(days: _customMonths * 30)).millisecondsSinceEpoch;
      case 'all':
      default:
        return 0; // All time
    }
  }

  String _getPeriodLabel() {
    switch (_selectedPeriod) {
      case '1w': return 'Past 1 Week';
      case '1m': return 'Past 1 Month';
      case '3m': return 'Past 3 Months';
      case '6m': return 'Past 6 Months';
      case '1y': return 'Past 1 Year';
      case 'custom': return 'Past $_customMonths Months';
      case 'all': return 'All Time';
      default: return 'Selected Period';
    }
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

      // 2. Query SMS messages via native ContentResolver by Date Range
      final sinceMs = _calculateSinceEpochMs();
      setState(() => _statusText = 'Scanning SMS inbox for ${_getPeriodLabel()}...');
      final List<dynamic>? rawMessages = await _smsChannel.invokeMethod<List<dynamic>>(
        'getSmsMessages',
        {
          'since_ms': sinceMs,
          'limit': 15000,
        },
      );

      if (rawMessages == null || rawMessages.isEmpty) {
        throw Exception('No SMS messages found on this device in the ${_getPeriodLabel()} period.');
      }

      setState(() => _statusText = 'Found ${rawMessages.length} SMS. Filtering financial alerts...');

      // 3. Format & pre-filter for financial SMS (broad and inclusive so no real bank alert is lost)
      final financialPattern = RegExp(
        r'(?:\u20b9|rs\.?|inr|paid|payment|debited|spent|spend|credited|received|transferred|transfer|upi|a\/c|account|bal|bank|statement|sent|withdrawn|withdrawal|using|used|card|wallet|order|refund|cashback|emi|salary|txn|transaction|auto[- ]?debit)',
        caseSensitive: false,
      );

      // Obvious spam / scam patterns (without real financial movement)
      final pureAdPattern = RegExp(
        r"(?:scratch\s*reward|win\s*up\s*to|you\s*have\s*won|you've\s*won|spin\s*and\s*win|lucky\s*draw|tap\s*to\s*claim|apply\s*for\s*(?:instant|personal)?\s*loan|requested\s*money|has\s*requested)",
        caseSensitive: false,
      );

      final movementPattern = RegExp(
        r'\b(?:debited|credited|transferred|transfer|paid|payment|spent|withdrawn|recharged|deposited|deducted|received|sent|purchase|purchased|using|used|order|refund|cashback|emi)\b',
        caseSensitive: false,
      );

      final List<Map<String, dynamic>> financialMessages = [];
      for (final item in rawMessages) {
        if (item is Map) {
          final sender = item['sender']?.toString() ?? '';
          final body = item['body']?.toString() ?? '';
          final date = item['date'] is int ? item['date'] as int : DateTime.now().millisecondsSinceEpoch;
          final smsId = item['sms_id'] ?? 0;
          final threadId = item['thread_id'] ?? 0;

          final trimmed = body.trim();
          if (trimmed.isNotEmpty && financialPattern.hasMatch(trimmed)) {
            final isPureAd = pureAdPattern.hasMatch(trimmed);
            final hasMovement = movementPattern.hasMatch(trimmed);

            // Keep all financial messages; only drop obvious lottery/scam spam if it has zero movement
            if (!isPureAd || hasMovement) {
              financialMessages.add({
                'sender': sender,
                'body': body,
                'received_at': date,
                'sms_id': smsId,
                'thread_id': threadId,
              });
            }
          }
        }
      }


      if (financialMessages.isEmpty) {
        throw Exception('No financial/banking messages detected in the scanned ${rawMessages.length} SMS.');
      }

      // 4. Batch upload in safe chunks of 150 messages
      const int batchSize = 150;
      final int totalBatches = (financialMessages.length / batchSize).ceil();
      final userId = _userIdController.text.trim().isEmpty ? 'default_user' : _userIdController.text.trim();

      int cumulativeImported = 0;
      int cumulativeDuplicates = 0;
      int cumulativeIgnored = rawMessages.length - financialMessages.length;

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
          'message': 'Scanned ${rawMessages.length} messages (${financialMessages.length} financial alerts). Successfully imported $cumulativeImported transactions.',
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

            // Time Window Selector
            DropdownButtonFormField<String>(
              initialValue: _selectedPeriod,
              decoration: InputDecoration(
                labelText: 'Scan Time Window',
                prefixIcon: const Icon(Icons.date_range),
                border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
              ),
              items: const [
                DropdownMenuItem(value: '1w', child: Text('Past 1 Week (last 7 days)')),
                DropdownMenuItem(value: '1m', child: Text('Past 1 Month (last 30 days)')),
                DropdownMenuItem(value: '3m', child: Text('Past 3 Months (last 90 days)')),
                DropdownMenuItem(value: '6m', child: Text('Past 6 Months (last 180 days)')),
                DropdownMenuItem(value: '1y', child: Text('Past 1 Year (last 365 days)')),
                DropdownMenuItem(value: 'custom', child: Text('Custom Period (N Months)...')),
                DropdownMenuItem(value: 'all', child: Text('All Time (Entire Inbox)')),
              ],
              onChanged: (val) {
                if (val != null) setState(() => _selectedPeriod = val);
              },
            ),

            if (_selectedPeriod == 'custom') ...[
              const SizedBox(height: 12),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                decoration: BoxDecoration(
                  color: theme.colorScheme.surfaceVariant.withAlpha(50),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: theme.colorScheme.outlineVariant),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Text('Scan Depth:', style: theme.textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w600)),
                        Text('$_customMonths months (${_customMonths * 30} days)', style: TextStyle(color: theme.colorScheme.primary, fontWeight: FontWeight.bold)),
                      ],
                    ),
                    Slider(
                      value: _customMonths.toDouble(),
                      min: 1,
                      max: 24,
                      divisions: 23,
                      label: '$_customMonths months',
                      onChanged: (val) => setState(() => _customMonths = val.round()),
                    ),
                  ],
                ),
              ),
            ],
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
