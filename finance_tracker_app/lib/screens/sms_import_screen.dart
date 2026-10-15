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
  int _scanLimit = 1000;
  final TextEditingController _userIdController = TextEditingController(text: 'default_user');

  // Results
  Map<String, dynamic>? _importResult;
  String? _errorMessage;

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
      setState(() => _statusText = 'Scanning SMS inbox (up to $_scanLimit messages)...');
      final List<dynamic>? rawMessages = await _smsChannel.invokeMethod<List<dynamic>>(
        'getSmsMessages',
        {'limit': _scanLimit},
      );

      if (rawMessages == null || rawMessages.isEmpty) {
        throw Exception('No SMS messages found on this device.');
      }

      setState(() => _statusText = 'Found ${rawMessages.length} SMS. Sending to financial parser...');

      // 3. Format payload
      final List<Map<String, dynamic>> formatted = [];
      for (final item in rawMessages) {
        if (item is Map) {
          final sender = item['sender']?.toString() ?? '';
          final body = item['body']?.toString() ?? '';
          final date = item['date'] is int ? item['date'] as int : DateTime.now().millisecondsSinceEpoch;

          if (body.trim().isNotEmpty) {
            formatted.add({
              'sender': sender,
              'body': body,
              'received_at': date,
            });
          }
        }
      }

      if (formatted.isEmpty) {
        throw Exception('No messages available to analyze.');
      }

      setState(() => _statusText = 'Analyzing & uploading ${formatted.length} messages to cloud...');

      // 4. Send to FastAPI backend
      final userId = _userIdController.text.trim().isEmpty ? 'default_user' : _userIdController.text.trim();
      final res = await _apiClient.bulkImportSms(formatted, userId: userId);

      if (res.isSuccess && res.data != null) {
        setState(() {
          _importResult = res.data;
          _statusText = 'Import complete!';
        });
      } else {
        throw Exception(res.message);
      }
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

            // Scan Depth Limit
            DropdownButtonFormField<int>(
              initialValue: _scanLimit,
              decoration: InputDecoration(
                labelText: 'Messages Scan Depth',
                prefixIcon: const Icon(Icons.filter_list),
                border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
              ),
              items: const [
                DropdownMenuItem(value: 300, child: Text('Last 300 SMS (~1-2 months)')),
                DropdownMenuItem(value: 1000, child: Text('Last 1,000 SMS (~3-6 months)')),
                DropdownMenuItem(value: 3000, child: Text('Last 3,000 SMS (~1-2 years)')),
              ],
              onChanged: (val) {
                if (val != null) setState(() => _scanLimit = val);
              },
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
