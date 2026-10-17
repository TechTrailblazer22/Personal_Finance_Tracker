import 'package:flutter/material.dart';

import '../services/app_services.dart';
import '../services/storage_service.dart';
import '../ui/widgets.dart';

/// Lets the user check or change which server the app talks to, with a connection test.
///
/// Reachable from the sign-in screen: a wrong address would otherwise make signing in impossible,
/// and the rest of the settings only exist after signing in.
Future<void> showServerAddressDialog(BuildContext context) {
  final services = ServicesScope.of(context);
  return showDialog<void>(context: context, builder: (_) => _ServerAddressDialog(services: services));
}

class _ServerAddressDialog extends StatefulWidget {
  const _ServerAddressDialog({required this.services});

  final AppServices services;

  @override
  State<_ServerAddressDialog> createState() => _ServerAddressDialogState();
}

class _ServerAddressDialogState extends State<_ServerAddressDialog> {
  final _controller = TextEditingController();
  bool _testing = false;
  ({bool ok, String text})? _result;

  StorageService get _storage => widget.services.storage;

  @override
  void initState() {
    super.initState();
    _storage.getServerUrl().then((url) {
      if (mounted) setState(() => _controller.text = url);
    });
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  String get _cleaned => normalizeServerUrl(_controller.text);

  Future<void> _test() async {
    final address = _cleaned.isEmpty ? defaultServerUrl : _cleaned;
    setState(() {
      _testing = true;
      _result = null;
    });
    final outcome = await widget.services.uploads.testHealthConnection(address);
    if (!mounted) return;
    setState(() {
      _testing = false;
      _result = (ok: outcome.isSuccess, text: outcome.isSuccess ? 'Connected. This address works.' : outcome.message);
      _controller.text = address; // show what was actually tested
    });
  }

  Future<void> _useDefault() async {
    await _storage.resetServerUrl();
    if (!mounted) return;
    setState(() {
      _controller.text = defaultServerUrl;
      _result = null;
    });
  }

  Future<void> _save() async {
    await _storage.setServerUrl(_controller.text);
    if (mounted) Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final typed = _controller.text.trim();
    final willChange = typed.isNotEmpty && _cleaned != typed;

    return AlertDialog(
      title: const Text('Connection settings'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'The address of your Finance Tracker server. Leave it as it is unless support gave you a different one.',
              style: theme.textTheme.bodyMedium,
            ),
            const SizedBox(height: 16),
            TextField(
              key: const Key('server_address_field'),
              controller: _controller,
              keyboardType: TextInputType.url,
              autocorrect: false,
              onChanged: (_) => setState(() => _result = null),
              decoration: const InputDecoration(labelText: 'Server address', prefixIcon: Icon(Icons.link)),
            ),
            if (willChange)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text('Will be saved as $_cleaned', key: const Key('address_preview'), style: theme.textTheme.bodySmall),
              ),
            if (_result != null)
              Padding(
                padding: const EdgeInsets.only(top: 12),
                child: Semantics(
                  liveRegion: true,
                  child: InfoBanner(
                    key: const Key('address_result'),
                    message: _result!.text,
                    tone: _result!.ok ? Tone.good : Tone.bad,
                    icon: _result!.ok ? Icons.check_circle_outline : Icons.error_outline,
                  ),
                ),
              ),
          ],
        ),
      ),
      actionsOverflowButtonSpacing: 4,
      actions: [
        TextButton(key: const Key('address_default'), onPressed: _useDefault, child: const Text('Use default')),
        OutlinedButton(
          key: const Key('address_test'),
          onPressed: _testing ? null : _test,
          child: _testing ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2)) : const Text('Test'),
        ),
        FilledButton(key: const Key('address_save'), onPressed: _save, child: const Text('Save')),
      ],
    );
  }
}
