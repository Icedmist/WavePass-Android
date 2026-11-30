import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:wavepass_mobile/core/services/router_discovery_service.dart';
import 'package:wavepass_mobile/core/services/voucher_history_service.dart';
import 'package:wavepass_mobile/screens/router_setup_screen.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Multi-MikroTik Account Support', () {
    setUp(() {
      SharedPreferences.setMockInitialValues({});
      RouterDiscoveryService.routersNotifier.value = const [];
      RouterDiscoveryService.activeRouterIdNotifier.value = null;
    });

    test('migrates legacy single-router SharedPreferences into multi-router fleet', () async {
      SharedPreferences.setMockInitialValues({
        RouterDiscoveryService.keyRouterLocalIp: '192.168.88.1',
        RouterDiscoveryService.keyRouterUsername: 'admin',
        RouterDiscoveryService.keyRouterPassword: 'secret',
      });

      final routers = await RouterDiscoveryService.loadRouters();
      expect(routers.length, 1);
      expect(routers.first.localIp, '192.168.88.1');
      expect(routers.first.password, 'secret');
      expect(RouterDiscoveryService.activeRouterIdNotifier.value, routers.first.id);
    });

    test('adds, switches, edits, and removes multiple MikroTik routers on the same account', () async {
      final r1 = await RouterDiscoveryService.saveRouter(
        const RouterProfile(
          id: 'r-main',
          name: 'Main Floor MikroTik',
          localIp: '192.168.88.1',
          username: 'admin',
          password: 'pw1',
        ),
        setActive: true,
        syncCloud: false,
      );
      final r2 = await RouterDiscoveryService.saveRouter(
        const RouterProfile(
          id: 'r-upstairs',
          name: 'Upstairs Lounge AP',
          localIp: '192.168.88.2',
          tunnelEndpoint: 'https://tunnel.nexawavepass.com/upstairs',
          username: 'admin',
          password: 'pw2',
        ),
        setActive: false,
        syncCloud: false,
      );

      var list = await RouterDiscoveryService.loadRouters();
      expect(list.length, 2);
      expect(list.map((e) => e.name), containsAll(['Main Floor MikroTik', 'Upstairs Lounge AP']));
      expect(RouterDiscoveryService.activeRouterIdNotifier.value, r1.id);

      // Switching active router updates legacy SharedPreferences keys seamlessly
      await RouterDiscoveryService.setActiveRouter(r2.id);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString(RouterDiscoveryService.keyRouterLocalIp), '192.168.88.2');
      expect(prefs.getString(RouterDiscoveryService.keyRouterPassword), 'pw2');
      expect(prefs.getString(RouterDiscoveryService.keyRouterTunnelEndpoint), 'https://tunnel.nexawavepass.com/upstairs');

      // Removing a router preserves remaining routers and updates active router
      await RouterDiscoveryService.removeRouter(r2.id);
      list = await RouterDiscoveryService.loadRouters();
      expect(list.length, 1);
      expect(list.first.id, r1.id);
      expect(RouterDiscoveryService.activeRouterIdNotifier.value, r1.id);
    });

    test('rejects blacklisted upstream ISP gateways when adding a router', () async {
      expect(
        () => RouterDiscoveryService.saveRouter(
          const RouterProfile(
            id: 'r-bad',
            name: 'Starlink Dish',
            localIp: '192.168.1.1',
          ),
          syncCloud: false,
        ),
        throwsArgumentError,
      );
    });
  });

  group('Auto-Rejoin & Portal Script Hardening', () {
    test('onLoginScript uses mac-cookie + MAC lock + cloud voucher-login (without bypassed ip-binding)', () {
      const script = RouterDiscoveryService.onLoginScript;
      expect(script, contains('mac-address=\$curMac'));
      expect(script, contains('https://api.nexawavepass.com/api/v1/portal/voucher-login'));
      expect(script, contains('/system scheduler add name=\$sn'));
      expect(script, isNot(contains('ip-binding add')));
    });

    test('standard duration profiles enable idle-timeout=none, keepalive=10m, and mac-cookie', () {
      final profiles = RouterDiscoveryService.standardDurationProfiles
          .where((p) => p['name'] != 'wp-payment-trial')
          .toList();
      expect(profiles, isNotEmpty);
      for (final p in profiles) {
        expect(p['idle-timeout'], 'none');
        expect(p['keepalive-timeout'], '10m');
        expect(p['add-mac-cookie'], 'yes');
        expect(p['mac-cookie-timeout'], '3d');
      }
    });

    test('login.html and status.html call idempotent /api/v1/portal/voucher-login and /retrieve-voucher', () {
      final loginHtml = RouterSetupScreen.generateLoginHtml(
        'Test Venue',
        'test-venue',
        null,
        true,
        false,
        null,
        'onyx',
        null,
        null,
        'venue-uuid-123',
      );
      expect(loginHtml, contains('notifyCloudVoucherLogin'));
      expect(loginHtml, contains('https://api.nexawavepass.com/api/v1/portal/voucher-login'));
      expect(loginHtml, contains('keepalive: true'));
      expect(loginHtml, contains('https://api.nexawavepass.com/api/v1/portal/retrieve-voucher'));

      final statusHtml = RouterSetupScreen.generateStatusHtml('Test Venue', 'test-venue', 'venue-uuid-123');
      expect(statusHtml, contains('https://api.nexawavepass.com/api/v1/portal/voucher-login'));
      expect(statusHtml, isNot(contains('/rest/v1/Voucher?displayCodeEnc=')));
    });
  });

  group('Voucher Status Lifecycle', () {
    test('VoucherRecord computes effectiveStatus, expiry, and preserves routerName', () {
      final active = VoucherRecord(
        code: '123456',
        planTitle: '30m Pass',
        price: '₦500',
        durationSeconds: 1800,
        createdAt: DateTime.now().subtract(const Duration(minutes: 5)),
        usedAt: DateTime.now().subtract(const Duration(minutes: 5)),
        expiresAt: DateTime.now().add(const Duration(minutes: 25)),
        status: 'in_use',
        isOnline: true,
        routerName: 'Upstairs AP',
      );
      expect(active.effectiveStatus, 'in_use');
      expect(active.isExpired, isFalse);

      final roundTripped = VoucherRecord.fromJson(active.toJson());
      expect(roundTripped.routerName, 'Upstairs AP');
      expect(roundTripped.effectiveStatus, 'in_use');

      final expired = VoucherRecord(
        code: '654321',
        planTitle: '30m Pass',
        price: '₦500',
        durationSeconds: 1800,
        createdAt: DateTime.now().subtract(const Duration(hours: 2)),
        usedAt: DateTime.now().subtract(const Duration(hours: 1)),
        status: 'in_use',
      );
      expect(expired.isExpired, isTrue);
      expect(expired.effectiveStatus, 'expired');
    });
  });
}
