import 'package:finance_tracker_app/services/sms_prefilter.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('privacy: what must never be uploaded', () {
    test('personal phone numbers are dropped, even with money words', () {
      expect(SmsPrefilter.rejectReason('+919876543210', 'I paid Rs 500 to the plumber'), 'personal_number');
      expect(SmsPrefilter.rejectReason('9876543210', 'sent you 500 for dinner'), 'personal_number');
    });

    test('bank short codes and alphanumeric headers are allowed', () {
      expect(SmsPrefilter.shouldUpload('56767', 'Rs 40 debited from A/c XX1234'), isTrue);
      expect(SmsPrefilter.shouldUpload('VM-HDFCBK-S', 'Rs 40 debited from A/c XX1234'), isTrue);
      expect(SmsPrefilter.shouldUpload('AX-SBIUPI', 'A/C X5424 debited by 28.33'), isTrue);
    });

    test('promotional (-P) headers are dropped', () {
      expect(SmsPrefilter.rejectReason('AD-JIOPAY-P', 'Recharge with Rs 899 payment offer'), 'promotional_sender');
    });

    test('texts without a number or a money word stay on the phone', () {
      expect(SmsPrefilter.rejectReason('VM-HDFCBK-S', 'Hello, see you tomorrow'), 'no_number');
      expect(SmsPrefilter.rejectReason('VM-HDFCBK-S', 'Meeting at 5 pm tomorrow'), 'no_money_word');
      expect(SmsPrefilter.rejectReason('VM-HDFCBK-S', '   '), 'empty');
    });
  });

  group('recall: real payment shapes the old filter dropped', () {
    const real = [
      'Sent Rs.1.00 From HDFC Bank A/C *6812 To ADITYA BANSAL On 15/10/26 Ref 628812473149',
      'Dear UPI user A/C X5424 debited by 28.33 on date 17Oct26 trf to Atul Krishna Refno 629054601823',
      'Recharge Successful ! Plan Name : 799.0 Jio Number : 7067754166 Transaction ID : HGAMP078260459900199',
      'Congratulations! Automatic payment of Rs.4,243.28 for Furlenco has been setup successfully - Paytm',
      'Dear GPQXXXXX8L IPO ESDS Software Solution Limited : App no 2400024040846398 for Rs 14586.00 received.',
      'Your payment e-Mandate set at merchant platform with your credit card ending 9619 has been registered',
      'Your Loan A/c *0047 Credited for Rs:50000.00 on 01-10-2026 22:43:23 by BRANCH',
      'Cashback of Rs 5 has been credited to your Paytm wallet.',
    ];

    test('all are uploaded', () {
      for (final body in real) {
        expect(SmsPrefilter.shouldUpload('VM-HDFCBK-S', body), isTrue, reason: body);
      }
    });
  });
}
