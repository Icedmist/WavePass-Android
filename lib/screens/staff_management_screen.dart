import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import '../core/services/staff_role_service.dart';
import '../core/services/venue_state_service.dart';
import '../core/services/wavepass_api.dart';
import '../core/theme/app_theme.dart';

/// Owner/Admin screen for managing Venue Staff & Cashier accounts.
/// Cashiers can sell & print vouchers and view active devices + sales summary,
/// without access to Wallet/Cashouts, Plan pricing edits, or Router credentials.
class StaffManagementScreen extends StatefulWidget {
  const StaffManagementScreen({super.key});

  @override
  State<StaffManagementScreen> createState() => _StaffManagementScreenState();
}

class _StaffManagementScreenState extends State<StaffManagementScreen> {
  final _emailCtrl = TextEditingController();
  final _nameCtrl = TextEditingController();
  final _phoneCtrl = TextEditingController();
  String _selectedRole = 'Cashier';
  bool _loading = true;
  bool _adding = false;
  String? _error;
  List<Map<String, dynamic>> _staff = [];

  @override
  void initState() {
    super.initState();
    _loadStaff();
  }

  @override
  void dispose() {
    _emailCtrl.dispose();
    _nameCtrl.dispose();
    _phoneCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadStaff() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    final vid = VenueStateService.instance.currentVenueId;
    if (vid == null || vid.isEmpty) {
      if (mounted) {
        setState(() {
          _loading = false;
          _error = 'No active venue selected.';
        });
      }
      return;
    }
    try {
      final res = await WavePassApi.instance.listStaff(vid);
      if (!mounted) return;
      if (res['ok'] == true && res['staff'] is List) {
        setState(() {
          _staff = List<Map<String, dynamic>>.from(
            (res['staff'] as List).map((e) => Map<String, dynamic>.from(e as Map)),
          );
          _loading = false;
        });
      } else {
        setState(() {
          _loading = false;
          _error = res['message']?.toString() ?? res['error']?.toString() ?? 'Could not load staff members.';
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _loading = false;
          _error = 'Failed to fetch staff: $e';
        });
      }
    }
  }

  Future<void> _handleAddStaff() async {
    final email = _emailCtrl.text.trim().toLowerCase();
    if (email.isEmpty || !email.contains('@')) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Please enter a valid staff email address.'), backgroundColor: AppColors.accentRed),
      );
      return;
    }
    final vid = VenueStateService.instance.currentVenueId;
    if (vid == null || vid.isEmpty) return;

    setState(() => _adding = true);
    try {
      final res = await WavePassApi.instance.addStaff(
        venueId: vid,
        email: email,
        name: _nameCtrl.text.trim(),
        phone: _phoneCtrl.text.trim(),
        role: _selectedRole,
      );
      if (!mounted) return;
      if (res['ok'] == true) {
        _emailCtrl.clear();
        _nameCtrl.clear();
        _phoneCtrl.clear();
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(res['message']?.toString() ?? 'Staff member added!'),
            backgroundColor: AppColors.accentGreen,
          ),
        );
        await _loadStaff();
      } else {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(res['message']?.toString() ?? res['error']?.toString() ?? 'Could not add staff member.'),
            backgroundColor: AppColors.accentRed,
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Error adding staff: $e'), backgroundColor: AppColors.accentRed),
        );
      }
    } finally {
      if (mounted) setState(() => _adding = false);
    }
  }

  Future<void> _handleChangeRole(Map<String, dynamic> member, String newRole) async {
    final vid = VenueStateService.instance.currentVenueId;
    final userId = member['userId']?.toString();
    if (vid == null || userId == null) return;
    try {
      final res = await WavePassApi.instance.updateStaffRole(
        venueId: vid,
        userId: userId,
        role: newRole,
      );
      if (!mounted) return;
      if (res['ok'] == true) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Role updated to $newRole.'), backgroundColor: AppColors.accentGreen),
        );
        await _loadStaff();
      }
    } catch (_) {}
  }

  Future<void> _handleRemove(Map<String, dynamic> member) async {
    final vid = VenueStateService.instance.currentVenueId;
    final userId = member['userId']?.toString();
    if (vid == null || userId == null) return;

    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Remove Staff Member'),
        content: Text('Remove ${member['name'] ?? member['email']} from this venue?'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: AppColors.accentRed),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Remove', style: TextStyle(color: Colors.white)),
          ),
        ],
      ),
    );
    if (confirm != true) return;

    try {
      final res = await WavePassApi.instance.removeStaff(venueId: vid, userId: userId);
      if (!mounted) return;
      if (res['ok'] == true) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Staff member removed.'), backgroundColor: AppColors.accentGreen),
        );
        await _loadStaff();
      } else {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(res['message']?.toString() ?? res['error']?.toString() ?? 'Could not remove member.'),
            backgroundColor: AppColors.accentRed,
          ),
        );
      }
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context) {
    final canManage = StaffRoleService.instance.canManageStaff;
    return Scaffold(
      backgroundColor: AppColors.white,
      appBar: AppBar(
        backgroundColor: AppColors.white,
        elevation: 0,
        leading: IconButton(
          icon: const Icon(Icons.arrow_back_ios_rounded, color: AppColors.primary, size: 18),
          onPressed: () => context.pop(),
        ),
        title: const Text(
          'Staff & Cashier Roles',
          style: TextStyle(fontSize: 18, fontWeight: FontWeight.w900, color: AppColors.primary),
        ),
        actions: [
          IconButton(
            onPressed: _loadStaff,
            icon: const Icon(Icons.refresh_rounded, color: AppColors.primary),
            tooltip: 'Refresh',
          ),
        ],
      ),
      body: !canManage
          ? const Center(
              child: Padding(
                padding: EdgeInsets.all(24),
                child: Text(
                  'Only Venue Owners and Admins can manage staff accounts.',
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 14, color: AppColors.textLight, fontWeight: FontWeight.w600),
                ),
              ),
            )
          : ListView(
              padding: const EdgeInsets.all(20),
              children: [
                // Role permissions explanation banner
                Container(
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: AppColors.containerBg,
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(color: AppColors.cardBorder),
                  ),
                  child: const Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'CASHIER ACCESS RULES',
                        style: TextStyle(fontSize: 10, fontWeight: FontWeight.w900, color: AppColors.accentGreen, letterSpacing: 0.8),
                      ),
                      SizedBox(height: 6),
                      Text(
                        '• Cashiers can sell passes, generate/print vouchers, view active devices, and check sales summaries.\n'
                        '• Cashiers CANNOT view wallet cashouts, edit plan pricing, change MikroTik router credentials, or manage staff.',
                        style: TextStyle(fontSize: 12, color: AppColors.primary, height: 1.5),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 16),

                // Add Staff Form
                Container(
                  padding: const EdgeInsets.all(18),
                  decoration: BoxDecoration(
                    color: AppColors.containerBg,
                    borderRadius: BorderRadius.circular(20),
                    border: Border.all(color: AppColors.cardBorder),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text(
                        'ADD CASHIER OR ADMIN',
                        style: TextStyle(fontSize: 11, fontWeight: FontWeight.w900, color: AppColors.primary, letterSpacing: 0.8),
                      ),
                      const SizedBox(height: 12),
                      TextField(
                        key: const Key('staff_email_input'),
                        controller: _emailCtrl,
                        keyboardType: TextInputType.emailAddress,
                        autocorrect: false,
                        decoration: InputDecoration(
                          hintText: 'Staff email address *',
                          isDense: true,
                          filled: true,
                          fillColor: AppColors.white,
                          border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
                        ),
                      ),
                      const SizedBox(height: 10),
                      TextField(
                        controller: _nameCtrl,
                        textCapitalization: TextCapitalization.words,
                        decoration: InputDecoration(
                          hintText: 'Full name (optional)',
                          isDense: true,
                          filled: true,
                          fillColor: AppColors.white,
                          border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
                        ),
                      ),
                      const SizedBox(height: 10),
                      Row(
                        children: [
                          Expanded(
                            child: TextField(
                              controller: _phoneCtrl,
                              keyboardType: TextInputType.phone,
                              decoration: InputDecoration(
                                hintText: 'Phone (optional)',
                                isDense: true,
                                filled: true,
                                fillColor: AppColors.white,
                                border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
                              ),
                            ),
                          ),
                          const SizedBox(width: 10),
                          DropdownButton<String>(
                            value: _selectedRole,
                            items: const [
                              DropdownMenuItem(value: 'Cashier', child: Text('Cashier')),
                              DropdownMenuItem(value: 'Admin', child: Text('Admin')),
                            ],
                            onChanged: (v) {
                              if (v != null) setState(() => _selectedRole = v);
                            },
                          ),
                        ],
                      ),
                      const SizedBox(height: 14),
                      SizedBox(
                        width: double.infinity,
                        height: 46,
                        child: ElevatedButton.icon(
                          key: const Key('add_staff_button'),
                          onPressed: _adding ? null : _handleAddStaff,
                          icon: _adding
                              ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                              : const Icon(Icons.person_add_alt_1_rounded, size: 18, color: Colors.white),
                          label: Text(
                            _adding ? 'Adding...' : 'Add $_selectedRole',
                            style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w800, color: Colors.white),
                          ),
                          style: ElevatedButton.styleFrom(
                            backgroundColor: AppColors.primary,
                            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 20),

                const Text(
                  'VENUE TEAM MEMBERS',
                  style: TextStyle(fontSize: 11, fontWeight: FontWeight.w800, color: AppColors.textLight, letterSpacing: 0.8),
                ),
                const SizedBox(height: 10),

                if (_loading)
                  const Center(child: Padding(padding: EdgeInsets.all(24), child: CircularProgressIndicator()))
                else if (_error != null)
                  Padding(
                    padding: const EdgeInsets.all(16),
                    child: Text(_error!, style: const TextStyle(color: AppColors.accentRed, fontSize: 12)),
                  )
                else if (_staff.isEmpty)
                  const Padding(
                    padding: EdgeInsets.all(16),
                    child: Text('No staff members added yet.', style: TextStyle(color: AppColors.textLight, fontSize: 13)),
                  )
                else
                  ..._staff.map((m) {
                    final role = m['role']?.toString() ?? 'Cashier';
                    final isOwner = role.toLowerCase() == 'owner';
                    return Container(
                      margin: const EdgeInsets.only(bottom: 10),
                      padding: const EdgeInsets.all(14),
                      decoration: BoxDecoration(
                        color: AppColors.containerBg,
                        borderRadius: BorderRadius.circular(16),
                        border: Border.all(color: AppColors.cardBorder),
                      ),
                      child: Row(
                        children: [
                          CircleAvatar(
                            radius: 18,
                            backgroundColor: (isOwner ? AppColors.accentGreen : AppColors.primary).withValues(alpha: 0.14),
                            child: Icon(
                              isOwner ? Icons.verified_user_rounded : Icons.point_of_sale_rounded,
                              size: 18,
                              color: isOwner ? AppColors.accentGreen : AppColors.primary,
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  m['name']?.toString() ?? m['email']?.toString() ?? 'Staff',
                                  style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w800, color: AppColors.primary),
                                ),
                                Text(
                                  m['email']?.toString() ?? '',
                                  style: const TextStyle(fontSize: 11, color: AppColors.textLight),
                                ),
                              ],
                            ),
                          ),
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                            decoration: BoxDecoration(
                              color: (isOwner ? AppColors.accentGreen : AppColors.primary).withValues(alpha: 0.12),
                              borderRadius: BorderRadius.circular(8),
                            ),
                            child: Text(
                              role.toUpperCase(),
                              style: TextStyle(
                                fontSize: 10,
                                fontWeight: FontWeight.w900,
                                color: isOwner ? AppColors.accentGreen : AppColors.primary,
                              ),
                            ),
                          ),
                          if (!isOwner) ...[
                            PopupMenuButton<String>(
                              onSelected: (action) {
                                if (action == 'remove') {
                                  _handleRemove(m);
                                } else {
                                  _handleChangeRole(m, action);
                                }
                              },
                              itemBuilder: (_) => [
                                if (role != 'Cashier')
                                  const PopupMenuItem(value: 'Cashier', child: Text('Set as Cashier')),
                                if (role != 'Admin')
                                  const PopupMenuItem(value: 'Admin', child: Text('Promote to Admin')),
                                const PopupMenuItem(
                                  value: 'remove',
                                  child: Text('Remove', style: TextStyle(color: AppColors.accentRed)),
                                ),
                              ],
                            ),
                          ],
                        ],
                      ),
                    );
                  }),
              ],
            ),
    );
  }
}
