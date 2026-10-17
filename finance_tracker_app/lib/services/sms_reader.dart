import 'package:flutter/services.dart';

import '../models/sms_time_window.dart';

/// One message from the phone's inbox.
class RawSms {
  const RawSms({required this.sender, required this.body, required this.date});

  final String sender;
  final String body;

  /// Delivery time, epoch milliseconds.
  final int date;
}

/// Reads the SMS inbox for a time window. An interface so import logic is tested without a phone.
abstract class SmsReader {
  Future<List<RawSms>> read(SmsTimeWindow window);
}

class AndroidSmsReader implements SmsReader {
  static const MethodChannel _channel = MethodChannel('finance_tracker/sms_channel');

  @override
  Future<List<RawSms>> read(SmsTimeWindow window) async {
    final rows = await _channel.invokeMethod<List<dynamic>>(
      'getSmsMessages',
      {'since_ms': window.sinceMs, 'until_ms': window.untilMs},
    );
    return [
      for (final row in rows ?? const [])
        if (row is Map)
          RawSms(
            sender: row['sender']?.toString() ?? '',
            body: row['body']?.toString() ?? '',
            date: row['date'] is int ? row['date'] as int : DateTime.now().millisecondsSinceEpoch,
          ),
    ];
  }
}
