import 'package:flutter/material.dart';

import '../services/app_services.dart';
import '../ui/widgets.dart';

/// Server address and test tools. Clients should never need this; it is here for support.
class AdvancedScreen extends StatefulWidget {
  const AdvancedScreen({super.key});

  @override
  State<AdvancedScreen> createState() => _AdvancedScreenState();
}

class _AdvancedScreenState extends State<AdvancedScreen> {
  final _server = TextEditingController();
  final _dashboard = TextEditingController();
  final _token = TextEditingController();
  AppServices? _services;

  bool _busyConnection = false;
  bool _busyAlert = false;
  ({bool ok, String text})? _connection;
  ({bool ok, String text})? _alert;
  bool _saved = false;
  bool _showToken = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_services == null) {
      _services = ServicesScope.of(context);
      _load();
    }
  }

  Future<void> _load() async {
    final storage = _services!.storage;
    final server = await storage.getServerUrl();
    final dashboard = await storage.getDashboardUrl();
    final token = await storage.getApiToken();
    if (!mounted) return;
    setState(() {
      _server.text = server;
      _dashboard.text = dashboard;
      _token.text = token ?? '';
    });
  }

  @override
  void dispose() {
    _server.dispose();
    _dashboard.dispose();
    _token.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final storage = _services!.storage;
    await storage.setServerUrl(_server.text);
    await storage.setDashboardUrl(_dashboard.text);
    if (_token.text.trim().isNotEmpty) await storage.setApiToken(_token.text);
    if (!mounted) return;
    setState(() => _saved = true);
  }

  Future<void> _leaveDeveloperMode() async {
    await _services!.storage.setDeveloperMode(false);
    if (!mounted) return;
    Navigator.of(context).pop();
    ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Developer mode off. Using the default server.')));
  }

  Future<void> _testConnection() async {
    setState(() {
      _busyConnection = true;
      _connection = null;
    });
    await _save();
    final result = await _services!.uploads.testHealthConnection(await _services!.storage.getServerUrl());
    if (!mounted) return;
    setState(() {
      _busyConnection = false;
      _connection = (ok: result.isSuccess, text: result.isSuccess ? 'Connected to the server.' : result.message);
    });
  }

  Future<void> _sendTestAlert() async {
    setState(() {
      _busyAlert = true;
      _alert = null;
    });
    await _save();
    final now = DateTime.now();
    final response = await _services!.uploads.sendNotification({
      'package_name': 'com.google.android.apps.nbu.paisa.user',
      'title': 'Paid ₹250.00',
      'text': 'Paid ₹250 to Chai Point. UPI Ref ${now.millisecondsSinceEpoch}.',
      'big_text': null,
      'posted_at': now.millisecondsSinceEpoch,
      'notification_key': 'test_ui_${now.millisecondsSinceEpoch}',
      'device_id': await _services!.storage.getDeviceId(),
      'user_id': _services!.session.user?.email ?? '',
    });
    if (!mounted) return;
    setState(() {
      _busyAlert = false;
      _alert = (
        ok: response.isSuccess,
        text: response.isSuccess ? 'Test payment sent. Check Transactions in a moment.' : 'Failed: ${response.message}',
      );
    });
  }

  Widget _result(({bool ok, String text}) r) => Padding(
        padding: const EdgeInsets.only(top: 12),
        child: Semantics(
          liveRegion: true,
          child: InfoBanner(message: r.text, tone: r.ok ? Tone.good : Tone.bad, icon: r.ok ? Icons.check_circle_outline : Icons.error_outline),
        ),
      );

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Advanced')),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
        children: [
          const InfoBanner(
            message: 'Developer options. Clients never see this screen. A custom server address only applies while developer mode is on.',
            tone: Tone.warn,
            icon: Icons.warning_amber_outlined,
          ),
          const SizedBox(height: 16),
          SectionCard(
            title: 'Server',
            child: Column(
              children: [
                TextField(
                  key: const Key('server_field'),
                  controller: _server,
                  keyboardType: TextInputType.url,
                  autocorrect: false,
                  onChanged: (_) => setState(() => _saved = false),
                  decoration: const InputDecoration(labelText: 'Server address', prefixIcon: Icon(Icons.link)),
                ),
                const SizedBox(height: 12),
                TextField(
                  key: const Key('dashboard_field'),
                  controller: _dashboard,
                  keyboardType: TextInputType.url,
                  autocorrect: false,
                  onChanged: (_) => setState(() => _saved = false),
                  decoration: const InputDecoration(labelText: 'Dashboard address (optional)', prefixIcon: Icon(Icons.dashboard_outlined)),
                ),
                const SizedBox(height: 12),
                TextField(
                  key: const Key('token_field'),
                  controller: _token,
                  obscureText: !_showToken,
                  autocorrect: false,
                  onChanged: (_) => setState(() => _saved = false),
                  decoration: InputDecoration(
                    labelText: 'Shared access token (older setups only)',
                    prefixIcon: const Icon(Icons.vpn_key_outlined),
                    suffixIcon: IconButton(
                      tooltip: _showToken ? 'Hide token' : 'Show token',
                      icon: Icon(_showToken ? Icons.visibility_off_outlined : Icons.visibility_outlined),
                      onPressed: () => setState(() => _showToken = !_showToken),
                    ),
                  ),
                ),
                const SizedBox(height: 16),
                Row(
                  children: [
                    Expanded(
                      child: FilledButton(key: const Key('save_advanced'), onPressed: _save, child: Text(_saved ? 'Saved ✓' : 'Save')),
                    ),
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(height: 16),
          OutlinedButton.icon(
            key: const Key('leave_developer_mode'),
            onPressed: _leaveDeveloperMode,
            icon: const Icon(Icons.lock_outline),
            label: const Text('Turn off developer mode (use the default server)'),
          ),
          const SizedBox(height: 16),
          SectionCard(
            title: 'Test',
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                OutlinedButton.icon(
                  key: const Key('test_connection'),
                  onPressed: _busyConnection ? null : _testConnection,
                  icon: _busyConnection ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2)) : const Icon(Icons.wifi_tethering),
                  label: const Text('Test connection'),
                ),
                if (_connection != null) _result(_connection!),
                const SizedBox(height: 12),
                OutlinedButton.icon(
                  key: const Key('send_test_alert'),
                  onPressed: _busyAlert ? null : _sendTestAlert,
                  icon: _busyAlert ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2)) : const Icon(Icons.send_rounded),
                  label: const Text('Send a test payment (₹250)'),
                ),
                if (_alert != null) _result(_alert!),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
