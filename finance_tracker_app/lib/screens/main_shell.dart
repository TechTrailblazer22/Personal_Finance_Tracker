import 'package:flutter/material.dart';

import '../services/app_services.dart';
import 'home_screen.dart';
import 'import_screen.dart';
import 'more_screen.dart';
import 'onboarding_screen.dart';
import 'transactions_screen.dart';

/// The signed-in app: four tabs, each built the first time it is opened.
class MainShell extends StatefulWidget {
  const MainShell({super.key});

  @override
  State<MainShell> createState() => _MainShellState();
}

class _MainShellState extends State<MainShell> {
  static const _home = 0, _transactions = 1, _import = 2, _more = 3;

  int _index = _home;
  final Set<int> _visited = {_home};

  // Opening Transactions "on a month" from elsewhere: the request counter lets the tab react even
  // when the same month is requested twice.
  String? _month;
  int _monthRequest = 0;

  void _select(int index) => setState(() {
        _index = index;
        _visited.add(index);
      });

  void _openTransactions({String? month}) {
    if (month != null) {
      _month = month;
      _monthRequest++;
    }
    _select(_transactions);
  }

  Future<void> _openPermissions() async {
    final services = ServicesScope.of(context);
    await Navigator.of(context).push(MaterialPageRoute<void>(
      builder: (ctx) => OnboardingScreen(allowSkip: false, onFinished: () => Navigator.of(ctx).pop()),
    ));
    services.notifyDataChanged(); // Home re-checks its status line
  }

  Widget _page(int index) {
    if (!_visited.contains(index)) return const SizedBox.shrink();
    return switch (index) {
      _home => HomeScreen(
          onOpenTransactions: _openTransactions,
          onOpenImport: () => _select(_import),
          onFixPermissions: _openPermissions,
        ),
      _transactions => TransactionsScreen(initialMonth: _month, monthRequest: _monthRequest),
      _import => ImportScreen(onViewTransactions: (month) => _openTransactions(month: month)),
      _more => MoreScreen(onFixPermissions: _openPermissions),
      _ => const SizedBox.shrink(),
    };
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: IndexedStack(index: _index, children: [for (var i = 0; i < 4; i++) _page(i)]),
      bottomNavigationBar: NavigationBar(
        selectedIndex: _index,
        onDestinationSelected: _select,
        destinations: const [
          NavigationDestination(icon: Icon(Icons.home_outlined), selectedIcon: Icon(Icons.home), label: 'Home'),
          NavigationDestination(icon: Icon(Icons.receipt_long_outlined), selectedIcon: Icon(Icons.receipt_long), label: 'Transactions'),
          NavigationDestination(icon: Icon(Icons.sms_outlined), selectedIcon: Icon(Icons.sms), label: 'Import'),
          NavigationDestination(icon: Icon(Icons.menu), selectedIcon: Icon(Icons.menu_open), label: 'More'),
        ],
      ),
    );
  }
}
