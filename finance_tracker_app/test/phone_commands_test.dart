import 'package:finance_tracker_app/models/finance_models.dart';
import 'package:finance_tracker_app/models/permission_state.dart';
import 'package:finance_tracker_app/services/phone_commands.dart';
import 'package:finance_tracker_app/services/transaction_sync.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fake_permission_gateway.dart';
import 'sync_after_search_test.dart' show Rig, TxnItemSpec, payment;
import 'test_support.dart';

// The website asks "check your phone's messages for this period"; the app does it and says how it went.

PhoneSyncRequest request(int id, DateTime from, DateTime to) => PhoneSyncRequest(id: id, start: from, endInclusive: to);

final september = request(5, DateTime(2026, 9, 1), DateTime(2026, 9, 30));

Future<Rig> signedInRig({Rig? rig}) async {
  final r = rig ?? Rig();
  await r.services.session.restore();
  return r;
}

void main() {
  group('reading a request', () {
    test('a date range becomes the messages from its first day to the end of its last', () {
      final w = september.window;
      expect(w.start, DateTime(2026, 9, 1));
      expect(w.end, DateTime(2026, 10, 1)); // the last day is included
    });

    test('open ends stay open', () {
      expect(const PhoneSyncRequest(id: 1).window.start, isNull);
      expect(const PhoneSyncRequest(id: 1).window.end, isNull);
      expect(PhoneSyncRequest(id: 1, start: DateTime(2026, 9, 1)).window.end, isNull);
    });

    test('it is parsed from the server\'s answer', () {
      final r = PhoneSyncRequest.fromJson({'id': 9, 'start_date': '2026-10-01', 'end_date': null});
      expect((r.id, r.start, r.endInclusive), (9, DateTime(2026, 10, 1), null));
    });

    test('a reversed range cannot crash the poller', () {
      expect(() => request(1, DateTime(2026, 10, 18), DateTime(2026, 10, 1)).window, returnsNormally);
    });
  });

  group('doing what the website asked', () {
    test('scans the period, uploads what it finds and reports how many new transactions came in', () async {
      final rig = await signedInRig();
      rig.serverSaves(const TxnItemSpec(77, 'Shop 1', 1, '2026-09-05'));
      rig.api.phoneRequests.add(september);

      final handled = await PhoneCommandService(rig.services).pollOnce();

      expect(handled, 1);
      expect(rig.reader.lastWindow?.start, DateTime(2026, 9, 1));
      expect(rig.reader.lastWindow?.end, DateTime(2026, 10, 1));
      expect(rig.uploadedBodies, hasLength(1));
      expect(rig.api.phoneReports, [(5, true, 1, null)]);
    });

    test('a period already synced is not scanned again, and is still answered', () async {
      final rig = await signedInRig();
      rig.serverSaves(const TxnItemSpec(77, 'Shop 1', 1, '2026-09-05'));
      final phone = PhoneCommandService(rig.services);

      rig.api.phoneRequests.add(september);
      await phone.pollOnce();
      final reads = rig.reader.reads;

      rig.api.phoneRequests.add(request(6, DateTime(2026, 9, 1), DateTime(2026, 9, 30)));
      await phone.pollOnce();

      expect(rig.reader.reads, reads); // the inbox was not read a second time
      expect(rig.api.phoneReports.last, (6, true, 0, null)); // but the website is told it is up to date
    });

    test('two requests for different periods each get their own answer, in order', () async {
      final rig = await signedInRig(rig: Rig(inbox: [payment(1), payment(2)]));
      rig.serverSaves(const TxnItemSpec(77, 'Shop 1', 1, '2026-09-05'));
      rig.api.phoneRequests
        ..add(september)
        ..add(request(6, DateTime(2026, 8, 1), DateTime(2026, 8, 31)));

      expect(await PhoneCommandService(rig.services).pollOnce(), 2);

      expect(rig.api.phoneReports.map((r) => r.$1), [5, 6]);
      expect(rig.api.phoneReports.every((r) => r.$2), isTrue);
    });

    test('with SMS access off it says so instead of pretending nothing was found', () async {
      final rig = await signedInRig(rig: Rig(perms: FakePermissionGateway(current: {AppPermission.sms: PermStatus.denied})));
      rig.api.phoneRequests.add(september);

      await PhoneCommandService(rig.services).pollOnce();

      final (id, ok, imported, message) = rig.api.phoneReports.single;
      expect((id, ok, imported), (5, false, 0));
      expect(message, contains('SMS access is off'));
      expect(rig.uploadedBodies, isEmpty);
    });

    test('an upload that keeps failing is reported as a failure the website can offer to retry', () async {
      final rig = await signedInRig();
      rig.respond = (batch, call) => importFailed('No internet', network: true);
      rig.api.phoneRequests.add(september);

      await PhoneCommandService(rig.services).pollOnce();

      expect(rig.api.phoneReports.single.$2, isFalse);
      expect(rig.api.phoneReports.single.$4, isNotNull);
    });
  });

  group('staying quiet when there is nothing to do', () {
    test('nothing asked: nothing scanned, nothing reported', () async {
      final rig = await signedInRig();
      expect(await PhoneCommandService(rig.services).pollOnce(), 0);
      expect(rig.reader.reads, 0);
      expect(rig.api.phoneReports, isEmpty);
    });

    test('signed out: the server is not even asked', () async {
      final rig = Rig(); // never restored, so nobody is signed in
      expect(await PhoneCommandService(rig.services).pollOnce(), 0);
      expect(rig.api.calls, isNot(contains('pendingPhoneRequests')));
    });

    test('server unreachable: no crash, no report', () async {
      final rig = await signedInRig();
      rig.api.phoneRequests.add(september);
      rig.api.failCalls.add('pendingPhoneRequests');
      expect(await PhoneCommandService(rig.services).pollOnce(), 0);
      expect(rig.api.phoneReports, isEmpty);
    });

    test('a report that cannot be sent does not lose or repeat the work', () async {
      final rig = await signedInRig();
      rig.serverSaves(const TxnItemSpec(77, 'Shop 1', 1, '2026-09-05'));
      rig.api.phoneRequests.add(september);
      rig.api.failCalls.add('reportPhoneRequest');

      expect(await PhoneCommandService(rig.services).pollOnce(), 1);
      expect(rig.uploadedBodies, hasLength(1)); // the transactions did reach the server
    });
  });

  group('listening while the app runs', () {
    testWidgets('asks straight away, then again every few seconds, and stops when told to', (tester) async {
      final rig = await signedInRig();
      final phone = PhoneCommandService(rig.services, interval: const Duration(seconds: 6));
      int asks() => rig.api.calls.where((c) => c == 'pendingPhoneRequests').length;

      phone.start();
      await tester.pump(const Duration(milliseconds: 1)); // the first ask is immediate
      expect(asks(), 1);

      await tester.pump(const Duration(seconds: 7));
      expect(asks(), 2);

      rig.api.phoneRequests.add(september);
      await tester.pump(const Duration(seconds: 7));
      for (var i = 0; i < 20 && rig.api.phoneReports.isEmpty; i++) {
        await tester.pump(const Duration(milliseconds: 100)); // let the scan and the report finish
      }
      expect(rig.api.phoneReports.map((r) => r.$1), [5]);

      phone.stop();
      final before = asks();
      await tester.pump(const Duration(seconds: 30));
      expect(asks(), before);
      expect(phone.running, isFalse);
    });

    testWidgets('slows down while the server cannot be reached, then recovers', (tester) async {
      final rig = await signedInRig();
      final phone = PhoneCommandService(rig.services, interval: const Duration(seconds: 6));
      int asks() => rig.api.calls.where((c) => c == 'pendingPhoneRequests').length;

      rig.api.offline = true;
      phone.start();
      await tester.pump(const Duration(milliseconds: 1));
      expect(asks(), 1); // fails: the next ask is 12 s away, not 6
      await tester.pump(const Duration(seconds: 10));
      expect(asks(), 1); // still waiting, where a healthy phone would have asked again at 6 s

      rig.api.offline = false;
      await tester.pump(const Duration(seconds: 3)); // 12 s: asks, works
      expect(asks(), 2);
      await tester.pump(const Duration(seconds: 7)); // and is back to the normal pace
      expect(asks(), 3);
      phone.stop();
    });
  });

  test('a waiting request is answered with the outcome of its own run', () async {
    final rig = await signedInRig();
    rig.serverSaves(const TxnItemSpec(77, 'Shop 1', 1, '2026-09-05'));
    final sync = rig.services.sync;

    final first = sync.syncForResult(september.window, topic: 'web:1');
    final second = sync.syncForResult(request(6, DateTime(2026, 8, 1), DateTime(2026, 8, 31)).window, topic: 'web:2');

    final a = await first;
    final b = await second;
    expect((a.phase, a.ok), (SyncPhase.done, true));
    expect(b.phase, SyncPhase.done);
  });
}
