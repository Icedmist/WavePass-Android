import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:wavepass_mobile/core/services/activation_code_service.dart';
import 'package:wavepass_mobile/core/services/system_admin_service.dart';
import 'package:wavepass_mobile/core/services/voucher_history_service.dart';
import 'package:wavepass_mobile/screens/venue_activation_screen.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('SystemAdminService Tests', () {
    setUp(() {
      SharedPreferences.setMockInitialValues({});
    });

    test('isSystemAdmin correctly recognizes super admin email', () async {
      final service = SystemAdminService.instance;
      expect(await service.isSystemAdmin('talk2icedmist@gmail.com'), isTrue);
      expect(await service.isSystemAdmin('TALK2ICEDMIST@GMAIL.COM'), isTrue);
      expect(await service.isSystemAdmin('talk2icedmist@gmail.com '), isTrue);
      expect(await service.isSystemAdmin('user@example.com'), isFalse);
    });

    test('isSystemAdmin recognizes stored admin_token', () async {
      SharedPreferences.setMockInitialValues({
        'admin_token': 'secret-admin-jwt-token',
        'sb-user-email': 'otheradmin@nexawavepass.com',
      });

      final service = SystemAdminService.instance;
      expect(await service.isSystemAdmin(), isTrue);
    });

    test('isSystemAdmin returns false for regular user without token', () async {
      SharedPreferences.setMockInitialValues({
        'sb-user-email': 'regular_owner@venue.com',
      });

      final service = SystemAdminService.instance;
      expect(await service.isSystemAdmin(), isFalse);
    });
  });

  group('ActivationCodeService Tests', () {
    setUp(() {
      SharedPreferences.setMockInitialValues({});
    });

    test('super admin account is permanently activated without code', () async {
      final service = ActivationCodeService.instance;
      expect(await service.isAccountActivated('talk2icedmist@gmail.com'), isTrue);
      expect(await service.isAccountActivated('TALK2ICEDMIST@GMAIL.COM'), isTrue);
    });

    test('regular accounts start unactivated', () async {
      final service = ActivationCodeService.instance;
      expect(await service.isAccountActivated('new_venue_owner@gmail.com'), isFalse);
    });

    test('offline redeem without backend does NOT activate (no format fallback)', () async {
      final service = ActivationCodeService.instance;
      final testEmail = 'new_venue_owner@gmail.com';

      // Initially not activated
      expect(await service.isAccountActivated(testEmail), isFalse);

      // Redeem with no backend reachable must fail, not locally self-activate
      final result = await service.redeemActivationCode(
        code: 'WP-ACT-TEST-0001',
        email: testEmail,
      );

      expect(result['ok'], isFalse);
      expect(await service.isAccountActivated(testEmail), isFalse);
      expect(await service.getActivatedCode(testEmail), isNull);
    });

    test('expired local activation locks the account even offline', () async {
      final service = ActivationCodeService.instance;
      final testEmail = 'expired_owner@gmail.com';
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool('wavepass_venue_activated_$testEmail', true);
      await prefs.setString(
        'wavepass_venue_activated_expiry_$testEmail',
        DateTime.now().subtract(const Duration(days: 1)).toIso8601String(),
      );

      expect(await service.isAccountActivated(testEmail), isFalse);
      expect(await service.getLastExpired(), isNotNull);
    });

    test('rejects empty or malformed activation codes', () async {
      final service = ActivationCodeService.instance;
      final result = await service.redeemActivationCode(
        code: '   ',
        email: 'user@test.com',
      );

      expect(result['ok'], isFalse);
      expect(result['error'], contains('Activation code is required'));
    });

    test('requestActivationCode validates email presence and format', () async {
      final service = ActivationCodeService.instance;
      final resEmpty = await service.requestActivationCode(email: '');
      expect(resEmpty['ok'], isFalse);
      expect(resEmpty['error'], contains('valid email address'));

      final resInvalid = await service.requestActivationCode(email: 'invalid-email');
      expect(resInvalid['ok'], isFalse);
      expect(resInvalid['error'], contains('valid email address'));
    });
  });

  group('Voucher Purge Tests', () {
    setUp(() {
      SharedPreferences.setMockInitialValues({});
    });

    test('purgeExpiredVouchers removes only expired vouchers from storage', () async {
      final service = VoucherHistoryService.instance;

      // Add 1 unused voucher
      await service.recordVoucher(
        code: 'WP-VALID-1',
        planTitle: '1 Hour Pass',
        price: '₦200',
        durationSeconds: 3600,
      );

      // Add another valid voucher
      await service.recordVoucher(
        code: 'WP-VALID-2',
        planTitle: '2 Hour Pass',
        price: '₦400',
        durationSeconds: 7200,
      );

      // Add 2 expired vouchers
      await service.recordVoucher(
        code: 'WP-EXPIRED-1',
        planTitle: '30 Min Pass',
        price: '₦100',
        durationSeconds: 1800,
      );
      await service.expireVoucher('WP-EXPIRED-1');

      await service.recordVoucher(
        code: 'WP-EXPIRED-2',
        planTitle: '6 Hour Pass',
        price: '₦1000',
        durationSeconds: 21600,
      );
      await service.expireVoucher('WP-EXPIRED-2');

      final beforePurge = await service.getHistory();
      expect(beforePurge.length, 4);
      expect(beforePurge.where((v) => v.status == 'expired').length, 2);

      // Execute purge
      final purgedCount = await service.purgeExpiredVouchers();
      expect(purgedCount, 2);

      final afterPurge = await service.getHistory();
      expect(afterPurge.length, 2);
      expect(afterPurge.any((v) => v.code == 'WP-EXPIRED-1'), isFalse);
      expect(afterPurge.any((v) => v.code == 'WP-EXPIRED-2'), isFalse);
      expect(afterPurge.any((v) => v.code == 'WP-VALID-1'), isTrue);
      expect(afterPurge.any((v) => v.code == 'WP-VALID-2'), isTrue);
    });
  });

  group('Paystack Automatic Activation Pricing & UI Tests', () {
    setUp(() {
      SharedPreferences.setMockInitialValues({});
    });

    test('calculates ₦70,000 for 1 year and ₦7,000/month for less than a year', () {
      expect(ActivationCodeService.yearlyPriceNgn, 70000);
      expect(ActivationCodeService.monthlyPriceNgn, 7000);
      expect(ActivationCodeService.yearlySavingsNgn, 14000);

      expect(ActivationCodeService.calculatePriceNgn(isYearly: true), 70000);
      expect(ActivationCodeService.calculatePriceNgn(isYearly: false, months: 1), 7000);
      expect(ActivationCodeService.calculatePriceNgn(isYearly: false, months: 3), 21000);
      expect(ActivationCodeService.calculatePriceNgn(isYearly: false, months: 6), 42000);
      expect(ActivationCodeService.calculatePriceNgn(isYearly: false, months: 11), 77000);
      expect(ActivationCodeService.calculatePriceNgn(isYearly: false, months: 12), 70000);

      expect(ActivationCodeService.formatNaira(70000), '₦70,000');
      expect(ActivationCodeService.formatNaira(7000), '₦7,000');
      expect(ActivationCodeService.formatNaira(21000), '₦21,000');
    });

    testWidgets('VenueActivationScreen toggles between ₦70,000 yearly and ₦7,000/month plans', (tester) async {
      await tester.pumpWidget(const MaterialApp(home: VenueActivationScreen()));
      await tester.pumpAndSettle();

      // Default is 1 Year (₦70,000)
      expect(find.text('Pay ₦70,000 with Paystack'), findsOneWidget);

      // Tap Monthly plan (₦7,000/mo)
      await tester.tap(find.byKey(const Key('activation_plan_monthly')));
      await tester.pumpAndSettle();
      expect(find.text('1 month'), findsOneWidget);
      expect(find.text('Pay ₦7,000 with Paystack'), findsOneWidget);

      // Increment to 3 months -> ₦21,000
      await tester.tap(find.byKey(const Key('activation_months_plus')));
      await tester.pump();
      await tester.tap(find.byKey(const Key('activation_months_plus')));
      await tester.pumpAndSettle();
      expect(find.text('3 months'), findsOneWidget);
      expect(find.text('Pay ₦21,000 with Paystack'), findsOneWidget);

      // Switch back to Yearly -> ₦70,000
      await tester.tap(find.byKey(const Key('activation_plan_yearly')));
      await tester.pumpAndSettle();
      expect(find.text('Pay ₦70,000 with Paystack'), findsOneWidget);
    });
  });
}
