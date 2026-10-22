import 'dart:async';

import 'package:finance_tracker_app/controllers/home_controller.dart' show LoadStatus;
import 'package:finance_tracker_app/controllers/sms_import_controller.dart';
import 'package:finance_tracker_app/controllers/transactions_controller.dart';
import 'package:finance_tracker_app/models/permission_state.dart';
import 'package:finance_tracker_app/models/search_filters.dart';
import 'package:finance_tracker_app/models/sms_time_window.dart';
import 'package:finance_tracker_app/screens/transactions_screen.dart';
import 'package:finance_tracker_app/services/api_client.dart';
import 'package:finance_tracker_app/services/app_services.dart';
import 'package:finance_tracker_app/services/sms_reader.dart';
import 'package:finance_tracker_app/services/sms_sync_ledger.dart';
import 'package:finance_tracker_app/services/transaction_sync.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fake_permission_gateway.dart';
import 'test_support.dart';

// Searching must bring in new transactions by itself: no import button, no extra step.

DateTime now = DateTime(2026, 10, 18, 12);
final delivered = DateTime(2026, 9, 5, 14, 32).millisecondsSinceEpoch;

RawSms payment(int i) => RawSms(sender: 'VM-HDFCBK-S', body: 'Rs $i.00 debited from A/c XX1234 to Shop $i. UPI Ref 4123456789$i.', date: delivered);

/// A phone whose inbox holds [inbox]; each upload is "the server" saving what it receives.
class Rig {
  Rig({List<RawSms>? inbox, FakePermissionGateway? perms, FakeFinanceApi? api, SmsReader? customReader}) {
    resetStorage(secure: signedInSecure(), prefs: signedInPrefs());
    this.api = api ?? FakeFinanceApi();
    reader = FakeSmsReader(inbox ?? [payment(1)]);
    gateway = perms ?? FakePermissionGateway(current: {AppPermission.sms: PermStatus.granted});
    uploads = FakeUploads(buildServices().storage, responder: (batch, call) {
      uploadedBodies.addAll(batch.map((m) => m['body'].toString()));
      return respond(batch, call);
    });
    services = buildServices(
      api: this.api,
      smsReader: customReader ?? reader,
      uploads: uploads,
      permissions: gateway,
      syncFactory: (s) => TransactionSyncService(
        s,
        importer: SmsImportController(s, retryDelay: (_) async {}),
        ledger: SmsSyncLedger(clock: () => now),
        clock: () => now,
      ),
    );
  }

  late final FakeFinanceApi api;
  late final FakeSmsReader reader;
  late final FakePermissionGateway gateway;
  late final FakeUploads uploads;
  late final AppServices services;
  final List<String> uploadedBodies = [];

  /// Default server: saves one new transaction per upload, as the real one does for a new payment.
  ApiResponse Function(List<Map<String, dynamic>> batch, int call) respond = (batch, call) => importOk();

  void serverSaves(TxnItemSpec spec) {
    respond = (batch, call) {
      if (!api.txns.any((t) => t.id == spec.id)) {
        api.txns.add(txn(spec.id, spec.merchant, spec.amount, date: spec.date));
        return importOk(
          imported: 1,
          summary: {'total_credit': 0, 'total_debit': spec.amount, 'credit_count': 0, 'debit_count': 1},
          items: [
            {'id': spec.id, 'date': spec.date, 'time': '14:32', 'amount': spec.amount, 'type': 'debit', 'merchant': spec.merchant, 'category': 'Other'},
          ],
        );
      }
      return importOk(duplicates: 1);
    };
  }

  TransactionsController controller() => TransactionsController(services, initialMonth: '2026-10', clock: () => now);
}

class TxnItemSpec {
  const TxnItemSpec(this.id, this.merchant, this.amount, this.date);
  final int id;
  final String merchant;
  final double amount;
  final String date;
}

const sepSearch = SearchFilters(dateMode: DateMode.month, month: 9, year: 2026);

Future<void> settle() async {
  for (var i = 0; i < 6; i++) {
    await pumpEventQueue();
  }
}

void main() {
  setUp(() => now = DateTime(2026, 10, 18, 12));

  group('a search brings in new transactions by itself', () {
    test('the saved results show immediately, then the newly found ones join them', () async {
      final rig = Rig()..serverSaves(const TxnItemSpec(50, 'Shop 1', 100, '2026-09-05'));
      final c = rig.controller();
      await c.refresh();

      c.applyFilters(sepSearch);
      await settle();

      expect(rig.reader.reads, 1);
      expect(c.syncPhase, SyncPhase.done);
      expect(c.syncAdded, 1);
      expect(c.items.map((t) => t.merchant), ['Shop 1']); // appeared without any further action
      expect(c.summary.debit, 100);
      expect(c.total, 1);
    });

    test('it scans exactly the messages the search is about', () async {
      final rig = Rig();
      final c = rig.controller();
      await c.refresh();

      c.applyFilters(sepSearch);
      await settle();
      expect(rig.reader.lastWindow!.start, DateTime(2026, 9, 1));
      expect(rig.reader.lastWindow!.end, DateTime(2026, 10, 1));

      c.applyFilters(const SearchFilters(dateMode: DateMode.last1));
      await settle();
      expect(rig.reader.lastWindow!.start, DateTime(2026, 9, 18));
      expect(rig.reader.lastWindow!.end, DateTime(2026, 10, 19)); // through today

      c.applyFilters(const SearchFilters(dateMode: DateMode.range, from: '2026-08-10', to: '2026-08-20'));
      await settle();
      expect(rig.reader.lastWindow!.start, DateTime(2026, 8, 10));
      expect(rig.reader.lastWindow!.end, DateTime(2026, 8, 21));
    });

    test('other screens are told when something new arrived (Home KPIs refresh)', () async {
      final rig = Rig()..serverSaves(const TxnItemSpec(50, 'Shop 1', 100, '2026-09-05'));
      final c = rig.controller();
      await c.refresh();
      var bumps = 0;
      rig.services.dataVersion.addListener(() => bumps++);

      c.applyFilters(sepSearch);
      await settle();
      expect(bumps, 1);
    });

    test('nothing new means no notification and no banner', () async {
      final rig = Rig(); // the server answers "already have it"
      final c = rig.controller();
      await c.refresh();
      var bumps = 0;
      rig.services.dataVersion.addListener(() => bumps++);

      c.applyFilters(sepSearch);
      await settle();
      expect((c.syncPhase, c.syncAdded, bumps), (SyncPhase.done, 0, 0));
    });

    test('new bills found in reminders also refresh the other screens', () async {
      final rig = Rig();
      rig.respond = (batch, call) {
        final ok = importOk();
        ok.data!['bills'] = {'found': 1, 'new': 1};
        return ok;
      };
      final c = rig.controller();
      await c.refresh();
      var bumps = 0;
      rig.services.dataVersion.addListener(() => bumps++);

      c.applyFilters(sepSearch);
      await settle();
      expect(bumps, 1);
      expect(c.syncAdded, 1);
    });

    test('an empty inbox is a complete answer, not an error', () async {
      final rig = Rig(inbox: []);
      final c = rig.controller();
      await c.refresh();
      c.applyFilters(sepSearch);
      await settle();
      expect((c.syncPhase, c.syncMessage), (SyncPhase.done, null));
    });
  });

  group('repeated searches do not repeat the work', () {
    test('a past month is synced once and never again', () async {
      final rig = Rig();
      final c = rig.controller();
      await c.refresh();

      c.applyFilters(sepSearch);
      await settle();
      c.applyFilters(const SearchFilters(merchant: 'x'));
      await settle();
      c.applyFilters(sepSearch);
      await settle();
      now = now.add(const Duration(days: 20));
      c.applyFilters(sepSearch);
      await settle();

      expect(rig.reader.reads, 2); // September once; the merchant search covers all time, a different window
      expect(rig.uploadedBodies.where((b) => b.contains('Shop 1')).length, 2);
    });

    test('a window that includes today is re-synced only when it has been a while, and only from where it left off', () async {
      final rig = Rig();
      final c = rig.controller();
      await c.refresh();
      const last1 = SearchFilters(dateMode: DateMode.last1);

      c.applyFilters(last1);
      await settle();
      expect(rig.reader.reads, 1);

      now = now.add(const Duration(minutes: 2)); // too soon
      c.applyFilters(last1);
      await settle();
      expect(rig.reader.reads, 1);

      now = now.add(const Duration(hours: 3));
      c.applyFilters(last1);
      await settle();
      expect(rig.reader.reads, 2);
      // from a day before the previous sync, not from the start of the window
      expect(rig.reader.lastWindow!.start, DateTime(2026, 10, 18, 12).subtract(const Duration(days: 1)));
    });

    test('a failed sync is not remembered, so the next search tries again', () async {
      final rig = Rig();
      rig.respond = (batch, call) => importFailed('down', network: true);
      final c = rig.controller();
      await c.refresh();
      c.applyFilters(sepSearch);
      await settle();
      expect(c.syncPhase, SyncPhase.failed);

      rig.respond = (batch, call) => importOk();
      c.applyFilters(sepSearch);
      await settle();
      expect(c.syncPhase, SyncPhase.done);
      expect(rig.reader.reads, 2);
    });

    test('two accounts on one phone never skip each other\'s first sync', () async {
      final rig = Rig();
      final ledger = SmsSyncLedger(clock: () => now);
      final w = SmsTimeWindow.month(2026, 9);
      await ledger.markSynced('local|a@example.com', w, now);
      expect(await ledger.plan('local|a@example.com', w), isNull);
      expect(await ledger.plan('local|b@example.com', w), isNotNull);
      expect(rig.reader.reads, 0);
    });
  });

  group('when the server loses its data', () {
    test('a past month that was synced is uploaded again after the server was recreated', () async {
      final rig = Rig()..serverSaves(const TxnItemSpec(50, 'Shop 1', 100, '2026-09-05'));
      final c = rig.controller();
      await c.refresh();

      c.applyFilters(sepSearch);
      await settle();
      expect(rig.reader.reads, 1);

      now = now.add(const Duration(hours: 2));
      c.applyFilters(const SearchFilters()); // something else
      await settle();
      c.applyFilters(sepSearch); // September again: it is closed, so normally nothing is read
      await settle();
      final readsWithSameServer = rig.reader.reads;
      expect(rig.api.txns.length, 1);

      // The host lost its database: a new id, and the earlier rows are gone
      rig.api.serverInstance = 'db-2';
      rig.api.txns.clear();
      now = now.add(const Duration(hours: 2));
      c.applyFilters(const SearchFilters(dateMode: DateMode.last1)); // changes the query so it searches again
      await settle();
      c.applyFilters(sepSearch);
      await settle();

      expect(rig.reader.reads, greaterThan(readsWithSameServer)); // read again, despite being a closed month
      expect(rig.api.txns.map((t) => t.merchant), ['Shop 1']); // and the data is back
    });

    test('the first time the server id is seen nothing is thrown away', () async {
      final rig = Rig()..serverSaves(const TxnItemSpec(50, 'Shop 1', 100, '2026-09-05'));
      final c = rig.controller();
      await c.refresh();
      c.applyFilters(sepSearch);
      await settle();
      now = now.add(const Duration(hours: 1));
      c.applyFilters(sepSearch);
      await settle();
      expect(rig.reader.reads, 1); // the closed month was not scanned a second time
    });

    test('an unreachable server does not stop the sync from running', () async {
      final rig = Rig()..serverSaves(const TxnItemSpec(50, 'Shop 1', 100, '2026-09-05'));
      rig.api.failCalls.add('instanceId');
      final c = rig.controller();
      await c.refresh();
      c.applyFilters(sepSearch);
      await settle();
      expect(rig.api.txns.length, 1);
    });
  });

  group('a long sync shows results as it goes', () {
    test('open screens are told about new transactions during the sync, not only at the end', () async {
      final inbox = [for (var i = 1; i <= 30; i++) payment(i)];
      final rig = Rig(inbox: inbox);
      var n = 0;
      rig.respond = (batch, call) {
        n++;
        final id = 1000 + n;
        rig.api.txns.add(txn(id, 'Shop $n', 10.0 * n, date: '2026-09-05'));
        now = now.add(const Duration(seconds: 10)); // each batch takes a while
        return importOk(imported: 1, summary: {'total_credit': 0, 'total_debit': 10.0 * n, 'credit_count': 0, 'debit_count': 1});
      };
      rig.services.sync; // create
      var announcements = 0;
      rig.services.dataVersion.addListener(() => announcements++);

      final tiny = SmsImportController(rig.services, batchSize: 5, minBatchSize: 5, retryDelay: (_) async {});
      final sync = TransactionSyncService(rig.services, importer: tiny, ledger: SmsSyncLedger(clock: () => now), clock: () => now);
      await sync.sync(SmsTimeWindow.preset(SmsWindowKind.allTime));
      expect(announcements, greaterThan(1)); // several times during the run, plus the end
    });
  });

  group('clearing the screen and searching again', () {
    test('re-importing what was already imported creates no duplicates and refills the list', () async {
      final rig = Rig()..serverSaves(const TxnItemSpec(50, 'Shop 1', 100, '2026-10-05'));
      final c = rig.controller();
      await c.refresh();

      c.applyFilters(const SearchFilters(dateMode: DateMode.last1));
      await settle();
      expect(rig.api.txns.length, 1);
      expect(c.items.length, 1);

      c.clearResults();
      expect(c.items, isEmpty);
      expect(c.cleared, isTrue);
      expect(rig.api.txns.length, 1); // clearing deleted nothing

      now = now.add(const Duration(minutes: 30)); // long enough for the window to be synced again
      final uploadsBefore = rig.uploadedBodies.length;
      c.applyFilters(const SearchFilters(dateMode: DateMode.last1));
      await settle();

      expect(rig.uploadedBodies.length, greaterThan(uploadsBefore)); // it did fetch the messages again
      expect(rig.api.txns.length, 1); // the server recognised them
      expect(c.cleared, isFalse);
      expect(c.items.map((t) => t.merchant), ['Shop 1']);
    });

    test('a sync that finishes while the screen is cleared does not refill it', () async {
      final slow = _SlowReader([payment(1)]);
      final rig = Rig(customReader: slow)..serverSaves(const TxnItemSpec(50, 'Shop 1', 100, '2026-10-05'));
      final c = rig.controller();
      await c.refresh();

      c.applyFilters(const SearchFilters(dateMode: DateMode.last1));
      await pumpEventQueue();
      c.clearResults();
      slow.release();
      await settle();

      expect(rig.api.txns.length, 1); // the sync did its work in the background
      expect(c.items, isEmpty); // but the screen stays as the user left it
      expect(c.cleared, isTrue);
    });

    test('clear drops an answer that was still on its way', () async {
      final rig = Rig();
      rig.api.delay = (call) => call == 'transactions' ? const Duration(milliseconds: 50) : Duration.zero;
      final c = rig.controller();
      final loading = c.refresh();
      c.clearResults();
      await loading;
      await settle();
      expect(c.items, isEmpty);
      expect(c.total, 0);
    });
  });

  group('overlapping searches', () {
    test('one sync at a time; searches made meanwhile fold into one follow-up for the latest search', () async {
      final slow = _SlowReader([payment(1)]);
      final rig = Rig(customReader: slow);
      final c = rig.controller();
      await c.refresh();

      c.applyFilters(sepSearch); // starts, then waits inside the reader
      await pumpEventQueue();
      expect(c.syncing, isTrue);
      c.applyFilters(SearchFilters.forMonth('2026-08')); // meanwhile...
      c.applyFilters(SearchFilters.forMonth('2026-07')); // ...and again: only the last one matters
      await pumpEventQueue();
      expect(slow.started.length, 1); // nothing ran in parallel

      slow.release();
      await settle();
      slow.release();
      await settle();

      expect(slow.maxConcurrent, 1);
      expect(slow.started.map((w) => w.start!.month), [9, 7]); // September, then the latest (July); August folded away
      expect(c.syncPhase, SyncPhase.done);
    });

    test('the list always shows the latest search, even if an older sync finishes later', () async {
      final rig = Rig()..serverSaves(const TxnItemSpec(50, 'Shop 1', 100, '2026-09-05'));
      rig.api.txns.add(txn(1, 'August thing', 5, date: '2026-08-02'));
      final c = rig.controller();
      await c.refresh();

      c.applyFilters(sepSearch);
      c.applyFilters(SearchFilters.forMonth('2026-08'));
      await settle();
      await settle();

      expect(c.query.month, '2026-08');
      expect(c.items.map((t) => t.merchant), ['August thing']);
    });
  });

  group('when the messages cannot be checked', () {
    test('SMS access off: say so, keep the saved results, and never pop a dialog by itself', () async {
      final rig = Rig(perms: FakePermissionGateway());
      rig.api.txns.add(txn(1, 'Saved shop', 10, date: '2026-09-05'));
      final c = rig.controller();
      await c.refresh();

      c.applyFilters(sepSearch);
      await settle();

      expect(c.syncPhase, SyncPhase.unavailable);
      expect(c.syncNeedsPermission, isTrue);
      expect(c.syncMessage, contains('SMS access is off'));
      expect(rig.gateway.requested, isEmpty);
      expect(c.items.map((t) => t.merchant), ['Saved shop']);
      expect(c.status, LoadStatus.ready);
    });

    test('tapping Allow asks once, then syncs', () async {
      final rig = Rig(perms: FakePermissionGateway())..serverSaves(const TxnItemSpec(50, 'Shop 1', 100, '2026-09-05'));
      final c = rig.controller();
      await c.refresh();
      c.applyFilters(sepSearch);
      await settle();
      expect(c.syncNeedsPermission, isTrue);

      await c.syncNow(askPermission: true);
      await settle();
      expect(rig.gateway.requested, [AppPermission.sms]);
      expect(c.syncPhase, SyncPhase.done);
      expect(c.items.map((t) => t.merchant), ['Shop 1']);
    });

    test('Android blocking SMS (restricted settings) points at App Info', () async {
      final rig = Rig(perms: FakePermissionGateway(onRequest: {AppPermission.sms: PermStatus.blocked}));
      final c = rig.controller();
      await c.refresh();
      await c.syncNow(askPermission: true);
      expect(c.syncPermissionBlocked, isTrue);
      expect(c.syncMessage, contains('blocking'));
      await c.openAppInfo();
      expect(rig.gateway.appInfoOpened, 1);
    });

    test('server trouble: explained, saved results stay, retry works and does not duplicate', () async {
      final rig = Rig(inbox: [payment(1), payment(2)]);
      rig.api.txns.add(txn(1, 'Saved shop', 10, date: '2026-09-05'));
      rig.respond = (batch, call) => importFailed('down', network: true);
      final c = rig.controller();
      await c.refresh();

      c.applyFilters(sepSearch);
      await settle();
      expect(c.syncPhase, SyncPhase.failed);
      expect(c.syncMessage, isNotEmpty);
      expect(c.items.map((t) => t.merchant), ['Saved shop']);

      rig.respond = (batch, call) => importOk(duplicates: batch.length);
      await c.syncNow();
      await settle();
      expect(c.syncPhase, SyncPhase.done);
      expect(c.items.length, 1);
    });

    test('an expired session is reported, not retried forever', () async {
      final rig = Rig();
      rig.respond = (batch, call) => importFailed('401', auth: true);
      final c = rig.controller();
      await c.refresh();
      c.applyFilters(sepSearch);
      await settle();
      expect(c.syncPhase, SyncPhase.failed);
      expect(rig.uploads.batches.length + rig.uploadedBodies.length, lessThan(5));
    });
  });

  group('SmsSyncLedger', () {
    test('first time: scan the whole window; past windows are then done; open windows resume from a day before', () async {
      resetStorage();
      final l = SmsSyncLedger(clock: () => now);
      final past = SmsTimeWindow.month(2026, 9);
      final open = SmsTimeWindow.month(2026, 10);

      expect((await l.plan('a', past))!.sinceMs, past.sinceMs);
      await l.markSynced('a', past, now);
      expect(await l.plan('a', past), isNull);

      await l.markSynced('a', open, DateTime(2026, 10, 10, 9));
      final again = await l.plan('a', open);
      expect(again!.start, DateTime(2026, 10, 9, 9));
      expect(again.end, open.end);
    });

    test('an open-ended search resumes with no upper bound', () async {
      resetStorage();
      final l = SmsSyncLedger(clock: () => now);
      final all = SmsTimeWindow.preset(SmsWindowKind.allTime);
      await l.markSynced('a', all, DateTime(2026, 10, 1));
      final next = await l.plan('a', all);
      expect(next!.start, DateTime(2026, 9, 30));
      expect(next.end, isNull);
    });

    test('never reaches back before the window the user asked for', () async {
      resetStorage();
      final l = SmsSyncLedger(clock: () => now);
      final w = SmsTimeWindow.between(DateTime(2026, 10, 10), DateTime(2026, 10, 19));
      await l.markSynced('a', w, DateTime(2026, 10, 10, 8));
      expect((await l.plan('a', w))!.start, DateTime(2026, 10, 10));
    });

    test('is remembered across restarts and survives junk in storage', () async {
      resetStorage();
      final w = SmsTimeWindow.month(2026, 9);
      await SmsSyncLedger(clock: () => now).markSynced('a', w, now);
      expect(await SmsSyncLedger(clock: () => now).plan('a', w), isNull);

      resetStorage(prefs: {'finance_tracker_sms_sync_ledger': 'not json'});
      expect(await SmsSyncLedger(clock: () => now).plan('a', w), isNotNull);
    });

    test('keeps only the most recent entries', () async {
      resetStorage();
      final l = SmsSyncLedger(clock: () => now);
      for (var i = 0; i < 70; i++) {
        await l.markSynced('a', SmsTimeWindow.between(DateTime(2020, 1, 1 + i), DateTime(2020, 1, 2 + i)), DateTime(2026, 1, 1).add(Duration(minutes: i)));
      }
      final oldest = SmsTimeWindow.between(DateTime(2020, 1, 1), DateTime(2020, 1, 2));
      final newest = SmsTimeWindow.between(DateTime(2020, 1, 70), DateTime(2020, 1, 71));
      expect(await l.plan('a', oldest), isNotNull); // forgotten, so it would be scanned again
      expect(await l.plan('a', newest), isNull);
    });
  });

  group('window for a search', () {
    test('matches the boundaries of the search itself', () {
      final today = DateTime(2026, 10, 18);
      final all = SearchFilters.none.smsWindow(today);
      expect([all.start, all.end], [null, null]);

      final month = const SearchFilters(dateMode: DateMode.month, month: 2, year: 2024).smsWindow(today);
      expect([month.start, month.end], [DateTime(2024, 2, 1), DateTime(2024, 3, 1)]);

      final two = const SearchFilters(dateMode: DateMode.last2).smsWindow(today);
      expect([two.start, two.end], [DateTime(2026, 8, 18), DateTime(2026, 10, 19)]);

      final openStart = const SearchFilters(dateMode: DateMode.range, to: '2026-09-30').smsWindow(today);
      expect([openStart.start, openStart.end], [null, DateTime(2026, 10, 1)]);
      final openEnd = const SearchFilters(dateMode: DateMode.range, from: '2026-09-01').smsWindow(today);
      expect([openEnd.start, openEnd.end], [DateTime(2026, 9, 1), null]);
      expect(openEnd.label, 'since 1 Sep 2026');
    });
  });

  group('on screen', () {
    Future<Rig> pump(WidgetTester tester, Rig rig) async {
      tester.view.physicalSize = const Size(1080, 2400);
      tester.view.devicePixelRatio = 2.5;
      addTearDown(tester.view.reset);
      final controller = rig.controller();
      await tester.pumpWidget(appHost(rig.services, MediaQuery(data: const MediaQueryData(size: Size(432, 960)), child: TransactionsScreen(controller: controller))));
      await tester.pumpAndSettle();
      return rig;
    }

    Future<void> search(WidgetTester tester, {String merchant = ''}) async {
      if (merchant.isNotEmpty) {
        await tester.enterText(find.byKey(const Key('merchant_field')), merchant);
        await tester.pump(const Duration(milliseconds: 400));
        await tester.pumpAndSettle();
      }
      await tester.tap(find.byKey(const Key('search_toggle')));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.byKey(const Key('search_button')));
      await tester.tap(find.byKey(const Key('search_button')));
    }

    testWidgets('there is no separate import button on Transactions', (tester) async {
      await pump(tester, Rig());
      expect(find.byKey(const Key('import_transactions')), findsNothing);
      expect(find.text('Import Transactions'), findsNothing);
    });

    testWidgets('Search Transactions shows progress, then the new transactions, with no other tap', (tester) async {
      final slow = _SlowReader([payment(1)]);
      final rig = Rig(customReader: slow)..serverSaves(const TxnItemSpec(50, 'Shop 1', 100, '2026-10-05'));
      await pump(tester, rig);

      await search(tester);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300)); // the list scrolls back up to the results
      expect(find.byKey(const Key('sync_banner')), findsOneWidget);
      expect(find.textContaining('Checking your messages'), findsWidgets);

      slow.release();
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('sync_banner')), findsNothing);
      expect(find.byKey(const Key('sync_found')), findsOneWidget);
      expect(find.text('Found 1 new transaction. The list and totals include them.'), findsOneWidget);
      expect(find.text('Shop 1'), findsOneWidget);
      expect(tester.widget<Text>(find.byKey(const Key('match_count'))).data, '1 matching transaction');
    });

    testWidgets('an empty list while looking says so instead of "no matches"', (tester) async {
      final slow = _SlowReader([payment(1)]);
      final rig = Rig(customReader: slow);
      await pump(tester, rig);
      await search(tester, merchant: 'zzzz');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('Looking for transactions…'), findsOneWidget);
      expect(find.text('No matches'), findsNothing);

      slow.release();
      await tester.pumpAndSettle();
      expect(find.text('No matches'), findsOneWidget);
    });

    testWidgets('SMS access off: a clear banner with Allow, and the saved list still shows', (tester) async {
      final rig = Rig(perms: FakePermissionGateway())..serverSaves(const TxnItemSpec(50, 'Shop 1', 100, '2026-10-05'));
      rig.api.txns.add(txn(1, 'Saved shop', 10, date: '2026-10-03'));
      await pump(tester, rig);

      await search(tester);
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('sync_permission')), findsOneWidget);
      expect(find.textContaining('SMS access is off'), findsOneWidget);
      expect(find.text('Saved shop'), findsOneWidget);

      await tester.tap(find.text('Allow'));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('sync_permission')), findsNothing);
      expect(find.text('Shop 1'), findsOneWidget);
    });

    testWidgets('a failure shows a Retry that works', (tester) async {
      final rig = Rig();
      rig.api.txns.add(txn(1, 'Saved shop', 10, date: '2026-10-03'));
      rig.respond = (batch, call) => importFailed('down', network: true);
      await pump(tester, rig);

      await search(tester);
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('sync_failed')), findsOneWidget);
      expect(find.text('Saved shop'), findsOneWidget);

      rig.serverSaves(const TxnItemSpec(50, 'Shop 1', 100, '2026-10-05'));
      await tester.tap(find.byKey(const Key('sync_failed')).first.evaluate().isEmpty ? find.text('Retry') : find.text('Retry'));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('sync_failed')), findsNothing);
      expect(find.text('Shop 1'), findsOneWidget);
    });
  });
}

/// An inbox that does not answer until told to, so tests can search while a sync is in progress.
class _SlowReader implements SmsReader {
  _SlowReader(this.messages);

  final List<RawSms> messages;
  final List<SmsTimeWindow> started = [];
  final List<Completer<void>> _gates = [];
  int _running = 0;
  int maxConcurrent = 0;

  void release() {
    if (_gates.isNotEmpty) _gates.removeAt(0).complete();
  }

  @override
  Future<List<RawSms>> read(SmsTimeWindow window) async {
    started.add(window);
    _running++;
    if (_running > maxConcurrent) maxConcurrent = _running;
    final gate = Completer<void>();
    _gates.add(gate);
    await gate.future;
    _running--;
    return List.of(messages);
  }
}

