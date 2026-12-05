import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:wavepass_mobile/core/services/activation_code_service.dart';
import 'package:wavepass_mobile/core/services/notification_service.dart';
import 'package:wavepass_mobile/core/services/staff_role_service.dart';
import 'package:wavepass_mobile/screens/sales_summary_screen.dart';
import 'package:wavepass_mobile/screens/staff_management_screen.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Subscription Countdown & Pre-Expiry Notifications (1a, 1b)', () {
    setUp(() {
      SharedPreferences.setMockInitialValues({});
      AppNotifier.instance.feed.value = [];
    });

    test('getLicenseSummary formats remaining life in days/months and flags <7 days expiringSoon', () async {
      final email = 'venueowner@test.com';
      final fiveDaysOut = DateTime.now().add(const Duration(days: 5)).toIso8601String();
      SharedPreferences.setMockInitialValues({
        'sb-user-email': email,
        ActivationCodeService.keyGlobalActivated: true,
        ActivationCodeService.keyGlobalExpiry: fiveDaysOut,
        'wavepass_venue_activated_$email': true,
        'wavepass_venue_activation_code_$email': 'WP-PAY-TEST-0001',
        'wavepass_venue_activated_expiry_$email': fiveDaysOut,
      });

      final summary = await ActivationCodeService.instance.getLicenseSummary(email);
      expect(summary['active'], isTrue);
      expect(summary['isPermanent'], isFalse);
      expect(summary['isExpiringSoon'], isTrue);
      expect(summary['daysRemaining'], inInclusiveRange(4, 6));
      expect(summary['formattedRemaining'].toString(), contains('day'));
    });

    test('checkAndNotifyPreExpiry emits deduplicated warning notification within 7 days', () async {
      final email = 'renew@test.com';
      final twoDaysOut = DateTime.now().add(const Duration(days: 2)).toIso8601String();
      SharedPreferences.setMockInitialValues({
        'sb-user-email': email,
        ActivationCodeService.keyGlobalActivated: true,
        ActivationCodeService.keyGlobalExpiry: twoDaysOut,
        'wavepass_venue_activated_$email': true,
        'wavepass_venue_activated_expiry_$email': twoDaysOut,
      });

      await ActivationCodeService.instance.checkAndNotifyPreExpiry(email);
      final countAfterFirst = AppNotifier.instance.feed.value
          .where((n) => n.reference?.startsWith('LICENSE_EXPIRY_') == true)
          .length;
      expect(countAfterFirst, 1);

      // Calling a second time for same expiry milestone must not duplicate
      await ActivationCodeService.instance.checkAndNotifyPreExpiry(email);
      final countAfterSecond = AppNotifier.instance.feed.value
          .where((n) => n.reference?.startsWith('LICENSE_EXPIRY_') == true)
          .length;
      expect(countAfterSecond, 1);
    });
  });

  group('Staff / Cashier Role Permissions & UI (4b)', () {
    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      await StaffRoleService.instance.clear();
    });

    test('Cashier role restricts wallet, plans, routers, and staff while allowing POS & summaries', () async {
      await StaffRoleService.instance.setLocalRoleForTesting('Cashier');
      expect(StaffRoleService.instance.isCashier, isTrue);
      expect(StaffRoleService.instance.canSellVouchers, isTrue);
      expect(StaffRoleService.instance.canViewActiveDevices, isTrue);
      expect(StaffRoleService.instance.canViewSalesSummary, isTrue);
      expect(StaffRoleService.instance.canManageWallet, isFalse);
      expect(StaffRoleService.instance.canEditPlans, isFalse);
      expect(StaffRoleService.instance.canManageRouters, isFalse);
      expect(StaffRoleService.instance.canManageStaff, isFalse);

      await StaffRoleService.instance.setLocalRoleForTesting('Owner');
      expect(StaffRoleService.instance.isOwnerOrAdmin, isTrue);
      expect(StaffRoleService.instance.canManageWallet, isTrue);
      expect(StaffRoleService.instance.canManageStaff, isTrue);
    });

    testWidgets('StaffManagementScreen restricts access for Cashiers and renders form for Owners', (tester) async {
      await StaffRoleService.instance.setLocalRoleForTesting('Cashier');
      await tester.pumpWidget(const MaterialApp(home: StaffManagementScreen()));
      await tester.pumpAndSettle();
      expect(find.textContaining('Only Venue Owners and Admins'), findsOneWidget);

      await StaffRoleService.instance.setLocalRoleForTesting('Owner');
      await tester.pumpWidget(const MaterialApp(home: StaffManagementScreen()));
      await tester.pumpAndSettle();
      expect(find.text('CASHIER ACCESS RULES'), findsOneWidget);
      expect(find.byKey(const Key('staff_email_input')), findsOneWidget);
    });
  });

  group('Daily / Weekly / Monthly Sales Summary Screen (4c)', () {
    setUp(() {
      SharedPreferences.setMockInitialValues({});
    });

    testWidgets('SalesSummaryScreen renders period chips, revenue cards, and share/PDF actions', (tester) async {
      await tester.pumpWidget(const MaterialApp(home: SalesSummaryScreen()));
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('sales_period_daily')), findsOneWidget);
      expect(find.byKey(const Key('sales_period_weekly')), findsOneWidget);
      expect(find.byKey(const Key('sales_period_monthly')), findsOneWidget);
      expect(find.text('Paystack Online'), findsOneWidget);
      expect(find.text('Cash / Counter'), findsOneWidget);
      expect(find.byKey(const Key('sales_summary_share_btn')), findsOneWidget);
      expect(find.byKey(const Key('sales_summary_pdf_btn')), findsOneWidget);

      await tester.tap(find.byKey(const Key('sales_period_daily')));
      await tester.pumpAndSettle();
      expect(find.textContaining('DAILY (LAST 24H) REVENUE'), findsOneWidget);
    });
  });
}
