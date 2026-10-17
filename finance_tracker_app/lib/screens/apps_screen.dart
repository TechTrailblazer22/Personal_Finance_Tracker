import 'package:flutter/material.dart';

import '../models/app_entry.dart';
import '../services/app_services.dart';
import '../services/storage_service.dart';
import '../ui/widgets.dart';

/// Which apps' payment notifications are watched. Everything else on the phone is ignored.
class AppsScreen extends StatefulWidget {
  const AppsScreen({super.key, this.storage});

  /// Injected by tests; defaults to the app's storage.
  final StorageService? storage;

  @override
  State<AppsScreen> createState() => _AppsScreenState();
}

class _AppsScreenState extends State<AppsScreen> {
  StorageService? _storage;
  List<AppEntry> _apps = [];
  String _query = '';
  bool _loading = true;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_storage == null) {
      _storage = widget.storage ?? ServicesScope.maybeOf(context)?.storage ?? StorageService();
      _load();
    }
  }

  Future<void> _load() async {
    final list = await _storage!.loadAppList();
    if (!mounted) return;
    setState(() {
      _apps = list;
      _loading = false;
    });
  }

  Future<void> _toggle(AppEntry app, bool value) async {
    setState(() => app.isEnabled = value);
    await _storage!.saveAppList(_apps);
  }

  Future<void> _addCustom() async {
    final name = TextEditingController();
    final package = TextEditingController();
    final added = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Add a payment app'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(key: const Key('custom_name'), controller: name, decoration: const InputDecoration(labelText: 'App name (e.g. Jupiter)')),
            const SizedBox(height: 12),
            TextField(
              key: const Key('custom_package'),
              controller: package,
              autocorrect: false,
              decoration: const InputDecoration(labelText: 'Package name', hintText: 'com.example.bankingapp', helperText: 'Found on the app\'s Play Store page address'),
            ),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(
            key: const Key('custom_add'),
            onPressed: () {
              if (name.text.trim().isNotEmpty && package.text.trim().isNotEmpty) Navigator.pop(ctx, true);
            },
            child: const Text('Add'),
          ),
        ],
      ),
    );
    if (added != true) return;
    setState(() => _apps.add(AppEntry(
          packageName: package.text.trim(),
          displayName: name.text.trim(),
          category: 'Custom',
          isEnabled: true,
          isCustom: true,
        )));
    await _storage!.saveAppList(_apps);
  }

  Future<void> _reset() async {
    setState(() => _apps = AppEntry.getDefaultApps());
    await _storage!.saveAppList(_apps);
    if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Back to the default list')));
  }

  IconData _icon(String category) => switch (category) {
        'UPI' => Icons.account_balance_wallet_outlined,
        'Cards' => Icons.credit_card,
        _ => Icons.account_balance_outlined,
      };

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final shown = _apps.where((a) {
      final q = _query.toLowerCase();
      return a.displayName.toLowerCase().contains(q) || a.packageName.toLowerCase().contains(q);
    }).toList();

    return Scaffold(
      appBar: AppBar(
        title: const Text('Payment apps'),
        actions: [
          IconButton(key: const Key('add_custom_app'), icon: const Icon(Icons.add), tooltip: 'Add an app', onPressed: _addCustom),
          IconButton(key: const Key('reset_apps'), icon: const Icon(Icons.restart_alt), tooltip: 'Back to default list', onPressed: _reset),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : Column(
              children: [
                const Padding(
                  padding: EdgeInsets.fromLTRB(16, 4, 16, 8),
                  child: InfoBanner(
                    icon: Icons.security,
                    message: 'Payment alerts are read only from the apps switched on here. Notifications from every other app are ignored on your phone.',
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
                  child: TextField(
                    key: const Key('apps_search'),
                    decoration: const InputDecoration(hintText: 'Search apps', prefixIcon: Icon(Icons.search)),
                    onChanged: (v) => setState(() => _query = v),
                  ),
                ),
                Expanded(
                  child: shown.isEmpty
                      ? const EmptyState(icon: Icons.search_off, title: 'No apps match')
                      : ListView.separated(
                          itemCount: shown.length,
                          separatorBuilder: (_, __) => const Divider(height: 1),
                          itemBuilder: (context, i) {
                            final app = shown[i];
                            return SwitchListTile(
                              key: Key('app_${app.packageName}'),
                              value: app.isEnabled,
                              title: Text(app.displayName, style: const TextStyle(fontWeight: FontWeight.w600)),
                              subtitle: Text(app.packageName, style: theme.textTheme.bodySmall),
                              secondary: CircleAvatar(
                                backgroundColor: app.isEnabled ? theme.colorScheme.primaryContainer : theme.colorScheme.surfaceContainerHighest,
                                child: Icon(
                                  _icon(app.category),
                                  size: 20,
                                  color: app.isEnabled ? theme.colorScheme.onPrimaryContainer : theme.colorScheme.onSurfaceVariant,
                                ),
                              ),
                              onChanged: (v) => _toggle(app, v),
                            );
                          },
                        ),
                ),
              ],
            ),
    );
  }
}
