/// Model representing an allowlisted payment application.
class AppEntry {
  final String packageName;
  final String displayName;
  final String category; // 'UPI', 'Bank', 'Cards'
  bool isEnabled;
  final bool isCustom;

  AppEntry({
    required this.packageName,
    required this.displayName,
    required this.category,
    this.isEnabled = true,
    this.isCustom = false,
  });

  Map<String, dynamic> toJson() {
    return {
      'package_name': packageName,
      'display_name': displayName,
      'category': category,
      'is_enabled': isEnabled,
      'is_custom': isCustom,
    };
  }

  factory AppEntry.fromJson(Map<String, dynamic> json) {
    return AppEntry(
      packageName: json['package_name'] as String,
      displayName: json['display_name'] as String,
      category: json['category'] as String? ?? 'Custom',
      isEnabled: json['is_enabled'] as bool? ?? true,
      isCustom: json['is_custom'] as bool? ?? false,
    );
  }

  /// Default predefined Indian payment, UPI, and bank applications
  static List<AppEntry> getDefaultApps() {
    return [
      // UPI & Digital Wallets
      AppEntry(
        packageName: 'com.google.android.apps.nbu.paisa.user',
        displayName: 'Google Pay',
        category: 'UPI',
      ),
      AppEntry(
        packageName: 'com.phonepe.app',
        displayName: 'PhonePe',
        category: 'UPI',
      ),
      AppEntry(
        packageName: 'net.one97.paytm',
        displayName: 'Paytm',
        category: 'UPI',
      ),
      AppEntry(
        packageName: 'com.dreamplug.androidapp',
        displayName: 'CRED',
        category: 'UPI',
      ),
      AppEntry(
        packageName: 'in.org.npci.upiapp',
        displayName: 'BHIM UPI',
        category: 'UPI',
      ),
      AppEntry(
        packageName: 'in.amazon.mShop.android.shopping',
        displayName: 'Amazon Pay',
        category: 'UPI',
      ),

      // Major Indian Banks
      AppEntry(
        packageName: 'com.snapwork.hdfc',
        displayName: 'HDFC MobileBanking',
        category: 'Bank',
      ),
      AppEntry(
        packageName: 'com.enstage.wibmo.hdfc',
        displayName: 'HDFC PayZapp',
        category: 'Bank',
      ),
      AppEntry(
        packageName: 'com.sbi.lotusintouch',
        displayName: 'SBI YONO',
        category: 'Bank',
      ),
      AppEntry(
        packageName: 'com.sbi.SBIFreedomPlus',
        displayName: 'SBI YONO Lite',
        category: 'Bank',
      ),
      AppEntry(
        packageName: 'com.csam.icici.bank.imobile',
        displayName: 'ICICI iMobile Pay',
        category: 'Bank',
      ),
      AppEntry(
        packageName: 'com.axis.mobile',
        displayName: 'Axis Mobile',
        category: 'Bank',
      ),
      AppEntry(
        packageName: 'com.msf.kbank.mobile',
        displayName: 'Kotak Mobile Banking',
        category: 'Bank',
      ),
      AppEntry(
        packageName: 'com.idfcfirstbank.optimus',
        displayName: 'IDFC FIRST Bank',
        category: 'Bank',
      ),
      AppEntry(
        packageName: 'com.mgs.induspsp',
        displayName: 'IndusInd IndusMobile',
        category: 'Bank',
      ),
      AppEntry(
        packageName: 'com.pnb.pnbone',
        displayName: 'PNB ONE',
        category: 'Bank',
      ),
      AppEntry(
        packageName: 'com.bankofbaroda.mconnect',
        displayName: 'Bank of Baroda bob World',
        category: 'Bank',
      ),

      // Cards
      AppEntry(
        packageName: 'com.ge.capital.kononline',
        displayName: 'SBI Card',
        category: 'Cards',
      ),
      AppEntry(
        packageName: 'com.onecard',
        displayName: 'OneCard',
        category: 'Cards',
      ),

      // Bank & Financial SMS Apps
      AppEntry(
        packageName: 'com.google.android.apps.messaging',
        displayName: 'Messages by Google',
        category: 'SMS',
      ),
      AppEntry(
        packageName: 'com.samsung.android.messaging',
        displayName: 'Samsung Messages',
        category: 'SMS',
      ),
    ];
  }
}
