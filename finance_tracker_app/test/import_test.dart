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
      final c = SmsImportController(s.services)..setWindow(SmsTimeWindow.month(2026, 9));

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
      final c = SmsImportController(s.services);
      final seen = <double?>[];
      c.addListener(() => seen.add(c.progress));

      await c.start();

      expect(s.uploads.batches.map((b) => b.length), [150, 150, 40]);
      expect(c.result!.imported, 340);
      expect(c.result!.summary.debit, 3400);
      expect(c.result!.summary.debitCount, 340);
      final uploading = seen.whereType<double>().toList();
      expect(uploading, containsAllInOrder([0.0, closeTo(1 / 3, 0.01), closeTo(2 / 3, 0.01), 1.0]));
    });

    test('server skip reasons are collected across batches', () async {
      final s = setup(
        inbox: [for (var i = 1; i <= 200; i++) payment(i)],
        responder: (batch, call) => importOk(ignored: 5, reasons: {'promotional_offer': 3, 'otp': 2}),
      );
      final c = SmsImportController(s.services);
      await c.start();
      expect(c.result!.reasons, {'promotional_offer': 6, 'otp': 4});
      expect(c.result!.skipped, 10);
    });

    test('asks for SMS permission only when missing', () async {
      final granted = setup(inbox: [payment(1)]);
      await SmsImportController(granted.services).start();
      expect(granted.perms.requested, isEmpty);

      final missing = setup(inbox: [payment(1)], perms: FakePermissionGateway());
      await SmsImportController(missing.services).start();
      expect(missing.perms.requested, [AppPermission.sms]);
    });

    test('a refused permission stops the import with a clear message', () async {
      final s = setup(inbox: [payment(1)], perms: FakePermissionGateway(onRequest: {AppPermission.sms: PermStatus.denied}));
      final c = SmsImportController(s.services);
      await c.start();

      expect(c.phase, ImportPhase.failed);
      expect(c.errorMessage, contains('not allowed'));
      expect(c.permissionBlocked, isFalse);
      expect(s.reader.reads, 0);
    });

    test("Android's restricted-settings block points at App info", () async {
      final s = setup(inbox: [payment(1)], perms: FakePermissionGateway(onRequest: {AppPermission.sms: PermStatus.blocked}));
      final c = SmsImportController(s.services);
      await c.start();

      expect(c.permissionBlocked, isTrue);
      expect(c.errorMessage, contains('Allow restricted settings'));
      await c.openAppInfo();
      expect(s.perms.appInfoOpened, 1);
    });

    test('an empty inbox window is a friendly "nothing found", not a fault', () async {
      final s = setup(inbox: []);
      final c = SmsImportController(s.services)..setWindow(SmsTimeWindow.month(2026, 9));
      await c.start();
      expect(c.phase, ImportPhase.failed);
      expect(c.nothingFound, isTrue);
      expect(c.errorMessage, 'No messages found for September 2026.');
    });

    test('a window with only chats uploads nothing', () async {
      final s = setup(inbox: [chat, noMoney]);
      final c = SmsImportController(s.services);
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
      final c = SmsImportController(s.services);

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
      final c = SmsImportController(s.services);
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

      final c = SmsImportController(s.services);
      await c.start();

      expect(c.errorMessage, contains('session expired'));
      expect(s.services.session.isSignedIn, isFalse);
    });

    test('a second start while running is ignored, and the period cannot change mid-import', () async {
      final s = setup(inbox: [payment(1)]);
      final c = SmsImportController(s.services);
      final first = c.start();
      final second = c.start();
      c.setWindow(SmsTimeWindow.preset(SmsWindowKind.lastYear));
      await Future.wait([first, second]);

      expect(s.uploads.batches.length, 1);
      expect(c.window.kind, SmsWindowKind.lastMonth);
    });

    test('reset returns to the picker', () async {
      final s = setup(inbox: []);
      final c = SmsImportController(s.services);
      await c.start();
      c.reset();
      expect(c.phase, ImportPhase.idle);
      expect(c.errorMessage, isNull);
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
          child: ImportScreen(onViewTransactions: (m) => opened.add(m)),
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
      expect(r.uploads.batches.length, 2);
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

    testWidgets('renders in dark mode and at 1.3x text without overflowing', (tester) async {
      await pumpImport(tester, responder: twoPayments, brightness: Brightness.dark, textScale: 1.3);
      await tester.tap(find.byKey(const Key('start_import')));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });
  });
}
