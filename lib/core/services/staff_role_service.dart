import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'supabase_service.dart';
import 'venue_state_service.dart';
import 'wavepass_api.dart';

/// Manages the signed-in user's venue role & permissions (Owner, Admin, Cashier, Operator).
/// Cashiers can sell & print vouchers, view voucher lifecycle, active devices, and sales
/// summaries, while Wallet/Cashouts, Plan editing, Router setup, and Staff management are
/// restricted to Owners and Admins.
class StaffRoleService {
  StaffRoleService._();
  static final StaffRoleService instance = StaffRoleService._();

  static const String _keyRole = 'wavepass_staff_role';
  static const String _superAdminEmail = 'talk2icedmist@gmail.com';

  final ValueNotifier<String> roleNotifier = ValueNotifier<String>('Owner');

  String get currentRole => roleNotifier.value;
  bool get isCashier {
    final r = currentRole.toLowerCase();
    return r == 'cashier' || r == 'operator' || r == 'viewer';
  }

  bool get isOwnerOrAdmin => !isCashier;
  bool get canSellVouchers => true;
  bool get canViewActiveDevices => true;
  bool get canViewSalesSummary => true;
  bool get canManageWallet => isOwnerOrAdmin;
  bool get canEditPlans => isOwnerOrAdmin;
  bool get canManageRouters => isOwnerOrAdmin;
  bool get canManageStaff => isOwnerOrAdmin;

  Future<void> warmCache() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final saved = prefs.getString(_keyRole);
      if (saved != null && saved.isNotEmpty) {
        roleNotifier.value = saved;
      }
    } catch (_) {}
  }

  Future<String> refreshRole({String? email, String? venueId}) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final resolvedEmail = (email ??
              prefs.getString('sb-user-email') ??
              SupabaseService.instance.currentUser?.email ??
              '')
          .toLowerCase()
          .trim();

      if (resolvedEmail.isEmpty || resolvedEmail == _superAdminEmail) {
        roleNotifier.value = 'Owner';
        await prefs.setString(_keyRole, 'Owner');
        return 'Owner';
      }

      final vid = venueId ?? VenueStateService.instance.currentVenueId;
      final res = await WavePassApi.instance.getMyStaffRole(
        email: resolvedEmail,
        venueId: vid,
      );
      if (res['ok'] == true && res['role'] != null) {
        final role = res['role'].toString();
        roleNotifier.value = role;
        await prefs.setString(_keyRole, role);
        return role;
      }
    } catch (e) {
      debugPrint('[StaffRoleService] refreshRole note: $e');
    }
    return roleNotifier.value;
  }

  Future<void> setLocalRoleForTesting(String role) async {
    roleNotifier.value = role;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_keyRole, role);
  }

  Future<void> clear() async {
    roleNotifier.value = 'Owner';
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(_keyRole);
    } catch (_) {}
  }
}
