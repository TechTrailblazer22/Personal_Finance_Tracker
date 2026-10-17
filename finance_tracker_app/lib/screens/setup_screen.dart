import 'package:flutter/material.dart';
import 'package:notification_listener_service/notification_listener_service.dart';
import '../services/api_client.dart';
import '../services/storage_service.dart';
import 'onboarding_screen.dart';

class SetupScreen extends StatefulWidget {
  const SetupScreen({super.key});

  @override
  State<SetupScreen> createState() => _SetupScreenState();
}

class _SetupScreenState extends State<SetupScreen> {
  final _storageService = StorageService();
  final _apiClient = ApiClient();

  final _urlController = TextEditingController();
  final _tokenController = TextEditingController();
  final _emailController = TextEditingController();

  bool _isNotificationPermissionGranted = false;
  bool _isTestingConnection = false;
  bool _isSendingTestAlert = false;
  String? _testAlertResult;
  bool? _testAlertSuccess;
  bool _obscureToken = true;
  String? _connectionResultText;
  bool? _connectionSuccess;

  @override
  void initState() {
    super.initState();
    _loadConfig();
    _checkPermissions();
  }

  Future<void> _loadConfig() async {
    final url = await _storageService.getServerUrl();
    final token = await _storageService.getApiToken();
    final email = await _storageService.getUserEmail();
    setState(() {
      _urlController.text = url;
      _tokenController.text = token ?? '';
      _emailController.text = email;
    });
  }

  Future<void> _checkPermissions() async {
    final granted = await NotificationListenerService.isPermissionGranted();
    setState(() {
      _isNotificationPermissionGranted = granted;
    });
  }

  Future<void> _requestNotificationPermission() async {
    await NotificationListenerService.requestPermission();
    // Poll briefly after user returns from system settings
    for (int i = 0; i < 5; i++) {
      await Future.delayed(const Duration(milliseconds: 600));
      final granted = await NotificationListenerService.isPermissionGranted();
      if (granted) {
        setState(() => _isNotificationPermissionGranted = true);
        break;
      }
    }
  }

  Future<void> _saveConfig() async {
    await _storageService.setServerUrl(_urlController.text);
    await _storageService.setApiToken(_tokenController.text);
    await _storageService.setUserEmail(_emailController.text);
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text('Configuration saved successfully!'),
        backgroundColor: Colors.teal,
      ),
    );
  }

  Future<void> _testConnection() async {
    setState(() {
      _isTestingConnection = true;
      _connectionResultText = null;
      _connectionSuccess = null;
    });

    await _saveConfig();
    final res = await _apiClient.testHealthConnection(_urlController.text);

    setState(() {
      _isTestingConnection = false;
      _connectionSuccess = res.isSuccess;
      _connectionResultText = res.message;
    });
  }

  Future<void> _sendTestAlert() async {
    setState(() {
      _isSendingTestAlert = true;
      _testAlertResult = null;
      _testAlertSuccess = null;
    });

    await _saveConfig();
    final now = DateTime.now();
    final testPayload = {
      'package_name': 'com.google.android.apps.nbu.paisa.user',
      'title': 'Paid ₹250.00',
      'text': 'Paid ₹250 to Chai Point. UPI Ref ${now.millisecondsSinceEpoch}.',
      'big_text': null,
      'posted_at': now.millisecondsSinceEpoch,
      'notification_key': 'test_ui_${now.millisecondsSinceEpoch}',
      'device_id': await _storageService.getDeviceId(),
      'user_id': _emailController.text.trim().isNotEmpty ? _emailController.text.trim() : 'default_user',
    };

    final res = await _apiClient.sendNotification(testPayload);
    setState(() {
      _isSendingTestAlert = false;
      _testAlertSuccess = res.isSuccess;
      _testAlertResult = res.isSuccess
          ? 'Live UPI alert recorded! Check your Web Dashboard.'
          : 'Failed: ${res.message}';
    });
  }

  void _showRestrictedSettingsDialog() {
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Row(
          children: [
            Icon(Icons.shield_outlined, color: Colors.amber),
            SizedBox(width: 8),
            Text('Android 13+ Restricted Settings'),
          ],
        ),
        content: const SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                'On Android 13 & 14, sideloaded APKs have Notification Access disabled by default with "Restricted setting".',
                style: TextStyle(fontWeight: FontWeight.bold),
              ),
              SizedBox(height: 12),
              Text('How to unlock it in 4 steps:'),
              SizedBox(height: 8),
              Text('1. Open your phone\'s Settings > Apps > Finance Tracker.'),
              Text('2. Tap the 3 dots (⋮) in the top-right corner.'),
              Text('3. Tap "Allow restricted settings".'),
              Text('4. Confirm with your phone PIN or fingerprint.'),
              SizedBox(height: 12),
              Text('Once unlocked, return here and enable Notification Access.'),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('GOT IT'),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return Scaffold(
      appBar: AppBar(
        title: const Text('Listener Setup'),
        actions: [
          IconButton(
            icon: const Icon(Icons.verified_user_outlined),
            tooltip: 'Permissions',
            onPressed: () async {
              await Navigator.of(context).push(MaterialPageRoute(
                builder: (ctx) => OnboardingScreen(allowSkip: false, onFinished: () => Navigator.of(ctx).pop()),
              ));
              _loadConfig();
              _checkPermissions();
            },
          ),
          IconButton(
            icon: const Icon(Icons.help_outline),
            tooltip: 'Sideloaded APK Help',
            onPressed: _showRestrictedSettingsDialog,
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          // Step 1: Notification Access Permission
          Card(
            elevation: 2,
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text(
                        '1. Notification Access',
                        style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.bold),
                      ),
                      Chip(
                        label: Text(
                          _isNotificationPermissionGranted ? 'GRANTED' : 'REQUIRED',
                          style: TextStyle(
                            color: _isNotificationPermissionGranted ? Colors.green[900] : Colors.red[900],
                            fontWeight: FontWeight.bold,
                            fontSize: 12,
                          ),
                        ),
                        backgroundColor: _isNotificationPermissionGranted ? Colors.green[100] : Colors.red[100],
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Text(
                    'Allows the app to read incoming UPI and bank payment alerts.',
                    style: theme.textTheme.bodyMedium?.copyWith(color: Colors.grey[700]),
                  ),
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      ElevatedButton.icon(
                        icon: const Icon(Icons.notifications_active),
                        label: const Text('Grant Access'),
                        onPressed: _requestNotificationPermission,
                      ),
                      const SizedBox(width: 8),
                      TextButton.icon(
                        icon: const Icon(Icons.info_outline, size: 18),
                        label: const Text('Greyed out?'),
                        onPressed: _showRestrictedSettingsDialog,
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 12),

          // Step 2: Battery Optimization
          Card(
            elevation: 2,
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '2. Background Reliability',
                    style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.bold),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    'To ensure Xiaomi, OnePlus, or Samsung devices don\'t kill the listener, disable Battery Optimization and allow "Autostart" in app info.',
                    style: theme.textTheme.bodyMedium?.copyWith(color: Colors.grey[700]),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 12),

          // Step 3: Backend URL & API Token
          Card(
            elevation: 2,
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '3. Backend Configuration',
                    style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.bold),
                  ),
                  const SizedBox(height: 12),
                  const Text(
                    'Quick Presets:',
                    style: TextStyle(fontSize: 12, color: Colors.grey),
                  ),
                  const SizedBox(height: 6),
                  Wrap(
                    spacing: 8,
                    runSpacing: 6,
                    children: [
                      ActionChip(
                        avatar: const Icon(Icons.cloud_done, size: 16, color: Colors.teal),
                        label: const Text('Render Cloud (24/7)'),
                        onPressed: () {
                          setState(() {
                            _urlController.text = 'https://aditya-finance-backend.onrender.com';
                          });
                        },
                      ),
                      ActionChip(
                        avatar: const Icon(Icons.wifi, size: 16, color: Colors.teal),
                        label: const Text('Wi-Fi LAN (192.168.1.2:8000)'),
                        onPressed: () {
                          setState(() {
                            _urlController.text = 'http://192.168.1.2:8000';
                          });
                        },
                      ),
                      ActionChip(
                        avatar: const Icon(Icons.phone_android, size: 16, color: Colors.teal),
                        label: const Text('Emulator (10.0.2.2:8000)'),
                        onPressed: () {
                          setState(() {
                            _urlController.text = 'http://10.0.2.2:8000';
                          });
                        },
                      ),
                      ActionChip(
                        avatar: const Icon(Icons.dns, size: 16, color: Colors.teal),
                        label: const Text('Docker Nginx (:80)'),
                        onPressed: () {
                          setState(() {
                            _urlController.text = 'http://192.168.1.2';
                          });
                        },
                      ),
                    ],
                  ),
                  const SizedBox(height: 16),
                  TextField(
                    controller: _urlController,
                    decoration: const InputDecoration(
                      labelText: 'FastAPI Backend URL',
                      hintText: 'https://aditya-finance-backend.onrender.com',
                      prefixIcon: Icon(Icons.link),
                      border: OutlineInputBorder(),
                    ),
                  ),
                  const SizedBox(height: 16),
                  TextField(
                    controller: _tokenController,
                    obscureText: _obscureToken,
                    decoration: InputDecoration(
                      labelText: 'API Token (API_TOKEN from .env)',
                      prefixIcon: const Icon(Icons.vpn_key),
                      border: const OutlineInputBorder(),
                      suffixIcon: IconButton(
                        icon: Icon(_obscureToken ? Icons.visibility : Icons.visibility_off),
                        onPressed: () => setState(() => _obscureToken = !_obscureToken),
                      ),
                    ),
                  ),
                  const SizedBox(height: 16),
                  TextField(
                    controller: _emailController,
                    decoration: const InputDecoration(
                      labelText: 'Dashboard Account Email (Optional)',
                      hintText: 'friend@gmail.com',
                      helperText: 'Links your phone alerts to your personal web dashboard account.',
                      prefixIcon: Icon(Icons.person_outline),
                      border: OutlineInputBorder(),
                    ),
                  ),
                  const SizedBox(height: 16),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      ElevatedButton.icon(
                        icon: _isTestingConnection
                            ? const SizedBox(
                                width: 18,
                                height: 18,
                                child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                              )
                            : const Icon(Icons.wifi_tethering),
                        label: const Text('Test Connection'),
                        onPressed: _isTestingConnection ? null : _testConnection,
                        style: ElevatedButton.styleFrom(
                          backgroundColor: Colors.teal,
                          foregroundColor: Colors.white,
                        ),
                      ),
                      OutlinedButton.icon(
                        icon: const Icon(Icons.save),
                        label: const Text('Save'),
                        onPressed: _saveConfig,
                      ),
                      FilledButton.tonalIcon(
                        icon: _isSendingTestAlert
                            ? const SizedBox(
                                width: 18,
                                height: 18,
                                child: CircularProgressIndicator(strokeWidth: 2),
                              )
                            : const Icon(Icons.send_rounded),
                        label: const Text('Send Test Alert (₹250)'),
                        onPressed: _isSendingTestAlert ? null : _sendTestAlert,
                      ),
                    ],
                  ),
                  if (_connectionResultText != null) ...[
                    const SizedBox(height: 12),
                    Container(
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: _connectionSuccess == true ? Colors.green.withValues(alpha: 0.15) : Colors.red.withValues(alpha: 0.15),
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(
                          color: _connectionSuccess == true ? Colors.green : Colors.red,
                        ),
                      ),
                      child: Row(
                        children: [
                          Icon(
                            _connectionSuccess == true ? Icons.check_circle : Icons.error,
                            color: _connectionSuccess == true ? Colors.green : Colors.red,
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              _connectionResultText!,
                              style: TextStyle(
                                color: _connectionSuccess == true ? Colors.green[200] : Colors.red[200],
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                  if (_testAlertResult != null) ...[
                    const SizedBox(height: 12),
                    Container(
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: _testAlertSuccess == true ? Colors.teal.withValues(alpha: 0.15) : Colors.red.withValues(alpha: 0.15),
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(
                          color: _testAlertSuccess == true ? Colors.teal : Colors.red,
                        ),
                      ),
                      child: Row(
                        children: [
                          Icon(
                            _testAlertSuccess == true ? Icons.verified : Icons.warning_amber,
                            color: _testAlertSuccess == true ? Colors.teal : Colors.red,
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              _testAlertResult!,
                              style: TextStyle(
                                color: _testAlertSuccess == true ? Colors.teal[200] : Colors.red[200],
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  @override
  void dispose() {
    _urlController.dispose();
    _tokenController.dispose();
    _emailController.dispose();
    super.dispose();
  }
}
