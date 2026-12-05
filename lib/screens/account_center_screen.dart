import 'dart:async';
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../core/router/app_router.dart';
import '../core/services/supabase_service.dart';
import '../core/services/venue_state_service.dart';
import '../core/services/router_discovery_service.dart';
import '../core/services/wavepass_api.dart';
import '../core/services/system_admin_service.dart';
import '../core/services/activation_code_service.dart';
import '../core/services/staff_role_service.dart';
import '../core/services/app_update_service.dart';
import '../core/services/voucher_history_service.dart';
import '../core/services/notification_service.dart';
import '../core/theme/app_theme.dart';

class AccountCenterScreen extends StatefulWidget {
  const AccountCenterScreen({super.key});

  @override
  State<AccountCenterScreen> createState() => _AccountCenterScreenState();
}

class _AccountCenterScreenState extends State<AccountCenterScreen> {
  final _nameController = TextEditingController();
  final _emailController = TextEditingController();

  final _currentPasswordController = TextEditingController();
  final _newPasswordController = TextEditingController();
  final _confirmPasswordController = TextEditingController();
  bool _obscureCurrent = true;
  bool _obscureNew = true;
  bool _obscureConfirm = true;

  // Router Hardware Admin Credentials
  final _routerIpController = TextEditingController(text: '192.168.88.1');
  final _routerUserController = TextEditingController(text: 'admin');
  final _routerPassController = TextEditingController();
  bool _obscureRouterPass = true;
  bool _savingRouterCreds = false;

  final _venueNameController = TextEditingController();

  bool _loadingProfile = false;
  bool _savingProfile = false;
  bool _changingPassword = false;
  bool _savingVenue = false;
  bool _isSystemAdmin = false;
  Map<String, dynamic>? _licenseSummary;

  @override
  void initState() {
    super.initState();
    _loadInitialData();
  }

  @override
  void dispose() {
    _nameController.dispose();
    _emailController.dispose();
    _currentPasswordController.dispose();
    _newPasswordController.dispose();
    _confirmPasswordController.dispose();
    _venueNameController.dispose();
    _routerIpController.dispose();
    _routerUserController.dispose();
    _routerPassController.dispose();
    super.dispose();
  }

  Future<void> _loadInitialData() async {
    setState(() => _loadingProfile = true);
    try {
      final user = SupabaseService.instance.currentUser;
      final prefs = await SharedPreferences.getInstance();
      final savedEmail = prefs.getString('sb-user-email') ?? user?.email ?? '';
      _emailController.text = savedEmail;
      _nameController.text = user?.userMetadata?['name']?.toString() ?? 'Venue Owner';

      final isAdmin = savedEmail.isNotEmpty && await SystemAdminService.instance.isSystemAdmin(savedEmail);
      final licenseSummary = await ActivationCodeService.instance.getLicenseSummary(savedEmail);
      await StaffRoleService.instance.refreshRole(email: savedEmail);
      if (mounted) {
        setState(() {
          _isSystemAdmin = isAdmin;
          _licenseSummary = licenseSummary;
        });
      }

      var venue = VenueStateService.instance.currentVenue;
      venue ??= await VenueStateService.instance.refreshVenue();

      if (mounted && venue != null) {
        _venueNameController.text = venue['name']?.toString() ?? 'My Venue';
      }

      final savedRouterIp = prefs.getString(RouterDiscoveryService.keyRouterLocalIp);
      if (savedRouterIp != null && RouterDiscoveryService.isForbiddenIspGateway(savedRouterIp)) {
        await prefs.remove(RouterDiscoveryService.keyRouterLocalIp);
      }
      final initialRouterIp = (savedRouterIp != null && !RouterDiscoveryService.isForbiddenIspGateway(savedRouterIp))
          ? savedRouterIp
          : '192.168.88.1';
      final savedRouterUser = prefs.getString(RouterDiscoveryService.keyRouterUsername) ?? 'admin';
      final savedRouterPass = prefs.getString(RouterDiscoveryService.keyRouterPassword) ?? '';
      if (mounted) {
        _routerIpController.text = initialRouterIp;
        _routerUserController.text = savedRouterUser;
        _routerPassController.text = savedRouterPass;
      }
    } catch (_) {
    } finally {
      if (mounted) setState(() => _loadingProfile = false);
    }
  }

  Future<void> _handleUpdateProfile() async {
    final name = _nameController.text.trim();
    final email = _emailController.text.trim();
    if (email.isEmpty) {
      _showToast('Email address is required', isError: true);
      return;
    }

    setState(() => _savingProfile = true);
    try {
      await WavePassApi.instance.updateProfile(
        email: email,
        name: name,
        newEmail: email,
      );

      try {
        await SupabaseService.instance.client.auth.updateUser(
          UserAttributes(email: email, data: {'name': name}),
        );
      } catch (_) {}

      final prefs = await SharedPreferences.getInstance();
      await prefs.setString('sb-user-email', email);

      if (mounted) {
        _showToast('Profile details updated successfully');
      }
    } catch (e) {
      if (mounted) _showToast('Failed to update profile: $e', isError: true);
    } finally {
      if (mounted) setState(() => _savingProfile = false);
    }
  }

  Future<void> _handleChangePassword() async {
    final current = _currentPasswordController.text.trim();
    final newPass = _newPasswordController.text.trim();
    final confirm = _confirmPasswordController.text.trim();

    if (current.isEmpty || newPass.isEmpty) {
      _showToast('Current and new passwords are required', isError: true);
      return;
    }
    if (newPass.length < 6) {
      _showToast('New password must be at least 6 characters', isError: true);
      return;
    }
    if (newPass != confirm) {
      _showToast('New passwords do not match', isError: true);
      return;
    }

    setState(() => _changingPassword = true);
    try {
      final email = _emailController.text.trim();
      final res = await WavePassApi.instance.changePassword(
        email: email,
        currentPassword: current,
        newPassword: newPass,
      );

      if (res['ok'] == false) {
        throw Exception(res['error'] ?? 'Incorrect current password');
      }

      try {
        await SupabaseService.instance.client.auth.updateUser(
          UserAttributes(password: newPass),
        );
      } catch (_) {}

      _currentPasswordController.clear();
      _newPasswordController.clear();
      _confirmPasswordController.clear();

      if (mounted) {
        _showToast('Password changed successfully');
      }
    } catch (e) {
      if (mounted) _showToast('Failed to change password: $e', isError: true);
    } finally {
      if (mounted) setState(() => _changingPassword = false);
    }
  }

  Future<void> _handleUpdateRouterCredentials() async {
    final ip = _routerIpController.text.trim().isNotEmpty ? _routerIpController.text.trim() : '192.168.88.1';
    if (RouterDiscoveryService.isForbiddenIspGateway(ip)) {
      _showToast('$ip is an upstream ISP modem/dish gateway (e.g. Starlink dish) and cannot be targeted as the MikroTik router.', isError: true);
      return;
    }
    final user = _routerUserController.text.trim().isNotEmpty ? _routerUserController.text.trim() : 'admin';
    final pass = _routerPassController.text.trim();

    setState(() => _savingRouterCreds = true);
    try {
      final res = await RouterDiscoveryService.updateRouterAdminPassword(
        newPassword: pass,
        ip: ip,
        username: user,
      );

      if (mounted) {
        if (res['hardwareUpdated'] == true) {
          _showToast('Router password successfully updated on hardware & saved in app!');
        } else {
          _showToast('Router password saved! All active device & voucher features will use this password.');
        }
      }
    } catch (e) {
      if (mounted) _showToast('Failed to update router password: $e', isError: true);
    } finally {
      if (mounted) setState(() => _savingRouterCreds = false);
    }
  }

  Future<void> _handleUpdateVenue() async {
    final name = _venueNameController.text.trim();

    if (name.isEmpty) {
      _showToast('Venue name is required', isError: true);
      return;
    }

    setState(() => _savingVenue = true);
    try {
      await VenueStateService.instance.updateVenue(name: name);

      if (mounted) {
        _showToast('Venue details updated');
      }
    } catch (e) {
      if (mounted) _showToast('Failed to update venue: $e', isError: true);
    } finally {
      if (mounted) setState(() => _savingVenue = false);
    }
  }

  Future<void> _handleDeleteAccount() async {
    final passwordCtrl = TextEditingController();
    bool obscureDelPass = true;
    String? deleteErr;
    bool deleting = false;

    final confirmed = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
          title: Row(
            children: const [
              Icon(Icons.warning_amber_rounded, color: AppColors.accentRed, size: 24),
              SizedBox(width: 8),
              Text('Delete Account', style: TextStyle(fontWeight: FontWeight.w900, fontSize: 17, color: AppColors.primary)),
            ],
          ),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'Are you sure? This will permanently delete your operator credentials and revoke venue access. This action cannot be undone.',
                  style: TextStyle(fontSize: 13, color: AppColors.textLight, height: 1.4),
                ),
                const SizedBox(height: 16),
                const Text(
                  'CONFIRM YOUR PASSWORD',
                  style: TextStyle(fontSize: 10, fontWeight: FontWeight.w800, color: AppColors.textMuted, letterSpacing: 0.5),
                ),
                const SizedBox(height: 6),
                TextField(
                  controller: passwordCtrl,
                  obscureText: obscureDelPass,
                  decoration: InputDecoration(
                    hintText: '••••••••••••',
                    suffixIcon: IconButton(
                      icon: Icon(obscureDelPass ? Icons.visibility_outlined : Icons.visibility_off_outlined, size: 18, color: AppColors.textLight),
                      onPressed: () => setDialogState(() => obscureDelPass = !obscDelPass(obscureDelPass)),
                    ),
                  ),
                ),
                if (deleteErr != null) ...[
                  const SizedBox(height: 10),
                  Text(deleteErr!, style: const TextStyle(fontSize: 12, color: AppColors.accentRedDark, fontWeight: FontWeight.w600)),
                ],
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: deleting ? null : () => Navigator.of(ctx).pop(false),
              child: const Text('Cancel', style: TextStyle(color: AppColors.textLight, fontWeight: FontWeight.w700)),
            ),
            ElevatedButton(
              onPressed: deleting
                  ? null
                  : () async {
                      final p = passwordCtrl.text.trim();
                      if (p.isEmpty) {
                        setDialogState(() => deleteErr = 'Password is required to delete account.');
                        return;
                      }
                      setDialogState(() {
                        deleting = true;
                        deleteErr = null;
                      });
                      try {
                        final res = await WavePassApi.instance.deleteAccount(
                          email: _emailController.text.trim(),
                          password: p,
                        );
                        if (res['ok'] == false) {
                          throw Exception(res['error'] ?? 'Incorrect password');
                        }
                        if (ctx.mounted) Navigator.of(ctx).pop(true);
                      } catch (err) {
                        setDialogState(() {
                          deleting = false;
                          deleteErr = err.toString().replaceAll('Exception: ', '');
                        });
                      }
                    },
              style: ElevatedButton.styleFrom(backgroundColor: AppColors.accentRed),
              child: deleting
                  ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                  : const Text('Delete Permanently', style: TextStyle(fontWeight: FontWeight.w800)),
            ),
          ],
        ),
      ),
    );

    if (confirmed == true) {
      await _signOutUser();
      if (mounted) {
        _showToast('Account deleted successfully');
        context.go(AppRouter.login);
      }
    }
  }

  bool obscDelPass(bool val) => !val;

  Future<void> _signOutUser() async {
    try {
      AppNotifier.instance.stopPaymentPolling();
      VoucherHistoryService.instance.stopMonitoring();
      VoucherHistoryService.instance.stopPeriodicSync();
      await SupabaseService.instance.signOut();
    } catch (_) {}
    try {
      final prefs = await SharedPreferences.getInstance();
      final currentEmail = prefs.getString('sb-user-email');
      if (currentEmail != null && currentEmail.isNotEmpty) {
        await prefs.setString('sb-last-signed-in-email', currentEmail);
      }
      await prefs.remove('sb-user-email');
      await prefs.remove('admin_token');
      await VenueStateService.instance.clearVenue(preserveUserCache: true);
    } catch (_) {}
  }

  Future<void> _handleSignOut() async {
    await _signOutUser();
    if (mounted) {
      context.go(AppRouter.login);
    }
  }

  bool _checkingForUpdates = false;

  Future<void> _handleCheckForUpdates() async {
    setState(() => _checkingForUpdates = true);
    try {
      final update = await AppUpdateService.instance.checkForUpdate(force: true);
      if (!mounted) return;
      if (update.hasUpdate) {
        AppUpdateService.instance.showUpdateDialog(context, update);
      } else {
        _showToast('WavePass is up to date (v${AppUpdateService.instance.currentVersion})');
      }
    } catch (e) {
      if (mounted) _showToast('Could not check for updates: $e', isError: true);
    } finally {
      if (mounted) setState(() => _checkingForUpdates = false);
    }
  }

  void _showToast(String msg, {bool isError = false}) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(msg),
        backgroundColor: isError ? AppColors.accentRed : AppColors.accentGreen,
        behavior: SnackBarBehavior.floating,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.white,
      appBar: AppBar(
        backgroundColor: AppColors.white,
        elevation: 0,
        leading: IconButton(
          icon: const Icon(Icons.arrow_back_ios_rounded, color: AppColors.primary, size: 18),
          onPressed: () => context.canPop() ? context.pop() : context.go(AppRouter.dashboard),
        ),
        title: const Text(
          'Account Center',
          style: TextStyle(fontSize: 18, fontWeight: FontWeight.w900, color: AppColors.primary),
        ),
        actions: [
          TextButton.icon(
            onPressed: _handleSignOut,
            icon: const Icon(Icons.logout_rounded, color: AppColors.accentRed, size: 16),
            label: const Text('Sign Out', style: TextStyle(color: AppColors.accentRed, fontWeight: FontWeight.w800, fontSize: 12)),
          ),
        ],
      ),
      body: _loadingProfile
          ? const Center(child: CircularProgressIndicator(color: AppColors.primary))
          : ListView(
              padding: const EdgeInsets.fromLTRB(20, 8, 20, 32),
              children: [
                // Header Banner
                Container(
                  padding: const EdgeInsets.all(20),
                  decoration: BoxDecoration(color: AppColors.primary, borderRadius: BorderRadius.circular(24)),
                  child: Row(
                    children: [
                      ClipRRect(
                        borderRadius: BorderRadius.circular(14),
                        child: Image.asset('assets/images/logo.png', width: 44, height: 44, fit: BoxFit.cover),
                      ),
                      const SizedBox(width: 14),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              _emailController.text.isNotEmpty ? _emailController.text : 'Venue Owner',
                              style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w800, fontSize: 14),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                            Text(
                              '${_venueNameController.text} • Role: Owner',
                              style: const TextStyle(color: Colors.white70, fontSize: 11),
                            ),
                            const SizedBox(height: 6),
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                              decoration: BoxDecoration(color: Colors.white.withValues(alpha: 0.12), borderRadius: BorderRadius.circular(8)),
                              child: const Text('ONLINE • VERIFIED', style: TextStyle(color: AppColors.accentGreen, fontSize: 9, fontWeight: FontWeight.w800, fontFamily: 'monospace')),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 20),

                if (_isSystemAdmin) ...[
                  Container(
                    decoration: BoxDecoration(
                      gradient: const LinearGradient(
                        colors: [Color(0xFF0F172A), Color(0xFF1E293B)],
                        begin: Alignment.topLeft,
                        end: Alignment.bottomRight,
                      ),
                      borderRadius: BorderRadius.circular(20),
                      border: Border.all(color: const Color(0xFF00E5FF).withValues(alpha: 0.3)),
                      boxShadow: [
                        BoxShadow(
                          color: const Color(0xFF00E5FF).withValues(alpha: 0.1),
                          blurRadius: 16,
                          offset: const Offset(0, 4),
                        ),
                      ],
                    ),
                    padding: const EdgeInsets.all(18),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Container(
                              padding: const EdgeInsets.all(8),
                              decoration: BoxDecoration(
                                color: const Color(0xFF00E5FF).withValues(alpha: 0.15),
                                borderRadius: BorderRadius.circular(10),
                              ),
                              child: const Icon(Icons.admin_panel_settings_rounded, color: Color(0xFF00E5FF), size: 22),
                            ),
                            const SizedBox(width: 12),
                            const Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    'SYSTEM ADMINISTRATOR',
                                    style: TextStyle(color: Color(0xFF00E5FF), fontSize: 13, fontWeight: FontWeight.w900, letterSpacing: 1.1),
                                  ),
                                  Text(
                                    'Full fleet monitor, audits, controls & activation codes',
                                    style: TextStyle(color: Colors.white70, fontSize: 11),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 14),
                        ElevatedButton.icon(
                          onPressed: () => context.push(AppRouter.systemAdmin),
                          icon: const Icon(Icons.dashboard_customize_rounded, size: 16),
                          label: const Text('LAUNCH SYSTEM ADMIN HUB', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 12)),
                          style: ElevatedButton.styleFrom(
                            backgroundColor: const Color(0xFF00E5FF),
                            foregroundColor: const Color(0xFF0F172A),
                            minimumSize: const Size.fromHeight(42),
                            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 20),
                ],

                // SECTION 1: PROFILE DETAILS
                _cardSection(
                  title: 'USER DETAILS',
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      _inputLabel('FULL NAME'),
                      TextField(
                        controller: _nameController,
                        decoration: const InputDecoration(hintText: 'e.g. Jane Doe'),
                      ),
                      const SizedBox(height: 12),
                      _inputLabel('EMAIL ADDRESS'),
                      TextField(
                        controller: _emailController,
                        keyboardType: TextInputType.emailAddress,
                        decoration: const InputDecoration(hintText: 'admin@venue.com'),
                      ),
                      const SizedBox(height: 16),
                      SizedBox(
                        width: double.infinity,
                        height: 44,
                        child: ElevatedButton(
                          onPressed: _savingProfile ? null : _handleUpdateProfile,
                          style: ElevatedButton.styleFrom(backgroundColor: AppColors.primary),
                          child: _savingProfile
                              ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                              : const Text('Save Profile Details', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w800)),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 16),

                // SECTION 2: CHANGE PASSWORD WITH EYE TOGGLERS
                _cardSection(
                  title: 'SECURITY: CHANGE PASSWORD',
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      _inputLabel('CURRENT PASSWORD'),
                      TextField(
                        controller: _currentPasswordController,
                        obscureText: _obscureCurrent,
                        decoration: InputDecoration(
                          hintText: 'Enter current password',
                          suffixIcon: IconButton(
                            icon: Icon(_obscureCurrent ? Icons.visibility_outlined : Icons.visibility_off_outlined, color: AppColors.textLight, size: 18),
                            onPressed: () => setState(() => _obscureCurrent = !_obscureCurrent),
                          ),
                        ),
                      ),
                      const SizedBox(height: 12),
                      _inputLabel('NEW PASSWORD'),
                      TextField(
                        controller: _newPasswordController,
                        obscureText: _obscureNew,
                        decoration: InputDecoration(
                          hintText: 'Minimum 6 characters',
                          suffixIcon: IconButton(
                            icon: Icon(_obscureNew ? Icons.visibility_outlined : Icons.visibility_off_outlined, color: AppColors.textLight, size: 18),
                            onPressed: () => setState(() => _obscureNew = !_obscureNew),
                          ),
                        ),
                      ),
                      const SizedBox(height: 12),
                      _inputLabel('CONFIRM NEW PASSWORD'),
                      TextField(
                        controller: _confirmPasswordController,
                        obscureText: _obscureConfirm,
                        decoration: InputDecoration(
                          hintText: 'Re-enter new password',
                          suffixIcon: IconButton(
                            icon: Icon(_obscureConfirm ? Icons.visibility_outlined : Icons.visibility_off_outlined, color: AppColors.textLight, size: 18),
                            onPressed: () => setState(() => _obscureConfirm = !_obscureConfirm),
                          ),
                        ),
                      ),
                      const SizedBox(height: 16),
                      SizedBox(
                        width: double.infinity,
                        height: 44,
                        child: ElevatedButton(
                          onPressed: _changingPassword ? null : _handleChangePassword,
                          style: ElevatedButton.styleFrom(backgroundColor: AppColors.primary),
                          child: _changingPassword
                              ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                              : const Text('Update Account Password', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w800)),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 16),

                // SECTION: MIKROTIK ROUTER HARDWARE ADMIN CREDENTIALS
                _cardSection(
                  title: 'ROUTER HARDWARE ADMIN CREDENTIALS',
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text(
                        'Credentials used by WavePass to communicate with your MikroTik router gateway on the local network (Port 8728 / REST API / FTP). Changing this updates your hardware and app credentials.',
                        style: TextStyle(fontSize: 12, color: AppColors.textMuted, height: 1.4),
                      ),
                      const SizedBox(height: 14),
                      Row(
                        children: [
                          Expanded(
                            flex: 3,
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                _inputLabel('GATEWAY IP'),
                                TextField(
                                  controller: _routerIpController,
                                  decoration: const InputDecoration(hintText: '192.168.88.1'),
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            flex: 2,
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                _inputLabel('ADMIN USER'),
                                TextField(
                                  controller: _routerUserController,
                                  decoration: const InputDecoration(hintText: 'admin'),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 12),
                      _inputLabel('ROUTER ADMIN PASSWORD'),
                      TextField(
                        controller: _routerPassController,
                        obscureText: _obscureRouterPass,
                        decoration: InputDecoration(
                          hintText: 'Leave blank if fresh router',
                          helperText: 'Changing this updates router hardware and saves app credentials',
                          suffixIcon: IconButton(
                            icon: Icon(
                              _obscureRouterPass ? Icons.visibility_outlined : Icons.visibility_off_outlined,
                              color: AppColors.textLight,
                              size: 18,
                            ),
                            onPressed: () => setState(() => _obscureRouterPass = !_obscureRouterPass),
                          ),
                        ),
                      ),
                      const SizedBox(height: 16),
                      SizedBox(
                        width: double.infinity,
                        height: 44,
                        child: ElevatedButton(
                          onPressed: _savingRouterCreds ? null : _handleUpdateRouterCredentials,
                          style: ElevatedButton.styleFrom(backgroundColor: AppColors.primary),
                          child: _savingRouterCreds
                              ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                              : const Text('Save & Sync Router Password', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w800)),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 16),

                // SECTION 3: VENUE SETTINGS
                _cardSection(
                  title: 'VENUE SETTINGS',
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      _inputLabel('VENUE DISPLAY NAME'),
                      TextField(
                        controller: _venueNameController,
                        decoration: const InputDecoration(hintText: 'e.g. Central City Café'),
                      ),
                      const SizedBox(height: 16),
                      SizedBox(
                        width: double.infinity,
                        height: 44,
                        child: ElevatedButton(
                          onPressed: _savingVenue ? null : _handleUpdateVenue,
                          style: ElevatedButton.styleFrom(backgroundColor: AppColors.primary),
                          child: _savingVenue
                              ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                              : const Text('Save Venue Settings', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w800)),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 16),

                // SECTION 4: SUBSCRIPTION & LICENSE STATUS (1a)
                if (_licenseSummary != null) ...[
                  Container(
                    key: const Key('account_license_status_card'),
                    padding: const EdgeInsets.all(18),
                    decoration: BoxDecoration(
                      color: (_licenseSummary!['isExpiringSoon'] == true
                              ? const Color(0xFFFEF3C7)
                              : AppColors.accentGreen.withValues(alpha: 0.08)),
                      borderRadius: BorderRadius.circular(20),
                      border: Border.all(
                        color: (_licenseSummary!['isExpiringSoon'] == true
                                ? const Color(0xFFD97706)
                                : AppColors.accentGreen)
                            .withValues(alpha: 0.4),
                      ),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Icon(
                              Icons.workspace_premium_rounded,
                              size: 18,
                              color: _licenseSummary!['isExpiringSoon'] == true
                                  ? const Color(0xFFD97706)
                                  : AppColors.accentGreen,
                            ),
                            const SizedBox(width: 8),
                            const Expanded(
                              child: Text(
                                'WAVEPASS SUBSCRIPTION',
                                style: TextStyle(fontSize: 11, fontWeight: FontWeight.w900, letterSpacing: 0.8, color: AppColors.primary),
                              ),
                            ),
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                              decoration: BoxDecoration(
                                color: AppColors.primary.withValues(alpha: 0.1),
                                borderRadius: BorderRadius.circular(8),
                              ),
                              child: Text(
                                StaffRoleService.instance.currentRole.toUpperCase(),
                                style: const TextStyle(fontSize: 9, fontWeight: FontWeight.w900, color: AppColors.primary),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 10),
                        Text(
                          _licenseSummary!['isPermanent'] == true
                              ? (_licenseSummary!['formattedRemaining']?.toString() ?? 'Active License')
                              : 'Remaining: ${_licenseSummary!['formattedRemaining'] ?? 'Active'}',
                          style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w900, color: AppColors.primary),
                        ),
                        if (_licenseSummary!['code'] != null) ...[
                          const SizedBox(height: 4),
                          Text(
                            'Code: ${_licenseSummary!['code']}',
                            style: const TextStyle(fontSize: 11, fontFamily: 'monospace', color: AppColors.textLight),
                          ),
                        ],
                        if (_licenseSummary!['isPermanent'] != true && StaffRoleService.instance.isOwnerOrAdmin) ...[
                          const SizedBox(height: 12),
                          SizedBox(
                            width: double.infinity,
                            height: 42,
                            child: ElevatedButton.icon(
                              key: const Key('account_renew_license_button'),
                              onPressed: () => context.push(AppRouter.activateVenue),
                              icon: const Icon(Icons.bolt_rounded, size: 16, color: Colors.white),
                              label: const Text(
                                'Renew via Paystack (₦70,000/yr or ₦7,000/mo)',
                                style: TextStyle(fontSize: 12, fontWeight: FontWeight.w800, color: Colors.white),
                              ),
                              style: ElevatedButton.styleFrom(
                                backgroundColor: AppColors.accentGreen,
                                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                  const SizedBox(height: 16),
                ],

                // SECTION 4B: QUICK HUBS & LEGAL
                _section('VENUE HUBS', [
                  _row(context, 'Daily / Weekly Sales Summary', Icons.bar_chart_rounded, () => context.push(AppRouter.salesSummary)),
                  if (StaffRoleService.instance.canManageStaff)
                    _row(context, 'Staff & Cashier Roles', Icons.groups_rounded, () => context.push(AppRouter.staffManagement)),
                  if (StaffRoleService.instance.canManageWallet)
                    _row(context, 'Venue Wallet & Payouts', Icons.account_balance_wallet_rounded, () => context.push(AppRouter.wallet), isLocked: true),
                  _row(context, 'Notifications', Icons.notifications_rounded, () => context.push(AppRouter.notifications)),
                  _row(context, 'How to Use & Onboarding Guide', Icons.help_outline_rounded, () => context.push(AppRouter.howToUse)),
                ]),
                const SizedBox(height: 8),

                _section('LEGAL & POLICIES', [
                  _row(context, 'Terms of Use', Icons.gavel_rounded, () => context.push(AppRouter.terms)),
                  _row(context, 'Privacy Policy', Icons.privacy_tip_rounded, () => context.push(AppRouter.privacy)),
                ]),
                const SizedBox(height: 16),

                // SECTION 5: DANGER ZONE (DELETE ACCOUNT)
                Container(
                  padding: const EdgeInsets.all(18),
                  decoration: BoxDecoration(
                    color: AppColors.redTint,
                    borderRadius: BorderRadius.circular(20),
                    border: Border.all(color: AppColors.accentRed.withValues(alpha: 0.3)),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: const [
                          Icon(Icons.delete_forever_rounded, color: AppColors.accentRed, size: 20),
                          SizedBox(width: 8),
                          Text('Danger Zone', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w900, color: AppColors.accentRedDark)),
                        ],
                      ),
                      const SizedBox(height: 6),
                      const Text(
                        'Permanently delete your account. Requires entering your password to confirm.',
                        style: TextStyle(fontSize: 12, color: AppColors.textLight, height: 1.4),
                      ),
                      const SizedBox(height: 12),
                      SizedBox(
                        width: double.infinity,
                        height: 42,
                        child: OutlinedButton.icon(
                          onPressed: _handleDeleteAccount,
                          icon: const Icon(Icons.delete_outline_rounded, color: AppColors.accentRed, size: 18),
                          label: const Text('Delete Account', style: TextStyle(color: AppColors.accentRed, fontWeight: FontWeight.w800, fontSize: 13)),
                          style: OutlinedButton.styleFrom(
                            side: const BorderSide(color: AppColors.accentRed, width: 1.2),
                            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 16),

                // APP VERSION & REMOTE UPDATE CHECK
                InkWell(
                  onTap: _checkingForUpdates ? null : _handleCheckForUpdates,
                  borderRadius: BorderRadius.circular(16),
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                    decoration: BoxDecoration(
                      color: AppColors.containerBg,
                      borderRadius: BorderRadius.circular(16),
                      border: Border.all(color: AppColors.cardBorder),
                    ),
                    child: Row(
                      children: [
                        Container(
                          padding: const EdgeInsets.all(8),
                          decoration: BoxDecoration(
                            color: AppColors.white,
                            borderRadius: BorderRadius.circular(10),
                            border: Border.all(color: AppColors.cardBorder),
                          ),
                          child: const Icon(Icons.system_update_rounded, size: 18, color: AppColors.navy),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              const Text(
                                'WavePass Version',
                                style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: AppColors.primary),
                              ),
                              Text(
                                'v${AppUpdateService.instance.currentVersion}',
                                style: const TextStyle(fontSize: 11, color: AppColors.textMuted),
                              ),
                            ],
                          ),
                        ),
                        TextButton(
                          onPressed: _checkingForUpdates ? null : _handleCheckForUpdates,
                          child: _checkingForUpdates
                              ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                              : const Text('Check for Updates', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 12, color: AppColors.navy)),
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 16),

                // SECTION 6: SIGN OUT
                SizedBox(
                  width: double.infinity,
                  height: 48,
                  child: OutlinedButton.icon(
                    onPressed: _handleSignOut,
                    icon: const Icon(Icons.logout_rounded, color: AppColors.accentRed, size: 18),
                    label: const Text('Sign Out of WavePass', style: TextStyle(color: AppColors.accentRed, fontWeight: FontWeight.w800, fontSize: 14)),
                    style: OutlinedButton.styleFrom(
                      side: BorderSide(color: AppColors.accentRed.withValues(alpha: 0.4), width: 1.2),
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
                    ),
                  ),
                ),
                const SizedBox(height: 16),
              ],
            ),
    );
  }

  Widget _inputLabel(String text) => Padding(
        padding: const EdgeInsets.only(bottom: 6),
        child: Text(
          text,
          style: const TextStyle(fontSize: 10, fontWeight: FontWeight.w800, color: AppColors.textMuted, letterSpacing: 0.5),
        ),
      );

  Widget _cardSection({required String title, required Widget child}) => Container(
        padding: const EdgeInsets.all(20),
        decoration: BoxDecoration(
          color: AppColors.containerBg,
          borderRadius: BorderRadius.circular(22),
          border: Border.all(color: AppColors.cardBorder),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(title, style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w800, letterSpacing: 0.8, color: AppColors.textLight)),
            const SizedBox(height: 14),
            child,
          ],
        ),
      );

  Widget _section(String title, List<Widget> rows) => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(4, 12, 4, 8),
            child: Text(title, style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w700, letterSpacing: 0.8, color: AppColors.textLight)),
          ),
          Container(
            decoration: BoxDecoration(
              color: AppColors.containerBg,
              borderRadius: BorderRadius.circular(18),
              border: Border.all(color: AppColors.cardBorder),
            ),
            child: Column(children: rows),
          ),
        ],
      );

  Widget _row(
    BuildContext c,
    String label,
    IconData icon,
    VoidCallback onTap, {
    bool isLocked = false,
  }) =>
      InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(18),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
          child: Row(
            children: [
              Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: AppColors.white,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: AppColors.cardBorder),
                ),
                child: Icon(icon, size: 18, color: AppColors.primary),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Row(
                  children: [
                    Flexible(
                      child: Text(label, style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w700, color: AppColors.primary), overflow: TextOverflow.ellipsis),
                    ),
                    if (isLocked) ...[
                      const SizedBox(width: 8),
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                        decoration: BoxDecoration(
                          color: const Color(0xFFFEF3C7),
                          borderRadius: BorderRadius.circular(6),
                          border: Border.all(color: const Color(0xFFFDE68A)),
                        ),
                        child: const Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(Icons.lock_rounded, size: 10, color: Color(0xFFB45309)),
                            SizedBox(width: 3),
                            Text(
                              'LOCKED',
                              style: TextStyle(
                                fontSize: 9,
                                fontWeight: FontWeight.w800,
                                color: Color(0xFFB45309),
                                letterSpacing: 0.5,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              const Icon(Icons.arrow_forward_ios_rounded, size: 14, color: AppColors.textLight),
            ],
          ),
        ),
      );
}

