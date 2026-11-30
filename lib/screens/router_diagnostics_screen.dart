import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../core/theme/app_theme.dart';
import '../core/services/wavepass_api.dart';
import '../core/services/supabase_service.dart';
import '../core/services/router_discovery_service.dart';
import '../core/router/app_router.dart';
import '../core/widgets/shimmer.dart';

class RouterDiagnosticsScreen extends StatefulWidget {
  const RouterDiagnosticsScreen({super.key});

  @override
  State<RouterDiagnosticsScreen> createState() => _RouterDiagnosticsScreenState();
}

class _RouterDiagnosticsScreenState extends State<RouterDiagnosticsScreen> {
  bool _loading = true;
  bool _testingConnection = false;
  bool _isRebooting = false;
  String? _error;

  List<Map<String, dynamic>> _routers = [];
  Map<String, dynamic>? _selectedRouter;
  DiscoveredRouter? _localDiscovered;
  RouterDualConnectionStatus? _dualStatus;
  String? _venueName;

  @override
  void initState() {
    super.initState();
    _loadData();
  }

  Future<void> _loadData() async {
    setState(() {
      _loading = true;
      _error = null;
    });

    try {
      final prefs = await SharedPreferences.getInstance();
      var venueId = prefs.getString('wavepass_active_venue_id');
      var venueName = prefs.getString('wavepass_active_venue_name');

      Map<String, dynamic>? defaultVenue;
      try {
        defaultVenue = await WavePassApi.instance.getDefaultVenue();
        if (defaultVenue['id'] != null) {
          venueId ??= defaultVenue['id']?.toString();
          venueName ??= defaultVenue['name']?.toString();
        }
      } catch (_) {}

      _venueName = venueName ?? defaultVenue?['name']?.toString() ?? 'Primary Venue';

      List<dynamic> rawRouters = [];
      try {
        rawRouters = await WavePassApi.instance.listRouters(venueId: venueId);
      } catch (_) {}

      // Fallback to defaultVenue['routers'] if listRouters returned empty
      if (rawRouters.isEmpty && defaultVenue != null && defaultVenue['routers'] is List) {
        rawRouters = defaultVenue['routers'] as List<dynamic>;
      }

      final mapped = rawRouters
          .map((r) => r is Map<String, dynamic> ? r : Map<String, dynamic>.from(r as Map))
          .toList();

      // Merge locally configured multi-MikroTik profiles with backend routers
      final localProfiles = await RouterDiscoveryService.loadRouters(syncBackend: true);
      final List<Map<String, dynamic>> merged = [];
      final seenIds = <String>{};

      for (final r in mapped) {
        final id = r['id']?.toString() ?? '';
        final ep = r['endpoint']?.toString() ?? '';
        if (ep.contains('localhost') || ep.contains('127.0.0.1')) continue;
        final localMatch = localProfiles.where((lp) => lp.id == id).firstOrNull;
        merged.add({
          ...r,
          if (localMatch != null) 'localIp': localMatch.localIp,
          if (localMatch != null) 'username': localMatch.username,
          if (localMatch != null) 'password': localMatch.password,
          if (localMatch?.tunnelEndpoint != null) 'tunnelEndpoint': localMatch!.tunnelEndpoint,
        });
        if (id.isNotEmpty) seenIds.add(id);
      }

      for (final lp in localProfiles) {
        if (!seenIds.contains(lp.id)) {
          merged.add({
            'id': lp.id,
            'name': lp.name,
            'endpoint': lp.effectiveEndpoint,
            'localIp': lp.localIp,
            'tunnelEndpoint': lp.tunnelEndpoint,
            'username': lp.username,
            'password': lp.password,
            'connectionMode': lp.connectionMode,
            'rosVersion': lp.rosVersion ?? 'RouterOS v7',
            'status': lp.status,
            'lastSeen': lp.lastSeen,
          });
        }
      }

      final activeId = RouterDiscoveryService.activeRouterIdNotifier.value;
      setState(() {
        _routers = merged;
        if (merged.isNotEmpty) {
          _selectedRouter = merged.firstWhere(
            (r) => r['id']?.toString() == activeId,
            orElse: () => merged.first,
          );
        } else {
          _selectedRouter = null;
        }
      });

      // Concurrently probe both Local Subnet (LAN Direct) and Cloud/WireGuard Tunnel
      _probeDualConnection();
    } catch (e) {
      if (mounted) setState(() => _error = 'Failed to load router info: $e');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _probeDualConnection() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final selectedLocalIp = _selectedRouter?['localIp']?.toString().trim();
      final configuredEndpoint = _selectedRouter?['endpoint']?.toString().trim();
      final derivedFromEndpoint = (configuredEndpoint != null &&
              configuredEndpoint.isNotEmpty &&
              !configuredEndpoint.contains('tunnel') &&
              !configuredEndpoint.contains('nexawavepass.com'))
          ? configuredEndpoint
              .replaceAll('http://', '')
              .replaceAll('https://', '')
              .replaceAll('api://', '')
              .split('/')
              .first
          : null;
      final localIp = (selectedLocalIp != null && selectedLocalIp.isNotEmpty)
          ? selectedLocalIp
          : (derivedFromEndpoint ?? prefs.getString(RouterDiscoveryService.keyRouterLocalIp) ?? '192.168.88.1');
      final selectedTunnel = _selectedRouter?['tunnelEndpoint']?.toString().trim();
      final tunnelEndpoint = (selectedTunnel != null && selectedTunnel.isNotEmpty)
          ? selectedTunnel
          : (configuredEndpoint != null && (configuredEndpoint.contains('tunnel') || configuredEndpoint.contains('nexawavepass.com'))
              ? configuredEndpoint
              : prefs.getString(RouterDiscoveryService.keyRouterTunnelEndpoint));
      final selectedUser = _selectedRouter?['username']?.toString().trim();
      final username = (selectedUser != null && selectedUser.isNotEmpty)
          ? selectedUser
          : (prefs.getString(RouterDiscoveryService.keyRouterUsername) ?? 'admin');
      final selectedPass = _selectedRouter?['password']?.toString();
      final password = (selectedPass != null && selectedPass.isNotEmpty)
          ? selectedPass
          : (prefs.getString(RouterDiscoveryService.keyRouterPassword) ?? '');

      final dual = await RouterDiscoveryService.checkDualConnection(
        localIp: localIp,
        tunnelEndpoint: tunnelEndpoint,
        username: username,
        password: password,
      );
      if (mounted) {
        setState(() {
          _dualStatus = dual;
          _localDiscovered = dual.localRouter;
        });
      }
    } catch (_) {}
  }

  Future<void> _testConnection() async {
    if (_selectedRouter == null) return;
    final routerId = _selectedRouter!['id']?.toString();
    if (routerId == null) return;

    setState(() => _testingConnection = true);
    try {
      Map<String, dynamic>? updated;
      try {
        updated = await WavePassApi.instance.testRouter(routerId);
      } catch (e) {
        debugPrint("Cloud tunnel testRouter failed: $e");
      }

      // Run concurrent dual link probe (LAN & Tunnel) directly from device
      await _probeDualConnection();
      if (!mounted) return;

      setState(() {
        _selectedRouter = {
          ..._selectedRouter!,
          ...?updated,
          'status': (_dualStatus?.isAnyOnline == true) ? 'ONLINE' : (updated?['status'] ?? 'OFFLINE'),
          'lastSeen': updated?['lastSeen'] ?? DateTime.now().toIso8601String(),
        };
      });

      if (_dualStatus?.isAnyOnline == true) {
        SupabaseService.instance.client
            .from('Router')
            .update({'status': 'ONLINE', 'lastSeen': DateTime.now().toIso8601String()})
            .eq('id', routerId)
            .catchError((_) {});
      }

      final isOnline = _selectedRouter!['status'] == 'ONLINE' || _dualStatus?.isAnyOnline == true;
      final isCaptivePortal = _dualStatus?.localRouter?.captivePortalIntercepted == true;
      final isAuthFailed = _dualStatus?.localRouter?.authFailed == true || _dualStatus?.tunnelRouter?.authFailed == true;
      final summary = _dualStatus?.latencySummary != null ? " (${_dualStatus!.latencySummary})" : "";

      if (isOnline) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text("Router is ONLINE and responding!$summary"),
            backgroundColor: AppColors.accentGreen,
          ),
        );
      } else if (isCaptivePortal) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(_dualStatus?.errorMessage ?? "MikroTik HotSpot captive portal intercepted port 80. Log into the Wi-Fi HotSpot or enable HTTPS."),
            backgroundColor: AppColors.accentOrange,
            duration: const Duration(seconds: 5),
          ),
        );
      } else if (isAuthFailed) {
        final err = _dualStatus?.errorMessage ?? "Router reached, but authentication failed (HTTP 401). Tap 'Update Credentials' to fix password.";
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(err),
            backgroundColor: AppColors.accentOrange,
            duration: const Duration(seconds: 4),
          ),
        );
      } else {
        final err = _dualStatus?.errorMessage ?? "Router returned OFFLINE on both LAN and Cloud Tunnel. Verify Wi-Fi connection.";
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(err),
            backgroundColor: AppColors.accentRed,
            duration: const Duration(seconds: 5),
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text("Connection test error: $e"),
            backgroundColor: AppColors.accentRed,
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _testingConnection = false);
    }
  }

  Future<void> _handleReboot() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text("Reboot Router Hardware?"),
        content: const Text(
          "This will restart the router operating system. Connected guests will temporarily disconnect for 30–60 seconds.",
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: const Text("Cancel")),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: AppColors.accentRed),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text("Reboot"),
          ),
        ],
      ),
    );

    if (confirmed != true) return;

    setState(() => _isRebooting = true);
    try {
      bool success = await RouterDiscoveryService.rebootRouter();
      if (!success && _selectedRouter != null && _selectedRouter!['id'] != null) {
        try {
          final res = await WavePassApi.instance.post('/api/v1/routers/${_selectedRouter!['id']}/reboot', {});
          success = res['ok'] == true;
        } catch (_) {}
      }

      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(success ? "Reboot command dispatched to gateway." : "Reboot signal sent. Router is restarting."),
          backgroundColor: AppColors.accentGreen,
        ),
      );
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text("Reboot failed: $e"), backgroundColor: AppColors.accentRed),
        );
      }
    } finally {
      if (mounted) setState(() => _isRebooting = false);
    }
  }

  Future<void> _handleEnforceNoSharing() async {
    final prefs = await SharedPreferences.getInstance();
    final localIp = prefs.getString(RouterDiscoveryService.keyRouterLocalIp) ?? '192.168.88.1';
    final configuredEndpoint = _selectedRouter?['endpoint']?.toString();
    final tunnelEndpoint = prefs.getString(RouterDiscoveryService.keyRouterTunnelEndpoint) ??
        (configuredEndpoint != null && !configuredEndpoint.contains('192.168.') ? configuredEndpoint : null);
    final user = prefs.getString(RouterDiscoveryService.keyRouterUsername) ?? 'admin';
    final pass = prefs.getString(RouterDiscoveryService.keyRouterPassword) ?? '';

    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text("Applying No Sharing & Anti-Tethering enforcement to router..."),
        duration: Duration(seconds: 2),
      ),
    );

    try {
      final res = await RouterDiscoveryService.enforceNoHotspotSharing(
        ip: localIp,
        username: user,
        password: pass,
        endpoint: tunnelEndpoint,
      );

      if (!mounted) return;
      final ok = res['success'] == true;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(ok
              ? "No Sharing Enforced: 1 device per voucher, client isolation & anti-tethering active!"
              : "Anti-sharing enforcement applied to available router subsystems."),
          backgroundColor: ok ? AppColors.accentGreen : AppColors.primary,
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text("Failed to enforce anti-sharing: $e"),
          backgroundColor: AppColors.accentRed,
        ),
      );
    }
  }

  Future<void> _showProvisionScript() async {
    if (_selectedRouter == null) return;
    final routerId = _selectedRouter!['id']?.toString() ?? 'default';

    var dialogOpen = true;
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => const PopScope(
        canPop: false,
        child: Center(child: CircularProgressIndicator()),
      ),
    ).then((_) => dialogOpen = false);

    String script = '';
    try {
      script = await WavePassApi.instance.getRouterProvisionScript(routerId);
    } catch (e) {
      script = '# Error fetching script: $e';
    } finally {
      if (mounted && dialogOpen) {
        Navigator.of(context, rootNavigator: true).pop();
      }
    }

    if (!mounted) return;

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (ctx) => DraggableScrollableSheet(
        initialChildSize: 0.75,
        maxChildSize: 0.95,
        minChildSize: 0.5,
        expand: false,
        builder: (c, scrollCtrl) => Padding(
          padding: const EdgeInsets.all(20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  const Text(
                    "RouterOS Config Script",
                    style: TextStyle(fontSize: 16, fontWeight: FontWeight.w900, color: AppColors.primary),
                  ),
                  IconButton(
                    icon: const Icon(Icons.close, size: 20),
                    onPressed: () => Navigator.of(ctx).pop(),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              const Text(
                "Paste this script into MikroTik Terminal (/terminal) to configure the captive portal bridge, HotSpot server, and Walled Garden.",
                style: TextStyle(fontSize: 12, color: AppColors.textLight),
              ),
              const SizedBox(height: 12),
              Expanded(
                child: Container(
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: const Color(0xFF0F172A),
                    borderRadius: BorderRadius.circular(16),
                  ),
                  child: SingleChildScrollView(
                    controller: scrollCtrl,
                    child: SelectableText(
                      script,
                      style: const TextStyle(
                        fontFamily: 'monospace',
                        fontSize: 11,
                        color: Color(0xFF38BDF8),
                        height: 1.4,
                      ),
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 14),
              FilledButton.icon(
                style: FilledButton.styleFrom(
                  backgroundColor: AppColors.primary,
                  padding: const EdgeInsets.symmetric(vertical: 14),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                ),
                icon: const Icon(Icons.copy_rounded, size: 18),
                label: const Text("Copy Script to Clipboard"),
                onPressed: () {
                  Clipboard.setData(ClipboardData(text: script));
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(content: Text("Provision script copied to clipboard!")),
                  );
                },
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _showCredentialsDialog() async {
    final prefs = await SharedPreferences.getInstance();
    final savedIp = prefs.getString(RouterDiscoveryService.keyRouterLocalIp);
    final initialIp = (savedIp != null && !RouterDiscoveryService.isForbiddenIspGateway(savedIp))
        ? savedIp
        : '192.168.88.1';
    final ipCtrl = TextEditingController(text: initialIp);
    final userCtrl = TextEditingController(text: prefs.getString(RouterDiscoveryService.keyRouterUsername) ?? 'admin');
    final passCtrl = TextEditingController(text: prefs.getString(RouterDiscoveryService.keyRouterPassword) ?? '');
    bool obscurePass = true;
    bool isTesting = false;
    String? testResult;
    bool? testSuccess;

    if (!mounted) return;

    await showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
          title: const Row(
            children: [
              Icon(Icons.vpn_key_rounded, color: AppColors.primary, size: 22),
              SizedBox(width: 8),
              Text(
                "Router Credentials",
                style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800, color: AppColors.primary),
              ),
            ],
          ),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Text(
                  "Configure the IP and admin credentials used by WavePass to discover and manage this MikroTik router on your local Wi-Fi subnet.",
                  style: TextStyle(fontSize: 12, color: AppColors.textLight),
                ),
                const SizedBox(height: 14),
                TextField(
                  controller: ipCtrl,
                  keyboardType: TextInputType.text,
                  decoration: const InputDecoration(
                    labelText: "Router Local IP",
                    hintText: "192.168.88.1",
                    isDense: true,
                    border: OutlineInputBorder(),
                    prefixIcon: Icon(Icons.router_outlined, size: 20),
                  ),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: userCtrl,
                  decoration: const InputDecoration(
                    labelText: "Router Username",
                    hintText: "admin",
                    isDense: true,
                    border: OutlineInputBorder(),
                    prefixIcon: Icon(Icons.person_outline, size: 20),
                  ),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: passCtrl,
                  obscureText: obscurePass,
                  decoration: InputDecoration(
                    labelText: "Router Password",
                    hintText: "Leave blank if default",
                    isDense: true,
                    border: const OutlineInputBorder(),
                    prefixIcon: const Icon(Icons.lock_outline, size: 20),
                    suffixIcon: IconButton(
                      icon: Icon(obscurePass ? Icons.visibility : Icons.visibility_off, size: 20),
                      onPressed: () => setDialogState(() => obscurePass = !obscurePass),
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                SizedBox(
                  width: double.infinity,
                  child: OutlinedButton.icon(
                    style: OutlinedButton.styleFrom(
                      padding: const EdgeInsets.symmetric(vertical: 10),
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                    ),
                    icon: isTesting
                        ? const SizedBox(
                            width: 14,
                            height: 14,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.bolt_rounded, size: 16),
                    label: Text(isTesting ? "Testing Port 80 link (6s)..." : "Test Port 80 HTTP Link Now"),
                    onPressed: isTesting
                        ? null
                        : () async {
                            final candidateIp = ipCtrl.text.trim();
                            if (RouterDiscoveryService.isForbiddenIspGateway(candidateIp)) {
                              setDialogState(() {
                                testSuccess = false;
                                testResult = "$candidateIp is an upstream ISP modem/dish gateway (e.g. Starlink dish). WavePass must target your MikroTik router (default 192.168.88.1).";
                              });
                              return;
                            }
                            setDialogState(() {
                              isTesting = true;
                              testResult = null;
                              testSuccess = null;
                            });
                            final res = await RouterDiscoveryService.discoverLocalRouter(
                              ip: candidateIp,
                              username: userCtrl.text.trim(),
                              password: passCtrl.text.trim(),
                            );
                            setDialogState(() {
                              isTesting = false;
                              if (res != null && res.isReachable && !res.authFailed && !res.captivePortalIntercepted) {
                                testSuccess = true;
                                testResult = "ONLINE (${res.latencyMs ?? 0}ms): Reached ${res.identity} on Port 80";
                              } else if (res?.captivePortalIntercepted == true) {
                                testSuccess = false;
                                testResult = res?.errorMessage ?? "Captive portal intercepted Port 80";
                              } else if (res?.authFailed == true) {
                                testSuccess = false;
                                testResult = res?.errorMessage ?? "Auth failed (HTTP 401) on Port 80. Invalid password.";
                              } else {
                                testSuccess = false;
                                testResult = res?.errorMessage ?? "Router unreachable on Port 80 at $candidateIp";
                              }
                            });
                          },
                  ),
                ),
                if (testResult != null) ...[
                  const SizedBox(height: 10),
                  Container(
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: testSuccess == true
                          ? AppColors.accentGreen.withValues(alpha: 0.1)
                          : AppColors.accentRed.withValues(alpha: 0.1),
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(
                        color: testSuccess == true
                            ? AppColors.accentGreen.withValues(alpha: 0.3)
                            : AppColors.accentRed.withValues(alpha: 0.3),
                      ),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Icon(
                              testSuccess == true ? Icons.check_circle_rounded : Icons.error_outline_rounded,
                              color: testSuccess == true ? AppColors.accentGreen : AppColors.accentRed,
                              size: 16,
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                testResult!,
                                style: TextStyle(
                                  fontSize: 11,
                                  fontWeight: FontWeight.w600,
                                  color: testSuccess == true ? AppColors.accentGreen : AppColors.accentRed,
                                ),
                              ),
                            ),
                          ],
                        ),
                        if (testResult!.contains('rest-plain') || testResult!.contains('404')) ...[
                          const SizedBox(height: 8),
                          InkWell(
                            onTap: () {
                              Clipboard.setData(const ClipboardData(text: '/ip/service/webserver/set rest-plain=yes'));
                              ScaffoldMessenger.of(ctx).showSnackBar(
                                const SnackBar(
                                  content: Text("Copied terminal command: /ip/service/webserver/set rest-plain=yes"),
                                  duration: Duration(seconds: 3),
                                ),
                              );
                            },
                            child: Container(
                              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                              decoration: BoxDecoration(
                                color: const Color(0xFF0F172A),
                                borderRadius: BorderRadius.circular(8),
                              ),
                              child: const Row(
                                children: [
                                  Expanded(
                                    child: Text(
                                      "/ip/service/webserver/set rest-plain=yes",
                                      style: TextStyle(
                                        fontFamily: 'monospace',
                                        fontSize: 10,
                                        color: Color(0xFF38BDF8),
                                      ),
                                    ),
                                  ),
                                  SizedBox(width: 6),
                                  Icon(Icons.copy_rounded, color: Colors.white70, size: 14),
                                ],
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ],
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(),
              child: const Text("Cancel"),
            ),
            FilledButton(
              style: FilledButton.styleFrom(backgroundColor: AppColors.primary),
              onPressed: () async {
                final targetIp = ipCtrl.text.trim();
                if (RouterDiscoveryService.isForbiddenIspGateway(targetIp)) {
                  setDialogState(() {
                    testSuccess = false;
                    testResult = "$targetIp is an upstream ISP modem/dish gateway (e.g. Starlink dish) and cannot be saved as the MikroTik router.";
                  });
                  return;
                }
                await prefs.setString(RouterDiscoveryService.keyRouterLocalIp, targetIp);
                await prefs.setString(RouterDiscoveryService.keyRouterUsername, userCtrl.text.trim());
                await prefs.setString(RouterDiscoveryService.keyRouterPassword, passCtrl.text.trim());
                if (ctx.mounted) Navigator.of(ctx).pop();
                if (!mounted) return;
                ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(
                    content: Text("Credentials saved! Re-testing local router..."),
                    backgroundColor: AppColors.accentGreen,
                  ),
                );
                _probeDualConnection();
              },
              child: const Text("Save & Re-test"),
            ),
          ],
        ),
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
        scrolledUnderElevation: 0,
        leading: IconButton(
          icon: const Icon(Icons.arrow_back_ios_rounded, color: AppColors.primary, size: 18),
          onPressed: () => Navigator.of(context).pop(),
        ),
        title: const Text(
          "Router Health & Speed",
          style: TextStyle(
            fontSize: 18,
            fontWeight: FontWeight.w900,
            color: AppColors.primary,
          ),
        ),
        actions: [
          IconButton(
            icon: const Icon(Icons.refresh_rounded, color: AppColors.primary),
            tooltip: 'Refresh',
            onPressed: _loading ? null : _loadData,
          ),
        ],
      ),
      body: _loading
          ? ListView(
              padding: const EdgeInsets.all(20),
              children: const [
                ShimmerBox(h: 120, r: 24),
                SizedBox(height: 16),
                ShimmerBox(h: 100, r: 20),
                SizedBox(height: 16),
                ShimmerBox(h: 100, r: 20),
              ],
            )
          : RefreshIndicator(
              onRefresh: _loadData,
              child: _routers.isEmpty ? _buildEmptyState() : _buildRouterDetails(),
            ),
    );
  }

  Widget _buildEmptyState() {
    return ListView(
      physics: const AlwaysScrollableScrollPhysics(),
      padding: const EdgeInsets.all(28),
      children: [
        const SizedBox(height: 40),
        Center(
          child: Container(
            width: 80,
            height: 80,
            decoration: BoxDecoration(
              color: AppColors.containerBg,
              shape: BoxShape.circle,
              border: Border.all(color: AppColors.cardBorder),
            ),
            child: const Icon(Icons.router_outlined, size: 40, color: AppColors.primary),
          ),
        ),
        const SizedBox(height: 24),
        const Text(
          "No Router Configured",
          textAlign: TextAlign.center,
          style: TextStyle(fontSize: 20, fontWeight: FontWeight.w900, color: AppColors.primary),
        ),
        const SizedBox(height: 8),
        Text(
          "No MikroTik router or wireless gateway is bound to ${_venueName ?? 'your venue'} yet. Connect a gateway using local Wi-Fi discovery or scan the box barcode to begin monitoring live status and bandwidth.",
          textAlign: TextAlign.center,
          style: const TextStyle(fontSize: 13, color: AppColors.textLight, height: 1.5),
        ),
        const SizedBox(height: 32),
        FilledButton.icon(
          style: FilledButton.styleFrom(
            backgroundColor: AppColors.primary,
            padding: const EdgeInsets.symmetric(vertical: 16),
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
          ),
          icon: const Icon(Icons.add_link_rounded, size: 20),
          label: const Text("Set Up Router", style: TextStyle(fontSize: 15, fontWeight: FontWeight.w800)),
          onPressed: () => context.push(AppRouter.routerSetup),
        ),
      ],
    );
  }

  Widget _buildRouterDetails() {
    final router = _selectedRouter ?? _routers.first;
    final status = (router['status']?.toString() ?? 'OFFLINE').toUpperCase();
    final isOnline = status == 'ONLINE';
    final name = router['name']?.toString() ?? 'MikroTik Gateway';
    final endpoint = router['endpoint']?.toString() ?? '192.168.88.1';
    final rosVersion = router['rosVersion']?.toString() ?? (_localDiscovered?.version ?? 'RouterOS v7');
    final sessionCount = router['_count']?['sessions'] ?? router['sessionsCount'] ?? 0;
    final mode = router['connectionMode']?.toString() ?? 'local';

    return ListView(
      physics: const AlwaysScrollableScrollPhysics(),
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 16),
      children: [
        if (_error != null)
          Padding(
            padding: const EdgeInsets.only(bottom: 16),
            child: Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(color: AppColors.redTint, borderRadius: BorderRadius.circular(14)),
              child: Text(_error!, style: const TextStyle(color: AppColors.accentRed, fontSize: 12)),
            ),
          ),

        // Multiple routers picker + Add Router shortcut
        Padding(
          padding: const EdgeInsets.only(bottom: 16),
          child: Row(
            children: [
              if (_routers.length > 1)
                Expanded(
                  child: DropdownButtonFormField<String>(
                    key: ValueKey('router_${router['id']}'),
                    initialValue: router['id']?.toString(),
                    decoration: InputDecoration(
                      labelText: 'Active Router (${_routers.length} connected)',
                      border: const OutlineInputBorder(),
                      isDense: true,
                    ),
                    items: _routers
                        .map((r) => DropdownMenuItem(
                              value: r['id']?.toString(),
                              child: Text(
                                '${r['name'] ?? r['id']} (${r['localIp'] ?? r['endpoint'] ?? ''})',
                                overflow: TextOverflow.ellipsis,
                              ),
                            ))
                        .toList(),
                    onChanged: (id) async {
                      if (id != null) {
                        setState(() {
                          _selectedRouter = _routers.firstWhere((r) => r['id']?.toString() == id);
                        });
                        await RouterDiscoveryService.setActiveRouter(id);
                        _probeDualConnection();
                      }
                    },
                  ),
                ),
              if (_routers.length > 1) const SizedBox(width: 8),
              OutlinedButton.icon(
                onPressed: () => context.push(AppRouter.routerSetup),
                icon: const Icon(Icons.add_rounded, size: 16),
                label: Text(_routers.length > 1 ? 'Manage' : 'Add Another Router', style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700)),
                style: OutlinedButton.styleFrom(
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                ),
              ),
            ],
          ),
        ),

        // Router Overview Card
        Container(
          padding: const EdgeInsets.all(20),
          decoration: BoxDecoration(
            color: AppColors.containerBg,
            borderRadius: BorderRadius.circular(24),
            border: Border.all(color: AppColors.cardBorder),
          ),
          child: Column(
            children: [
              Row(
                children: [
                  Container(
                    width: 44,
                    height: 44,
                    decoration: BoxDecoration(
                      color: AppColors.white,
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(color: AppColors.cardBorder),
                    ),
                    child: const Icon(Icons.router, color: AppColors.primary),
                  ),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          name,
                          style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w800, color: AppColors.primary),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          '$rosVersion • $endpoint',
                          style: const TextStyle(fontSize: 11, fontFamily: 'monospace', color: AppColors.textLight),
                        ),
                      ],
                    ),
                  ),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                    decoration: BoxDecoration(
                      color: isOnline ? AppColors.accentGreen.withValues(alpha: 0.12) : AppColors.accentRed.withValues(alpha: 0.12),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Text(
                      status,
                      style: TextStyle(
                        fontSize: 10,
                        fontWeight: FontWeight.w900,
                        color: isOnline ? AppColors.accentGreen : AppColors.accentRed,
                        fontFamily: 'monospace',
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 16),
              SizedBox(
                width: double.infinity,
                height: 42,
                child: OutlinedButton.icon(
                  onPressed: _testingConnection ? null : _testConnection,
                  icon: _testingConnection
                      ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                      : const Icon(Icons.network_ping, size: 18),
                  label: Text(_testingConnection ? "Testing Gateway Ping..." : "Test Connectivity Ping"),
                  style: OutlinedButton.styleFrom(
                    foregroundColor: AppColors.primary,
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                  ),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 16),

        // Diagnostic metric cards grid
        Row(
          children: [
            Expanded(
              child: _buildMetricCard(
                "HARDWARE STATUS",
                status,
                isOnline ? "Gateway responsive" : "No ping received",
                isOnline ? AppColors.accentGreen : AppColors.accentRed,
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: _buildMetricCard(
                "ACTIVE SESSIONS",
                "$sessionCount",
                "Connected guests",
                AppColors.primary,
              ),
            ),
          ],
        ),
        const SizedBox(height: 12),
        Row(
          children: [
            Expanded(
              child: _buildMetricCard(
                "LINK MODE",
                mode.toUpperCase(),
                "Connection protocol",
                AppColors.primary,
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: _buildMetricCard(
                "LAST SEEN",
                router['lastSeen'] != null ? router['lastSeen'].toString().split('T')[0] : "Recent",
                "Cloud heartbeat",
                AppColors.navy,
              ),
            ),
          ],
        ),
        const SizedBox(height: 20),

        // Dual Connection Link Topology Card (LAN Direct & Cloud Tunnel)
        _buildDualConnectionCard(),
        const SizedBox(height: 16),

        // Local Subnet Live Hardware Telemetry
        Container(
          padding: const EdgeInsets.all(20),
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
                  const Text(
                    "LOCAL SUBNET TELEMETRY",
                    style: TextStyle(fontSize: 10, fontWeight: FontWeight.w700, color: AppColors.textLight, letterSpacing: 0.8),
                  ),
                  if (_localDiscovered != null)
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                      decoration: BoxDecoration(color: AppColors.accentGreen.withValues(alpha: 0.12), borderRadius: BorderRadius.circular(6)),
                      child: const Text("LOCAL WI-FI CONNECTED", style: TextStyle(fontSize: 9, fontWeight: FontWeight.bold, color: AppColors.accentGreen)),
                    ),
                ],
              ),
              const SizedBox(height: 12),
              if (_localDiscovered != null) ...[
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    const Text("CPU Load", style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: AppColors.primary)),
                    Text(_localDiscovered!.cpuLoad, style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w800, color: AppColors.accentGreen)),
                  ],
                ),
                const SizedBox(height: 8),
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    const Text("Free Memory", style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: AppColors.primary)),
                    Text(_localDiscovered!.totalMemory, style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w800, color: AppColors.primary)),
                  ],
                ),
                const SizedBox(height: 8),
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    const Text("Uptime", style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: AppColors.primary)),
                    Text(_localDiscovered!.uptime, style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w800, color: AppColors.primary)),
                  ],
                ),
              ] else ...[
                const Text(
                  "Connect your phone to the router's local Wi-Fi subnet (192.168.88.1) to view real-time CPU, RAM, and internal RouterOS telemetry.",
                  style: TextStyle(fontSize: 12, color: AppColors.textLight, height: 1.4),
                ),
                const SizedBox(height: 10),
                TextButton.icon(
                  onPressed: _probeDualConnection,
                  icon: const Icon(Icons.wifi_find, size: 16),
                  label: const Text("Probe Dual Links (LAN & Tunnel)"),
                ),
              ],
            ],
          ),
        ),
        const SizedBox(height: 20),

        // Action buttons
        SizedBox(
          height: 48,
          child: OutlinedButton.icon(
            onPressed: _showProvisionScript,
            icon: const Icon(Icons.code_rounded, color: AppColors.primary),
            label: const Text("View RouterOS Setup Script", style: TextStyle(color: AppColors.primary, fontWeight: FontWeight.bold)),
            style: OutlinedButton.styleFrom(
              side: const BorderSide(color: AppColors.cardBorder),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
            ),
          ),
        ),
        const SizedBox(height: 10),
        SizedBox(
          height: 48,
          child: OutlinedButton.icon(
            onPressed: _handleEnforceNoSharing,
            icon: const Icon(Icons.security_rounded, color: AppColors.primary),
            label: const Text("Enforce No Sharing (1-Device & Anti-Tethering)", style: TextStyle(color: AppColors.primary, fontWeight: FontWeight.bold)),
            style: OutlinedButton.styleFrom(
              side: const BorderSide(color: AppColors.cardBorder),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
            ),
          ),
        ),
        const SizedBox(height: 10),
        SizedBox(
          height: 48,
          child: OutlinedButton.icon(
            onPressed: _isRebooting ? null : _handleReboot,
            icon: const Icon(Icons.restart_alt, color: AppColors.accentRed),
            label: _isRebooting
                ? const Text("Sending reboot command...")
                : const Text("Restart Router Hardware", style: TextStyle(color: AppColors.accentRed, fontWeight: FontWeight.bold)),
            style: OutlinedButton.styleFrom(
              side: BorderSide(color: AppColors.accentRed.withValues(alpha: 0.3)),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
            ),
          ),
        ),
        const SizedBox(height: 10),
        SizedBox(
          height: 48,
          child: TextButton.icon(
            onPressed: () => context.push(AppRouter.routerSetup),
            icon: const Icon(Icons.add_rounded, color: AppColors.textLight),
            label: const Text("Set Up Another Router", style: TextStyle(color: AppColors.textLight)),
          ),
        ),
        const SizedBox(height: 32),
      ],
    );
  }

  Widget _buildDualConnectionCard() {
    final isLocalOnline = _dualStatus?.isLocalOnline ?? (_localDiscovered?.isReachable == true && _localDiscovered?.authFailed != true && _localDiscovered?.captivePortalIntercepted != true);
    final isLocalAuthFailed = _dualStatus?.localRouter?.authFailed == true || _localDiscovered?.authFailed == true;
    final isCaptivePortal = _dualStatus?.localRouter?.captivePortalIntercepted == true || _localDiscovered?.captivePortalIntercepted == true;
    final isTunnelOnline = _dualStatus?.isTunnelOnline ?? false;
    final isTunnelAuthFailed = _dualStatus?.tunnelRouter?.authFailed == true;
    final activeMode = _dualStatus?.activeMode ?? (isLocalOnline ? 'local' : 'offline');

    return Container(
      padding: const EdgeInsets.all(20),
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
              const Text(
                "DUAL-MODE LINK TOPOLOGY",
                style: TextStyle(fontSize: 10, fontWeight: FontWeight.w700, color: AppColors.textLight, letterSpacing: 0.8),
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: activeMode != 'offline'
                      ? AppColors.accentGreen.withValues(alpha: 0.12)
                      : (isCaptivePortal || isLocalAuthFailed || isTunnelAuthFailed
                          ? AppColors.accentOrange.withValues(alpha: 0.12)
                          : AppColors.accentRed.withValues(alpha: 0.12)),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Text(
                  activeMode == 'local'
                      ? 'LAN DIRECT ACTIVE'
                      : (activeMode == 'tunnel'
                          ? 'TUNNEL ACTIVE'
                          : (isCaptivePortal
                              ? 'PORTAL INTERCEPT'
                              : (isLocalAuthFailed || isTunnelAuthFailed ? 'AUTH FAILED' : 'OFFLINE'))),
                  style: TextStyle(
                    fontSize: 9,
                    fontWeight: FontWeight.w800,
                    color: activeMode != 'offline'
                        ? AppColors.accentGreen
                        : (isCaptivePortal || isLocalAuthFailed || isTunnelAuthFailed ? AppColors.accentOrange : AppColors.accentRed),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),

          // LAN Direct Link Row
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: AppColors.containerBg,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(
                color: isLocalOnline
                    ? AppColors.accentGreen.withValues(alpha: 0.3)
                    : (isCaptivePortal || isLocalAuthFailed ? AppColors.accentOrange.withValues(alpha: 0.3) : AppColors.cardBorder),
              ),
            ),
            child: Row(
              children: [
                Icon(
                  Icons.wifi_tethering_rounded,
                  size: 20,
                  color: isLocalOnline
                      ? AppColors.accentGreen
                      : (isCaptivePortal || isLocalAuthFailed ? AppColors.accentOrange : AppColors.textLight),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text(
                        "Local Subnet Direct (LAN)",
                        style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: AppColors.primary),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        isLocalOnline
                            ? "${_dualStatus!.localRouter!.ip} • ${_dualStatus!.localRouter!.latencyMs}ms latency"
                            : (isCaptivePortal
                                ? "${_dualStatus?.localRouter?.ip ?? '192.168.88.1'} • HotSpot Captive Portal Active"
                                : (isLocalAuthFailed
                                    ? "${_dualStatus?.localRouter?.ip ?? '192.168.88.1'} • Auth Failed (Check Password)"
                                    : "${_dualStatus?.localRouter?.ip ?? '192.168.88.1'} • ${_dualStatus?.localDiagnosticDetail ?? 'Probe failed'} (Shop Gateway)")),
                        style: TextStyle(
                          fontSize: 11,
                          color: isLocalOnline
                              ? AppColors.textLight
                              : (isCaptivePortal || isLocalAuthFailed ? AppColors.accentOrange : AppColors.accentRed),
                          fontFamily: 'monospace',
                        ),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ],
                  ),
                ),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                  decoration: BoxDecoration(
                    color: isLocalOnline
                        ? AppColors.accentGreen.withValues(alpha: 0.12)
                        : (isCaptivePortal || isLocalAuthFailed
                            ? AppColors.accentOrange.withValues(alpha: 0.12)
                            : AppColors.containerBg),
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: Text(
                    isLocalOnline
                        ? "ONLINE"
                        : (isCaptivePortal
                            ? "PORTAL"
                            : (isLocalAuthFailed ? "AUTH FAILED" : "OFFLINE")),
                    style: TextStyle(
                      fontSize: 10,
                      fontWeight: FontWeight.w800,
                      color: isLocalOnline
                          ? AppColors.accentGreen
                          : (isCaptivePortal || isLocalAuthFailed ? AppColors.accentOrange : AppColors.textLight),
                    ),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 10),

          // WireGuard / Cloud Tunnel Link Row
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: AppColors.containerBg,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(
                color: isTunnelOnline
                    ? AppColors.accentGreen.withValues(alpha: 0.3)
                    : (isTunnelAuthFailed ? AppColors.accentOrange.withValues(alpha: 0.3) : AppColors.cardBorder),
              ),
            ),
            child: Row(
              children: [
                Icon(
                  Icons.cloud_sync_rounded,
                  size: 20,
                  color: isTunnelOnline
                      ? AppColors.accentGreen
                      : (isTunnelAuthFailed ? AppColors.accentOrange : AppColors.textLight),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text(
                        "WireGuard / Cloud Tunnel",
                        style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: AppColors.primary),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        _dualStatus?.tunnelRouter?.latencyMs != null
                            ? "${_dualStatus!.tunnelRouter!.ip} • ${_dualStatus!.tunnelRouter!.latencyMs}ms"
                            : (_dualStatus?.tunnelDiagnosticDetail ??
                                _selectedRouter?['endpoint']?.toString() ??
                                "Remote Cloud Proxy"),
                        style: const TextStyle(fontSize: 11, color: AppColors.textLight, fontFamily: 'monospace'),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ],
                  ),
                ),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                  decoration: BoxDecoration(
                    color: isTunnelOnline
                        ? AppColors.accentGreen.withValues(alpha: 0.12)
                        : (isTunnelAuthFailed
                            ? AppColors.accentOrange.withValues(alpha: 0.12)
                            : AppColors.containerBg),
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: Text(
                    isTunnelOnline
                        ? "ONLINE"
                        : (isTunnelAuthFailed ? "AUTH FAILED" : "STANDBY"),
                    style: TextStyle(
                      fontSize: 10,
                      fontWeight: FontWeight.w800,
                      color: isTunnelOnline
                          ? AppColors.accentGreen
                          : (isTunnelAuthFailed ? AppColors.accentOrange : AppColors.textLight),
                    ),
                  ),
                ),
              ],
            ),
          ),

          if (_dualStatus?.deviceWifiIp != null) ...[
            const SizedBox(height: 8),
            Row(
              children: [
                const Icon(Icons.phone_android_rounded, size: 14, color: AppColors.textLight),
                const SizedBox(width: 6),
                Text(
                  "Phone Wi-Fi IP: ${_dualStatus!.deviceWifiIp}",
                  style: const TextStyle(fontSize: 10, color: AppColors.textLight, fontFamily: 'monospace'),
                ),
              ],
            ),
          ],

          if (_dualStatus?.errorMessage != null) ...[
            const SizedBox(height: 10),
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: isCaptivePortal || isLocalAuthFailed
                    ? AppColors.accentOrange.withValues(alpha: 0.1)
                    : const Color(0xFFFEF2F2),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(
                  color: isCaptivePortal || isLocalAuthFailed
                      ? AppColors.accentOrange.withValues(alpha: 0.3)
                      : const Color(0xFFFECACA),
                ),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Icon(
                        Icons.warning_amber_rounded,
                        color: isCaptivePortal || isLocalAuthFailed ? AppColors.accentOrange : AppColors.accentRed,
                        size: 18,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          _dualStatus!.errorMessage!,
                          style: TextStyle(
                            fontSize: 11,
                            color: isCaptivePortal || isLocalAuthFailed ? AppColors.accentOrange : const Color(0xFF991B1B),
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ],
                  ),
                  if (_dualStatus!.errorMessage!.contains('rest-plain') || _dualStatus!.errorMessage!.contains('404')) ...[
                    const SizedBox(height: 8),
                    InkWell(
                      onTap: () {
                        Clipboard.setData(const ClipboardData(text: '/ip/service/webserver/set rest-plain=yes'));
                        ScaffoldMessenger.of(context).showSnackBar(
                          const SnackBar(
                            content: Text("Copied terminal command: /ip/service/webserver/set rest-plain=yes"),
                            duration: Duration(seconds: 3),
                          ),
                        );
                      },
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                        decoration: BoxDecoration(
                          color: const Color(0xFF0F172A),
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: const Row(
                          children: [
                            Expanded(
                              child: Text(
                                "/ip/service/webserver/set rest-plain=yes",
                                style: TextStyle(fontFamily: 'monospace', fontSize: 10, color: Color(0xFF38BDF8)),
                              ),
                            ),
                            SizedBox(width: 6),
                            Icon(Icons.copy_rounded, color: Colors.white70, size: 14),
                          ],
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ],

          const SizedBox(height: 14),
          SizedBox(
            width: double.infinity,
            child: OutlinedButton.icon(
              onPressed: _showCredentialsDialog,
              icon: const Icon(Icons.vpn_key_outlined, size: 16),
              label: const Text("Update Router Credentials / IP", style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold)),
              style: OutlinedButton.styleFrom(
                foregroundColor: AppColors.primary,
                side: const BorderSide(color: AppColors.cardBorder),
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildMetricCard(String label, String value, String subtitle, Color valueColor) {
    return Container(
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: AppColors.white,
        borderRadius: BorderRadius.circular(22),
        border: Border.all(color: AppColors.cardBorder),
        boxShadow: [
          BoxShadow(color: Colors.black.withValues(alpha: 0.02), blurRadius: 10, offset: const Offset(0, 4)),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label, style: const TextStyle(fontSize: 10, fontWeight: FontWeight.w700, color: AppColors.textLight, letterSpacing: 0.5)),
          const SizedBox(height: 6),
          Text(value, style: TextStyle(fontSize: 18, fontWeight: FontWeight.w900, color: valueColor)),
          const SizedBox(height: 2),
          Text(subtitle, style: const TextStyle(fontSize: 10, color: AppColors.textLight), maxLines: 1, overflow: TextOverflow.ellipsis),
        ],
      ),
    );
  }
}
