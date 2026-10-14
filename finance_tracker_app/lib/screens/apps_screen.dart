import 'package:flutter/material.dart';
import '../models/app_entry.dart';
import '../services/storage_service.dart';

class AppsScreen extends StatefulWidget {
  const AppsScreen({super.key});

  @override
  State<AppsScreen> createState() => _AppsScreenState();
}

class _AppsScreenState extends State<AppsScreen> {
  final _storageService = StorageService();
  List<AppEntry> _apps = [];
  String _searchQuery = '';
  bool _isLoading = true;

  @override
  void initState() {
    super.initState();
    _loadApps();
  }

  Future<void> _loadApps() async {
    setState(() => _isLoading = true);
    final list = await _storageService.loadAppList();
    setState(() {
      _apps = list;
      _isLoading = false;
    });
  }

  Future<void> _toggleApp(int index, bool value) async {
    setState(() {
      _apps[index].isEnabled = value;
    });
    await _storageService.saveAppList(_apps);
  }

  Future<void> _addCustomApp() async {
    final pkgController = TextEditingController();
    final nameController = TextEditingController();

    await showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Add Payment App'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: nameController,
              decoration: const InputDecoration(
                labelText: 'App Name (e.g. Jupiter, Fi)',
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: pkgController,
              decoration: const InputDecoration(
                labelText: 'Package Name',
                hintText: 'com.example.bankingapp',
                border: OutlineInputBorder(),
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('CANCEL'),
          ),
          ElevatedButton(
            onPressed: () async {
              final pkg = pkgController.text.trim();
              final name = nameController.text.trim();
              if (pkg.isNotEmpty && name.isNotEmpty) {
                final newEntry = AppEntry(
                  packageName: pkg,
                  displayName: name,
                  category: 'Custom',
                  isEnabled: true,
                  isCustom: true,
                );
                setState(() {
                  _apps.add(newEntry);
                });
                await _storageService.saveAppList(_apps);
                if (ctx.mounted) Navigator.pop(ctx);
              }
            },
            child: const Text('ADD'),
          ),
        ],
      ),
    );
  }

  Future<void> _resetToDefaults() async {
    final defaults = AppEntry.getDefaultApps();
    setState(() {
      _apps = defaults;
    });
    await _storageService.saveAppList(_apps);
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('Reset to default allowlist')),
    );
  }

  @override
  Widget build(BuildContext context) {
    final filtered = _apps.where((app) {
      final q = _searchQuery.toLowerCase();
      return app.displayName.toLowerCase().contains(q) ||
          app.packageName.toLowerCase().contains(q);
    }).toList();

    return Scaffold(
      appBar: AppBar(
        title: const Text('Allowed Payment Apps'),
        actions: [
          IconButton(
            icon: const Icon(Icons.add),
            tooltip: 'Add Custom App',
            onPressed: _addCustomApp,
          ),
          IconButton(
            icon: const Icon(Icons.refresh),
            tooltip: 'Reset Defaults',
            onPressed: _resetToDefaults,
          ),
        ],
      ),
      body: _isLoading
          ? const Center(child: CircularProgressIndicator())
          : Column(
              children: [
                // Privacy Banner
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
                  color: Colors.teal[50],
                  child: Row(
                    children: [
                      Icon(Icons.security, size: 20, color: Colors.teal[800]),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          'Filtered on this device. Untoggled apps are completely ignored.',
                          style: TextStyle(
                            fontSize: 12,
                            color: Colors.teal[900],
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),

                // Search Bar
                Padding(
                  padding: const EdgeInsets.all(12),
                  child: TextField(
                    decoration: InputDecoration(
                      hintText: 'Search allowed apps...',
                      prefixIcon: const Icon(Icons.search),
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(10),
                      ),
                      isDense: true,
                    ),
                    onChanged: (val) => setState(() => _searchQuery = val),
                  ),
                ),

                // List of Apps
                Expanded(
                  child: ListView.separated(
                    itemCount: filtered.length,
                    separatorBuilder: (_, __) => const Divider(height: 1),
                    itemBuilder: (context, idx) {
                      final app = filtered[idx];
                      final origIdx = _apps.indexOf(app);

                      return SwitchListTile(
                        value: app.isEnabled,
                        title: Text(
                          app.displayName,
                          style: const TextStyle(fontWeight: FontWeight.bold),
                        ),
                        subtitle: Text(
                          app.packageName,
                          style: TextStyle(fontSize: 12, color: Colors.grey[600]),
                        ),
                        secondary: CircleAvatar(
                          backgroundColor: app.isEnabled ? Colors.teal[100] : Colors.grey[200],
                          child: Icon(
                            app.category == 'UPI'
                                ? Icons.account_balance_wallet
                                : app.category == 'Cards'
                                    ? Icons.credit_card
                                    : Icons.account_balance,
                            color: app.isEnabled ? Colors.teal[800] : Colors.grey,
                            size: 20,
                          ),
                        ),
                        onChanged: (val) => _toggleApp(origIdx, val),
                      );
                    },
                  ),
                ),
              ],
            ),
    );
  }
}
