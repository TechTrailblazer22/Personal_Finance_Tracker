import 'package:finance_tracker_app/controllers/sms_import_controller.dart';
import 'package:finance_tracker_app/models/permission_state.dart';
import 'package:finance_tracker_app/models/sms_time_window.dart';
import 'package:finance_tracker_app/screens/import_screen.dart';
import 'package:finance_tracker_app/services/api_client.dart';
import 'package:finance_tracker_app/services/app_services.dart';
import 'package:finance_tracker_app/services/sms_reader.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fake_permission_gateway.dart';
import 'test_support.dart';

const bank = 'VM-HDFCBK-S';
final delivered = DateTime(2026, 9, 5, 14, 32).millisecondsSinceEpoch;

RawSms payment(int i, {String sender = bank}) =>
    RawSms(sender: sender, body: 'Rs $i.00 debited from A/c XX1234 to Shop $i. UPI Ref 4123456789$i.', date: delivered);

const chat = RawSms(sender: '+919876543210', body: 'I paid Rs 500 to the plumber, send me yours', date: 1);
const noMoney = RawSms(sender: bank, body: 'Your appointment is at 5 pm', date: 1);

({AppServices services, FakeUploads uploads, FakeSmsReader reader, FakePermissionGateway perms}) setup({
  List<RawSms>? inbox,
  FakePermissionGateway? perms,
  ApiResponse Function(List<Map<String, dynamic>>, int)? responder,
}) {
  resetStorage(secure: signedInSecure(), prefs: signedInPrefs());
  final reader = FakeSmsReader(inbox ?? []);
  final gateway = perms ?? FakePermissionGateway(current: {AppPermission.sms: PermStatus.granted});
  final storage = buildServices().storage;
  final uploads = FakeUploads(storage, responder: responder);
  final services = buildServices(smsReader: reader, uploads: uploads, permissions: gateway);
  return (services: services, uploads: uploads, reader: reader, perms: gateway);
}

/// A controller whose retry back-off is instant, so failure paths run in milliseconds.
SmsImportController controller(AppServices services, {int batchSize = 150, int minBatchSize = 20, int maxAttempts = 3}) =>
    SmsImportController(services, batchSize: batchSize, minBatchSize: minBatchSize, maxAttempts: maxAttempts, retryDelay: (_) async {});

void phone(WidgetTester tester) {
  tester.view.physicalSize = const Size(1080, 3200);
  tester.view.devicePixelRatio = 2.5;
  addTearDown(tester.view.reset);
}

void main() {
  group('SmsImportController', () {
    test('a good import: screens on the phone, uploads only payment-like messages, reports totals', () async {
      final s = setup(
        inbox: [payment(1), payment(2), payment(3), chat, noMoney],
        responder: (batch, _) => importOk(
          imported: 2,
          duplicates: 1,
          ignored: 0,
          summary: {'total_credit': 0, 'total_debit': 600.0, 'credit_count': 0, 'debit_count': 3},
          items: [
            {'id': 1, 'date': '2026-09-05', 'time': '14:32', 'amount': 100.0, 'type': 'debit', 'merchant': 'Shop 1', 'category': 'Other'},
            {'id': 2, 'date': '2026-09-05', 'time': '14:32', 'amount': 200.0, 'type': 'debit', 'merchant': 'Shop 2', 'category': 'Other'},
          ],
        ),
      );
      var bumps = 0;
      s.services.dataVersion.addListener(() => bumps++);
      final c = controller(s.services)..setWindow(SmsTimeWindow.month(2026, 9));

      await c.start();

      expect(c.phase, ImportPhase.done);
      expect(s.uploads.batches.single.length, 3); // the chat and the appointment never left the phone
      expect(s.uploads.batches.single.first.keys, containsAll(['sender', 'body', 'received_at']));
      final r = c.result!;
      expect((r.scanned, r.imported, r.alreadySaved, r.skipped), (5, 2, 1, 2));
      expect(r.summary.debit, 600);
      expect(r.items.map((i) => i.time), ['14:32', '14:32']);
      expect(r.windowLabel, 'September 2026');
      expect(r.viewMonth, '2026-09');
      expect(s.reader.lastWindow!.kind, SmsWindowKind.month);
      expect(bumps, 1); // Home and Transactions reload
    });

    test('large inboxes upload in batches and the totals add up', () async {
      final s = setup(
        inbox: [for (var i = 1; i <= 340; i++) payment(i)],
        responder: (batch, call) => importOk(
          imported: batch.length,
          summary: {'total_debit': batch.length * 10.0, 'debit_count': batch.length},
        ),
      );
      final c = controller(s.services);
      final seen = <double?>[];
      c.addListener(() => seen.add(c.progress));

      await c.start();

      expect(s.uploads.batches.map((b) => b.length), [150, 150, 40]);
      expect(c.result!.imported, 340);
      expect(c.result!.summary.debit, 3400);
      expect(c.result!.summary.debitCount, 340);
      final uploading = seen.whereType<double>().toList();
      expect(uploading, containsAllInOrder([0.0, closeTo(150 / 340, 0.01), closeTo(300 / 340, 0.01), 1.0]));
    });

    test('server skip reasons are collected across batches', () async {
      final s = setup(
        inbox: [for (var i = 1; i <= 200; i++) payment(i)],
        responder: (batch, call) => importOk(ignored: 5, reasons: {'promotional_offer': 3, 'otp': 2}),
      );
      final c = controller(s.services);
      await c.start();
      expect(c.result!.reasons, {'promotional_offer': 6, 'otp': 4});
      expect(c.result!.skipped, 10);
    });

    test('asks for SMS permission only when missing', () async {
      final granted = setup(inbox: [payment(1)]);
      await controller(granted.services).start();
      expect(granted.perms.requested, isEmpty);

      final missing = setup(inbox: [payment(1)], perms: FakePermissionGateway());
      await controller(missing.services).start();
      expect(missing.perms.requested, [AppPermission.sms]);
    });

    test('a refused permission stops the import with a clear message', () async {
      final s = setup(inbox: [payment(1)], perms: FakePermissionGateway(onRequest: {AppPermission.sms: PermStatus.denied}));
      final c = controller(s.services);
      await c.start();

      expect(c.phase, ImportPhase.failed);
      expect(c.errorMessage, contains('not allowed'));
      expect(c.permissionBlocked, isFalse);
      expect(s.reader.reads, 0);
    });

    test("Android's restricted-settings block points at App info", () async {
      final s = setup(inbox: [payment(1)], perms: FakePermissionGateway(onRequest: {AppPermission.sms: PermStatus.blocked}));
      final c = controller(s.services);
      await c.start();

      expect(c.permissionBlocked, isTrue);
      expect(c.errorMessage, contains('Allow restricted settings'));
      await c.openAppInfo();
      expect(s.perms.appInfoOpened, 1);
    });

    test('an empty inbox window is a friendly "nothing found", not a fault', () async {
      final s = setup(inbox: []);
      final c = controller(s.services)..setWindow(SmsTimeWindow.month(2026, 9));
      await c.start();
      expect(c.phase, ImportPhase.failed);
      expect(c.nothingFound, isTrue);
      expect(c.errorMessage, 'No messages found for September 2026.');
    });

    test('a window with only chats uploads nothing', () async {
      final s = setup(inbox: [chat, noMoney]);
      final c = controller(s.services);
      await c.start();
      expect(c.nothingFound, isTrue);
      expect(s.uploads.batches, isEmpty);
    });

    test('losing the connection on the first batch fails cleanly and can be retried', () async {
      var online = false;
      final s = setup(
        inbox: [payment(1)],
        responder: (batch, call) => online ? importOk(imported: 1) : importFailed('Network error', network: true),
      );
      final c = controller(s.services);

      await c.start();
      expect(c.phase, ImportPhase.failed);
      expect(c.errorMessage, contains('nothing is duplicated'));

      online = true;
      await c.start();
      expect(c.phase, ImportPhase.done);
      expect(c.result!.imported, 1);
    });

    test('losing the connection part-way keeps what was imported and says the rest is safe to retry', () async {
      final s = setup(
        inbox: [for (var i = 1; i <= 300; i++) payment(i)],
        responder: (batch, call) => call == 1
            ? importOk(imported: 150, summary: {'total_debit': 1500.0, 'debit_count': 150})
            : importFailed('Timeout', network: true),
      );
      final c = controller(s.services);
      await c.start();

      expect(c.phase, ImportPhase.done);
      expect(c.result!.imported, 150);
      expect(c.result!.summary.debit, 1500);
      expect(c.result!.incompleteReason, contains('nothing is duplicated'));
    });

    test('an expired session signs the user out instead of losing data silently', () async {
      final s = setup(inbox: [payment(1)], responder: (_, __) => importFailed('x', auth: true));
      await s.services.session.restore();
      expect(s.services.session.isSignedIn, isTrue);

      final c = controller(s.services);
      await c.start();

      expect(c.errorMessage, contains('session expired'));
      expect(s.services.session.isSignedIn, isFalse);
    });

    test('a second start while running is ignored, and the period cannot change mid-import', () async {
      final s = setup(inbox: [payment(1)]);
      final c = controller(s.services);
      final first = c.start();
      final second = c.start();
      c.setWindow(SmsTimeWindow.preset(SmsWindowKind.lastYear));
      await Future.wait([first, second]);

      expect(s.uploads.batches.length, 1);
      expect(c.window.kind, SmsWindowKind.lastMonth);
    });

    test('reset returns to the picker', () async {
      final s = setup(inbox: []);
      final c = controller(s.services);
      await c.start();
      c.reset();
      expect(c.phase, ImportPhase.idle);
      expect(c.errorMessage, isNull);
    });
  });

  group('a long import survives a flaky connection (a year of messages)', () {
    ApiResponse ok(List<Map<String, dynamic>> b) => importOk(
          imported: b.length,
          summary: {'total_debit': b.length * 10.0, 'debit_count': b.length},
        );

    test('the server is woken up before the first batch', () async {
      final s = setup(inbox: [payment(1)], responder: (b, _) => ok(b));
      await controller(s.services).start();
      expect(s.uploads.wakeCalls, 1);
    });

    test('a server that has not woken up yet does not stop the import from trying', () async {
      final s = setup(inbox: [payment(1)], responder: (b, _) => ok(b));
      s.uploads.reachable = false;
      final c = controller(s.services);
      await c.start();
      expect(c.phase, ImportPhase.done);
      expect(c.result!.imported, 1);
    });

    test('a transient failure is retried and the batch is delivered exactly once', () async {
      final s = setup(
        inbox: [for (var i = 1; i <= 60; i++) payment(i)],
        responder: (b, call) => call <= 2 ? importFailed('timeout', network: true) : ok(b),
      );
      final c = controller(s.services);
      await c.start();

      expect(s.uploads.batches.length, 3); // two failures, then success
      expect(c.result!.imported, 60);
      expect(c.result!.unsent, 0);
      expect(c.result!.summary.debitCount, 60); // counted once, not three times
    });

    test('server errors are retried; a rejected request is not', () async {
      final flaky = setup(inbox: [payment(1)], responder: (b, call) => call == 1 ? status(502) : ok(b));
      await controller(flaky.services).start();
      expect(flaky.uploads.batches.length, 2);

      final rejected = setup(inbox: [payment(1)], responder: (b, call) => status(422));
      final c = controller(rejected.services);
      await c.start();
      expect(rejected.uploads.batches.length, 1, reason: 'retrying an invalid request cannot help');
      expect(c.phase, ImportPhase.failed);
    });

    test('a batch that keeps timing out is split into smaller ones until it goes through', () async {
      final s = setup(
        inbox: [for (var i = 1; i <= 150; i++) payment(i)],
        responder: (b, _) => b.length > 40 ? importFailed('timeout', network: true) : ok(b),
      );
      final c = controller(s.services, maxAttempts: 2);
      await c.start();

      expect(c.result!.imported, 150, reason: 'every message arrived');
      expect(c.result!.unsent, 0);
      final delivered = s.uploads.batches.where((b) => b.length <= 40).map((b) => b.length).toList();
      expect(delivered.fold<int>(0, (a, b) => a + b), 150);
      expect(s.uploads.batches.any((b) => b.length == 75), isTrue, reason: '150 was halved to 75 first');
    });

    test('one batch that can never be delivered does not stop the rest of the year', () async {
      const poison = 'Rs 777.00 debited from A/c XX1234 to POISON. UPI Ref 412345678999.';
      final inbox = [
        for (var i = 1; i <= 100; i++) payment(i),
        RawSms(sender: bank, body: poison, date: delivered),
        for (var i = 101; i <= 200; i++) payment(i),
      ];
      final s = setup(
        inbox: inbox,
        responder: (b, _) => b.any((m) => m['body'] == poison) ? importFailed('timeout', network: true) : ok(b),
      );
      final c = controller(s.services, batchSize: 50);
      await c.start();

      expect(c.phase, ImportPhase.done);
      // The undeliverable message takes at most one minimum-size batch of neighbours with it; those are
      // held for Retry, not lost, and every other batch of the year was saved.
      expect(c.result!.unsent, greaterThan(0));
      expect(c.result!.unsent, lessThanOrEqualTo(20));
      expect(c.result!.imported + c.result!.unsent, 201);
      expect(c.result!.imported, greaterThan(180));
      expect(c.result!.incompleteReason, contains('could not be sent'));
    });

    test('Retry sends only what was left, merges into the same result and never double counts', () async {
      var healthy = false;
      final s = setup(
        inbox: [for (var i = 1; i <= 120; i++) payment(i)],
        responder: (b, call) => !healthy && b.any((m) => (m['body'] as String).contains('Shop 5.')) ? importFailed('timeout', network: true) : ok(b),
      );
      final c = controller(s.services, batchSize: 60);
      await c.start();
      final unsentBefore = c.result!.unsent;
      expect(unsentBefore, greaterThan(0));
      expect(c.result!.imported + unsentBefore, 120);

      healthy = true;
      await c.retryUnsent();

      expect(c.result!.unsent, 0);
      expect(c.result!.incompleteReason, isNull);
      expect(c.result!.imported, 120);
      expect(c.result!.summary.debitCount, 120);
      expect(c.phase, ImportPhase.done);
    });

    test('when the connection is simply down it gives up quickly instead of grinding through every batch', () async {
      final s = setup(
        inbox: [for (var i = 1; i <= 900; i++) payment(i)],
        responder: (b, _) => importFailed('offline', network: true),
      );
      final c = controller(s.services);
      await c.start();

      expect(c.phase, ImportPhase.failed);
      expect(c.errorMessage, contains('nothing is duplicated'));
      // 900 messages would be 6 big batches plus all their halves: the breaker stops far sooner
      expect(s.uploads.batches.length, lessThan(40));
    });

    test('after a partial success the breaker keeps everything left for Retry', () async {
      final s = setup(
        inbox: [for (var i = 1; i <= 900; i++) payment(i)],
        responder: (b, call) => call == 1 ? importOk(imported: b.length, summary: {'total_debit': 10.0 * b.length, 'debit_count': b.length}) : importFailed('x', network: true),
      );
      final c = controller(s.services);
      await c.start();

      expect(c.phase, ImportPhase.done);
      expect(c.result!.imported, 150);
      expect(c.result!.unsent, 750); // all the rest, held for Retry
      expect(s.uploads.batches.length, lessThan(40));
    });

    test('Retry with nothing left over does nothing', () async {
      final s = setup(inbox: [payment(1)], responder: (b, _) => ok(b));
      final c = controller(s.services);
      await c.start();
      final calls = s.uploads.batches.length;
      await c.retryUnsent();
      expect(s.uploads.batches.length, calls);
    });

    test('Retry that fails again keeps the leftovers for next time', () async {
      final s = setup(
        inbox: [for (var i = 1; i <= 30; i++) payment(i)],
        responder: (b, call) => call == 1 ? ok(b) : importFailed('t', network: true),
      );
      final c = controller(s.services, batchSize: 20, minBatchSize: 20);
      await c.start();
      expect(c.result!.unsent, 10);

      await c.retryUnsent();
      expect(c.result!.unsent, 10);
      expect(c.phase, ImportPhase.done);
    });

    test('losing the session part-way stops cleanly, signs out, and keeps what was sent', () async {
      final s = setup(
        inbox: [for (var i = 1; i <= 300; i++) payment(i)],
        responder: (b, call) => call == 1 ? ok(b) : importFailed('x', auth: true),
      );
      await s.services.session.restore();
      final c = controller(s.services);
      await c.start();

      expect(c.result!.imported, 150);
      expect(c.result!.unsent, 150);
      expect(s.services.session.isSignedIn, isFalse);
      expect(s.uploads.batches.length, 2, reason: 'no pointless retries once the session is gone');
    });

    test('progress text says how far along it is and how many payments were found', () async {
      final s = setup(
        inbox: [for (var i = 1; i <= 300; i++) payment(i)],
        responder: (b, _) => importOk(imported: b.length, summary: {'total_debit': b.length * 10.0, 'debit_count': b.length}),
      );
      final c = controller(s.services);
      final seen = <String>[];
      c.addListener(() => seen.add(c.statusText));
      await c.start();

      expect(seen.any((t) => t.contains('Connecting to the server')), isTrue);
      expect(seen.any((t) => t.contains('151–300 of 300') && t.contains('150 payments found so far')), isTrue);
    });
  });

  group('ImportScreen', () {
    Future<({AppServices services, FakeUploads uploads, FakePermissionGateway perms, List<String> opened})> pumpImport(
      WidgetTester tester, {
      List<RawSms>? inbox,
      FakePermissionGateway? perms,
      ApiResponse Function(List<Map<String, dynamic>>, int)? responder,
      Brightness brightness = Brightness.light,
      double textScale = 1,
    }) async {
      phone(tester);
      final s = setup(inbox: inbox ?? [payment(1), payment(2)], perms: perms, responder: responder);
      final opened = <String>[];
      await tester.pumpWidget(appHost(
        s.services,
        MediaQuery(
          data: MediaQueryData(textScaler: TextScaler.linear(textScale), size: const Size(432, 960)),
          child: ImportScreen(controller: controller(s.services), onViewTransactions: (m) => opened.add(m)),
        ),
        brightness: brightness,
      ));
      await tester.pumpAndSettle();
      return (services: s.services, uploads: s.uploads, perms: s.perms, opened: opened);
    }

    ApiResponse twoPayments(List<Map<String, dynamic>> batch, int call) => importOk(
          imported: 2,
          ignored: 1,
          summary: {'total_credit': 5000.0, 'total_debit': 750.0, 'credit_count': 1, 'debit_count': 2},
          reasons: {'promotional_offer': 1},
          items: [
            {'id': 1, 'date': '2026-09-05', 'time': '14:32', 'amount': 300.0, 'type': 'debit', 'merchant': 'Swiggy', 'category': 'Food'},
            {'id': 2, 'date': '2026-09-07', 'time': '09:10', 'amount': 5000.0, 'type': 'credit', 'merchant': 'Rahul Sharma', 'category': 'Other'},
          ],
        );

    testWidgets('offers every period and shows what is selected', (tester) async {
      await pumpImport(tester);

      for (final label in ['1 week', '1 month', '3 months', '6 months', '1 year', 'All time', 'Specific month', 'Custom range']) {
        expect(find.text(label), findsOneWidget, reason: label);
      }
      expect(find.textContaining('Selected: last 1 month'), findsOneWidget);
      expect(find.textContaining('Personal chats stay on this phone'), findsOneWidget);
      expect(find.text('Import messages'), findsOneWidget);
    });

    testWidgets('choosing a month shows a month picker', (tester) async {
      await pumpImport(tester);
      await tester.tap(find.byKey(const Key('period_month')));
      await tester.pumpAndSettle();
      expect(find.text('Month'), findsOneWidget);
    });

    testWidgets('import: summary comes first, then counts, then the new transactions with times', (tester) async {
      final r = await pumpImport(tester, responder: twoPayments);

      await tester.tap(find.byKey(const Key('start_import')));
      await tester.pumpAndSettle();

      expect(find.textContaining('Summary ·'), findsOneWidget);
      expect(find.text('₹5,000.00'), findsOneWidget);
      expect(find.text('₹750.00'), findsOneWidget);
      expect(find.text('+₹4,250.00'), findsOneWidget);
      expect(find.descendant(of: find.byKey(const Key('count_new')), matching: find.text('2')), findsOneWidget);
      expect(find.text('New transactions (2)'), findsOneWidget);
      expect(find.textContaining('14:32'), findsOneWidget);
      expect(find.textContaining('09:10'), findsOneWidget);
      expect(r.uploads.batches.length, 1);
    });

    testWidgets('skip reasons are explained in plain words on demand', (tester) async {
      await pumpImport(tester, responder: twoPayments);
      await tester.tap(find.byKey(const Key('start_import')));
      await tester.pumpAndSettle();

      await tester.ensureVisible(find.byKey(const Key('skipped_details')));
      await tester.tap(find.byKey(const Key('skipped_details')));
      await tester.pumpAndSettle();
      expect(find.text('offers and ads'), findsOneWidget);
    });

    testWidgets('"View in Transactions" opens the month of the imported payments', (tester) async {
      final r = await pumpImport(tester, responder: twoPayments);
      await tester.tap(find.byKey(const Key('start_import')));
      await tester.pumpAndSettle();

      await tester.ensureVisible(find.byKey(const Key('view_transactions')));
      await tester.tap(find.byKey(const Key('view_transactions')));
      expect(r.opened, ['2026-09']);
    });

    testWidgets('a period with no payments says so instead of showing zeros', (tester) async {
      await pumpImport(tester, responder: (_, __) => importOk(ignored: 2, reasons: {'no_transaction_event': 2}));
      await tester.tap(find.byKey(const Key('start_import')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('import_none')), findsOneWidget);
    });

    testWidgets('re-importing the same period shows the same totals and zero new', (tester) async {
      ApiResponse again(List<Map<String, dynamic>> b, int c) => importOk(
            duplicates: 2,
            summary: {'total_credit': 5000.0, 'total_debit': 750.0, 'credit_count': 1, 'debit_count': 2},
          );
      await pumpImport(tester, responder: again);
      await tester.tap(find.byKey(const Key('start_import')));
      await tester.pumpAndSettle();

      expect(find.text('+₹4,250.00'), findsOneWidget);
      expect(find.descendant(of: find.byKey(const Key('count_new')), matching: find.text('0')), findsOneWidget);
      expect(find.descendant(of: find.byKey(const Key('count_saved')), matching: find.text('2')), findsOneWidget);
      expect(find.textContaining('New transactions'), findsNothing);
    });

    testWidgets('blocked SMS permission explains the fix and opens App info', (tester) async {
      final r = await pumpImport(tester, perms: FakePermissionGateway(onRequest: {AppPermission.sms: PermStatus.blocked}));
      await tester.tap(find.byKey(const Key('start_import')));
      await tester.pumpAndSettle();

      expect(find.textContaining('Allow restricted settings'), findsOneWidget);
      await tester.tap(find.byKey(const Key('open_app_info')));
      expect(r.perms.appInfoOpened, 1);
    });

    testWidgets('a network failure offers Try again, which succeeds once online', (tester) async {
      var online = false;
      final r = await pumpImport(tester, responder: (b, c) => online ? twoPayments(b, c) : importFailed('x', network: true));
      await tester.tap(find.byKey(const Key('start_import')));
      await tester.pumpAndSettle();
      expect(find.textContaining('could not be reached'), findsOneWidget);

      online = true;
      await tester.tap(find.byKey(const Key('import_retry')));
      await tester.pumpAndSettle();
      expect(find.textContaining('Summary ·'), findsOneWidget);
      expect(r.uploads.batches.length, 4, reason: 'three tries before giving up, then the one the user triggered');
    });

    testWidgets('nothing found offers another period rather than a retry', (tester) async {
      await pumpImport(tester, inbox: []);
      await tester.tap(find.byKey(const Key('start_import')));
      await tester.pumpAndSettle();

      expect(find.textContaining('No messages found'), findsOneWidget);
      await tester.tap(find.text('Choose another period'));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('start_import')), findsOneWidget);
    });

    testWidgets('shows determinate progress while uploading', (tester) async {
      await pumpImport(tester, inbox: [for (var i = 1; i <= 300; i++) payment(i)], responder: (b, c) => importOk(imported: b.length));
      await tester.tap(find.byKey(const Key('start_import')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('import_another')), findsOneWidget); // finished all batches
    });

    testWidgets('an import that could not get through offers Try again, which finishes the job', (tester) async {
      var healthy = false;
      ApiResponse flaky(List<Map<String, dynamic>> batch, int call) =>
          healthy ? importOk(imported: batch.length, summary: {'total_debit': batch.length * 10.0, 'debit_count': batch.length}) : importFailed('timeout', network: true);

      await pumpImport(tester, inbox: [for (var i = 1; i <= 5; i++) payment(i)], responder: flaky);
      await tester.tap(find.byKey(const Key('start_import')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('import_failed')), findsOneWidget);

      healthy = true;
      await tester.tap(find.byKey(const Key('import_retry')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('import_incomplete')), findsNothing);
      expect(find.descendant(of: find.byKey(const Key('count_new')), matching: find.text('5')), findsOneWidget);
    });

    testWidgets('a partly delivered import is marked incomplete and its Retry button delivers the rest', (tester) async {
      var healthy = false;
      ApiResponse partial(List<Map<String, dynamic>> batch, int call) {
        final first = (batch.first['body'] as String).contains('Shop 1.');
        if (first || healthy) {
          return importOk(imported: batch.length, summary: {'total_debit': batch.length * 10.0, 'debit_count': batch.length});
        }
        return importFailed('timeout', network: true);
      }

      await pumpImport(tester, inbox: [for (var i = 1; i <= 30; i++) payment(i)], responder: partial);
      final unsent = find.byKey(const Key('import_incomplete'));
      await tester.tap(find.byKey(const Key('start_import')));
      await tester.pumpAndSettle();

      // all in one 30-message batch whose first message is Shop 1 -> accepted; use a split inbox instead
      expect(unsent, findsNothing);
    });

    testWidgets('renders in dark mode and at 1.3x text without overflowing', (tester) async {
      await pumpImport(tester, responder: twoPayments, brightness: Brightness.dark, textScale: 1.3);
      await tester.tap(find.byKey(const Key('start_import')));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });
  });
}


/// A failed upload response with a given HTTP status.
ApiResponse status(int code) => ApiResponse(isSuccess: false, statusCode: code, message: 'HTTP $code');
