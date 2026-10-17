/// Cheap on-device screen that decides which SMS may leave the phone.
///
/// Its job is privacy and bandwidth, not accuracy: the server's rule engine makes the real
/// decision. So this errs on the side of keeping anything that might be a payment, and drops only
/// what can never be one: messages from personal phone numbers (chats), DLT-promotional senders,
/// and texts with no number or no money-related word at all.
class SmsPrefilter {
  SmsPrefilter._();

  /// Promotional sender headers end in "-P", e.g. "AD-JIOPAY-P".
  static final RegExp _promotionalHeader = RegExp(r'^(?:[A-Z]{2}-)?[A-Z0-9&]{3,11}-P$');

  /// Purely numeric senders: long ones are people, short ones (<= 9 digits) are bank short codes.
  static final RegExp _numericSender = RegExp(r'^\+?[\d\s\-]+$');

  static final RegExp _digit = RegExp(r'\d');

  /// Any word a payment confirmation, receipt, mandate or cashback credit could contain.
  static final RegExp _moneyWord = RegExp(
    r'debited|credited|deducted|withdrawn|spent|paid|sent|received|transferred|deposited|refund|'
    r'cashback|recharge|payment|mandate|auto-?pay|automatic|purchase|txn|transaction|app\s*no',
    caseSensitive: false,
  );

  /// Why a message must stay on the phone, or `null` if it may be uploaded.
  static String? rejectReason(String sender, String body) {
    final text = body.trim();
    if (text.isEmpty) return 'empty';

    final from = sender.trim().toUpperCase();
    if (from.isNotEmpty) {
      if (_numericSender.hasMatch(from)) {
        final digits = from.replaceAll(RegExp(r'\D'), '');
        if (digits.length >= 10) return 'personal_number';
      } else if (_promotionalHeader.hasMatch(from)) {
        return 'promotional_sender';
      }
    }

    if (!_digit.hasMatch(text)) return 'no_number';
    if (!_moneyWord.hasMatch(text)) return 'no_money_word';
    return null;
  }

  static bool shouldUpload(String sender, String body) => rejectReason(sender, body) == null;
}
