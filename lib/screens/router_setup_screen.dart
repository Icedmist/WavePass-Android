import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_image_compress/flutter_image_compress.dart';
import 'package:go_router/go_router.dart';
import 'package:image_picker/image_picker.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../core/router/app_router.dart';
import '../core/theme/app_theme.dart';
import '../core/services/activation_code_service.dart';
import '../core/services/venue_state_service.dart';
import '../core/services/router_discovery_service.dart';
import '../core/services/supabase_service.dart';
import '../core/services/wavepass_api.dart';
import '../core/services/user_app_state_service.dart';

class RouterSetupScreen extends StatefulWidget {
  const RouterSetupScreen({super.key});

  @visibleForTesting
  static String generateLoginHtml(
    String venueName,
    String slug, [
    List<Map<String, dynamic>>? plans,
    bool isPaystackConfigured = true,
    bool useHostedSubdomainPortal = false,
    List<Map<String, dynamic>>? bankAccounts,
    String templateId = 'onyx',
    String? bgImageUrl,
    String? logoUrl,
    String? venueId,
  ]) =>
      _RouterSetupScreenState._generateLoginHtml(
        venueName,
        slug,
        plans,
        isPaystackConfigured,
        useHostedSubdomainPortal,
        bankAccounts,
        templateId,
        bgImageUrl,
        logoUrl,
        venueId,
      );

  static String generateStatusHtml(String venueName, String slug, [String? venueId]) =>
      _RouterSetupScreenState._generateStatusHtml(venueName, slug, venueId);

  static String generateLogoutHtml(String venueName, String slug) =>
      _RouterSetupScreenState._generateLogoutHtml(venueName, slug);

  @override
  State<RouterSetupScreen> createState() => _RouterSetupScreenState();
}

class _RouterSetupScreenState extends State<RouterSetupScreen> {
  bool _isScanning = false;
  DiscoveredRouter? _foundRouter;
  bool _isConfiguring = false;
  String? _successMessage;

  // Custom gateway credentials / IP & Multi-MikroTik Fleet
  bool _showCustomSettings = false;
  final _ipCtrl = TextEditingController(text: "192.168.88.1");
  final _tunnelCtrl = TextEditingController();
  final _userCtrl = TextEditingController(text: "admin");
  final _passCtrl = TextEditingController();
  bool _obscureRouterPass = true;
  List<RouterProfile> _savedRouters = [];
  String? _activeRouterId;
  bool _loadingRouters = false;

  // Export script state
  bool _exportingScript = false;
  String? _exportedScript;
  bool _exportingPortalHtml = false;
  bool _uploadingPortalFiles = false;
  int _selectedPortalTabIndex = 0;
  final bool _useHostedSubdomainPortal = false;
  String _selectedPortalTemplate = 'onyx'; // 'onyx', 'ivory', 'neopop', 'aurora'
  String? _customPortalBgUrl;
  String? _customPortalLogoUrl;
  bool _uploadingPortalBg = false;
  bool _uploadingPortalLogo = false;
  Map<String, String>? _portalSuite;
  String? _portalSuiteVenueId;

  static const Map<String, String> _presetBackgrounds = {
    'Lounge': 'https://images.unsplash.com/photo-1517248135467-4c7edcad34c4?q=80&w=1200&auto=format&fit=crop',
    'Cafe': 'https://images.unsplash.com/photo-1554118811-1e0d58224f24?q=80&w=1200&auto=format&fit=crop',
    'Workspace': 'https://images.unsplash.com/photo-1527192491265-7e15c55b1ed2?q=80&w=1200&auto=format&fit=crop',
    'Nightlife': 'https://images.unsplash.com/photo-1514933651103-005eec06c04b?q=80&w=1200&auto=format&fit=crop',
  };

  static const Map<String, String> _presetLogos = {
    'Crown VIP': 'data:image/svg+xml;base64,PHN2ZyB4bWxucz0iaHR0cDovL3d3dy53My5vcmcvMjAwMC9zdmciIHZpZXdCb3g9IjAgMCAxMDAgMTAwIj48cmVjdCB3aWR0aD0iMTAwIiBoZWlnaHQ9IjEwMCIgcng9IjIyIiBmaWxsPSIjMTExODI3Ii8+PHBhdGggZD0iTTI1IDY1IEwyMCAzNSBMMzggNDggTDUwIDI1IEw2MiA0OCBMODAgMzUgTDc1IDY1IFoiIGZpbGw9IiNGNTlFMEIiLz48Y2lyY2xlIGN4PSI1MCIgY3k9IjIyIiByPSI0IiBmaWxsPSIjRkRFNjhBIi8+PGNpcmNsZSBjeD0iMjAiIGN5PSIzMiIgcj0iNCIgZmlsbD0iI0ZERTY4QSIvPjxjaXJjbGUgY3g9IjgwIiBjeT0iMzIiIHI9IjQiIGZpbGw9IiNGREU2OEEiLz48cmVjdCB4PSIyNSIgeT0iNjgiIHdpZHRoPSI1MCIgaGVpZ2h0PSI3IiByeD0iMy41IiBmaWxsPSIjRjU5RTBCIi8+PC9zdmc+',
    'Bistro': 'data:image/svg+xml;base64,PHN2ZyB4bWxucz0iaHR0cDovL3d3dy53My5vcmcvMjAwMC9zdmciIHZpZXdCb3g9IjAgMCAxMDAgMTAwIj48cmVjdCB3aWR0aD0iMTAwIiBoZWlnaHQ9IjEwMCIgcng9IjIyIiBmaWxsPSIjMDY0RTNCIi8+PHBhdGggZD0iTTMwIDQwIEw3MCA0MCBMNjUgNzIgQTE1IDE1IDAgMCAxIDUwIDgyIEExNSAxNSAwIDAgMSAzNSA3MiBaIiBmaWxsPSIjQTdGM0QwIi8+PHBhdGggZD0iTTcwIDQ2IEM3OCA0NiA4MiA1MCA4MiA1NiBDODIgNjIgNzYgNjYgNjggNjYiIHN0cm9rZT0iI0E3RjNEMCIgc3Ryb2tlLXdpZHRoPSI1IiBmaWxsPSJub25lIi8+PHBhdGggZD0iTTQyIDIyIFE0NiAzMCA0MiAzNiBNNTAgMTggUTU0IDI4IDUwIDM2IE01OCAyMiBRNjIgMzAgNTggMzYiIHN0cm9rZT0iIzM0RDM5OSIgc3Ryb2tlLXdpZHRoPSIzIiBzdHJva2UtbGluZWNhcD0icm91bmQiIGZpbGw9Im5vbmUiLz48L3N2Zz4=',
    'Tech': 'data:image/svg+xml;base64,PHN2ZyB4bWxucz0iaHR0cDovL3d3dy53My5vcmcvMjAwMC9zdmciIHZpZXdCb3g9IjAgMCAxMDAgMTAwIj48cmVjdCB3aWR0aD0iMTAwIiBoZWlnaHQ9IjEwMCIgcng9IjIyIiBmaWxsPSIjRTExRDQ4Ii8+PHBhdGggZD0iTTU1IDE4IEwzMCA1NCBMNDggNTQgTDQyIDgyIEw3MiA0NCBMNTIgNDQgWiIgZmlsbD0iI0ZFRjA4QSIvPjwvc3ZnPg==',
  };

  @override
  void initState() {
    super.initState();
    VenueStateService.instance.venueNotifier.addListener(_onVenueOrPlansChanged);
    VenueStateService.instance.plansNotifier.addListener(_onVenueOrPlansChanged);
    _checkActivationGate();
    _loadSavedCredentials();
    _loadConnectedRouters();
  }

  Future<void> _loadConnectedRouters() async {
    if (mounted) setState(() => _loadingRouters = true);
    try {
      final list = await RouterDiscoveryService.loadRouters(syncBackend: true);
      final activeId = RouterDiscoveryService.activeRouterIdNotifier.value ??
          (list.isNotEmpty ? list.first.id : null);
      if (mounted) {
        setState(() {
          _savedRouters = list;
          _activeRouterId = activeId;
        });
      }
    } catch (_) {
    } finally {
      if (mounted) setState(() => _loadingRouters = false);
    }
  }

  Future<void> _selectRouterProfile(RouterProfile router) async {
    await RouterDiscoveryService.setActiveRouter(router.id);
    if (!mounted) return;
    setState(() {
      _activeRouterId = router.id;
      _ipCtrl.text = router.localIp;
      _tunnelCtrl.text = router.tunnelEndpoint ?? '';
      _userCtrl.text = router.username;
      _passCtrl.text = router.password;
      _foundRouter = null;
      _successMessage = null;
      _showCustomSettings = true;
    });
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('Active MikroTik switched to "${router.name}" (${router.localIp})'),
        backgroundColor: AppColors.primary,
        duration: const Duration(seconds: 2),
      ),
    );
  }

  Future<void> _deleteRouterProfile(RouterProfile router) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Remove MikroTik Router?'),
        content: Text('Disconnect "${router.name}" (${router.localIp}) from this account?'),
        actions: [
          TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: const Text('Cancel')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: AppColors.accentRed),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Remove'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    await RouterDiscoveryService.removeRouter(router.id);
    await _loadConnectedRouters();
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Removed "${router.name}" from account.')),
      );
    }
  }

  Future<void> _showAddOrEditRouterDialog({RouterProfile? existing}) async {
    final nameCtrl = TextEditingController(
      text: existing?.name ?? 'MikroTik #${_savedRouters.length + 1}',
    );
    final ipCtrl = TextEditingController(
      text: existing?.localIp ?? '192.168.88.${_savedRouters.isEmpty ? 1 : _savedRouters.length + 1}',
    );
    final userCtrl = TextEditingController(text: existing?.username ?? 'admin');
    final passCtrl = TextEditingController(text: existing?.password ?? '');
    final tunnelCtrl = TextEditingController(text: existing?.tunnelEndpoint ?? '');
    bool obscure = true;
    String? errMsg;

    final saved = await showDialog<RouterProfile>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlg) => AlertDialog(
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
          title: Text(
            existing == null ? 'Connect Another MikroTik' : 'Edit MikroTik Router',
            style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w900, color: AppColors.primary),
          ),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Text(
                  'Link multiple MikroTik routers to the same WavePass account. Vouchers sold or generated will sync across all connected routers.',
                  style: TextStyle(fontSize: 11, color: AppColors.textLight, height: 1.4),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: nameCtrl,
                  decoration: const InputDecoration(
                    labelText: 'Router Name / Location',
                    hintText: 'e.g. Upstairs Lounge / Branch 2',
                    isDense: true,
                    border: OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: ipCtrl,
                  decoration: const InputDecoration(
                    labelText: 'Local IP Address',
                    hintText: '192.168.88.1 or 192.168.88.2',
                    isDense: true,
                    border: OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 10),
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: userCtrl,
                        decoration: const InputDecoration(
                          labelText: 'Username',
                          hintText: 'admin',
                          isDense: true,
                          border: OutlineInputBorder(),
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: TextField(
                        controller: passCtrl,
                        obscureText: obscure,
                        decoration: InputDecoration(
                          labelText: 'Password',
                          isDense: true,
                          border: const OutlineInputBorder(),
                          suffixIcon: IconButton(
                            icon: Icon(obscure ? Icons.visibility_off : Icons.visibility, size: 16),
                            onPressed: () => setDlg(() => obscure = !obscure),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: tunnelCtrl,
                  decoration: const InputDecoration(
                    labelText: 'Cloud Tunnel URL (Optional)',
                    hintText: 'https://tunnel.nexawavepass.com/...',
                    isDense: true,
                    border: OutlineInputBorder(),
                  ),
                ),
                if (errMsg != null) ...[
                  const SizedBox(height: 8),
                  Text(errMsg!, style: const TextStyle(fontSize: 11, color: AppColors.accentRed, fontWeight: FontWeight.w700)),
                ],
              ],
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.of(ctx).pop(), child: const Text('Cancel')),
            FilledButton(
              style: FilledButton.styleFrom(backgroundColor: AppColors.primary),
              onPressed: () {
                final cleanIp = ipCtrl.text.trim();
                final cleanName = nameCtrl.text.trim();
                if (cleanName.isEmpty || cleanIp.isEmpty) {
                  setDlg(() => errMsg = 'Router name and IP address are required.');
                  return;
                }
                if (RouterDiscoveryService.isForbiddenIspGateway(cleanIp)) {
                  setDlg(() => errMsg = '$cleanIp is a blocked ISP modem/dish gateway, not a MikroTik.');
                  return;
                }
                Navigator.of(ctx).pop(RouterProfile(
                  id: existing?.id ?? 'router_${DateTime.now().millisecondsSinceEpoch}',
                  name: cleanName,
                  localIp: cleanIp,
                  tunnelEndpoint: tunnelCtrl.text.trim().isNotEmpty ? tunnelCtrl.text.trim() : null,
                  username: userCtrl.text.trim().isNotEmpty ? userCtrl.text.trim() : 'admin',
                  password: passCtrl.text.trim(),
                  venueId: VenueStateService.instance.currentVenueId,
                  status: existing?.status ?? 'ONLINE',
                  rosVersion: existing?.rosVersion,
                ));
              },
              child: Text(existing == null ? 'Add Router' : 'Save Changes'),
            ),
          ],
        ),
      ),
    );

    if (saved != null) {
      final persisted = await RouterDiscoveryService.saveRouter(saved, setActive: true);
      await _loadConnectedRouters();
      await _selectRouterProfile(persisted);
    }
  }

  void _onVenueOrPlansChanged() {
    if (mounted) {
      setState(() {
        _portalSuite = null;
        _portalSuiteVenueId = null;
      });
    }
  }

  Future<void> _checkActivationGate() async {
    final isActivated = await ActivationCodeService.instance.isAccountActivated();
    if (!isActivated && mounted) {
      context.go(AppRouter.activateVenue);
    }
  }

  Future<void> _loadSavedCredentials() async {
    final prefs = await SharedPreferences.getInstance();
    final savedIp = prefs.getString(RouterDiscoveryService.keyRouterLocalIp);
    if (savedIp != null && RouterDiscoveryService.isForbiddenIspGateway(savedIp)) {
      await prefs.remove(RouterDiscoveryService.keyRouterLocalIp);
    }
    final effectiveIp = (savedIp != null && !RouterDiscoveryService.isForbiddenIspGateway(savedIp))
        ? savedIp
        : '192.168.88.1';
    final savedTunnel = prefs.getString(RouterDiscoveryService.keyRouterTunnelEndpoint);
    final savedUser = prefs.getString(RouterDiscoveryService.keyRouterUsername);
    final savedPass = prefs.getString(RouterDiscoveryService.keyRouterPassword);
    final savedTemplate = prefs.getString('wavepass_portal_template');
    final savedBg = prefs.getString('wavepass_portal_bg_url');
    final savedLogo = prefs.getString('wavepass_portal_logo_url');

    if (mounted) {
      setState(() {
        _ipCtrl.text = effectiveIp;
        if (savedTunnel != null && savedTunnel.isNotEmpty) _tunnelCtrl.text = savedTunnel;
        if (savedUser != null && savedUser.isNotEmpty) _userCtrl.text = savedUser;
        if (savedPass != null && savedPass.isNotEmpty) {
          _passCtrl.text = savedPass;
          _showCustomSettings = true;
        }
        if (savedTemplate != null && savedTemplate.isNotEmpty && savedTemplate != 'classic-glass') {
          _selectedPortalTemplate = savedTemplate;
        } else {
          _selectedPortalTemplate = 'onyx';
        }
        if (savedBg != null && savedBg.isNotEmpty) {
          _customPortalBgUrl = savedBg;
          if (savedBg.startsWith('data:image/')) {
            _migrateBase64ToStorage(savedBg, isBg: true);
          }
        }
        if (savedLogo != null && savedLogo.isNotEmpty) {
          _customPortalLogoUrl = savedLogo;
          if (savedLogo.startsWith('data:image/')) {
            _migrateBase64ToStorage(savedLogo, isBg: false);
          }
        } else {
          final venueLogo = VenueStateService.instance.currentLogoUrl;
          if (venueLogo != null && venueLogo.isNotEmpty) {
            _customPortalLogoUrl = venueLogo;
            if (venueLogo.startsWith('data:image/')) {
              _migrateBase64ToStorage(venueLogo, isBg: false);
            }
          }
        }
      });
    }
  }

  Future<void> _saveCredentials() async {
    final prefs = await SharedPreferences.getInstance();
    final targetIp = _ipCtrl.text.trim();
    if (!RouterDiscoveryService.isForbiddenIspGateway(targetIp)) {
      await prefs.setString(RouterDiscoveryService.keyRouterLocalIp, targetIp);
    } else {
      await prefs.remove(RouterDiscoveryService.keyRouterLocalIp);
    }
    await prefs.setString(RouterDiscoveryService.keyRouterTunnelEndpoint, _tunnelCtrl.text.trim());
    await prefs.setString(RouterDiscoveryService.keyRouterUsername, _userCtrl.text.trim());
    await prefs.setString(RouterDiscoveryService.keyRouterPassword, _passCtrl.text.trim());
    UserAppStateService.instance.saveRouterConfig(
      localIp: targetIp,
      username: _userCtrl.text.trim(),
      password: _passCtrl.text.trim(),
      tunnelEndpoint: _tunnelCtrl.text.trim(),
    );
  }

  /// Strict venue resolution for portal/script generation.
  /// Prefers the operator's active venue, then their membership venue.
  /// Global default venue is super-admin (or logged-out preview) only —
  /// using it for regular operators is what leaked other venues' pricing
  /// into Admin Hub and the guest login.html portal page.
  Future<Map<String, dynamic>?> _resolvePortalVenue() async {
    final current = VenueStateService.instance.currentVenue;
    if (current != null && (current['id']?.toString().isNotEmpty ?? false)) {
      return current;
    }
    try {
      final primary = await SupabaseService.instance.getPrimaryVenue();
      if (primary != null) return primary;
    } catch (_) {}
    try {
      final prefs = await SharedPreferences.getInstance();
      final email =
          (prefs.getString('sb-user-email') ?? SupabaseService.instance.currentUser?.email ?? '')
              .toLowerCase()
              .trim();
      if (email.isEmpty || email == SupabaseService.superAdminEmail) {
        return await WavePassApi.instance.getDefaultVenue();
      }
    } catch (_) {}
    return VenueStateService.instance.currentVenue;
  }

  @override
  void dispose() {
    VenueStateService.instance.venueNotifier.removeListener(_onVenueOrPlansChanged);
    VenueStateService.instance.plansNotifier.removeListener(_onVenueOrPlansChanged);
    _ipCtrl.dispose();
    _tunnelCtrl.dispose();
    _userCtrl.dispose();
    _passCtrl.dispose();
    super.dispose();
  }

  Future<void> _handleAutoDiscover() async {
    setState(() {
      _isScanning = true;
      _foundRouter = null;
      _successMessage = null;
    });

    final targetIp = _ipCtrl.text.trim().isNotEmpty ? _ipCtrl.text.trim() : "192.168.88.1";
    if (RouterDiscoveryService.isForbiddenIspGateway(targetIp)) {
      setState(() {
        _isScanning = false;
        _foundRouter = null;
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text("$targetIp is an upstream ISP modem/dish gateway (e.g. Starlink dish). WavePass must target your MikroTik router (default 192.168.88.1)."),
          backgroundColor: Colors.red,
        ),
      );
      return;
    }
    final tunnel = _tunnelCtrl.text.trim();
    final user = _userCtrl.text.trim().isNotEmpty ? _userCtrl.text.trim() : "admin";
    final pass = _passCtrl.text.trim();

    try {
      await _saveCredentials();

      // 1. Probe local router
      DiscoveredRouter? router = await RouterDiscoveryService.discoverLocalRouter(
        ip: targetIp,
        username: user,
        password: pass,
      );

      // 2. If local probe fails and tunnel endpoint provided, probe tunnel
      if (router == null && tunnel.isNotEmpty) {
        router = await RouterDiscoveryService.probeEndpoint(
          tunnel,
          username: user,
          password: pass,
          connectionType: "Tunnel",
        );
      }

      if (mounted) {
        final isOnline = router != null && router.isReachable && !router.authFailed && !router.captivePortalIntercepted;
        setState(() {
          _foundRouter = isOnline ? router : null;
        });

      if (router == null || (!router.isReachable && !router.captivePortalIntercepted && !router.authFailed)) {
        final errorMsg = router?.errorMessage ?? "No MikroTik router detected at $targetIp${tunnel.isNotEmpty ? ' or tunnel' : ''}. Verify you are connected to the router's Wi-Fi.";
        final is404 = router?.statusCode == 404 || errorMsg.contains('rest-plain') || errorMsg.contains('404');
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(errorMsg),
            backgroundColor: AppColors.accentRed,
            duration: Duration(seconds: is404 ? 8 : 5),
            action: is404
                ? SnackBarAction(
                    label: 'COPY CMD',
                    textColor: Colors.amber,
                    onPressed: () {
                      Clipboard.setData(const ClipboardData(text: '/ip/service/webserver/set rest-plain=yes'));
                    },
                  )
                : null,
          ),
        );
      } else if (router.captivePortalIntercepted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(router.errorMessage ?? "HotSpot captive portal intercepted port 80. Please authenticate or enable HTTPS."),
            backgroundColor: AppColors.accentOrange,
            duration: const Duration(seconds: 5),
          ),
        );
      } else if (router.authFailed) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(router.errorMessage ?? "Router detected at ${router.ip}, but login failed (HTTP 401). Please check the admin password."),
            backgroundColor: AppColors.accentOrange,
            duration: const Duration(seconds: 5),
          ),
        );
      } else {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text("MikroTik router detected successfully at ${router.ip}!"),
            backgroundColor: AppColors.accentGreen,
          ),
        );
      }
    }
  } finally {
    if (mounted) {
      setState(() => _isScanning = false);
    }
  }
}

  Future<void> _handleInstallHotspot() async {
    if (_foundRouter == null) return;
    setState(() {
      _isConfiguring = true;
    });

    try {
      final venue = await _resolvePortalVenue();
      if (venue == null || venue['id'] == null) {
        if (mounted) {
          setState(() => _isConfiguring = false);
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text('No venue found for this account. Create or join a venue first.'),
              backgroundColor: Colors.red,
            ),
          );
        }
        return;
      }
      final venueId = venue['id']?.toString() ?? 'default';
      final venueName = venue['name']?.toString() ?? 'WavePass Venue';
      final slug = venue['slug']?.toString() ?? 'venue';

      final user = _userCtrl.text.trim().isNotEmpty ? _userCtrl.text.trim() : "admin";
      final pass = _passCtrl.text.trim();
      final tunnel = _tunnelCtrl.text.trim().isNotEmpty ? _tunnelCtrl.text.trim() : null;

      await _saveCredentials();

      // 1. Configure router hardware via RouterOS REST API
      final hwResult = await RouterDiscoveryService.installHotspotOnRouter(
        ip: _foundRouter!.ip,
        username: user,
        password: pass,
        slug: slug,
        venueName: venueName,
        tunnelEndpoint: tunnel,
      );

      // 2. Register/update router in the account's multi-MikroTik fleet & WavePass Cloud API
      final routerName = _foundRouter!.identity.isNotEmpty ? _foundRouter!.identity : 'MikroTik HotSpot';
      final cleanLocalIp = _foundRouter!.ip
          .replaceAll('http://', '')
          .replaceAll('https://', '')
          .replaceAll('api://', '')
          .split('/')
          .first;
      bool cloudSynced = false;
      try {
        final existingActive = _savedRouters.where((r) => r.id == _activeRouterId).firstOrNull;
        final matchesExisting = existingActive != null &&
            (existingActive.localIp == cleanLocalIp || existingActive.localIp == _ipCtrl.text.trim());
        await RouterDiscoveryService.saveRouter(
          RouterProfile(
            id: matchesExisting ? existingActive.id : 'router_${DateTime.now().millisecondsSinceEpoch}',
            name: matchesExisting ? existingActive.name : routerName,
            localIp: cleanLocalIp.isNotEmpty ? cleanLocalIp : '192.168.88.1',
            tunnelEndpoint: tunnel,
            username: user,
            password: pass,
            venueId: venueId,
            rosVersion: _foundRouter!.version,
            status: 'ONLINE',
            lastSeen: DateTime.now().toIso8601String(),
          ),
          setActive: true,
        );
        await _loadConnectedRouters();
        cloudSynced = true;
      } catch (e) {
        debugPrint('WavePass Cloud sync deferred (LAN mode active): $e');
      }

      // 3. Mark router as ONLINE in Supabase immediately if network available
      try {
        await SupabaseService.instance.client
            .from('Router')
            .update({
              'status': 'ONLINE',
              'lastSeen': DateTime.now().toIso8601String(),
            })
            .eq('venueId', venueId);
      } catch (_) {}

      if (mounted) {
        final hwSuccess = hwResult['success'] == true;
        setState(() {
          _isConfiguring = false;
          _successMessage = hwSuccess
              ? (cloudSynced
                  ? "HotSpot installed & active! Router '${_foundRouter!.identity}' is configured with captive portal DNS 'wavepass.local'."
                  : "HotSpot installed & active on LAN! Router '${_foundRouter!.identity}' is ready for sales.")
              : "Router '${_foundRouter!.identity}' bound to venue. Ready for sales!";
        });

        _showInstallSuccessModal(
          identity: _foundRouter!.identity,
          ip: _foundRouter!.ip,
          slug: slug,
          hwSuccess: hwSuccess,
        );
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _isConfiguring = false;
          _successMessage = "HotSpot registered with venue. (${e.toString().replaceAll('Exception: ', '')})";
        });
      }
    }
  }

  Future<void> _enforceNoSharing() async {
    await _saveCredentials();
    if (!mounted) return;
    final enteredIp = _ipCtrl.text.trim().isNotEmpty ? _ipCtrl.text.trim() : "192.168.88.1";
    final targetIp = _foundRouter?.ip ?? enteredIp;
    if (RouterDiscoveryService.isForbiddenIspGateway(targetIp)) {
      setState(() => _isConfiguring = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text("$targetIp is an upstream ISP modem/dish gateway (e.g. Starlink dish). WavePass must target your MikroTik router (default 192.168.88.1)."),
          backgroundColor: Colors.red,
        ),
      );
      return;
    }

    setState(() => _isConfiguring = true);
    final user = _userCtrl.text.trim().isNotEmpty ? _userCtrl.text.trim() : "admin";
    final pass = _passCtrl.text.trim();
    final tunnel = _tunnelCtrl.text.trim().isNotEmpty ? _tunnelCtrl.text.trim() : null;

    try {
      final res = await RouterDiscoveryService.enforceNoHotspotSharing(
        ip: targetIp,
        username: user,
        password: pass,
        endpoint: tunnel,
      );

      if (mounted) {
        setState(() => _isConfiguring = false);
        final ok = res['success'] == true;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(ok
                ? "No Sharing Enforced: 1 device per voucher, client isolation & anti-tethering active!"
                : "Anti-sharing enforcement applied to available router subsystems."),
            backgroundColor: ok ? AppColors.accentGreen : AppColors.primary,
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        setState(() => _isConfiguring = false);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text("Failed to enforce anti-sharing: $e"),
            backgroundColor: AppColors.accentRed,
          ),
        );
      }
    }
  }

  void _showInstallSuccessModal({
    required String identity,
    required String ip,
    required String slug,
    required bool hwSuccess,
  }) {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) => Container(
        padding: const EdgeInsets.all(24),
        decoration: const BoxDecoration(
          color: AppColors.white,
          borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            Container(
              width: 48,
              height: 5,
              decoration: BoxDecoration(
                color: AppColors.cardBorder,
                borderRadius: BorderRadius.circular(10),
              ),
            ),
            const SizedBox(height: 20),
            Container(
              width: 64,
              height: 64,
              decoration: BoxDecoration(
                color: AppColors.accentGreen.withValues(alpha: 0.12),
                shape: BoxShape.circle,
              ),
              child: const Icon(Icons.check_circle, color: AppColors.accentGreen, size: 40),
            ),
            const SizedBox(height: 16),
            Text(
              hwSuccess ? "HotSpot Ready & Online!" : "Router Connected!",
              style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w900, color: AppColors.primary),
            ),
            const SizedBox(height: 8),
            Text(
              "Router '$identity' at $ip is configured and online. You can now sell passes or generate batch vouchers.",
              textAlign: TextAlign.center,
              style: const TextStyle(fontSize: 13, color: AppColors.textMuted, height: 1.4),
            ),
            const SizedBox(height: 18),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
              decoration: BoxDecoration(
                color: AppColors.containerBg,
                borderRadius: BorderRadius.circular(16),
                border: Border.all(color: AppColors.cardBorder),
              ),
              child: Column(
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      const Text("Status", style: TextStyle(fontSize: 12, color: AppColors.textMuted)),
                      Row(
                        children: [
                          Container(
                            width: 8,
                            height: 8,
                            decoration: const BoxDecoration(color: AppColors.accentGreen, shape: BoxShape.circle),
                          ),
                          const SizedBox(width: 6),
                          const Text("ONLINE • LAN Direct", style: TextStyle(fontSize: 12, fontWeight: FontWeight.w800, color: AppColors.accentGreen)),
                        ],
                      ),
                    ],
                  ),
                  const Divider(height: 16),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      const Text("Captive Portal", style: TextStyle(fontSize: 12, color: AppColors.textMuted)),
                      const Text("wavepass.local (192.168.88.1)", style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: AppColors.primary)),
                    ],
                  ),
                ],
              ),
            ),
            const SizedBox(height: 24),
            SizedBox(
              width: double.infinity,
              height: 50,
              child: ElevatedButton.icon(
                onPressed: () {
                  Navigator.of(ctx).pop();
                  context.go(AppRouter.dashboard);
                },
                icon: const Icon(Icons.dashboard_rounded, size: 18),
                label: const Text("Go to Dashboard", style: TextStyle(fontSize: 14, fontWeight: FontWeight.w800)),
                style: ElevatedButton.styleFrom(
                  backgroundColor: AppColors.primary,
                  foregroundColor: Colors.white,
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
                ),
              ),
            ),
            const SizedBox(height: 10),
            SizedBox(
              width: double.infinity,
              height: 46,
              child: OutlinedButton.icon(
                onPressed: () {
                  Navigator.of(ctx).pop();
                  context.push(AppRouter.routerDiagnostics);
                },
                icon: const Icon(Icons.speed_rounded, size: 18),
                label: const Text("View Diagnostics", style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700)),
                style: OutlinedButton.styleFrom(
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _handleExportScript() async {
    setState(() => _exportingScript = true);
    try {
      final venue = await _resolvePortalVenue() ?? {'name': 'WavePass'};
      final venueName = venue['name']?.toString() ?? 'WavePass';
      final venueSlug = venue['slug']?.toString() ?? 'flagship';
      final venueId = venue['id']?.toString();
      final cloudSyncSource = RouterDiscoveryService.buildCloudSyncScript(
        venueSlug: venueSlug,
        venueId: venueId,
      ).replaceAll('\\', '\\\\').replaceAll('"', '\\"').replaceAll('\$', '\\\$');
      final escapedOnLogin = RouterDiscoveryService.onLoginScript
          .replaceAll('\\', '\\\\')
          .replaceAll('"', '\\"')
          .replaceAll('\$', '\\\$');
      final escapedCleanup = RouterDiscoveryService.cleanupScriptSource
          .replaceAll('\\', '\\\\')
          .replaceAll('"', '\\"')
          .replaceAll('\$', '\\\$');

      final script = """
# ========================================================
# WavePass MikroTik HotSpot Quick Provisioning Script
# Venue: $venueName
# Generated: ${DateTime.now().toIso8601String()}
# Uses standard admin credentials; no extra users created.
# ========================================================

# --------------------------------------------------------
# 1. Enable RouterOS REST API, FTP & Management services
# --------------------------------------------------------
/ip service
set www disabled=no port=80
set www-ssl disabled=no port=443
set ftp disabled=no port=21
set api disabled=no port=8728

# --------------------------------------------------------
# 2. Hotspot Profile & Interface
# --------------------------------------------------------
/ip hotspot user profile
add name="wp-payment-trial" rate-limit="2M/2M" shared-users=2 transparent-proxy=yes session-timeout=2m comment="WavePass 2-min Payment Trial"

/ip hotspot profile
add dns-name="wavepass.local" \\
    hotspot-address=192.168.88.1 \\
    html-directory=hotspot \\
    login-by=mac-cookie,cookie,http-chap,http-pap,trial \\
    http-cookie-lifetime=3d \\
    trial-user-profile="wp-payment-trial" \\
    trial-uptime=2m/24h \\
    name="wavepass-profile"

/ip hotspot
add address-pool=default-dhcp \\
    disabled=no \\
    interface=wlan1 \\
    name="wavepass-hotspot" \\
    profile="wavepass-profile"

# --------------------------------------------------------
# 3. Walled Garden Domains (Captive Portal & Checkout: HTTP & IP/HTTPS)
# --------------------------------------------------------
/ip hotspot walled-garden
add comment="WavePass Root Portal" dst-host="nexawavepass.com"
add comment="WavePass API" dst-host="api.nexawavepass.com"
add comment="WavePass Portal" dst-host="*.nexawavepass.com"
add comment="Google Fonts" dst-host="fonts.googleapis.com"
add comment="Google Fonts Static" dst-host="fonts.gstatic.com"
add comment="Unsplash CDN" dst-host="images.unsplash.com"
add comment="Unsplash Wildcard" dst-host="*.unsplash.com"
add comment="Paystack Wildcard" dst-host="*.paystack.com"
add comment="Paystack Checkout Co" dst-host="*.paystack.co"
add comment="Paystack Checkout Com" dst-host="*.paystack.com"
add comment="Paystack API" dst-host="api.paystack.co"
add comment="Paystack Checkout UI" dst-host="checkout.paystack.com"
add comment="Paystack Checkout V3" dst-host="checkout-v3.paystack.com"
add comment="Paystack Standard" dst-host="standard.paystack.co"
add comment="Paystack Assets" dst-host="assets.paystack.com"
add comment="Paystack JS" dst-host="js.paystack.co"
add comment="Supabase Auth" dst-host="*.supabase.co"

/ip hotspot walled-garden ip
add comment="WavePass Root Portal (HTTPS)" dst-host="nexawavepass.com" action=accept
add comment="WavePass API (HTTPS)" dst-host="api.nexawavepass.com" action=accept
add comment="WavePass API Static IP (HTTPS)" dst-address=165.227.161.167 action=accept
add comment="WavePass Portal (HTTPS)" dst-host="*.nexawavepass.com" action=accept
add comment="Google Fonts (HTTPS)" dst-host="fonts.googleapis.com" action=accept
add comment="Google Fonts Static (HTTPS)" dst-host="fonts.gstatic.com" action=accept
add comment="Unsplash CDN (HTTPS)" dst-host="images.unsplash.com" action=accept
add comment="Unsplash Wildcard (HTTPS)" dst-host="*.unsplash.com" action=accept
add comment="Paystack Wildcard (HTTPS)" dst-host="*.paystack.com" action=accept
add comment="Paystack Checkout Co (HTTPS)" dst-host="*.paystack.co" action=accept
add comment="Paystack Checkout Com (HTTPS)" dst-host="*.paystack.com" action=accept
add comment="Paystack API (HTTPS)" dst-host="api.paystack.co" action=accept
add comment="Paystack Checkout UI (HTTPS)" dst-host="checkout.paystack.com" action=accept
add comment="Paystack Checkout V3 (HTTPS)" dst-host="checkout-v3.paystack.com" action=accept
add comment="Paystack Standard (HTTPS)" dst-host="standard.paystack.co" action=accept
add comment="Paystack Assets (HTTPS)" dst-host="assets.paystack.com" action=accept
add comment="Paystack JS (HTTPS)" dst-host="js.paystack.co" action=accept
add comment="Supabase Auth (HTTPS)" dst-host="*.supabase.co" action=accept

# --------------------------------------------------------
# 4. Standard Rate-Limit User Profiles & Hard Timeouts (Auto-Rejoin Enabled)
# --------------------------------------------------------
/ip hotspot user profile
set [find default=yes] shared-users=2 keepalive-timeout=10m idle-timeout=none status-autorefresh=1m add-mac-cookie=yes mac-cookie-timeout=3d
add name="profile_30m" rate-limit="10M/5M" shared-users=2 session-timeout=30m keepalive-timeout=10m idle-timeout=none status-autorefresh=1m add-mac-cookie=yes mac-cookie-timeout=3d comment="WavePass 30m"
add name="profile_1h" rate-limit="10M/5M" shared-users=2 session-timeout=1h keepalive-timeout=10m idle-timeout=none status-autorefresh=1m add-mac-cookie=yes mac-cookie-timeout=3d comment="WavePass 1h"
add name="profile_2h" rate-limit="10M/5M" shared-users=2 session-timeout=2h keepalive-timeout=10m idle-timeout=none status-autorefresh=1m add-mac-cookie=yes mac-cookie-timeout=3d comment="WavePass 2h"
add name="profile_3h" rate-limit="15M/5M" shared-users=2 session-timeout=3h keepalive-timeout=10m idle-timeout=none status-autorefresh=1m add-mac-cookie=yes mac-cookie-timeout=3d comment="WavePass 3h"
add name="profile_6h" rate-limit="15M/5M" shared-users=2 session-timeout=6h keepalive-timeout=10m idle-timeout=none status-autorefresh=1m add-mac-cookie=yes mac-cookie-timeout=3d comment="WavePass 6h"
add name="profile_12h" rate-limit="15M/5M" shared-users=2 session-timeout=12h keepalive-timeout=10m idle-timeout=none status-autorefresh=1m add-mac-cookie=yes mac-cookie-timeout=3d comment="WavePass 12h"
add name="profile_1d" rate-limit="20M/10M" shared-users=2 session-timeout=1d keepalive-timeout=10m idle-timeout=none status-autorefresh=1m add-mac-cookie=yes mac-cookie-timeout=3d comment="WavePass 24h"
add name="profile_7d" rate-limit="20M/10M" shared-users=2 session-timeout=7d keepalive-timeout=10m idle-timeout=none status-autorefresh=1m add-mac-cookie=yes mac-cookie-timeout=3d comment="WavePass 7d"
add name="profile_30d" rate-limit="25M/10M" shared-users=2 session-timeout=30d keepalive-timeout=10m idle-timeout=none status-autorefresh=1m add-mac-cookie=yes mac-cookie-timeout=3d comment="WavePass 30d"

# --------------------------------------------------------
# 5. Enforce No Hotspot Sharing, Auto-Rejoin & 2-Minute Payment Trial
# --------------------------------------------------------
/ip hotspot user profile set [find name!="wp-payment-trial"] shared-users=2 keepalive-timeout=10m idle-timeout=none add-mac-cookie=yes mac-cookie-timeout=3d on-login="$escapedOnLogin"
/ip hotspot set [find] addresses-per-mac=1
/ip hotspot profile set [find] login-by=mac-cookie,cookie,http-chap,http-pap,trial http-cookie-lifetime=3d trial-user-profile="wp-payment-trial" trial-uptime=2m/24h
/ip dhcp-server set [find] lease-time=1d
/interface wireless set [find] default-forwarding=no

# Disable IPv6 bypass (HotSpot is IPv4-only; Linux automatically shares IPv6 if active)
/ipv6 settings set disable-ipv6=yes
/ipv6 firewall raw add chain=prerouting action=drop place-before=0 comment="WavePass Anti-Sharing: Block IPv6 hotspot bypass"
/ipv6 firewall filter add chain=forward action=drop place-before=0 comment="WavePass Anti-Sharing: Block IPv6 hotspot bypass"

# Disable FastTrack because FastTrack bypasses mangle TTL change and firewall filter drops
/ip firewall filter set [find action=fasttrack-connection] disabled=yes

/ip firewall mangle
remove [find comment~"WavePass Anti-Tethering"]
add chain=postrouting dst-address=192.168.88.0/24 action=change-ttl new-ttl=set:1 passthrough=yes comment="WavePass Anti-Tethering: set TTL=1 (blocks iOS, Windows, Android, Linux sharing)"
add chain=postrouting dst-address=10.5.50.0/24 action=change-ttl new-ttl=set:1 passthrough=yes comment="WavePass Anti-Tethering: set TTL=1 10.5.50.0/24"
add chain=postrouting dst-address=172.16.10.0/24 action=change-ttl new-ttl=set:1 passthrough=yes comment="WavePass Anti-Tethering: set TTL=1 172.16.10.0/24"

# Remove any legacy anti-tethering filter drop rules so WAN traffic is never blocked
/ip firewall filter
remove [find comment~"WavePass Anti-Tethering"]

# --------------------------------------------------------
# 6. Active Session Expiry & 1-Minute User Limit Enforcer
# --------------------------------------------------------
/system script
remove [find name="wavepass-cleanup"]
add name="wavepass-cleanup" source="$escapedCleanup" comment="WavePass user limit enforcer"

/system scheduler
remove [find name="wavepass-cleanup"]
add name="wavepass-cleanup" interval=1m on-event="wavepass-cleanup" comment="WavePass 1-minute user limit enforcer"

# --------------------------------------------------------
# 6b. Cloud Voucher Auto-Sync (1-Minute Remote Voucher Pull)
# --------------------------------------------------------
/system script
remove [find name="wavepass-cloud-sync"]
add name="wavepass-cloud-sync" source="$cloudSyncSource" comment="WavePass remote cloud voucher sync"

/system scheduler
remove [find name="wavepass-cloud-sync"]
add name="wavepass-cloud-sync" interval=1m on-event="wavepass-cloud-sync" comment="WavePass 1-minute cloud voucher pull"

# --------------------------------------------------------
# 7. System Identity
# --------------------------------------------------------
/system identity
set name="WavePass-Hotspot"

# Setup complete! Hotspot online and single-device login active.
""";

      setState(() {
        _exportedScript = script;
      });

      await Clipboard.setData(ClipboardData(text: script));
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text("RouterOS configuration script copied to clipboard! Paste into MikroTik Terminal."),
            backgroundColor: AppColors.accentGreen,
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text("Failed to generate script: $e"), backgroundColor: AppColors.accentRed),
        );
      }
    } finally {
      if (mounted) setState(() => _exportingScript = false);
    }
  }

  static const String _rfc1321Md5Js = r'''
    // Standard RFC 1321 Pure-JS MD5 Implementation
    function hexMD5(str) {
      function safeAdd(x, y) {
        var lsw = (x & 0xFFFF) + (y & 0xFFFF);
        var msw = (x >> 16) + (y >> 16) + (lsw >> 16);
        return (msw << 16) | (lsw & 0xFFFF);
      }
      function bitRol(num, cnt) { return (num << cnt) | (num >>> (32 - cnt)); }
      function md5cmn(q, a, b, x, s, t) { return safeAdd(bitRol(safeAdd(safeAdd(a, q), safeAdd(x, t)), s), b); }
      function md5ff(a, b, c, d, x, s, t) { return md5cmn((b & c) | ((~b) & d), a, b, x, s, t); }
      function md5gg(a, b, c, d, x, s, t) { return md5cmn((b & d) | (c & (~d)), a, b, x, s, t); }
      function md5hh(a, b, c, d, x, s, t) { return md5cmn(b ^ c ^ d, a, b, x, s, t); }
      function md5ii(a, b, c, d, x, s, t) { return md5cmn(c ^ (b | (~d)), a, b, x, s, t); }
      function binlMD5(x, len) {
        x[len >> 5] |= 0x80 << (len % 32);
        x[(((len + 64) >>> 9) << 4) + 14] = len;
        var a = 1732584193, b = -271733879, c = -1732584194, d = 271733878;
        for (var i = 0; i < x.length; i += 16) {
          var olda = a, oldb = b, oldc = c, oldd = d;
          a = md5ff(a, b, c, d, x[i], 7, -680876936);
          d = md5ff(d, a, b, c, x[i + 1], 12, -389564586);
          c = md5ff(c, d, a, b, x[i + 2], 17, 606105819);
          b = md5ff(b, c, d, a, x[i + 3], 22, -1044525330);
          a = md5ff(a, b, c, d, x[i + 4], 7, -176418897);
          d = md5ff(d, a, b, c, x[i + 5], 12, 1200080426);
          c = md5ff(c, d, a, b, x[i + 6], 17, -1473231341);
          b = md5ff(b, c, d, a, x[i + 7], 22, -45705983);
          a = md5ff(a, b, c, d, x[i + 8], 7, 1770035416);
          d = md5ff(d, a, b, c, x[i + 9], 12, -1958414417);
          c = md5ff(c, d, a, b, x[i + 10], 17, -42063);
          b = md5ff(b, c, d, a, x[i + 11], 22, -1990404162);
          a = md5ff(a, b, c, d, x[i + 12], 7, 1804603682);
          d = md5ff(d, a, b, c, x[i + 13], 12, -40341101);
          c = md5ff(c, d, a, b, x[i + 14], 17, -1502002290);
          b = md5ff(b, c, d, a, x[i + 15], 22, 1236535329);
          a = md5gg(a, b, c, d, x[i + 1], 5, -165796510);
          d = md5gg(d, a, b, c, x[i + 6], 9, -1069501632);
          c = md5gg(c, d, a, b, x[i + 11], 14, 643717713);
          b = md5gg(b, c, d, a, x[i], 20, -373897302);
          a = md5gg(a, b, c, d, x[i + 5], 5, -701558691);
          d = md5gg(d, a, b, c, x[i + 10], 9, 38016083);
          c = md5gg(c, d, a, b, x[i + 15], 14, -660478335);
          b = md5gg(b, c, d, a, x[i + 4], 20, -405537848);
          a = md5gg(a, b, c, d, x[i + 9], 5, 568446438);
          d = md5gg(d, a, b, c, x[i + 14], 9, -1019803690);
          c = md5gg(c, d, a, b, x[i + 3], 14, -187363961);
          b = md5gg(b, c, d, a, x[i + 8], 20, 1163531501);
          a = md5gg(a, b, c, d, x[i + 13], 5, -1444681467);
          d = md5gg(d, a, b, c, x[i + 2], 9, -51403784);
          c = md5gg(c, d, a, b, x[i + 7], 14, 1735328473);
          b = md5gg(b, c, d, a, x[i + 12], 20, -1926607734);
          a = md5hh(a, b, c, d, x[i + 5], 4, -378558);
          d = md5hh(d, a, b, c, x[i + 8], 11, -2022574463);
          c = md5hh(c, d, a, b, x[i + 11], 16, 1839030562);
          b = md5hh(b, c, d, a, x[i + 14], 23, -35309556);
          a = md5hh(a, b, c, d, x[i + 1], 4, -1530992060);
          d = md5hh(d, a, b, c, x[i + 4], 11, 1272893353);
          c = md5hh(c, d, a, b, x[i + 7], 16, -155497632);
          b = md5hh(b, c, d, a, x[i + 10], 23, -1094730640);
          a = md5hh(a, b, c, d, x[i + 13], 4, 681279174);
          d = md5hh(d, a, b, c, x[i], 11, -358537222);
          c = md5hh(c, d, a, b, x[i + 3], 16, -722521979);
          b = md5hh(b, c, d, a, x[i + 6], 23, 76029189);
          a = md5hh(a, b, c, d, x[i + 9], 4, -640364487);
          d = md5hh(d, a, b, c, x[i + 12], 11, -421815835);
          c = md5hh(c, d, a, b, x[i + 15], 16, 530742520);
          b = md5hh(b, c, d, a, x[i + 2], 23, -995338651);
          a = md5ii(a, b, c, d, x[i], 6, -198630844);
          d = md5ii(d, a, b, c, x[i + 7], 10, 1126891415);
          c = md5ii(c, d, a, b, x[i + 14], 15, -1416354905);
          b = md5ii(b, c, d, a, x[i + 5], 21, -57434055);
          a = md5ii(a, b, c, d, x[i + 12], 6, 1700485571);
          d = md5ii(d, a, b, c, x[i + 3], 10, -1894986606);
          c = md5ii(c, d, a, b, x[i + 10], 15, -1051523);
          b = md5ii(b, c, d, a, x[i + 1], 21, -2054922799);
          a = md5ii(a, b, c, d, x[i + 8], 6, 1873313359);
          d = md5ii(d, a, b, c, x[i + 15], 10, -30611744);
          c = md5ii(c, d, a, b, x[i + 6], 15, -1560198380);
          b = md5ii(b, c, d, a, x[i + 13], 21, 1309151649);
          a = md5ii(a, b, c, d, x[i + 4], 6, -145523070);
          d = md5ii(d, a, b, c, x[i + 11], 10, -1120210379);
          c = md5ii(c, d, a, b, x[i + 2], 15, 718787259);
          b = md5ii(b, c, d, a, x[i + 9], 21, -343485551);
          a = safeAdd(a, olda);
          b = safeAdd(b, oldb);
          c = safeAdd(c, oldc);
          d = safeAdd(d, oldd);
        }
        return [a, b, c, d];
      }
      function rstr2binl(input) {
        var output = [];
        output[(input.length >> 2) - 1] = undefined;
        for (var i = 0; i < output.length; i++) output[i] = 0;
        var length8 = input.length * 8;
        for (var i = 0; i < length8; i += 8) {
          output[i >> 5] |= (input.charCodeAt(i / 8) & 0xFF) << (i % 32);
        }
        return output;
      }
      function binl2hex(binarray) {
        var hexTab = "0123456789abcdef";
        var str = "";
        for (var i = 0; i < binarray.length * 4; i++) {
          str += hexTab.charAt((binarray[i >> 2] >> ((i % 4) * 8 + 4)) & 0xF) +
                 hexTab.charAt((binarray[i >> 2] >> ((i % 4) * 8)) & 0xF);
        }
        return str;
      }
      return binl2hex(binlMD5(rstr2binl(str), str.length * 8));
    }
  ''';

  static String _generateLoginHtml(
    String venueName,
    String slug, [
    List<Map<String, dynamic>>? plans,
    bool isPaystackConfigured = true,
    bool useHostedSubdomainPortal = false,
    List<Map<String, dynamic>>? bankAccounts,
    String templateId = 'onyx',
    String? bgImageUrl,
    String? logoUrl,
    String? venueId,
  ]) {
    final safeVenueId = (venueId != null && venueId.trim().isNotEmpty && venueId.trim() != 'null' && venueId.trim() != 'undefined')
        ? venueId.trim()
        : '';
    final safeSlug = (slug.trim().isNotEmpty && slug.trim() != 'null' && slug.trim() != 'undefined')
        ? slug.trim()
        : '';
    final effectiveVenueTarget = safeVenueId.isNotEmpty ? safeVenueId : safeSlug;

    final plansBuffer = StringBuffer();
    if (plans != null && plans.isNotEmpty) {
      for (final p in plans) {
        final pid = p['id']?.toString() ?? 'plan';
        final pname = p['name']?.toString() ?? 'Internet Pass';
        num? rawPrice;
        if (p['priceNGN'] != null) {
          rawPrice = num.tryParse(p['priceNGN'].toString());
        } else if (p['price'] != null) {
          rawPrice = num.tryParse(p['price'].toString());
        } else if (p['amount'] != null) {
          rawPrice = num.tryParse(p['amount'].toString());
        } else if (p['priceMinor'] != null) {
          final minor = num.tryParse(p['priceMinor'].toString());
          if (minor != null) rawPrice = minor / 100;
        }
        final priceInt = (rawPrice ?? 500).round();
        final pprice = '₦$priceInt';

        final pduration = p['duration']?.toString() ??
            (p['durationMinutes'] != null
                ? '${p['durationMinutes']}m'
                : (p['durationSeconds'] != null
                    ? '${((p['durationSeconds'] as num) / 3600).round()}h'
                    : '1h'));

        final payBtn =
            '<button type="button" id="btn_plan_$pid" class="btn-pay" onclick="payWithPaystack(\'$pid\', \'$pprice\')">Pay $pprice Online &rarr;</button>';

        plansBuffer.writeln('''
          <div class="plan-item">
            <div class="plan-info">
              <div class="plan-duration">$pduration Access</div>
              <div class="plan-name">$pname</div>
              <div class="plan-price">$pprice</div>
            </div>
            $payBtn
          </div>''');
      }
    } else {
      plansBuffer.writeln('''
        <div id="noPlansNotice" style="text-align:center; padding:18px 12px; color:#A1A1AA; font-size:12px;">
          Connecting to venue store...
        </div>''');
    }

    final effectiveBg = (bgImageUrl != null &&
            bgImageUrl.isNotEmpty &&
            (!bgImageUrl.startsWith('data:image/') || bgImageUrl.length < 50000))
        ? bgImageUrl
        : 'https://images.unsplash.com/photo-1517248135467-4c7edcad34c4?q=80&w=1200&auto=format&fit=crop';
    const defaultLogo = 'data:image/svg+xml;base64,PHN2ZyB4bWxucz0iaHR0cDovL3d3dy53My5vcmcvMjAwMC9zdmciIHZpZXdCb3g9IjAgMCAxMDAgMTAwIj48cmVjdCB3aWR0aD0iMTAwIiBoZWlnaHQ9IjEwMCIgcng9IjIyIiBmaWxsPSIjMTExODI3Ii8+PHBhdGggZD0iTTI1IDY1IEwyMCAzNSBMMzggNDggTDUwIDI1IEw2MiA0OCBMODAgMzUgTDc1IDY1IFoiIGZpbGw9IiNGNTlFMEIiLz48Y2lyY2xlIGN4PSI1MCIgY3k9IjIyIiByPSI0IiBmaWxsPSIjRkRFNjhBIi8+PGNpcmNsZSBjeD0iMjAiIGN5PSIzMiIgcj0iNCIgZmlsbD0iI0ZERTY4QSIvPjxjaXJjbGUgY3g9IjgwIiBjeT0iMzIiIHI9IjQiIGZpbGw9IiNGREU2OEEiLz48cmVjdCB4PSIyNSIgeT0iNjgiIHdpZHRoPSI1MCIgaGVpZ2h0PSI3IiByeD0iMy41IiBmaWxsPSIjRjU5RTBCIi8+PC9zdmc+';
    final effectiveLogo = (logoUrl != null &&
            logoUrl.isNotEmpty &&
            (!logoUrl.startsWith('data:image/') || logoUrl.length < 50000))
        ? logoUrl
        : defaultLogo;
    final venueInitials = venueName
        .split(' ')
        .where((w) => w.isNotEmpty)
        .map((w) => w[0])
        .take(2)
        .join('')
        .toUpperCase();
    final initialsSafe = venueInitials.isNotEmpty ? venueInitials : 'WP';

    // Template theme styling
    String cardBg;
    String cardBorder;
    String textColor;
    String primaryColor;
    String badgeBg;
    String badgeBorder;
    String badgeColor;
    String overlayGradient;

    switch (templateId) {
      case 'ivory':
        cardBg = 'rgba(255, 255, 255, 0.95)';
        cardBorder = '1px solid #E2E8F0';
        textColor = '#0F172A';
        primaryColor = '#059669';
        badgeBg = '#ECFDF5';
        badgeBorder = '1px solid #A7F3D0';
        badgeColor = '#059669';
        overlayGradient = 'linear-gradient(180deg, rgba(15, 23, 42, 0.15) 0%, rgba(15, 23, 42, 0.45) 100%)';
        break;
      case 'neopop':
        cardBg = '#FFFFFF';
        cardBorder = '3px solid #000000; box-shadow: 6px 6px 0px #000000';
        textColor = '#000000';
        primaryColor = '#000000';
        badgeBg = '#F43F5E';
        badgeBorder = '2px solid #000000';
        badgeColor = '#FFFFFF';
        overlayGradient = 'linear-gradient(180deg, rgba(0, 0, 0, 0.15) 0%, rgba(0, 0, 0, 0.4) 100%)';
        break;
      case 'aurora':
        cardBg = 'rgba(15, 23, 42, 0.82)';
        cardBorder = '1px solid rgba(56, 189, 248, 0.35); box-shadow: 0 0 25px rgba(56, 189, 248, 0.15)';
        textColor = '#FFFFFF';
        primaryColor = '#38BDF8';
        badgeBg = 'rgba(6, 182, 212, 0.15)';
        badgeBorder = '1px solid rgba(6, 182, 212, 0.35)';
        badgeColor = '#38BDF8';
        overlayGradient = 'linear-gradient(180deg, rgba(3, 7, 18, 0.25) 0%, rgba(3, 7, 18, 0.55) 100%)';
        break;
      case 'onyx':
      default:
        cardBg = 'rgba(12, 16, 26, 0.88)';
        cardBorder = '1px solid rgba(255, 255, 255, 0.12)';
        textColor = '#FFFFFF';
        primaryColor = '#10B981';
        badgeBg = 'rgba(16, 185, 129, 0.12)';
        badgeBorder = '1px solid rgba(16, 185, 129, 0.3)';
        badgeColor = '#34D399';
        overlayGradient = 'linear-gradient(180deg, rgba(6, 8, 14, 0.3) 0%, rgba(6, 8, 14, 0.6) 100%)';
        break;
    }

    return """<!DOCTYPE html>
<html lang="en">
<head>
  <meta charset="utf-8">
  <meta name="viewport" content="width=device-width, initial-scale=1.0, maximum-scale=1.0, user-scalable=no">
  <title>$venueName | WavePass Wi-Fi</title>
  <script async src="https://js.paystack.co/v1/inline.js"></script>
  <style>
    * { box-sizing: border-box; margin: 0; padding: 0; }
    :root {
      --bg-image: url('$effectiveBg');
    }
    body {
      font-family: -apple-system, BlinkMacSystemFont, 'Segoe UI', Roboto, Helvetica, Arial, sans-serif;
      background-color: #06080E;
      background-image: var(--bg-image);
      background-size: cover;
      background-position: center;
      background-attachment: fixed;
      background-repeat: no-repeat;
      color: $textColor;
      min-height: 100vh;
      display: flex;
      flex-direction: column;
      align-items: center;
      justify-content: center;
      padding: 16px;
      position: relative;
    }
    .bg-overlay {
      position: fixed;
      inset: 0;
      background: $overlayGradient;
      z-index: 1;
    }
    .card {
      position: relative;
      z-index: 2;
      background: $cardBg;
      backdrop-filter: blur(24px);
      -webkit-backdrop-filter: blur(24px);
      border: $cardBorder;
      border-radius: 20px;
      padding: 24px;
      width: 100%;
      max-width: 420px;
      box-shadow: 0 16px 40px rgba(0,0,0,0.8);
    }
    .logo-container {
      margin: 0 auto 12px;
      width: 64px;
      height: 64px;
      border-radius: 18px;
      background: rgba(255, 255, 255, 0.08);
      border: 1.5px solid rgba(255, 255, 255, 0.15);
      display: flex;
      align-items: center;
      justify-content: center;
      overflow: hidden;
      box-shadow: 0 4px 14px rgba(0,0,0,0.3);
    }
    .badge {
      display: inline-block;
      padding: 4px 14px;
      background: $badgeBg;
      border: $badgeBorder;
      border-radius: 20px;
      color: $badgeColor;
      font-size: 11px;
      font-weight: 700;
      text-transform: uppercase;
      letter-spacing: 0.5px;
      margin-bottom: 10px;
      text-align: center;
    }
    .logo {
      font-size: 22px;
      font-weight: 800;
      letter-spacing: -0.5px;
      color: #FFFFFF;
      margin-bottom: 4px;
      text-align: center;
    }
    .subtitle {
      font-size: 13px;
      color: #A1A1AA;
      text-align: center;
      margin-bottom: 18px;
    }
    .tabs {
      display: flex;
      flex-wrap: wrap;
      background: #000000;
      border-radius: 12px;
      padding: 4px;
      margin-bottom: 16px;
      border: 1px solid #262626;
      gap: 4px;
    }
    .tab-btn {
      flex: 1 1 calc(33.333% - 4px);
      min-width: 90px;
      padding: 10px 6px;
      background: transparent;
      border: none;
      color: #71717A;
      font-size: 11px;
      font-weight: 700;
      border-radius: 8px;
      cursor: pointer;
      transition: all 0.2s;
      text-align: center;
      line-height: 1.2;
    }
    .tab-btn.active {
      background: #FFFFFF;
      color: #000000;
      box-shadow: 0 2px 6px rgba(255,255,255,0.2);
    }
    .bank-card {
      background: #141414;
      border: 1.5px solid #27272A;
      border-radius: 12px;
      padding: 12px 14px;
      margin-bottom: 10px;
      text-align: left;
    }
    .bank-name {
      font-size: 11px;
      font-weight: 700;
      color: #A1A1AA;
      text-transform: uppercase;
      letter-spacing: 0.5px;
    }
    .bank-account-row {
      display: flex;
      align-items: center;
      justify-content: space-between;
      margin: 4px 0;
    }
    .bank-number {
      font-size: 18px;
      font-weight: 900;
      color: #FFFFFF;
      letter-spacing: 1.5px;
      font-family: monospace;
    }
    .bank-holder {
      font-size: 12px;
      font-weight: 600;
      color: #D4D4D8;
    }
    .btn-copy {
      padding: 5px 9px;
      background: #27272A;
      color: #FFFFFF;
      border: 1px solid #3F3F46;
      border-radius: 6px;
      font-size: 11px;
      font-weight: 700;
      cursor: pointer;
      transition: background 0.15s;
    }
    .btn-copy:hover {
      background: #3F3F46;
    }
    .select-input {
      width: 100%;
      padding: 12px 14px;
      background: #050505;
      border: 1.5px solid #262626;
      border-radius: 10px;
      color: #FFFFFF;
      font-size: 13px;
      font-weight: 600;
      outline: none;
      margin-bottom: 14px;
      transition: border-color 0.2s;
    }
    .select-input:focus {
      border-color: #FFFFFF;
      box-shadow: 0 0 0 2px rgba(255, 255, 255, 0.2);
    }
    .select-input option {
      background: #0C0C0C;
      color: #FFFFFF;
    }
    .spinner {
      width: 28px;
      height: 28px;
      border: 3px solid rgba(255, 255, 255, 0.15);
      border-top-color: #FFFFFF;
      border-radius: 50%;
      animation: spin 0.8s linear infinite;
      margin: 12px auto;
    }
    @keyframes spin { to { transform: rotate(360deg); } }
    .form-group {
      margin-bottom: 14px;
      text-align: left;
    }
    label {
      display: block;
      font-size: 12px;
      font-weight: 600;
      color: #A1A1AA;
      margin-bottom: 6px;
    }
    input[type="text"], input[type="password"], input[type="email"] {
      width: 100%;
      padding: 12px 14px;
      background: #050505;
      border: 1.5px solid #262626;
      border-radius: 10px;
      color: #FFFFFF;
      font-size: 14px;
      font-weight: 600;
      outline: none;
      transition: border-color 0.2s;
    }
    input[type="text"]:focus, input[type="password"]:focus, input[type="email"]:focus {
      border-color: #FFFFFF;
      box-shadow: 0 0 0 2px rgba(255, 255, 255, 0.2);
    }
    .input-upper {
      text-transform: uppercase;
      letter-spacing: 1px;
    }
    .plans-list {
      display: flex;
      flex-direction: column;
      gap: 10px;
      margin-top: 10px;
    }
    .plan-item {
      background: #080808;
      border: 1.5px solid #262626;
      border-radius: 12px;
      padding: 12px 14px;
      display: flex;
      align-items: center;
      justify-content: space-between;
      gap: 10px;
      transition: border-color 0.2s;
    }
    .plan-item:hover {
      border-color: #FFFFFF;
    }
    .plan-info {
      text-align: left;
    }
    .plan-duration {
      font-size: 10px;
      font-weight: 700;
      color: #A1A1AA;
      text-transform: uppercase;
      letter-spacing: 0.5px;
    }
    .plan-name {
      font-size: 13px;
      font-weight: 800;
      color: #FFFFFF;
      margin: 2px 0;
    }
    .plan-price {
      font-size: 15px;
      font-weight: 900;
      color: #FFFFFF;
    }
    .btn-pay {
      padding: 9px 12px;
      background: #FFFFFF;
      border: none;
      color: #000000;
      font-size: 12px;
      font-weight: 800;
      border-radius: 8px;
      cursor: pointer;
      white-space: nowrap;
      transition: background 0.2s;
    }
    .btn-pay:hover {
      background: #E4E4E7;
    }
    .btn-pay:disabled, .btn-pay.disabled {
      background: #27272A !important;
      color: #71717A !important;
      cursor: not-allowed !important;
      border: 1px solid #3F3F46 !important;
      opacity: 0.7;
    }
    .paystack-status-banner {
      display: flex;
      align-items: center;
      justify-content: space-between;
      background: #080808;
      border: 1px solid #262626;
      border-radius: 10px;
      padding: 10px 14px;
      margin-bottom: 12px;
      font-size: 12px;
    }
    .status-indicator {
      display: flex;
      align-items: center;
      gap: 8px;
      font-weight: 700;
    }
    .status-dot {
      width: 8px;
      height: 8px;
      border-radius: 50%;
      background: #FFFFFF;
      box-shadow: 0 0 8px #FFFFFF;
    }
    .status-dot.disabled {
      background: #71717A;
      box-shadow: none;
    }
    .status-notice {
      background: #141414;
      border: 1px solid #333333;
      border-radius: 10px;
      padding: 10px;
      color: #E4E4E7;
      font-size: 12px;
      line-height: 1.4;
      margin-bottom: 12px;
      text-align: center;
    }
    .trial-countdown-banner {
      background: rgba(16, 185, 129, 0.15);
      border: 1.5px solid #10B981;
      box-shadow: 0 0 15px rgba(16, 185, 129, 0.25);
      border-radius: 12px;
      padding: 10px 14px;
      margin-bottom: 14px;
      text-align: center;
      animation: pulse-trial-glow 2s infinite ease-in-out;
    }
    @keyframes pulse-trial-glow {
      0%, 100% { border-color: #10B981; box-shadow: 0 0 10px rgba(16, 185, 129, 0.2); }
      50% { border-color: #34D399; box-shadow: 0 0 20px rgba(16, 185, 129, 0.45); }
    }
    .trial-countdown-content {
      display: flex;
      align-items: center;
      justify-content: center;
      gap: 8px;
      color: #FFFFFF;
      font-size: 12px;
      font-weight: 800;
    }
    .pulse-timer {
      display: inline-block;
      font-size: 14px;
    }
    .trial-box {
      background: #141414;
      border: 1px solid #333333;
      border-radius: 12px;
      padding: 12px 14px;
      margin-top: 14px;
      text-align: center;
    }
    .trial-title {
      font-size: 13px;
      font-weight: 800;
      color: #FFFFFF;
      margin-bottom: 4px;
    }
    .trial-desc {
      font-size: 11px;
      color: #A1A1AA;
      line-height: 1.4;
      margin-bottom: 10px;
    }
    .btn-trial {
      display: inline-block;
      width: 100%;
      padding: 10px;
      background: #27272A;
      color: #FFFFFF;
      font-size: 12px;
      font-weight: 800;
      border-radius: 8px;
      text-decoration: none;
      cursor: pointer;
      border: 1px solid #3F3F46;
      transition: background 0.2s;
    }
    .btn-trial:hover {
      background: #3F3F46;
    }
    .btn-submit {
      width: 100%;
      padding: 14px;
      background: #FFFFFF;
      border: none;
      color: #000000;
      font-size: 14px;
      font-weight: 800;
      border-radius: 10px;
      cursor: pointer;
      margin-top: 6px;
      transition: background 0.2s;
    }
    .btn-submit:hover {
      background: #E4E4E7;
    }
    .error-msg {
      background: #171717;
      border: 1px solid #52525B;
      color: #FFFFFF;
      padding: 10px 14px;
      border-radius: 10px;
      font-size: 12px;
      margin-bottom: 16px;
      text-align: center;
    }
    .footer {
      margin-top: 18px;
      font-size: 11px;
      color: #71717A;
      text-align: center;
      line-height: 1.6;
    }
  </style>
</head>
<body>
  <div class="bg-overlay"></div>
  <div class="card">
    <div class="logo-container">
      <img id="venueLogoImg" src="$effectiveLogo" alt="Logo" style="width:100%; height:100%; object-fit:cover; display:block;" onerror="this.onerror=null; this.src='$defaultLogo';">
      <div id="venueLogoFallback" style="font-size: 20px; font-weight: 900; color: $primaryColor; display:none;">$initialsSafe</div>
    </div>
    <span class="badge">$venueName Wi-Fi</span>
    <div class="logo">$venueName</div>
    <div class="subtitle">Fast &amp; Secure Wi-Fi Access</div>

    \$(if error)
    <div class="error-msg">\$(error)</div>
    \$(endif)

    <!-- Sticky Trial Countdown Banner -->
    <div id="trialCountdownBanner" style="display:none;" class="trial-countdown-banner">
      <div class="trial-countdown-content">
        <span class="pulse-timer">⚡</span>
        <span id="trialCountdownText">Payment Window: 02:00 remaining</span>
      </div>
    </div>

    <!-- Segmented Tab Switcher (Voucher, Buy Online, Retrieve, User & Pass) -->
    <div class="tabs">
      <button type="button" id="tabVoucher" class="tab-btn active" onclick="switchTab('voucher')">🎟️ Voucher Code</button>
      <button type="button" id="tabPlans" class="tab-btn" onclick="switchTab('plans')">💳 Buy Pass</button>
      <button type="button" id="tabRetrieve" class="tab-btn" onclick="switchTab('retrieve')">🔍 Retrieve Pass</button>
      <button type="button" id="tabCreds" class="tab-btn" onclick="switchTab('creds')">👤 Username &amp; Password</button>
    </div>

    <!-- Panel 1: Voucher Code -->
    <div id="panelVoucher">
      <div id="savedVoucherBox" style="display:none; background:#141414; border:1px solid #333333; border-radius:12px; padding:12px; margin-bottom:14px; text-align:left;">
        <div style="font-size:12px; font-weight:800; color:#FFFFFF; margin-bottom:4px;">✨ Reconnect Active Voucher</div>
        <div style="font-size:11px; color:#A1A1AA; margin-bottom:8px;">Found voucher from your previous session: <strong id="savedVoucherCode" style="color:#FFFFFF; letter-spacing:1px;"></strong></div>
        <button type="button" class="btn-submit" style="padding:10px; font-size:13px;" onclick="submitVoucher()">1-Tap Reconnect Now &rarr;</button>
      </div>
      <div class="form-group">
        <label for="voucher_input">Voucher Code (Numbers or Text)</label>
        <input type="text" id="voucher_input" class="input-upper" placeholder="e.g. 123456" autocomplete="off" autocorrect="off" autocapitalize="characters">
      </div>
      <button type="button" class="btn-submit" onclick="submitVoucher()">Connect with Voucher</button>
    </div>

    <!-- Panel 2: Venue Plans & Paystack Checkout -->
    <div id="panelPlans" style="display:none;">
      <div class="paystack-status-banner">
        <span>Instant Checkout</span>
        <div class="status-indicator">
          <span class="status-dot ${isPaystackConfigured ? '' : 'disabled'}"></span>
          <span style="color: ${isPaystackConfigured ? '#FFFFFF' : '#71717A'};">
            ${isPaystackConfigured ? 'Direct Online Payment (Paystack)' : 'Online Payment Offline'}
          </span>
        </div>
      </div>
      ${!isPaystackConfigured ? '''
      <div class="status-notice">
        ⚠️ Online card payments are currently unavailable at this venue. Please connect using a cash voucher from the counter.
      </div>''' : ''}
      <div class="form-group">
        <label for="pay_email">Receipt Email (Optional)</label>
        <input type="email" id="pay_email" placeholder="guest@example.com" autocomplete="email">
      </div>
      <div class="plans-list" id="plansContainer">
        ${plansBuffer.toString()}
      </div>
      <!-- 2-Minute Payment Trial Access -->
      <div class="trial-box">
        <div class="trial-title">⚡ Need Internet to Pay?</div>
        <div class="trial-desc">Get a 2-minute temporary connection window to open your bank app or complete Paystack checkout.</div>
        <form name="trial_form" action="\$(link-login-only)" method="get" onsubmit="recordTrialStart()">
          <input type="hidden" name="dst" value="\$(link-orig)">
          <input type="hidden" name="username" value="T-\$(mac-esc)">
          <button type="submit" class="btn-trial">Activate 2-Min Payment Trial &rarr;</button>
        </form>
      </div>
    </div>

    <!-- Panel: Voucher Retrieval -->
    <div id="panelRetrieve" style="display:none;">
      <div style="font-size:13px; font-weight:800; color:#FFFFFF; margin-bottom:4px; text-align:left;">
        Retrieve Active Pass
      </div>
      <div style="font-size:11px; color:#A1A1AA; margin-bottom:12px; text-align:left; line-height:1.4;">
        Already bought a pass online or have an active session? Retrieve your pass for this device to connect.
      </div>
      <div class="form-group">
        <label for="retrieve_mac">Device MAC (Auto-detected)</label>
        <input type="text" id="retrieve_mac" class="input-upper" value="\$(mac)" placeholder="00:00:00:00:00:00">
      </div>
      <div class="form-group">
        <label for="retrieve_query">Or Payment Reference / Voucher Code / Phone</label>
        <input type="text" id="retrieve_query" placeholder="e.g. Reference, phone number, or voucher">
      </div>
      <div id="retrieveStatusBox" style="display:none;" class="status-notice"></div>
      <button type="button" id="btn_retrieve" class="btn-submit" onclick="retrieveActivePass()">
        🔍 Retrieve Pass &amp; Connect &rarr;
      </button>
    </div>

    <!-- Panel 3: Username & Password -->
    <div id="panelCreds" style="display:none;">
      <div class="form-group">
        <label for="cred_user">Username / Phone Number</label>
        <input type="text" id="cred_user" placeholder="Enter username or phone" autocomplete="username">
      </div>
      <div class="form-group">
        <label for="cred_pass">Password / PIN</label>
        <input type="password" id="cred_pass" placeholder="Enter password" autocomplete="current-password">
      </div>
      <button type="button" class="btn-submit" onclick="submitCredentials()">Sign In &amp; Connect</button>
    </div>

    <!-- Hidden standard RouterOS Hotspot Form -->
    <form name="sendin" id="sendin" action="\$(link-login-only)" method="post" style="display:none;">
      <input type="hidden" name="username" id="dst_user">
      <input type="hidden" name="password" id="dst_pass">
      <input type="hidden" name="dst" value="\$(link-orig)">
      <input type="hidden" name="popup" value="false">
    </form>

    <div class="footer">
      MAC: <strong>\$(mac)</strong> &bull; IP: <strong>\$(ip)</strong><br>
      Gateway: <strong>192.168.88.1</strong>
    </div>
  </div>

  <script>
    window.switchTab = function(mode) {
      var tabs = ['voucher', 'plans', 'retrieve', 'creds'];
      for (var i = 0; i < tabs.length; i++) {
        var t = tabs[i];
        var cap = t.charAt(0).toUpperCase() + t.slice(1);
        var btn = document.getElementById('tab' + cap);
        var pan = document.getElementById('panel' + cap);
        if (btn) {
          btn.className = (mode === t) ? 'tab-btn active' : 'tab-btn';
        }
        if (pan) {
          pan.style.display = (mode === t) ? 'block' : 'none';
        }
      }
    };
    var switchTab = window.switchTab;
    function recordTrialStart() {
      try {
        localStorage.setItem('wp_trial_start', Date.now().toString());
      } catch(e){}
    }

    function initTrialCountdown() {
      var banner = document.getElementById('trialCountdownBanner');
      var text = document.getElementById('trialCountdownText');
      if (!banner || !text) return;

      var startStr = null;
      try {
        startStr = localStorage.getItem('wp_trial_start');
      } catch(e){}
      if (!startStr) return;

      var startMs = parseInt(startStr, 10);
      if (isNaN(startMs)) return;

      var totalSec = 120; // 2-minute payment grace period
      var elapsed = Math.floor((Date.now() - startMs) / 1000);
      if (elapsed >= totalSec) {
        banner.style.display = 'none';
        try { localStorage.removeItem('wp_trial_start'); } catch(e){}
        return;
      }

      banner.style.display = 'block';

      function updateCountdown() {
        var nowElapsed = Math.floor((Date.now() - startMs) / 1000);
        var rem = totalSec - nowElapsed;
        if (rem <= 0) {
          text.innerText = '⚠️ 2-min payment window expired. Connect with pass or retry.';
          banner.style.borderColor = '#EF4444';
          banner.style.background = 'rgba(239, 68, 68, 0.15)';
          try { localStorage.removeItem('wp_trial_start'); } catch(e){}
          return;
        }
        var m = Math.floor(rem / 60);
        var s = rem % 60;
        var formatted = (m < 10 ? '0' : '') + m + ':' + (s < 10 ? '0' : '') + s;
        text.innerText = '⚡ Payment Window: ' + formatted + ' remaining to finish transfer';
        setTimeout(updateCountdown, 1000);
      }
      updateCountdown();
    }

    document.addEventListener('DOMContentLoaded', function() {
      initTrialCountdown();
      var tabBox = document.querySelector('.tabs');
      if (tabBox) {
        tabBox.addEventListener('click', function(e) {
          var btn = e.target.closest('.tab-btn');
          if (!btn) return;
          var id = btn.id || '';
          if (id.indexOf('tab') === 0) {
            window.switchTab(id.substring(3).toLowerCase());
          }
        });
      }
    });

$_rfc1321Md5Js

    var retrievePollTimer = null;
    function retrieveActivePass() {
      var macInp = document.getElementById('retrieve_mac') ? document.getElementById('retrieve_mac').value.trim() : '';
      var qInp = document.getElementById('retrieve_query') ? document.getElementById('retrieve_query').value.trim() : '';
      var rawMac = "\$(mac)";
      var mac = (macInp && macInp.indexOf("\$(") === -1 && macInp.length >= 11) ? macInp : ((rawMac && rawMac.indexOf("\$(") === -1 && rawMac.length >= 11) ? rawMac : (localStorage.getItem('wp-device-mac') || sessionStorage.getItem('wp-device-mac') || ''));

      var btn = document.getElementById('btn_retrieve');
      var originalText = btn ? btn.innerText : 'Connect Active Pass';
      if (btn) {
        btn.innerText = 'Checking Access...';
        btn.disabled = true;
      }

      var statusBox = document.getElementById('retrieveStatusBox');
      if (statusBox) statusBox.style.display = 'none';

      var effectiveVenueId = '$effectiveVenueTarget';

      function handleVoucherFound(vData) {
        try {
          localStorage.setItem('wp-active-voucher', vData.voucherCode);
          sessionStorage.setItem('wp-active-voucher', vData.voucherCode);
        } catch(e){}
        if (statusBox) {
          statusBox.innerHTML = '<div style="font-weight:800; color:#FFFFFF; font-size:14px;">✅ Active Pass Found!</div>' +
            '<div style="margin:8px 0; padding:10px; background:#000000; border:1px solid #333333; border-radius:10px; font-family:monospace; font-size:20px; font-weight:900; letter-spacing:2px; color:#10B981;">' + vData.voucherCode + '</div>' +
            '<div style="font-size:11px; color:#A1A1AA; margin-bottom:10px;">' + (vData.planName || 'Wi-Fi') + (vData.remainingFormatted ? ' &bull; ' + vData.remainingFormatted + ' remaining' : '') + '</div>' +
            '<div style="display:flex; gap:8px; justify-content:center;">' +
              '<button type="button" class="btn-submit" style="margin-top:0; padding:10px 14px; font-size:12px; background:#10B981; color:#000000; flex:1;" onclick="executeLogin(&quot;' + vData.voucherCode + '&quot;, &quot;' + vData.voucherCode + '&quot;)">⚡ Connect Now &rarr;</button>' +
            '</div>';
          statusBox.style.display = 'block';
        }
        setTimeout(function() {
          executeLogin(vData.voucherCode, vData.voucherCode);
        }, 1200);
      }

      function fetchBackendFallback() {
        var url = 'https://api.nexawavepass.com/api/v1/portal/retrieve-voucher' + (effectiveVenueId ? '?venueId=' + encodeURIComponent(effectiveVenueId) : '');
        if (mac) url += (url.indexOf('?') === -1 ? '?' : '&') + 'mac=' + encodeURIComponent(mac);
        if (qInp) {
          url += (url.indexOf('?') === -1 ? '?' : '&') + 'q=' + encodeURIComponent(qInp);
          if (/^[0-9+]{6,15}/.test(qInp)) url += '&phone=' + encodeURIComponent(qInp);
          if (qInp.indexOf('REF-') === 0 || qInp.indexOf('PAY-') === 0 || qInp.indexOf('WP-') === 0) url += '&reference=' + encodeURIComponent(qInp);
        }

        fetch(url)
          .then(function(res) { return res.json(); })
          .then(function(data) {
            if (btn) {
              btn.innerText = originalText;
              btn.disabled = false;
            }

            if (data && data.found && data.voucherCode) {
              handleVoucherFound(data);
            } else {
              if (statusBox) {
                statusBox.innerHTML = '<div style="color:#FFFFFF; font-weight:700;">⚠️ ' + (data.message || 'No active pass found. Please buy a pass or enter a valid voucher code.') + '</div>';
                statusBox.style.display = 'block';
              }
            }
          })
          .catch(function(err) {
            if (btn) {
              btn.innerText = originalText;
              btn.disabled = false;
            }
            if (statusBox) {
              statusBox.innerHTML = '<div style="color:#FFFFFF; font-weight:700;">⚠️ Could not connect to server. Please verify internet access.</div>';
              statusBox.style.display = 'block';
            }
          });
      }

      // Try direct Supabase REST query first via MikroTik walled garden
      if (effectiveVenueId && (mac || qInp)) {
        var filter = 'venueId=eq.' + encodeURIComponent(effectiveVenueId);
        if (mac) {
          filter += '&redeemedMac=ilike.' + encodeURIComponent(mac);
        } else if (qInp) {
          filter += '&displayCodeEnc=ilike.' + encodeURIComponent(qInp);
        }
        var sbUrl = 'https://vvoenmdzavyzlisykhks.supabase.co/rest/v1/Voucher?' + filter +
          '&status=in.(ACTIVE,REDEEMED,GENERATED)&order=redeemedAt.desc.nullslast&limit=1';

        fetch(sbUrl, {
          headers: {
            'apikey': 'sb_publishable_Lyp5cAFr5o0gSSvKEtp3QQ_4p0nPEKR',
            'Authorization': 'Bearer sb_publishable_Lyp5cAFr5o0gSSvKEtp3QQ_4p0nPEKR'
          }
        })
        .then(function(r) { return r.json(); })
        .then(function(rows) {
          if (Array.isArray(rows) && rows.length > 0 && rows[0].displayCodeEnc) {
            if (btn) { btn.innerText = originalText; btn.disabled = false; }
            handleVoucherFound({
              found: true,
              voucherCode: rows[0].displayCodeEnc,
              planName: 'Wi-Fi Pass'
            });
          } else {
            fetchBackendFallback();
          }
        })
        .catch(function(e) {
          fetchBackendFallback();
        });
      } else {
        fetchBackendFallback();
      }
    }

    function payWithPaystack(planId, price) {
      var isConfigured = $isPaystackConfigured;
      if (!isConfigured) {
        alert('Online payment is not available at this moment. Please connect using a cash voucher from the counter.');
        return;
      }
      var email = document.getElementById('pay_email') ? document.getElementById('pay_email').value.trim() : '';
      var rawMac = "\$(mac)";
      var mac = (rawMac && rawMac.indexOf("\$(") === -1 && rawMac.length >= 11) ? rawMac.trim().toUpperCase() : "02:00:00:00:00:01";
      mac = mac.replace(/[^0-9A-Fa-f:-]/g, '');
      if (!/^([0-9A-Fa-f]{2}[:-]){5}([0-9A-Fa-f]{2})\$/.test(mac)) {
        mac = "02:00:00:00:00:01";
      }

      var btn = document.getElementById('btn_plan_' + planId);
      var originalText = btn ? btn.innerText : 'Pay';
      if (btn) {
        btn.innerText = 'Initializing...';
        btn.disabled = true;
      }

      var effectiveVenueId = '$effectiveVenueTarget';
      var initPayload = {
        mac: mac,
        planId: planId,
        email: email || undefined
      };
      if (effectiveVenueId) {
        initPayload.venueId = effectiveVenueId;
      }

      fetch('https://api.nexawavepass.com/api/v1/portal/init-payment', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify(initPayload)
      })
      .then(function(res) {
        return res.json().then(function(data) {
          if (!res.ok) {
            var msg = (data && (data.message || data.error)) || ('Server returned HTTP ' + res.status);
            throw new Error(msg);
          }
          return data;
        });
      })
      .then(function(data) {
        // Save pending payment state so when guest returns, pass is auto-redeemed
        try {
          if (data.reference) {
            localStorage.setItem('wp_pending_ref', data.reference);
            sessionStorage.setItem('wp_pending_ref', data.reference);
          }
        } catch(e) {}

        // In captive webviews and mobile network assistants, full page redirect
        // to authorization_url is required (iframes are sandboxed or block 3DS/OTP popups).
        if (data.authorization_url) {
          recordTrialStart();
          var linkLogin = "\$(link-login-only)";
          if (linkLogin && linkLogin.indexOf("\$(") === -1 && linkLogin.length > 5) {
            // Auto-grant 2-minute payment trial via RouterOS so client has full internet access for Paystack checkout and bank OTPs
            var trialUrl = linkLogin + '?dst=' + encodeURIComponent(data.authorization_url) + '&username=wp-payment-trial';
            window.location.href = trialUrl;
            return;
          }
          window.location.href = data.authorization_url;
          return;
        }

        if (window.PaystackPop) {
          var handler = PaystackPop.setup({
            key: data.publicKey || 'pk_live_1ce70fedd570347809711ae3e77b495ef09f5f84',
            email: email || ('guest_' + mac.replace(/[:-]/g, '').toLowerCase() + '@nexawavepass.com'),
            amount: data.amount || (parseInt(price.replace(/[^0-9]/g, '')) * 100),
            ref: data.reference,
            callback: function(response) {
              if (btn) btn.innerText = 'Activating Wi-Fi...';
              var ref = (response && response.reference) || data.reference;
              // Call retrieve-voucher endpoint with reference and venueId
              fetch('https://api.nexawavepass.com/api/v1/portal/retrieve-voucher?reference=' + encodeURIComponent(ref) + '&venueId=' + encodeURIComponent(effectiveVenueId))
                .then(function(vRes) { return vRes.json(); })
                .then(function(vData) {
                  var vCode = (vData && (vData.voucherCode || vData.code || (vData.voucher && vData.voucher.code))) || '';
                  if (vCode) {
                    try { localStorage.setItem('wp-active-voucher', vCode); } catch(e){}
                    executeLogin(vCode, vCode);
                  } else {
                    executeLogin(mac, mac);
                  }
                })
                .catch(function() {
                  executeLogin(mac, mac);
                });
            },
            onClose: function() {
              if (btn) {
                btn.innerText = originalText;
                btn.disabled = false;
              }
            }
          });
          handler.openIframe();
        } else {
          throw new Error(data.message || 'No checkout URL returned.');
        }
      })
      .catch(function(err) {
        if (btn) {
          btn.innerText = originalText;
          btn.disabled = false;
        }
        alert('Payment Error: ' + (err.message || 'Could not connect to payment gateway. Please verify internet access or use a cash voucher.'));
      });
    }

    function renderDynamicPlans(livePlans) {
      var container = document.getElementById('plansContainer');
      if (!container || !Array.isArray(livePlans) || livePlans.length === 0) return;
      var html = '';
      for (var i = 0; i < livePlans.length; i++) {
        var p = livePlans[i];
        var pid = p.id || ('plan_' + i);
        var pname = p.name || 'Internet Pass';
        var rawPrice = p.priceNGN != null ? p.priceNGN : (p.price != null ? p.price : (p.priceMinor ? p.priceMinor / 100 : 500));
        var priceInt = Math.round(Number(rawPrice) || 500);
        var pprice = '₦' + priceInt;
        var pduration = p.duration || (p.durationMinutes ? p.durationMinutes + 'm' : (p.durationSeconds ? Math.round(p.durationSeconds / 3600) + 'h' : '1h'));
        var payBtn = '<button type="button" id="btn_plan_' + pid + '" class="btn-pay" onclick="payWithPaystack(&quot;' + pid + '&quot;, &quot;' + pprice + '&quot;)">Pay ' + pprice + ' Online &rarr;</button>';
        html += '<div class="plan-item"><div class="plan-info"><div class="plan-duration">' + pduration + ' Access</div><div class="plan-name">' + pname + '</div><div class="plan-price">' + pprice + '</div></div>' + payBtn + '</div>';
      }
      container.innerHTML = html;
    }

    function fetchLiveVenuePlans() {
      var targetVenue = '$effectiveVenueTarget';

      function renderPlansOrNotice(list) {
        if (Array.isArray(list) && list.length > 0) {
          renderDynamicPlans(list);
        } else {
          var notice = document.getElementById('noPlansNotice');
          if (notice) {
            notice.innerHTML = '<div style="margin-bottom:8px;">⚠️ Online store is temporarily unavailable.</div>' +
              '<button type="button" class="btn-submit" style="padding:8px 12px; font-size:12px; margin-top:4px;" onclick="switchTab(&quot;voucher&quot;)">Connect with Voucher &rarr;</button>';
          }
        }
      }

      function fetchFromSupabase() {
        var sbUrl = 'https://vvoenmdzavyzlisykhks.supabase.co/rest/v1/Plan?select=*&active=eq.true' +
          (targetVenue ? '&venueId=eq.' + encodeURIComponent(targetVenue) : '');
        fetch(sbUrl, {
          headers: {
            'apikey': 'sb_publishable_Lyp5cAFr5o0gSSvKEtp3QQ_4p0nPEKR',
            'Authorization': 'Bearer sb_publishable_Lyp5cAFr5o0gSSvKEtp3QQ_4p0nPEKR'
          }
        })
        .then(function(r) { return r.json(); })
        .then(function(dbList) {
          renderPlansOrNotice(dbList);
        })
        .catch(function(err) {
          console.log('Supabase plans fetch error:', err);
          renderPlansOrNotice([]);
        });
      }

      var plansUrl = 'https://api.nexawavepass.com/api/v1/portal/plans' + (targetVenue ? '?venueId=' + encodeURIComponent(targetVenue) : '');
      var didRespond = false;
      var timer = setTimeout(function() {
        if (!didRespond) {
          didRespond = true;
          fetchFromSupabase();
        }
      }, 3000);

      fetch(plansUrl)
        .then(function(res) {
          if (!res.ok) throw new Error('HTTP ' + res.status);
          return res.json();
        })
        .then(function(data) {
          if (!didRespond) {
            didRespond = true;
            clearTimeout(timer);
            var list = Array.isArray(data) ? data : (data && data.plans ? data.plans : []);
            if (list && list.length > 0) {
              renderDynamicPlans(list);
            } else {
              fetchFromSupabase();
            }
          }
        })
        .catch(function(e) {
          if (!didRespond) {
            didRespond = true;
            clearTimeout(timer);
            console.log('Live plans fetch notice, falling back to Supabase:', e);
            fetchFromSupabase();
          }
        });
    }
    fetchLiveVenuePlans();

    function executeLogin(username, password) {
      var u = (username || '').trim();
      var p = (password || '').trim();
      if (!u) {
        alert('Please enter a valid voucher code or username.');
        return;
      }
      document.getElementById('dst_user').value = u;

      var chapId = "\$(chap-id)";
      var chapChallenge = "\$(chap-challenge)";

      // If MikroTik Hotspot served CHAP challenge variables, compute CHAP MD5 response
      if (chapId && chapChallenge && chapId !== "" && chapChallenge !== "" && chapId.indexOf("\$(") === -1) {
        document.getElementById('dst_pass').value = hexMD5(chapId + p + chapChallenge);
      } else {
        document.getElementById('dst_pass').value = p;
      }

      var form = document.sendin || document.getElementById('sendin') || (document.forms && document.forms['sendin']);
      if (form) {
        form.submit();
      }
    }

    function notifyCloudVoucherLogin(code, onDone) {
      var doneCalled = false;
      function finish() {
        if (doneCalled) return;
        doneCalled = true;
        if (typeof onDone === 'function') onDone();
      }
      if (!code) { finish(); return; }
      try {
        var rawMac = "\$(mac)";
        var devMac = (rawMac && rawMac.indexOf("\$(") === -1 && rawMac.length >= 11) ? rawMac.trim().toUpperCase() : undefined;
        var rawIp = "\$(ip)";
        var devIp = (rawIp && rawIp.indexOf("\$(") === -1) ? rawIp.trim() : undefined;
        var payload = JSON.stringify({
          code: code,
          mac: devMac,
          ip: devIp,
          venueId: '$safeVenueId' || undefined,
          venueSlug: '$safeSlug' || undefined
        });
        var url = 'https://api.nexawavepass.com/api/v1/portal/voucher-login';
        var safetyTimer = setTimeout(finish, 450);
        fetch(url, {
          method: 'POST',
          headers: { 'Content-Type': 'application/json' },
          body: payload,
          keepalive: true
        }).then(function() {
          clearTimeout(safetyTimer);
          finish();
        }).catch(function() {
          clearTimeout(safetyTimer);
          finish();
        });
      } catch(e) {
        finish();
      }
    }

    function submitVoucher() {
      var v = document.getElementById('voucher_input').value.trim().toUpperCase();
      if (!v) return;
      try {
        localStorage.setItem('wp-active-voucher', v);
        sessionStorage.setItem('wp-active-voucher', v);
      } catch(e){}

      notifyCloudVoucherLogin(v, function() {
        executeLogin(v, v);
      });
    }

    function submitCredentials() {
      var u = document.getElementById('cred_user').value.trim();
      var p = document.getElementById('cred_pass').value.trim();
      try {
        localStorage.setItem('wp-active-user', u);
        localStorage.setItem('wp-active-pass', p);
        sessionStorage.setItem('wp-active-user', u);
        sessionStorage.setItem('wp-active-pass', p);
      } catch(e){}
      notifyCloudVoucherLogin(u, function() {
        executeLogin(u, p);
      });
    }

    // Auto-login or prefill when opened with ?code= or ?username=
    window.addEventListener('DOMContentLoaded', function() {
      try {
        var params = new URLSearchParams(window.location.search);
        var ref = params.get('reference') || params.get('trxref') || params.get('ref');
        if (!ref) {
          try {
            ref = sessionStorage.getItem('wp_pending_ref') || localStorage.getItem('wp_pending_ref');
          } catch(e) {}
        }
        if (ref) {
          try {
            sessionStorage.removeItem('wp_pending_ref');
            localStorage.removeItem('wp_pending_ref');
          } catch(e) {}
          var effectiveVenueId = '$effectiveVenueTarget';
          var retrieveUrl = 'https://api.nexawavepass.com/api/v1/portal/retrieve-voucher?reference=' + encodeURIComponent(ref) + (effectiveVenueId ? '&venueId=' + encodeURIComponent(effectiveVenueId) : '');
          fetch(retrieveUrl)
            .then(function(vRes) { return vRes.json(); })
            .then(function(vData) {
              var vCode = (vData && (vData.voucherCode || vData.code || (vData.voucher && vData.voucher.code))) || '';
              if (vCode) {
                try { localStorage.setItem('wp-active-voucher', vCode); } catch(e){}
                executeLogin(vCode, vCode);
              }
            })
            .catch(function(e) {});
        }

        var c = params.get('code') || params.get('voucher');
        var u = params.get('username') || params.get('user');
        var p = params.get('password') || params.get('pass');
        var mode = params.get('mode') || params.get('tab');
        var trial = params.get('trial');

        if (trial === 'yes' || trial === '1') {
          var targetTrialUser = 'T-' + '\$(mac-esc)';
          var trialDst = params.get('dst') || '\$(link-orig-esc)';
          var trialUrl = '\$(link-login-only)?dst=' + encodeURIComponent(trialDst) + '&username=' + encodeURIComponent(targetTrialUser);
          window.location.replace(trialUrl);
          return;
        } else if (c) {
          try { localStorage.setItem('wp-active-voucher', c.toUpperCase()); } catch(e){}
          document.getElementById('voucher_input').value = c.toUpperCase();
          executeLogin(c.toUpperCase(), c.toUpperCase());
        } else if (u && p) {
          try { localStorage.setItem('wp-active-user', u); localStorage.setItem('wp-active-pass', p); } catch(e){}
          switchTab('creds');
          document.getElementById('cred_user').value = u;
          document.getElementById('cred_pass').value = p;
          executeLogin(u, p);
        } else if (u) {
          try { localStorage.setItem('wp-active-user', u); } catch(e){}
          switchTab('creds');
          document.getElementById('cred_user').value = u;
        } else if (mode === 'plans' || mode === 'pay') {
          switchTab('plans');
        } else if (mode === 'retrieve') {
          switchTab('retrieve');
        } else {
          // Permanent auto-rejoin: if this device still holds an unexpired
          // voucher, reconnect it without asking the user to retype anything.
          var savedV = null;
          try {
            savedV = localStorage.getItem('wp-active-voucher') || sessionStorage.getItem('wp-active-voucher');
          } catch(e){}
          var savedU = null, savedP = null;
          try {
            savedU = localStorage.getItem('wp-active-user') || sessionStorage.getItem('wp-active-user');
            savedP = localStorage.getItem('wp-active-pass') || sessionStorage.getItem('wp-active-pass');
          } catch(e){}

          var rawMac = "\$(mac)";
          var devMac = (rawMac && rawMac.indexOf("\$(") === -1 && rawMac.length >= 11) ? rawMac : null;
          try {
            if (devMac) {
              localStorage.setItem('wp-device-mac', devMac);
              sessionStorage.setItem('wp-device-mac', devMac);
            } else {
              devMac = localStorage.getItem('wp-device-mac') || sessionStorage.getItem('wp-device-mac') || null;
            }
          } catch(e){}

          if (savedV) {
            var vInp = document.getElementById('voucher_input');
            if (vInp && !vInp.value) {
              vInp.value = savedV;
              var sBox = document.getElementById('savedVoucherBox');
              if (sBox) sBox.style.display = 'block';
              var sCode = document.getElementById('savedVoucherCode');
              if (sCode) sCode.innerText = savedV;
            }
          }

          var errEl = document.querySelector('.error-msg');
          var hasError = errEl && errEl.innerText && errEl.innerText.trim().length > 0;
          if (hasError) {
            // An error was returned by RouterOS (e.g. temporary Wi-Fi / auth glitch).
            // Clear auto-attempt so we don't enter an infinite reload loop,
            // but PRESERVE saved voucher in localStorage so the user can easily 1-tap reconnect!
            try {
              sessionStorage.removeItem('wp-auto-attempt');
            } catch(e){}
            var errTxt = (errEl.innerText || '').toLowerCase();
            if (errTxt.indexOf('uptime') !== -1 || errTxt.indexOf('limit') !== -1 || errTxt.indexOf('expire') !== -1 || errTxt.indexOf('not found') !== -1 || errTxt.indexOf('invalid') !== -1) {
              if (savedV) {
                fetch('https://api.nexawavepass.com/api/v1/portal/voucher-expire', {
                  method: 'POST',
                  keepalive: true,
                  headers: { 'Content-Type': 'application/json' },
                  body: JSON.stringify({ code: savedV, reason: errTxt.slice(0, 120), venueId: '$effectiveVenueTarget' })
                }).catch(function(){});
              }
              try {
                localStorage.removeItem('wp-active-voucher');
                sessionStorage.removeItem('wp-active-voucher');
              } catch(e){}
              var sBox = document.getElementById('savedVoucherBox');
              if (sBox) sBox.style.display = 'none';
            } else if (savedV) {
              var sBox = document.getElementById('savedVoucherBox');
              if (sBox) sBox.style.display = 'block';
              var sCode = document.getElementById('savedVoucherCode');
              if (sCode) sCode.innerText = savedV;
            }
            return;
          }

          var now = Date.now();
          var lastAttempt = 0;
          try {
            var rawAttempt = sessionStorage.getItem('wp-auto-attempt');
            if (rawAttempt) {
              lastAttempt = parseInt(rawAttempt, 10) || 0;
            }
          } catch(e){}
          // Auto-rejoin with 20-second cooldown avoids lock deadlock across Android/iOS captive webviews
          var attempted = lastAttempt > 0 && (now - lastAttempt < 20000);
          if (!attempted && (devMac || savedV || (savedU && savedP))) {
            try { sessionStorage.setItem('wp-auto-attempt', now.toString()); } catch(e){}

            // 1. Instant local auto-rejoin: if this device already holds a saved voucher or credentials,
            // authenticate immediately without hanging on external cloud network latency!
            if (savedV) {
              executeLogin(savedV, savedV);
              return;
            } else if (savedU && savedP) {
              executeLogin(savedU, savedP);
              return;
            }

            // 2. Ephemeral or wiped storage with known MAC: query WavePass Backend first
            // (resolves both UUID and slug, supports dual-credential passwords, and never fails on RLS).
            var autoVenueId = '$effectiveVenueTarget';
            var autoVenueValid = autoVenueId && autoVenueId !== 'null' && autoVenueId !== 'undefined';
            if (autoVenueValid && devMac) {
              var autoUrl = 'https://api.nexawavepass.com/api/v1/portal/retrieve-voucher?venueId=' + encodeURIComponent(autoVenueId) + '&mac=' + encodeURIComponent(devMac);
              var executed = false;

              function doFetch(attempt) {
                var controller = (typeof AbortController !== 'undefined') ? new AbortController() : null;
                var timer = controller ? setTimeout(function() { controller.abort(); }, 4500) : null;
                var fetchOpts = controller ? { signal: controller.signal } : {};

                fetch(autoUrl, fetchOpts)
                  .then(function(res) { return res.json(); })
                  .then(function(data) {
                    if (timer) clearTimeout(timer);
                    if (data && data.found && data.voucherCode) {
                      executed = true;
                      var vCode = data.voucherCode;
                      var vPass = data.password || vCode;
                      try {
                        localStorage.setItem('wp-active-voucher', vCode);
                        sessionStorage.setItem('wp-active-voucher', vCode);
                        if (vPass !== vCode) {
                          localStorage.setItem('wp-active-user', vCode);
                          localStorage.setItem('wp-active-pass', vPass);
                        }
                      } catch(e){}
                      executeLogin(vCode, vPass);
                    }
                  })
                  .catch(function() {
                    if (timer) clearTimeout(timer);
                    if (attempt < 2) {
                      setTimeout(function() { doFetch(attempt + 1); }, 600);
                      return;
                    }
                    if (!executed && savedV) {
                      executed = true;
                      executeLogin(savedV, savedV);
                    }
                  });
              }
              doFetch(1);
            } else {
              if (savedV) {
                executeLogin(savedV, savedV);
              } else if (savedU && savedP) {
                executeLogin(savedU, savedP);
              }
            }
          }
        }
      } catch (e) {}
    });
  </script>
</body>
</html>""";
  }

  static String _generateStatusHtml(String venueName, String slug, [String? venueId]) {
    final safeVenueId = (venueId != null && venueId.trim().isNotEmpty && venueId.trim() != 'null' && venueId.trim() != 'undefined')
        ? venueId.trim()
        : '';
    return """<!DOCTYPE html>
<html lang="en">
<head>
  <meta charset="utf-8">
  <meta name="viewport" content="width=device-width, initial-scale=1.0, maximum-scale=1.0, user-scalable=no">
  <title>Connected | $venueName Wi-Fi</title>
  <style>
    * { box-sizing: border-box; margin: 0; padding: 0; }
    body {
      font-family: -apple-system, BlinkMacSystemFont, 'Segoe UI', Roboto, Helvetica, Arial, sans-serif;
      background: #000000;
      color: #FFFFFF;
      min-height: 100vh;
      display: flex;
      flex-direction: column;
      align-items: center;
      justify-content: center;
      padding: 20px;
    }
    .card {
      background: #0C0C0C;
      border: 1px solid #262626;
      border-radius: 20px;
      padding: 28px;
      width: 100%;
      max-width: 400px;
      box-shadow: 0 16px 40px rgba(0,0,0,0.8);
      text-align: center;
    }
    .status-badge {
      display: inline-flex;
      align-items: center;
      gap: 6px;
      padding: 6px 14px;
      background: #171717;
      border: 1px solid #FFFFFF;
      border-radius: 20px;
      color: #FFFFFF;
      font-size: 12px;
      font-weight: 700;
      text-transform: uppercase;
      letter-spacing: 0.5px;
      margin-bottom: 12px;
    }
    .pulse-dot {
      width: 8px;
      height: 8px;
      border-radius: 50%;
      background: #FFFFFF;
      box-shadow: 0 0 8px #FFFFFF;
    }
    .logo {
      font-size: 22px;
      font-weight: 800;
      color: #FFFFFF;
      margin-bottom: 4px;
    }
    .subtitle {
      font-size: 13px;
      color: #A1A1AA;
      margin-bottom: 20px;
    }
    .stats-table {
      width: 100%;
      background: #050505;
      border: 1px solid #262626;
      border-radius: 12px;
      padding: 14px;
      margin-bottom: 20px;
      text-align: left;
    }
    .stat-row {
      display: flex;
      justify-content: space-between;
      padding: 6px 0;
      border-bottom: 1px solid #1E1E22;
      font-size: 13px;
    }
    .stat-row:last-child {
      border-bottom: none;
    }
    .stat-label {
      color: #A1A1AA;
    }
    .stat-value {
      color: #FFFFFF;
      font-weight: 600;
      font-family: monospace;
    }
    .btn-logout {
      display: block;
      width: 100%;
      padding: 14px;
      background: #18181B;
      border: 1px solid #3F3F46;
      color: #FFFFFF;
      text-decoration: none;
      font-size: 14px;
      font-weight: 700;
      border-radius: 12px;
      cursor: pointer;
      margin-bottom: 10px;
      transition: background 0.15s;
    }
    .btn-logout:hover {
      background: #27272A;
    }
    .btn-refresh {
      display: block;
      width: 100%;
      padding: 12px;
      background: #FFFFFF;
      border: none;
      color: #000000;
      text-decoration: none;
      font-size: 13px;
      font-weight: 800;
      border-radius: 12px;
      text-align: center;
      transition: background 0.15s;
    }
    .btn-refresh:hover {
      background: #E4E4E7;
    }
    .footer {
      margin-top: 16px;
      font-size: 11px;
      color: #71717A;
    }
  </style>
</head>
<body>
  <div class="card">
    <div class="status-badge">
      <span class="pulse-dot"></span>
      Connected to Internet
    </div>
    <div class="logo">$venueName</div>
    <div class="subtitle">Session Active &bull; WavePass</div>

    <div class="stats-table">
      <div class="stat-row">
        <span class="stat-label">User / Voucher</span>
        <span class="stat-value">\$(username)</span>
      </div>
      <div class="stat-row">
        <span class="stat-label">IP Address</span>
        <span class="stat-value">\$(ip)</span>
      </div>
      <div class="stat-row">
        <span class="stat-label">Connected Time</span>
        <span class="stat-value">\$(uptime)</span>
      </div>
      \$(if session-time-left)
      <div class="stat-row">
        <span class="stat-label">Time Remaining</span>
        <span class="stat-value">\$(session-time-left)</span>
      </div>
      \$(endif)
      <div class="stat-row">
        <span class="stat-label">Data Transferred</span>
        <span class="stat-value">\$(bytes-in-nice) &darr; / \$(bytes-out-nice) &uarr;</span>
      </div>
      \$(if remain-bytes-total-nice)
      <div class="stat-row">
        <span class="stat-label">Data Remaining</span>
        <span class="stat-value">\$(remain-bytes-total-nice)</span>
      </div>
      \$(endif)
    </div>

    <form action="\$(link-logout)" name="logout">
      <input type="hidden" name="erase-cookie" value="on">
      <button type="submit" class="btn-logout">Disconnect Device</button>
    </form>

    <a href="\$(link-status)" class="btn-refresh">Refresh Status</a>

    <div class="footer">
      Device MAC: \$(mac)
    </div>
  </div>

  <script>
    try {
      var u = "\$(username)";
      var m = "\$(mac)";
      var ip = "\$(ip)";
      var venueId = "$safeVenueId";

      if (u && u !== "" && u.indexOf("\$(") === -1 && u.indexOf("T-") !== 0) {
        localStorage.setItem('wp-active-voucher', u);
        localStorage.setItem('wp-active-user', u);
        if (m && m.indexOf("\$(") === -1 && m.length >= 11) {
          localStorage.setItem('wp-device-mac', m);
        }

        var cleanMac = (m && m.indexOf("\$(") === -1 && m.length >= 11) ? m.trim().toUpperCase() : undefined;
        var cleanIp = (ip && ip.indexOf("\$(") === -1) ? ip.trim() : undefined;

        // Idempotently bind MAC & confirm ACTIVE status via WavePass Backend
        // (preserves original firstLoginAt & expiresAt on repeat rejoins/refreshes)
        fetch('https://api.nexawavepass.com/api/v1/portal/voucher-login', {
          method: 'POST',
          headers: { 'Content-Type': 'application/json' },
          body: JSON.stringify({
            code: u,
            mac: cleanMac,
            ip: cleanIp,
            venueId: venueId || undefined,
            venueSlug: "$slug" || undefined
          }),
          keepalive: true
        }).catch(function(){});
      }

      // Login succeeded: allow a fresh auto-rejoin attempt on the next disconnect.
      sessionStorage.removeItem('wp-auto-attempt');
    } catch (e) {}
  </script>
</body>
</html>""";
  }

  static String _generateLogoutHtml(String venueName, String slug) {
    return """<!DOCTYPE html>
<html lang="en">
<head>
  <meta charset="utf-8">
  <meta name="viewport" content="width=device-width, initial-scale=1.0, maximum-scale=1.0, user-scalable=no">
  <title>Disconnected | $venueName Wi-Fi</title>
  <style>
    * { box-sizing: border-box; margin: 0; padding: 0; }
    body {
      font-family: -apple-system, BlinkMacSystemFont, 'Segoe UI', Roboto, Helvetica, Arial, sans-serif;
      background: #000000;
      color: #FFFFFF;
      min-height: 100vh;
      display: flex;
      flex-direction: column;
      align-items: center;
      justify-content: center;
      padding: 20px;
    }
    .card {
      background: #0C0C0C;
      border: 1px solid #262626;
      border-radius: 20px;
      padding: 28px;
      width: 100%;
      max-width: 400px;
      box-shadow: 0 16px 40px rgba(0,0,0,0.8);
      text-align: center;
    }
    .icon-box {
      width: 56px;
      height: 56px;
      border-radius: 50%;
      background: #171717;
      border: 1px solid #333333;
      color: #FFFFFF;
      display: flex;
      align-items: center;
      justify-content: center;
      font-size: 24px;
      margin: 0 auto 16px;
    }
    .logo {
      font-size: 22px;
      font-weight: 800;
      color: #FFFFFF;
      margin-bottom: 6px;
    }
    .subtitle {
      font-size: 13px;
      color: #A1A1AA;
      margin-bottom: 24px;
      line-height: 1.5;
    }
    .stats-table {
      width: 100%;
      background: #050505;
      border: 1px solid #262626;
      border-radius: 12px;
      padding: 14px;
      margin-bottom: 24px;
      text-align: left;
    }
    .stat-row {
      display: flex;
      justify-content: space-between;
      padding: 6px 0;
      border-bottom: 1px solid #1E1E22;
      font-size: 13px;
    }
    .stat-row:last-child {
      border-bottom: none;
    }
    .stat-label {
      color: #A1A1AA;
    }
    .stat-value {
      color: #FFFFFF;
      font-weight: 600;
      font-family: monospace;
    }
    .btn-login {
      display: block;
      width: 100%;
      padding: 14px;
      background: #FFFFFF;
      color: #000000;
      text-decoration: none;
      font-size: 15px;
      font-weight: 800;
      border-radius: 12px;
      text-align: center;
      border: none;
      cursor: pointer;
      box-shadow: 0 4px 12px rgba(255, 255, 255, 0.15);
      transition: background 0.15s;
    }
    .btn-login:hover {
      background: #E4E4E7;
    }
    .footer {
      margin-top: 16px;
      font-size: 11px;
      color: #71717A;
    }
  </style>
</head>
<body>
  <div class="card">
    <div class="icon-box">&#x2715;</div>
    <div class="logo">You Are Logged Out</div>
    <div class="subtitle">Thank you for visiting $venueName.<br>Your Wi-Fi session has ended.</div>

    <div class="stats-table">
      <div class="stat-row">
        <span class="stat-label">User</span>
        <span class="stat-value">\$(username)</span>
      </div>
      <div class="stat-row">
        <span class="stat-label">Session Duration</span>
        <span class="stat-value">\$(uptime)</span>
      </div>
      <div class="stat-row">
        <span class="stat-label">Total Data</span>
        <span class="stat-value">\$(bytes-in-nice) &darr; / \$(bytes-out-nice) &uarr;</span>
      </div>
    </div>

    <form action="\$(link-login)" name="login">
      <button type="submit" class="btn-login">Log In Again</button>
    </form>

    <div class="footer">
      Device MAC: \$(mac) &bull; IP: \$(ip)
    </div>
  </div>
</body>
</html>""";
  }

  Future<Map<String, String>> _ensurePortalSuite() async {
    final venue = await _resolvePortalVenue() ?? {'slug': 'venue', 'name': 'WavePass Wi-Fi'};
    final venueKey = venue['id']?.toString() ?? venue['slug']?.toString() ?? 'venue';
    var plans = VenueStateService.instance.currentPlans;
    // Invalidate cached suite when active venue changes or when plans were not loaded yet
    if (_portalSuite != null && _portalSuiteVenueId == venueKey && plans.isNotEmpty) return _portalSuite!;
    final slug = venue['slug']?.toString() ?? 'venue';
    final venueName = venue['name']?.toString() ?? 'WavePass Wi-Fi';
    // Always refresh plans for THIS venue so the guest login.html portal page
    // shows the operator's own pricing — never another venue's or a stale cache.
    final activeId = VenueStateService.instance.currentVenueId;
    final venueIdStr = venue['id']?.toString();
    final slugStr = venue['slug']?.toString();
    if (plans.isEmpty || (activeId != null && venueIdStr != null && activeId != venueIdStr)) {
      try {
        if (venueIdStr != null && activeId != venueIdStr) {
          await VenueStateService.instance.refreshVenue(targetVenueId: venueIdStr);
        }
        plans = await VenueStateService.instance.refreshPlans();
      } catch (_) {}
    }
    if (plans.isEmpty && venueIdStr != null && venueIdStr.isNotEmpty) {
      try {
        final raw = await SupabaseService.instance.getActivePlans(venueIdStr);
        if (raw.isNotEmpty) {
          plans = raw.map((e) => Map<String, dynamic>.from(e)).toList();
          VenueStateService.instance.plansNotifier.value = plans;
        } else {
          final res = await SupabaseService.instance.client
              .from('Plan')
              .select('*')
              .eq('venueId', venueIdStr)
              .limit(10);
          final allRaw = List<Map<String, dynamic>>.from(res);
          if (allRaw.isNotEmpty) {
            plans = allRaw;
            VenueStateService.instance.plansNotifier.value = plans;
          }
        }
      } catch (_) {}
    }
    if (plans.isEmpty && ((venueIdStr != null && venueIdStr.isNotEmpty) || (slugStr != null && slugStr.isNotEmpty))) {
      try {
        final queryTarget = (venueIdStr != null && venueIdStr.isNotEmpty) ? venueIdStr : slugStr!;
        final raw = await WavePassApi.instance.listPlans(venueId: queryTarget).timeout(const Duration(seconds: 3));
        if (raw.isNotEmpty) {
          plans = raw.map((e) => Map<String, dynamic>.from(e as Map)).toList();
          VenueStateService.instance.plansNotifier.value = plans;
        }
      } catch (_) {}
    }
    final isPaystackConfigured = venue['paystack_configured'] != false;
    final venueId = venue['id']?.toString();

    final effectiveLogo = (_customPortalLogoUrl != null && _customPortalLogoUrl!.trim().isNotEmpty)
        ? _customPortalLogoUrl!.trim()
        : (VenueStateService.instance.currentLogoUrl != null && VenueStateService.instance.currentLogoUrl!.trim().isNotEmpty)
            ? VenueStateService.instance.currentLogoUrl!.trim()
            : null;

    final suite = {
      'login.html': _generateLoginHtml(
        venueName,
        slug,
        plans,
        isPaystackConfigured,
        _useHostedSubdomainPortal,
        null,
        _selectedPortalTemplate,
        _customPortalBgUrl,
        effectiveLogo,
        venueId,
      ),
      'status.html': _generateStatusHtml(venueName, slug, venueId),
      'logout.html': _generateLogoutHtml(venueName, slug),
    };
    if (mounted && plans.isNotEmpty) {
      setState(() {
        _portalSuite = suite;
        _portalSuiteVenueId = venueKey;
      });
    }
    return suite;
  }

  Future<void> _handleCopyCurrentPortalFile() async {
    setState(() => _exportingPortalHtml = true);
    try {
      final suite = await _ensurePortalSuite();
      final keys = ['login.html', 'status.html', 'logout.html'];
      final currentKey = keys[_selectedPortalTabIndex];
      final content = suite[currentKey] ?? '';

      await Clipboard.setData(ClipboardData(text: content));
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text("$currentKey copied to clipboard! Save to MikroTik Files -> hotspot/$currentKey."),
            backgroundColor: AppColors.accentGreen,
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text("Failed to copy file: $e"), backgroundColor: AppColors.accentRed),
        );
      }
    } finally {
      if (mounted) setState(() => _exportingPortalHtml = false);
    }
  }

  Future<void> _handleShareAllPortalFiles() async {
    setState(() => _exportingPortalHtml = true);
    try {
      final suite = await _ensurePortalSuite();
      final tempDir = await getTemporaryDirectory();
      final portalDir = Directory('${tempDir.path}/hotspot_suite');
      if (!await portalDir.exists()) {
        await portalDir.create(recursive: true);
      }

      final filesToShare = <XFile>[];
      for (final entry in suite.entries) {
        final f = File('${portalDir.path}/${entry.key}');
        await f.writeAsString(entry.value);
        filesToShare.add(XFile(f.path, mimeType: 'text/html', name: entry.key));
      }

      await SharePlus.instance.share(
        ShareParams(
          files: filesToShare,
          text: 'WavePass MikroTik HotSpot Portal Suite (login.html, status.html, logout.html)',
          subject: 'WavePass Portal Files',
        ),
      );
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text("Failed to share portal files: $e"), backgroundColor: AppColors.accentRed),
        );
      }
    } finally {
      if (mounted) setState(() => _exportingPortalHtml = false);
    }
  }

  Future<void> _handleAutoUploadPortalFiles() async {
    await _saveCredentials();
    setState(() => _uploadingPortalFiles = true);
    try {
      final suite = await _ensurePortalSuite();
      final ip = _ipCtrl.text.trim().isNotEmpty ? _ipCtrl.text.trim() : "192.168.88.1";
      final user = _userCtrl.text.trim().isNotEmpty ? _userCtrl.text.trim() : "admin";
      final pass = _passCtrl.text.trim();
      final tunnel = _tunnelCtrl.text.trim();

      final res = await RouterDiscoveryService.uploadPortalFiles(
        ip: ip,
        username: user,
        password: pass,
        files: suite,
        endpoint: tunnel.isNotEmpty ? tunnel : null,
      );

      final uploadedCount = res.values.where((v) => v).length;
      if (uploadedCount > 0) {
        try {
          final prefs = await SharedPreferences.getInstance();
          await prefs.setBool('wavepass_portal_suite_uploaded', true);
        } catch (_) {}
      }
      if (mounted) {
        if (uploadedCount > 0) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text("Successfully uploaded $uploadedCount/3 portal files (FTP/Hotspot) to router! Custom login and auto-auth active."),
              backgroundColor: AppColors.accentGreen,
              duration: const Duration(seconds: 4),
            ),
          );
        } else {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text("FTP/REST upload failed. Ensure router FTP port 21 is enabled, or use 'Share All 3' to drag files into WebFig/WinBox Files -> hotspot/."),
              backgroundColor: AppColors.accentOrange,
              duration: Duration(seconds: 6),
            ),
          );
        }
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text("Upload error: $e"), backgroundColor: AppColors.accentRed),
        );
      }
    } finally {
      if (mounted) setState(() => _uploadingPortalFiles = false);
    }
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
          "Set Up a Router",
          style: TextStyle(
            fontSize: 18,
            fontWeight: FontWeight.w900,
            color: AppColors.primary,
          ),
        ),
      ),
      body: SingleChildScrollView(
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Text(
              "Connect one or more MikroTik routers to your account. Vouchers sync automatically across all connected routers.",
              style: TextStyle(fontSize: 13, color: AppColors.textLight, height: 1.4),
            ),
            const SizedBox(height: 16),

            // ─── MULTI-MIKROTIK FLEET MANAGER CARD ───
            Container(
              padding: const EdgeInsets.all(18),
              decoration: BoxDecoration(
                color: AppColors.white,
                borderRadius: BorderRadius.circular(22),
                border: Border.all(color: AppColors.cardBorder),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              "Connected MikroTik Routers (${_savedRouters.length})",
                              style: const TextStyle(
                                fontSize: 15,
                                fontWeight: FontWeight.w900,
                                color: AppColors.primary,
                              ),
                            ),
                            const SizedBox(height: 2),
                            const Text(
                              "Tap a router to configure it, or add more MikroTiks to this account.",
                              style: TextStyle(fontSize: 11, color: AppColors.textLight),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 8),
                      FilledButton.icon(
                        onPressed: () => _showAddOrEditRouterDialog(),
                        icon: const Icon(Icons.add_rounded, size: 16),
                        label: const Text("Add", style: TextStyle(fontSize: 12, fontWeight: FontWeight.w800)),
                        style: FilledButton.styleFrom(
                          backgroundColor: AppColors.primary,
                          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  if (_loadingRouters)
                    const Center(
                      child: Padding(
                        padding: EdgeInsets.symmetric(vertical: 12),
                        child: CircularProgressIndicator(strokeWidth: 2),
                      ),
                    )
                  else if (_savedRouters.isEmpty)
                    Container(
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: AppColors.containerBg,
                        borderRadius: BorderRadius.circular(14),
                      ),
                      child: const Row(
                        children: [
                          Icon(Icons.router_outlined, size: 18, color: AppColors.textLight),
                          SizedBox(width: 10),
                          Expanded(
                            child: Text(
                              "No MikroTik saved yet. Tap 'Add' or use 'Find My Router' below to connect your first router.",
                              style: TextStyle(fontSize: 11, color: AppColors.textLight),
                            ),
                          ),
                        ],
                      ),
                    )
                  else
                    Column(
                      children: _savedRouters.map((router) {
                        final isActive = router.id == _activeRouterId;
                        final isOnline = router.status == 'ONLINE';
                        return Container(
                          margin: const EdgeInsets.only(bottom: 8),
                          decoration: BoxDecoration(
                            color: isActive
                                ? AppColors.accentGreen.withValues(alpha: 0.08)
                                : AppColors.containerBg,
                            borderRadius: BorderRadius.circular(14),
                            border: Border.all(
                              color: isActive ? AppColors.accentGreen : AppColors.cardBorder,
                              width: isActive ? 1.5 : 1,
                            ),
                          ),
                          child: ListTile(
                            dense: true,
                            contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 2),
                            onTap: () => _selectRouterProfile(router),
                            leading: Container(
                              width: 10,
                              height: 10,
                              decoration: BoxDecoration(
                                color: isOnline ? AppColors.accentGreen : AppColors.textLight,
                                shape: BoxShape.circle,
                              ),
                            ),
                            title: Row(
                              children: [
                                Flexible(
                                  child: Text(
                                    router.name,
                                    style: const TextStyle(
                                      fontSize: 13,
                                      fontWeight: FontWeight.w800,
                                      color: AppColors.primary,
                                    ),
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                                if (isActive) ...[
                                  const SizedBox(width: 6),
                                  Container(
                                    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                                    decoration: BoxDecoration(
                                      color: AppColors.accentGreen,
                                      borderRadius: BorderRadius.circular(6),
                                    ),
                                    child: const Text(
                                      "ACTIVE",
                                      style: TextStyle(fontSize: 9, fontWeight: FontWeight.w900, color: Colors.white),
                                    ),
                                  ),
                                ],
                              ],
                            ),
                            subtitle: Text(
                              '${router.localIp}${router.tunnelEndpoint != null && router.tunnelEndpoint!.isNotEmpty ? ' • Tunnel' : ''}',
                              style: const TextStyle(fontSize: 11, fontFamily: 'monospace', color: AppColors.textLight),
                            ),
                            trailing: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                IconButton(
                                  icon: const Icon(Icons.edit_outlined, size: 17, color: AppColors.primary),
                                  tooltip: 'Edit router',
                                  visualDensity: VisualDensity.compact,
                                  onPressed: () => _showAddOrEditRouterDialog(existing: router),
                                ),
                                IconButton(
                                  icon: const Icon(Icons.delete_outline_rounded, size: 17, color: AppColors.accentRed),
                                  tooltip: 'Remove router',
                                  visualDensity: VisualDensity.compact,
                                  onPressed: () => _deleteRouterProfile(router),
                                ),
                              ],
                            ),
                          ),
                        );
                      }).toList(),
                    ),
                ],
              ),
            ),
            const SizedBox(height: 20),

            // ─── OPTION 1: AUTO-FIND ON LOCAL WI-FI ───
            Container(
              padding: const EdgeInsets.all(22),
              decoration: BoxDecoration(
                color: AppColors.containerBg,
                borderRadius: BorderRadius.circular(26),
                border: Border.all(color: AppColors.cardBorder),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: const [
                      Text(
                        "OPTION 01",
                        style: TextStyle(
                          fontSize: 10,
                          fontWeight: FontWeight.w800,
                          color: AppColors.accentGreen,
                          letterSpacing: 0.8,
                        ),
                      ),
                      Text(
                        "Auto Wi-Fi Detection",
                        style: TextStyle(fontSize: 11, color: AppColors.textLight, fontWeight: FontWeight.bold),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  const Text(
                    "Auto-Find on Wi-Fi",
                    style: TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.w900,
                      color: AppColors.primary,
                    ),
                  ),
                  const SizedBox(height: 6),
                  const Text(
                    "1. Connect phone to your MikroTik Wi-Fi subnet.\n2. Tap 'Find My Router' to query hardware identity and install HotSpot in 1 tap.",
                    style: TextStyle(
                      fontSize: 12,
                      color: AppColors.textLight,
                      height: 1.5,
                    ),
                  ),
                  const SizedBox(height: 14),

                  // Optional IP / Credentials toggle
                  InkWell(
                    onTap: () => setState(() => _showCustomSettings = !_showCustomSettings),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 4),
                      child: Row(
                        children: [
                          Icon(
                            _showCustomSettings ? Icons.keyboard_arrow_up_rounded : Icons.tune_rounded,
                            size: 16,
                            color: AppColors.primary,
                          ),
                          const SizedBox(width: 6),
                          Text(
                            _showCustomSettings ? "Hide Custom Gateway IP" : "Custom Gateway IP & Credentials",
                            style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: AppColors.primary),
                          ),
                        ],
                      ),
                    ),
                  ),

                  if (_showCustomSettings) ...[
                    const SizedBox(height: 10),
                    Row(
                      children: [
                        Expanded(
                          flex: 3,
                          child: TextField(
                            controller: _ipCtrl,
                            onChanged: (_) => _saveCredentials(),
                            decoration: const InputDecoration(
                              labelText: "Gateway IP",
                              hintText: "192.168.88.1",
                              isDense: true,
                              border: OutlineInputBorder(),
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          flex: 2,
                          child: TextField(
                            controller: _userCtrl,
                            onChanged: (_) => _saveCredentials(),
                            decoration: const InputDecoration(
                              labelText: "Username",
                              hintText: "admin",
                              isDense: true,
                              border: OutlineInputBorder(),
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    TextField(
                      controller: _passCtrl,
                      obscureText: _obscureRouterPass,
                      onChanged: (_) => _saveCredentials(),
                      decoration: InputDecoration(
                        labelText: "Password (leave empty if fresh)",
                        hintText: "••••••••",
                        isDense: true,
                        border: const OutlineInputBorder(),
                        suffixIcon: IconButton(
                          icon: Icon(
                            _obscureRouterPass ? Icons.visibility_off_outlined : Icons.visibility_outlined,
                            size: 18,
                            color: AppColors.textLight,
                          ),
                          onPressed: () => setState(() => _obscureRouterPass = !_obscureRouterPass),
                        ),
                      ),
                    ),
                    const SizedBox(height: 8),
                    TextField(
                      controller: _tunnelCtrl,
                      onChanged: (_) => _saveCredentials(),
                      decoration: const InputDecoration(
                        labelText: "Cloud Tunnel Endpoint (Optional)",
                        hintText: "http://10.8.0.2:80 or tunnel.nexawavepass.com",
                        isDense: true,
                        border: OutlineInputBorder(),
                      ),
                    ),
                  ],

                  const SizedBox(height: 16),
                  SizedBox(
                    width: double.infinity,
                    height: 48,
                    child: ElevatedButton(
                      onPressed: _isScanning ? null : _handleAutoDiscover,
                      style: ElevatedButton.styleFrom(
                        backgroundColor: AppColors.primary,
                      ),
                      child: _isScanning
                          ? const SizedBox(
                              width: 18,
                              height: 18,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: Colors.white,
                              ),
                            )
                          : const Text(
                              "Find My Router",
                              style: TextStyle(fontSize: 14, fontWeight: FontWeight.w800),
                            ),
                    ),
                  ),

                  // Discovered Router Hardware Card
                  if (_foundRouter != null) ...[
                    const SizedBox(height: 16),
                    Container(
                      padding: const EdgeInsets.all(16),
                      decoration: BoxDecoration(
                        color: AppColors.white,
                        borderRadius: BorderRadius.circular(20),
                        border: Border.all(
                          color: _foundRouter!.authFailed
                              ? AppColors.accentOrange.withValues(alpha: 0.5)
                              : AppColors.accentGreen.withValues(alpha: 0.4),
                        ),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Container(
                                width: 10,
                                height: 10,
                                decoration: BoxDecoration(
                                  color: _foundRouter!.authFailed ? AppColors.accentOrange : AppColors.accentGreen,
                                  shape: BoxShape.circle,
                                ),
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Text(
                                  _foundRouter!.identity,
                                  style: const TextStyle(
                                    fontSize: 14,
                                    fontWeight: FontWeight.w900,
                                    color: AppColors.primary,
                                  ),
                                ),
                              ),
                              Text(
                                _foundRouter!.ip,
                                style: const TextStyle(
                                  fontSize: 11,
                                  fontFamily: 'monospace',
                                  color: AppColors.textLight,
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 10),
                          if (_foundRouter!.authFailed) ...[
                            Container(
                              padding: const EdgeInsets.all(12),
                              decoration: BoxDecoration(
                                color: AppColors.accentOrange.withValues(alpha: 0.1),
                                borderRadius: BorderRadius.circular(12),
                                border: Border.all(color: AppColors.accentOrange.withValues(alpha: 0.3)),
                              ),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Row(
                                    children: [
                                      const Icon(Icons.lock_person_outlined, color: AppColors.accentOrange, size: 18),
                                      const SizedBox(width: 8),
                                      const Expanded(
                                        child: Text(
                                          "Authentication Failed",
                                          style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold, color: AppColors.accentOrange),
                                        ),
                                      ),
                                    ],
                                  ),
                                  const SizedBox(height: 6),
                                  Text(
                                    _foundRouter!.errorMessage ?? "Router reached, but admin password was rejected. Enter the correct password in Custom Settings above and tap 'Find My Router' again.",
                                    style: const TextStyle(fontSize: 11, color: AppColors.primary, height: 1.3),
                                  ),
                                ],
                              ),
                            ),
                          ] else ...[
                            Row(
                              mainAxisAlignment: MainAxisAlignment.spaceBetween,
                              children: [
                                _buildMiniBadge("CPU", _foundRouter!.cpuLoad),
                                _buildMiniBadge("RAM", _foundRouter!.totalMemory),
                                _buildMiniBadge("UPTIME", _foundRouter!.uptime),
                                _buildMiniBadge("OS", _foundRouter!.version),
                              ],
                            ),
                            const SizedBox(height: 14),

                            if (_successMessage == null) ...[
                              SizedBox(
                                width: double.infinity,
                                height: 44,
                                child: ElevatedButton(
                                  onPressed: _isConfiguring ? null : _handleInstallHotspot,
                                  style: ElevatedButton.styleFrom(
                                    backgroundColor: AppColors.accentGreen,
                                  ),
                                  child: _isConfiguring
                                      ? const SizedBox(
                                          width: 18,
                                          height: 18,
                                          child: CircularProgressIndicator(
                                            strokeWidth: 2,
                                            color: Colors.white,
                                          ),
                                        )
                                      : const Text(
                                          "Install HotSpot in 1 Tap",
                                          style: TextStyle(
                                            fontSize: 13,
                                            fontWeight: FontWeight.w800,
                                          ),
                                        ),
                                ),
                              ),
                              const SizedBox(height: 10),
                              SizedBox(
                                width: double.infinity,
                                height: 44,
                                child: OutlinedButton.icon(
                                  onPressed: _isConfiguring ? null : _enforceNoSharing,
                                  icon: const Icon(Icons.security_rounded, size: 16, color: AppColors.primary),
                                  label: const Text(
                                    "Enforce No Sharing (1 Device/Voucher)",
                                    style: TextStyle(
                                      fontSize: 12,
                                      fontWeight: FontWeight.w800,
                                      color: AppColors.primary,
                                    ),
                                  ),
                                  style: OutlinedButton.styleFrom(
                                    side: const BorderSide(color: AppColors.cardBorder),
                                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                                  ),
                                ),
                              ),
                            ] else ...[
                              Container(
                                padding: const EdgeInsets.all(12),
                                decoration: BoxDecoration(
                                  color: AppColors.accentGreen.withValues(alpha: 0.1),
                                  borderRadius: BorderRadius.circular(12),
                                ),
                                child: Row(
                                  children: [
                                    const Icon(Icons.check_circle, color: AppColors.accentGreen, size: 20),
                                    const SizedBox(width: 8),
                                    Expanded(
                                      child: Text(
                                        _successMessage!,
                                        style: const TextStyle(
                                          fontSize: 12,
                                          fontWeight: FontWeight.w700,
                                          color: AppColors.accentGreen,
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              const SizedBox(height: 12),
                              Row(
                                children: [
                                  Expanded(
                                    child: ElevatedButton.icon(
                                      onPressed: () => context.push(AppRouter.routerDiagnostics),
                                      icon: const Icon(Icons.speed_rounded, size: 16),
                                      label: const Text("View Diagnostics", style: TextStyle(fontSize: 12)),
                                      style: ElevatedButton.styleFrom(backgroundColor: AppColors.primary),
                                    ),
                                  ),
                                  const SizedBox(width: 8),
                                  Expanded(
                                    child: OutlinedButton(
                                      onPressed: () => context.go(AppRouter.dashboard),
                                      style: OutlinedButton.styleFrom(
                                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                                      ),
                                      child: const Text("Dashboard", style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold)),
                                    ),
                                  ),
                                ],
                              ),
                            ],
                          ],
                        ],
                      ),
                    ),
                  ],
                ],
              ),
            ),
            const SizedBox(height: 20),

            // ─── OPTION 2: CAMERA BARCODE SCAN ───
            Container(
              padding: const EdgeInsets.all(22),
              decoration: BoxDecoration(
                color: AppColors.white,
                borderRadius: BorderRadius.circular(26),
                border: Border.all(color: AppColors.cardBorder),
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withValues(alpha: 0.03),
                    blurRadius: 16,
                    offset: const Offset(0, 4),
                  ),
                ],
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: const [
                      Text(
                        "OPTION 02",
                        style: TextStyle(
                          fontSize: 10,
                          fontWeight: FontWeight.w800,
                          color: AppColors.accentRed,
                          letterSpacing: 0.8,
                        ),
                      ),
                      Text(
                        "Cloud Box Provisioning",
                        style: TextStyle(fontSize: 11, color: AppColors.textLight, fontWeight: FontWeight.bold),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  const Text(
                    "Scan Box Barcode",
                    style: TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.w900,
                      color: AppColors.primary,
                    ),
                  ),
                  const SizedBox(height: 6),
                  const Text(
                    "Point camera at the serial barcode on your MikroTik box. Connects automatically through secure cloud tunnel.",
                    style: TextStyle(
                      fontSize: 12,
                      color: AppColors.textLight,
                      height: 1.5,
                    ),
                  ),
                  const SizedBox(height: 16),
                  SizedBox(
                    width: double.infinity,
                    height: 48,
                    child: OutlinedButton.icon(
                      onPressed: () => context.push(AppRouter.barcodeScanner),
                      icon: const Icon(Icons.qr_code_scanner, color: AppColors.primary, size: 20),
                      label: const Text(
                        "Open Barcode Scanner",
                        style: TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w800,
                          color: AppColors.primary,
                        ),
                      ),
                      style: OutlinedButton.styleFrom(
                        side: const BorderSide(color: AppColors.cardBorder, width: 1.5),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(16),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 20),

            // ─── OPTION 3: EXPORT MIKROTIK SETUP SCRIPT (.RSC) ───
            Container(
              padding: const EdgeInsets.all(22),
              decoration: BoxDecoration(
                color: AppColors.containerBg,
                borderRadius: BorderRadius.circular(26),
                border: Border.all(color: AppColors.cardBorder),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: const [
                      Text(
                        "OPTION 03",
                        style: TextStyle(
                          fontSize: 10,
                          fontWeight: FontWeight.w800,
                          color: AppColors.primary,
                          letterSpacing: 0.8,
                        ),
                      ),
                      Text(
                        "WinBox / Terminal Script",
                        style: TextStyle(fontSize: 11, color: AppColors.textLight, fontWeight: FontWeight.bold),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  const Text(
                    "Export .rsc Setup Script",
                    style: TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.w900,
                      color: AppColors.primary,
                    ),
                  ),
                  const SizedBox(height: 6),
                  const Text(
                    "Generate and copy the pre-configured RouterOS script with walled-garden rules and DNS captive profiles.",
                    style: TextStyle(
                      fontSize: 12,
                      color: AppColors.textLight,
                      height: 1.5,
                    ),
                  ),
                  const SizedBox(height: 16),
                  SizedBox(
                    width: double.infinity,
                    height: 48,
                    child: OutlinedButton.icon(
                      onPressed: _exportingScript ? null : _handleExportScript,
                      icon: _exportingScript
                          ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                          : const Icon(Icons.code_rounded, color: AppColors.primary, size: 20),
                      label: Text(
                        _exportingScript ? "Generating..." : "Copy Setup Script (.rsc)",
                        style: const TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w800,
                          color: AppColors.primary,
                        ),
                      ),
                      style: OutlinedButton.styleFrom(
                        side: const BorderSide(color: AppColors.cardBorder, width: 1.5),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
                      ),
                    ),
                  ),
                  if (_exportedScript != null) ...[
                    const SizedBox(height: 12),
                    Container(
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: AppColors.white,
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(color: AppColors.cardBorder),
                      ),
                      child: Text(
                        _exportedScript!,
                        maxLines: 6,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 10, fontFamily: 'monospace', color: AppColors.textMuted),
                      ),
                    ),
                  ],
                ],
              ),
            ),
            const SizedBox(height: 16),

            // ─── OPTION 4: COMPLETE HOTSPOT PORTAL SUITE ───
            Container(
              padding: const EdgeInsets.all(22),
              decoration: BoxDecoration(
                color: AppColors.containerBg,
                borderRadius: BorderRadius.circular(26),
                border: Border.all(color: AppColors.cardBorder),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: const [
                      Text(
                        "OPTION 04",
                        style: TextStyle(
                          fontSize: 10,
                          fontWeight: FontWeight.w900,
                          color: AppColors.accentGreen,
                          letterSpacing: 0.8,
                        ),
                      ),
                      Text(
                        "Complete Portal Suite",
                        style: TextStyle(fontSize: 11, color: AppColors.textLight, fontWeight: FontWeight.bold),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  const Text(
                    "Hotspot Portal Suite (login, status, logout)",
                    style: TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.w900,
                      color: AppColors.primary,
                    ),
                  ),
                  const SizedBox(height: 6),
                  const Text(
                    "Replaces MikroTik's default blue screen with your custom branded captive portal suite. Files are placed in MikroTik Files -> hotspot/ directory.",
                    style: TextStyle(
                      fontSize: 12,
                      color: AppColors.textLight,
                      height: 1.5,
                    ),
                  ),
                  const SizedBox(height: 12),
                  _buildTemplatePickerCard(),
                  const SizedBox(height: 14),

                  // Segmented Tabs: login.html | status.html | logout.html
                  Container(
                    decoration: BoxDecoration(
                      color: AppColors.white,
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(color: AppColors.cardBorder),
                    ),
                    padding: const EdgeInsets.all(4),
                    child: Row(
                      children: [
                        _buildPortalTab(0, "login.html", "Login & Pay"),
                        _buildPortalTab(1, "status.html", "Success"),
                        _buildPortalTab(2, "logout.html", "Logout"),
                      ],
                    ),
                  ),
                  const SizedBox(height: 12),

                  // File Content Preview Box
                  FutureBuilder<Map<String, String>>(
                    future: _ensurePortalSuite(),
                    builder: (context, snapshot) {
                      final suite = snapshot.data;
                      final keys = ['login.html', 'status.html', 'logout.html'];
                      final currentKey = keys[_selectedPortalTabIndex];
                      final content = suite?[currentKey] ?? 'Generating template...';

                      return Container(
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          color: AppColors.white,
                          borderRadius: BorderRadius.circular(14),
                          border: Border.all(color: AppColors.cardBorder),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              mainAxisAlignment: MainAxisAlignment.spaceBetween,
                              children: [
                                Text(
                                  currentKey,
                                  style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w800, color: AppColors.primary),
                                ),
                                Text(
                                  "${content.length} chars",
                                  style: const TextStyle(fontSize: 10, color: AppColors.textLight),
                                ),
                              ],
                            ),
                            const Divider(height: 12, thickness: 0.5),
                            Text(
                              content,
                              maxLines: 5,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(fontSize: 10, fontFamily: 'monospace', color: AppColors.textMuted),
                            ),
                          ],
                        ),
                      );
                    },
                  ),
                  const SizedBox(height: 16),

                  // Action Buttons: Copy Current File & Share All 3 Files
                  Row(
                    children: [
                      Expanded(
                        child: SizedBox(
                          height: 46,
                          child: OutlinedButton.icon(
                            onPressed: _exportingPortalHtml ? null : _handleCopyCurrentPortalFile,
                            icon: const Icon(Icons.copy_rounded, size: 16, color: AppColors.primary),
                            label: Text(
                              _exportingPortalHtml ? "Copying..." : "Copy Tab File",
                              style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: AppColors.primary),
                            ),
                            style: OutlinedButton.styleFrom(
                              side: const BorderSide(color: AppColors.cardBorder, width: 1.5),
                              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: SizedBox(
                          height: 46,
                          child: OutlinedButton.icon(
                            onPressed: _exportingPortalHtml ? null : _handleShareAllPortalFiles,
                            icon: const Icon(Icons.share_rounded, size: 16, color: AppColors.primary),
                            label: const Text(
                              "Share All 3",
                              style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: AppColors.primary),
                            ),
                            style: OutlinedButton.styleFrom(
                              side: const BorderSide(color: AppColors.cardBorder, width: 1.5),
                              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),

                  // Auto-Upload to Router Button
                  SizedBox(
                    width: double.infinity,
                    height: 48,
                    child: ElevatedButton.icon(
                      onPressed: _uploadingPortalFiles ? null : _handleAutoUploadPortalFiles,
                      icon: _uploadingPortalFiles
                          ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2, color: AppColors.white))
                          : const Icon(Icons.cloud_upload_rounded, color: AppColors.white, size: 18),
                      label: Text(
                        _uploadingPortalFiles ? "Uploading to Router..." : "Auto-Upload Suite to Router (hotspot/)",
                        style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w800, color: AppColors.white),
                      ),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: AppColors.accentGreen,
                        elevation: 0,
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _migrateBase64ToStorage(String dataUri, {required bool isBg}) async {
    try {
      final comma = dataUri.indexOf(',');
      if (comma == -1) return;
      final rawBase64 = dataUri.substring(comma + 1);
      final bytes = base64Decode(rawBase64);
      final ext = isBg ? 'jpg' : 'png';
      final fileName = '${isBg ? 'portal-bg' : 'venue-logo'}-${DateTime.now().millisecondsSinceEpoch}.$ext';
      await SupabaseService.instance.client.storage.from('venue_logos').uploadBinary(fileName, bytes);
      final pub = SupabaseService.instance.client.storage.from('venue_logos').getPublicUrl(fileName);
      if (pub.isNotEmpty) {
        final prefs = await SharedPreferences.getInstance();
        if (isBg) {
          await prefs.setString('wavepass_portal_bg_url', pub);
          UserAppStateService.instance.savePortalBranding(bgUrl: pub);
          if (mounted) setState(() => _customPortalBgUrl = pub);
        } else {
          await prefs.setString('wavepass_portal_logo_url', pub);
          await prefs.setString(VenueStateService.keyVenueLogo, pub);
          UserAppStateService.instance.savePortalBranding(logoUrl: pub);
          if (mounted) setState(() => _customPortalLogoUrl = pub);
        }
      }
    } catch (e) {
      debugPrint('[PortalStorage] Base64 migration error: $e');
    }
  }

  Future<void> _pickAndSetPortalBg() async {
    final picker = ImagePicker();
    final picked = await picker.pickImage(source: ImageSource.gallery, maxWidth: 1280, imageQuality: 80);
    if (picked != null) {
      setState(() => _uploadingPortalBg = true);
      try {
        final rawBytes = await picked.readAsBytes();
        final compressed = await FlutterImageCompress.compressWithList(
          rawBytes,
          minWidth: 1080,
          minHeight: 1080,
          quality: 72,
          format: CompressFormat.jpeg,
        );
        final bytes = compressed.isNotEmpty ? compressed : rawBytes;
        final base64Str = base64Encode(bytes);
        final dataUri = 'data:image/jpeg;base64,$base64Str';

        String effectiveUrl = '';
        try {
          final fileName = 'portal-bg-${DateTime.now().millisecondsSinceEpoch}.jpg';
          await SupabaseService.instance.client.storage.from('venue_logos').uploadBinary(fileName, bytes);
          final pub = SupabaseService.instance.client.storage.from('venue_logos').getPublicUrl(fileName);
          if (pub.isNotEmpty) effectiveUrl = pub;
        } catch (uploadErr) {
          debugPrint('[PortalStorage] Supabase bg upload error: $uploadErr');
        }
        if (effectiveUrl.isEmpty) {
          effectiveUrl = dataUri;
        }

        setState(() {
          _customPortalBgUrl = effectiveUrl;
          _portalSuite = null; _portalSuiteVenueId = null;
        });

        final prefs = await SharedPreferences.getInstance();
        await prefs.setString('wavepass_portal_bg_url', effectiveUrl);
        UserAppStateService.instance.savePortalBranding(bgUrl: effectiveUrl);
        await _ensurePortalSuite();
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text('Portal background photo updated!'),
              backgroundColor: AppColors.accentGreen,
            ),
          );
        }
      } catch (e) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text('Failed to load image: $e'),
              backgroundColor: AppColors.warmSand,
            ),
          );
        }
      } finally {
        if (mounted) setState(() => _uploadingPortalBg = false);
      }
    }
  }

  Future<void> _pickAndSetPortalLogo() async {
    final picker = ImagePicker();
    final picked = await picker.pickImage(source: ImageSource.gallery, maxWidth: 600, imageQuality: 85);
    if (picked != null) {
      setState(() => _uploadingPortalLogo = true);
      try {
        final rawBytes = await picked.readAsBytes();
        final compressed = await FlutterImageCompress.compressWithList(
          rawBytes,
          minWidth: 320,
          minHeight: 320,
          quality: 80,
          format: CompressFormat.png,
        );
        final bytes = compressed.isNotEmpty ? compressed : rawBytes;
        final base64Str = base64Encode(bytes);
        final dataUri = 'data:image/png;base64,$base64Str';

        String effectiveUrl = '';
        try {
          final fileName = 'venue-logo-${DateTime.now().millisecondsSinceEpoch}.png';
          await SupabaseService.instance.client.storage.from('venue_logos').uploadBinary(fileName, bytes);
          final pub = SupabaseService.instance.client.storage.from('venue_logos').getPublicUrl(fileName);
          if (pub.isNotEmpty) effectiveUrl = pub;
        } catch (uploadErr) {
          debugPrint('[PortalStorage] Supabase logo upload error: $uploadErr');
        }
        if (effectiveUrl.isEmpty) {
          effectiveUrl = dataUri;
        }

        setState(() {
          _customPortalLogoUrl = effectiveUrl;
          _portalSuite = null; _portalSuiteVenueId = null;
        });

        final prefs = await SharedPreferences.getInstance();
        await prefs.setString('wavepass_portal_logo_url', effectiveUrl);
        await prefs.setString(VenueStateService.keyVenueLogo, effectiveUrl);
        UserAppStateService.instance.savePortalBranding(logoUrl: effectiveUrl);
        await _ensurePortalSuite();
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text('Venue logo updated!'),
              backgroundColor: AppColors.accentGreen,
            ),
          );
        }
      } catch (e) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text('Failed to load logo: $e'),
              backgroundColor: AppColors.warmSand,
            ),
          );
        }
      } finally {
        if (mounted) setState(() => _uploadingPortalLogo = false);
      }
    }
  }

  Future<void> _setPresetBg(String url) async {
    setState(() {
      _customPortalBgUrl = url;
      _portalSuite = null; _portalSuiteVenueId = null;
    });
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('wavepass_portal_bg_url', url);
    UserAppStateService.instance.savePortalBranding(bgUrl: url);
    await _ensurePortalSuite();
  }

  Future<void> _resetBg() async {
    setState(() {
      _customPortalBgUrl = null;
      _portalSuite = null; _portalSuiteVenueId = null;
    });
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove('wavepass_portal_bg_url');
    UserAppStateService.instance.savePortalBranding(bgUrl: '');
    await _ensurePortalSuite();
  }

  Future<void> _setPresetLogo(String logoData) async {
    setState(() {
      _customPortalLogoUrl = logoData;
      _portalSuite = null; _portalSuiteVenueId = null;
    });
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('wavepass_portal_logo_url', logoData);
    await prefs.setString(VenueStateService.keyVenueLogo, logoData);
    UserAppStateService.instance.savePortalBranding(logoUrl: logoData);
    await _ensurePortalSuite();
  }

  Future<void> _resetLogo() async {
    final defaultVenueLogo = VenueStateService.instance.currentLogoUrl;
    setState(() {
      _customPortalLogoUrl = defaultVenueLogo;
      _portalSuite = null; _portalSuiteVenueId = null;
    });
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove('wavepass_portal_logo_url');
    UserAppStateService.instance.savePortalBranding(logoUrl: defaultVenueLogo ?? '');
    await _ensurePortalSuite();
  }

  Widget _buildImagePreview(
    String? imageUrl, {
    required double width,
    required double height,
    BoxFit fit = BoxFit.cover,
    Widget? placeholder,
  }) {
    if (imageUrl == null || imageUrl.trim().isEmpty) {
      return placeholder ??
          Container(
            width: width,
            height: height,
            color: AppColors.containerBg,
            child: const Icon(Icons.image_outlined, color: AppColors.textLight, size: 28),
          );
    }
    final trimmed = imageUrl.trim();
    if (trimmed.startsWith('data:image/')) {
      try {
        final commaIndex = trimmed.indexOf(',');
        if (commaIndex != -1) {
          final base64Data = trimmed.substring(commaIndex + 1);
          final bytes = base64Decode(base64Data);
          return Image.memory(
            bytes,
            width: width,
            height: height,
            fit: fit,
            errorBuilder: (ctx, err, stack) =>
                placeholder ?? const Icon(Icons.broken_image_rounded, color: AppColors.textLight),
          );
        }
      } catch (_) {}
    }
    return Image.network(
      trimmed,
      width: width,
      height: height,
      fit: fit,
      errorBuilder: (ctx, err, stack) =>
          placeholder ?? const Icon(Icons.broken_image_rounded, color: AppColors.textLight),
    );
  }

  Widget _buildTemplatePickerCard() {
    final templates = [
      {'id': 'onyx', 'name': 'Onyx Modern', 'subtitle': 'Tech / Dark'},
      {'id': 'ivory', 'name': 'Pure Ivory', 'subtitle': 'Clean Light'},
      {'id': 'neopop', 'name': 'Neo-Pop', 'subtitle': 'Brutalist'},
      {'id': 'aurora', 'name': 'Glass Aurora', 'subtitle': 'VIP Frosted'},
    ];

    final effectiveLogo = (_customPortalLogoUrl != null && _customPortalLogoUrl!.trim().isNotEmpty)
        ? _customPortalLogoUrl!.trim()
        : (VenueStateService.instance.currentLogoUrl != null && VenueStateService.instance.currentLogoUrl!.trim().isNotEmpty)
            ? VenueStateService.instance.currentLogoUrl!.trim()
            : _presetLogos['Crown VIP'];

    final effectiveBg = (_customPortalBgUrl != null && _customPortalBgUrl!.trim().isNotEmpty)
        ? _customPortalBgUrl!.trim()
        : _presetBackgrounds['Lounge'];

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: AppColors.white,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: AppColors.cardBorder),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.04),
            blurRadius: 10,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // 1. HEADER & TEMPLATES
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              const Row(
                children: [
                  Icon(Icons.palette_outlined, size: 16, color: AppColors.primary),
                  SizedBox(width: 6),
                  Text(
                    'PORTAL THEME & BRANDING',
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w800,
                      color: AppColors.primary,
                      letterSpacing: 0.8,
                    ),
                  ),
                ],
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: AppColors.accentGreen.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: const Text(
                  '100% Offline Ready',
                  style: TextStyle(fontSize: 9, fontWeight: FontWeight.bold, color: AppColors.accentGreen),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          const Text(
            'Select your captive portal look and feel:',
            style: TextStyle(fontSize: 11, color: AppColors.textLight),
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: templates.map((t) {
              final isSelected = _selectedPortalTemplate == t['id'];
              return ChoiceChip(
                label: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      t['name']!,
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.bold,
                        color: isSelected ? AppColors.white : AppColors.primary,
                      ),
                    ),
                    Text(
                      t['subtitle']!,
                      style: TextStyle(
                        fontSize: 9,
                        color: isSelected ? Colors.white70 : AppColors.textLight,
                      ),
                    ),
                  ],
                ),
                selected: isSelected,
                selectedColor: AppColors.primary,
                backgroundColor: AppColors.containerBg,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(10),
                  side: BorderSide(color: isSelected ? AppColors.primary : AppColors.cardBorder),
                ),
                onSelected: (selected) async {
                  if (selected) {
                    setState(() {
                      _selectedPortalTemplate = t['id']!;
                      _portalSuite = null; _portalSuiteVenueId = null;
                    });
                    final prefs = await SharedPreferences.getInstance();
                    await prefs.setString('wavepass_portal_template', t['id']!);
                    UserAppStateService.instance.savePortalBranding(templateId: t['id']!);
                    await _ensurePortalSuite();
                  }
                },
              );
            }).toList(),
          ),

          const SizedBox(height: 16),
          const Divider(height: 1, color: AppColors.cardBorder),
          const SizedBox(height: 16),

          // 2. BACKGROUND PHOTO CUSTOMIZER
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              const Row(
                children: [
                  Icon(Icons.wallpaper_rounded, size: 15, color: AppColors.primary),
                  SizedBox(width: 6),
                  Text(
                    'PORTAL BACKGROUND PHOTO (CLEAR)',
                    style: TextStyle(
                      fontSize: 10.5,
                      fontWeight: FontWeight.w800,
                      color: AppColors.primary,
                      letterSpacing: 0.6,
                    ),
                  ),
                ],
              ),
              if (_customPortalBgUrl != null)
                GestureDetector(
                  onTap: _resetBg,
                  child: const Text(
                    'Reset to Default',
                    style: TextStyle(fontSize: 10, fontWeight: FontWeight.bold, color: AppColors.accentRed),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 8),
          Container(
            height: 96,
            width: double.infinity,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: AppColors.cardBorder),
            ),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(13),
              child: Stack(
                fit: StackFit.expand,
                children: [
                  _buildImagePreview(
                    effectiveBg,
                    width: double.infinity,
                    height: 96,
                    fit: BoxFit.cover,
                  ),
                  Container(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        colors: [
                          Colors.black.withValues(alpha: 0.65),
                          Colors.black.withValues(alpha: 0.25),
                        ],
                        begin: Alignment.bottomCenter,
                        end: Alignment.topCenter,
                      ),
                    ),
                  ),
                  Positioned(
                    bottom: 8,
                    left: 10,
                    right: 10,
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Expanded(
                          child: Text(
                            _customPortalBgUrl != null
                                ? '✓ Custom background image applied'
                                : 'Default venue photo (clear view)',
                            style: const TextStyle(
                              fontSize: 10.5,
                              fontWeight: FontWeight.bold,
                              color: Colors.white,
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        ElevatedButton.icon(
                          onPressed: _uploadingPortalBg ? null : _pickAndSetPortalBg,
                          icon: _uploadingPortalBg
                              ? const SizedBox(width: 12, height: 12, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                              : const Icon(Icons.add_photo_alternate_rounded, size: 14, color: Colors.white),
                          label: Text(
                            _uploadingPortalBg ? 'Saving...' : 'Upload Photo',
                            style: const TextStyle(fontSize: 10.5, fontWeight: FontWeight.bold, color: Colors.white),
                          ),
                          style: ElevatedButton.styleFrom(
                            backgroundColor: AppColors.primary,
                            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                            minimumSize: Size.zero,
                            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              const Text('Presets: ', style: TextStyle(fontSize: 10, color: AppColors.textLight, fontWeight: FontWeight.bold)),
              Expanded(
                child: SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    children: _presetBackgrounds.entries.map((e) {
                      final isSelected = _customPortalBgUrl == e.value || (_customPortalBgUrl == null && e.key == 'Lounge');
                      return Padding(
                        padding: const EdgeInsets.only(right: 6),
                        child: ActionChip(
                          label: Text(e.key, style: TextStyle(fontSize: 9.5, fontWeight: FontWeight.w700, color: isSelected ? AppColors.primary : AppColors.textLight)),
                          backgroundColor: isSelected ? AppColors.accentGreen.withValues(alpha: 0.15) : AppColors.containerBg,
                          padding: const EdgeInsets.symmetric(horizontal: 4),
                          side: BorderSide(color: isSelected ? AppColors.accentGreen : AppColors.cardBorder),
                          onPressed: () => _setPresetBg(e.value),
                        ),
                      );
                    }).toList(),
                  ),
                ),
              ),
            ],
          ),

          const SizedBox(height: 16),
          const Divider(height: 1, color: AppColors.cardBorder),
          const SizedBox(height: 16),

          // 3. VENUE LOGO CUSTOMIZER
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              const Row(
                children: [
                  Icon(Icons.verified_user_outlined, size: 15, color: AppColors.primary),
                  SizedBox(width: 6),
                  Text(
                    'VENUE LOGO (AP WI-FI IDENTITY)',
                    style: TextStyle(
                      fontSize: 10.5,
                      fontWeight: FontWeight.w800,
                      color: AppColors.primary,
                      letterSpacing: 0.6,
                    ),
                  ),
                ],
              ),
              if (_customPortalLogoUrl != null)
                GestureDetector(
                  onTap: _resetLogo,
                  child: const Text(
                    'Reset',
                    style: TextStyle(fontSize: 10, fontWeight: FontWeight.bold, color: AppColors.accentRed),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 8),
          Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: AppColors.containerBg,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: AppColors.cardBorder),
            ),
            child: Row(
              children: [
                Container(
                  width: 52,
                  height: 52,
                  decoration: BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(color: AppColors.cardBorder),
                    boxShadow: [
                      BoxShadow(
                        color: Colors.black.withValues(alpha: 0.05),
                        blurRadius: 4,
                        offset: const Offset(0, 2),
                      ),
                    ],
                  ),
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(13),
                    child: _buildImagePreview(
                      effectiveLogo,
                      width: 52,
                      height: 52,
                      fit: BoxFit.cover,
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        _customPortalLogoUrl != null ? 'Custom Logo Active' : 'Venue Brand Badge',
                        style: const TextStyle(fontSize: 11, fontWeight: FontWeight.bold, color: AppColors.primary),
                      ),
                      const SizedBox(height: 2),
                      const Text(
                        'Rendered prominently at top of captive portal card.',
                        style: TextStyle(fontSize: 9.5, color: AppColors.textLight),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                ElevatedButton.icon(
                  onPressed: _uploadingPortalLogo ? null : _pickAndSetPortalLogo,
                  icon: _uploadingPortalLogo
                      ? const SizedBox(width: 12, height: 12, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                      : const Icon(Icons.upload_rounded, size: 14, color: Colors.white),
                  label: Text(
                    _uploadingPortalLogo ? 'Saving...' : 'Upload Logo',
                    style: const TextStyle(fontSize: 10.5, fontWeight: FontWeight.bold, color: Colors.white),
                  ),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: AppColors.primary,
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                    minimumSize: Size.zero,
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              const Text('Preset Logos: ', style: TextStyle(fontSize: 10, color: AppColors.textLight, fontWeight: FontWeight.bold)),
              Expanded(
                child: SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    children: _presetLogos.entries.map((e) {
                      final isSelected = _customPortalLogoUrl == e.value || (_customPortalLogoUrl == null && e.key == 'Crown VIP');
                      return Padding(
                        padding: const EdgeInsets.only(right: 6),
                        child: ActionChip(
                          label: Text(e.key, style: TextStyle(fontSize: 9.5, fontWeight: FontWeight.w700, color: isSelected ? AppColors.primary : AppColors.textLight)),
                          backgroundColor: isSelected ? AppColors.accentGreen.withValues(alpha: 0.15) : AppColors.containerBg,
                          padding: const EdgeInsets.symmetric(horizontal: 4),
                          side: BorderSide(color: isSelected ? AppColors.accentGreen : AppColors.cardBorder),
                          onPressed: () => _setPresetLogo(e.value),
                        ),
                      );
                    }).toList(),
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildPortalTab(int index, String title, String subtitle) {
    final isSelected = _selectedPortalTabIndex == index;
    return Expanded(
      child: GestureDetector(
        onTap: () => setState(() => _selectedPortalTabIndex = index),
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 8),
          decoration: BoxDecoration(
            color: isSelected ? AppColors.containerBg : Colors.transparent,
            borderRadius: BorderRadius.circular(10),
          ),
          child: Column(
            children: [
              Text(
                title,
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: isSelected ? FontWeight.w800 : FontWeight.w600,
                  color: isSelected ? AppColors.accentGreen : AppColors.textLight,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                subtitle,
                style: TextStyle(
                  fontSize: 8.5,
                  fontWeight: isSelected ? FontWeight.w700 : FontWeight.normal,
                  color: isSelected ? AppColors.primary : AppColors.textMuted,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildMiniBadge(String label, String value) {
    return Column(
      children: [
        Text(
          label,
          style: const TextStyle(
            fontSize: 9,
            fontWeight: FontWeight.w700,
            color: AppColors.textLight,
          ),
        ),
        const SizedBox(height: 2),
        Text(
          value,
          style: const TextStyle(
            fontSize: 11,
            fontWeight: FontWeight.w900,
            fontFamily: 'monospace',
            color: AppColors.primary,
          ),
        ),
      ],
    );
  }
}
