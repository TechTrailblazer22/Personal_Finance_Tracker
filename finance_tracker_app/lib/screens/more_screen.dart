import 'package:flutter/material.dart';

import '../models/permission_state.dart';
import '../services/app_services.dart';
import '../services/finance_api.dart';
import '../ui/widgets.dart';
import 'activity_log_screen.dart';
import 'advanced_screen.dart';
import 'apps_screen.dart';
import 'bills_screen.dart';
import 'import_screen.dart';
import 'subscriptions_screen.dart';

/// Account, permissions, the other things the website can do, and the rarely needed settings.
class MoreScreen extends StatefulWidget {
  const MoreScreen({super.key, required this.onFixPermissions, this.onOpenTransactions});

  final VoidCallback onFixPermissions;

  /// Jump to Transactions on a month ('YYYY-MM'), used by "View in Transactions" after a bulk import.
  final void Function(String month)? onOpenTransactions;

  @override
  State<MoreScreen> createState() => _MoreScreenState();
}

class _MoreScreenState extends State<MoreScreen> {
  late Future<bool> _permissionsOk;
  AppServices? _services;
  bool _developer = false;
  int _aboutTaps = 0;

  /// Count credit cards when the bill is paid (true) or when the card is used (false). Null until the server answers.
  bool? _cardsAtPayment;
  bool _savingCards = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_services == null) {
      _services = ServicesScope.of(context);
      _permissionsOk = _checkPermissions();
      _loadCardSetting();
      _services!.dataVersion.addListener(_refreshPermissions);
      _services!.storage.isDeveloperMode().then((on) {
        if (mounted) setState(() => _developer = on);
      });
    }
  }

  @override
  void dispose() {
    _services?.dataVersion.removeListener(_refreshPermissions);
    super.dispose();
  }

  void _refreshPermissions() {
    if (!mounted) return;
    final next = _checkPermissions();
    setState(() {
      _permissionsOk = next;
    });
  }

  Future<bool> _checkPermissions() async {
    try {
      final sms = await _services!.permissions.status(AppPermission.sms);
      final access = await _services!.permissions.status(AppPermission.notificationAccess);
      return sms == PermStatus.granted && access == PermStatus.granted;
    } catch (_) {
      return false;
    }
  }

  Future<void> _loadCardSetting() async {
    try {
      final atPayment = await _services!.api.cardsAtPayment();
      if (mounted) setState(() => _cardsAtPayment = atPayment);
    } catch (_) {
      // offline: the switch stays disabled until the next visit
    }
  }

  Future<void> _setCardSetting(bool atPayment) async {
    if (_savingCards) return;
    setState(() => _savingCards = true);
    try {
      final saved = await _services!.api.setCardsAtPayment(atPayment);
      if (!mounted) return;
      setState(() => _cardsAtPayment = saved);
      _services!.notifyDataChanged(); // every total on Home and Transactions now means something else
      _toast(saved ? 'Credit cards now count when you pay the bill' : 'Credit cards now count when you use the card');
    } on ApiException catch (e) {
      _toast(e.message);
    } catch (_) {
      _toast('Something went wrong. Please try again.');
    } finally {
      if (mounted) setState(() => _savingCards = false);
    }
  }

  /// A longer period in one go. Day to day it is not needed: searching Transactions checks messages itself.
  Future<void> _openImportHistory() async {
    await Navigator.of(context).push(MaterialPageRoute<void>(
      builder: (ctx) => ImportScreen(
        onViewTransactions: (month) {
          Navigator.of(ctx).pop();
          widget.onOpenTransactions?.call(month);
        },
      ),
    ));
    if (mounted) _services!.notifyDataChanged();
  }

  void _push(Widget page) => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => page));

  void _toast(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _signOut() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Sign out?'),
        content: const Text('Payments captured while you are signed out are kept on this phone and sent when you sign in again.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(key: const Key('confirm_sign_out'), onPressed: () => Navigator.pop(ctx, true), child: const Text('Sign out')),
        ],
      ),
    );
    if (ok == true) await _services!.session.signOut();
  }

  Future<void> _clearSmsImports() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Remove imported SMS transactions?'),
        content: const Text(
          'This deletes every transaction that came from an SMS import, so you can import again with a clean slate. '
          'Live alerts, statements and entries you added yourself are not touched.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(key: const Key('confirm_clear'), onPressed: () => Navigator.pop(ctx, true), child: const Text('Remove')),
        ],
      ),
    );
    if (ok != true) return;
    try {
      final removed = await _services!.api.clearSmsImports();
      _services!.notifyDataChanged();
      _toast('Removed $removed imported transaction${removed == 1 ? '' : 's'}');
    } on ApiException catch (e) {
      _toast(e.message);
    } catch (_) {
      _toast('Something went wrong. Please try again.');
    }
  }

  void _about() => showAboutDialog(
        context: context,
        applicationName: 'Finance Tracker',
        children: const [
          Text('Captures your bank and UPI payments from SMS and notifications and shows where your money goes. '
              'Message text is screened on your phone; only payment messages are sent to your account.'),
        ],
      );

  /// Seven quick taps on the account picture unlock developer options. Clients never discover this.
  /// (A dialog would swallow the later taps with its backdrop, so the target must not open anything.)
  Future<void> _avatarTapped() async {
    if (_developer) return;
    if (++_aboutTaps < 7) return;
    _aboutTaps = 0;
    await _services!.storage.setDeveloperMode(true);
    if (!mounted) return;
    setState(() => _developer = true);
    _toast('Developer options unlocked');
  }

  Future<void> _openDashboard() async {
    final url = Uri.tryParse(await _services!.storage.getDashboardUrl());
    if (url != null && url.hasScheme) await _services!.openUrl(url);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final user = _services!.session.user;
    final initial = (user?.name.isNotEmpty ?? false) ? user!.name[0].toUpperCase() : '?';

    Widget tile(IconData icon, String title, {String? subtitle, Widget? trailing, required VoidCallback onTap, Key? key}) => ListTile(
          key: key,
          leading: Icon(icon),
          title: Text(title),
          subtitle: subtitle == null ? null : Text(subtitle),
          trailing: trailing ?? const Icon(Icons.chevron_right),
          onTap: onTap,
        );

    return Scaffold(
      appBar: AppBar(title: const Text('More')),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
        children: [
          SectionCard(
            child: Row(
              children: [
                GestureDetector(
                  key: const Key('account_avatar'),
                  onTap: _avatarTapped,
                  child: CircleAvatar(radius: 24, child: Text(initial, style: const TextStyle(fontWeight: FontWeight.w800))),
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(user?.name ?? '', style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700)),
                      Text(user?.email ?? '', style: theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
                    ],
                  ),
                ),
                OutlinedButton(key: const Key('sign_out'), onPressed: _signOut, child: const Text('Sign out')),
              ],
            ),
          ),
          const SizedBox(height: 16),
          SectionCard(
            title: 'Your money',
            padding: const EdgeInsets.fromLTRB(4, 16, 4, 4),
            child: Column(
              children: [
                tile(Icons.event_note_outlined, 'Bills', subtitle: 'Due dates and payments', onTap: () => _push(const BillsScreen()), key: const Key('open_bills')),
                tile(Icons.autorenew, 'Subscriptions', subtitle: 'Recurring charges and price rises', onTap: () => _push(const SubscriptionsScreen()), key: const Key('open_subscriptions')),
                SwitchListTile(
                  key: const Key('cards_at_payment'),
                  secondary: const Icon(Icons.credit_card_outlined),
                  title: const Text('Count credit cards when I pay the bill'),
                  subtitle: Text(
                    _cardsAtPayment == true
                        ? 'Card purchases are left out of your spending. The bank debit that pays the card bill counts in the month it happens.'
                        : 'Off: a card purchase counts on the day you make it, and the bill payment is not counted again.',
                  ),
                  value: _cardsAtPayment ?? false,
                  onChanged: _cardsAtPayment == null || _savingCards ? null : _setCardSetting,
                ),
              ],
            ),
          ),
          const SizedBox(height: 16),
          SectionCard(
            title: 'Capture',
            padding: const EdgeInsets.fromLTRB(4, 16, 4, 4),
            child: Column(
              children: [
                FutureBuilder<bool>(
                  future: _permissionsOk,
                  builder: (context, snap) {
                    final ok = snap.data;
                    return tile(
                      Icons.verified_user_outlined,
                      'Permissions',
                      subtitle: ok == null ? 'Checking…' : (ok ? 'SMS and notification access allowed' : 'Needs attention'),
                      trailing: ok == false ? const StatusPill('FIX', tone: Tone.warn) : const Icon(Icons.chevron_right),
                      onTap: widget.onFixPermissions,
                      key: const Key('open_permissions'),
                    );
                  },
                ),
                tile(Icons.account_balance_wallet_outlined, 'Payment apps', subtitle: 'Choose which apps are watched', onTap: () => _push(const AppsScreen()), key: const Key('open_apps')),
                tile(Icons.history, 'Activity', subtitle: 'What the phone captured and sent', onTap: () => _push(const ActivityLogScreen()), key: const Key('open_activity')),
              ],
            ),
          ),
          const SizedBox(height: 16),
          SectionCard(
            title: 'Data',
            padding: const EdgeInsets.fromLTRB(4, 16, 4, 4),
            child: Column(
              children: [
                tile(
                  Icons.history_toggle_off,
                  'Import message history',
                  subtitle: 'Optional: read a longer period of messages in one go',
                  onTap: _openImportHistory,
                  key: const Key('open_import_history'),
                ),
                tile(Icons.delete_sweep_outlined, 'Remove imported SMS transactions', subtitle: 'Start an import again from scratch', onTap: _clearSmsImports, key: const Key('clear_sms')),
                tile(Icons.open_in_new, 'Open dashboard in browser', onTap: _openDashboard, key: const Key('open_dashboard_more')),
              ],
            ),
          ),
          const SizedBox(height: 16),
          SectionCard(
            padding: const EdgeInsets.fromLTRB(4, 4, 4, 4),
            child: Column(
              children: [
                if (_developer)
                  tile(Icons.tune, 'Developer options', subtitle: 'Server, test tools', onTap: () => _push(const AdvancedScreen()), key: const Key('open_advanced')),
                tile(
                  Icons.info_outline,
                  'About',
                  onTap: _about,
                  key: const Key('open_about'),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
