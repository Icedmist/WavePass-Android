import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'wavepass_api.dart';
import 'mikrotik_api_client.dart';
import 'user_app_state_service.dart';
import 'venue_state_service.dart';

/// Represents a MikroTik router configured under the user's account/venue.
/// Multiple [RouterProfile] entries can be linked to the same account so
/// operators can manage multi-AP / multi-branch sites from one WavePass login.
class RouterProfile {
  final String id;
  final String name;
  final String localIp;
  final String? tunnelEndpoint;
  final String username;
  final String password;
  final String? venueId;
  final String? rosVersion;
  final String status; // 'ONLINE' | 'OFFLINE'
  final String? lastSeen;

  const RouterProfile({
    required this.id,
    required this.name,
    required this.localIp,
    this.tunnelEndpoint,
    this.username = 'admin',
    this.password = '',
    this.venueId,
    this.rosVersion,
    this.status = 'OFFLINE',
    this.lastSeen,
  });

  String get effectiveEndpoint {
    final t = tunnelEndpoint?.trim() ?? '';
    if (t.isNotEmpty) return t;
    final ip = localIp.trim();
    if (ip.startsWith('http://') || ip.startsWith('https://') || ip.startsWith('api://')) {
      return ip;
    }
    return 'http://$ip';
  }

  String get connectionMode => (tunnelEndpoint != null && tunnelEndpoint!.trim().isNotEmpty) ? 'tunnel' : 'local';

  RouterProfile copyWith({
    String? id,
    String? name,
    String? localIp,
    String? tunnelEndpoint,
    String? username,
    String? password,
    String? venueId,
    String? rosVersion,
    String? status,
    String? lastSeen,
  }) {
    return RouterProfile(
      id: id ?? this.id,
      name: name ?? this.name,
      localIp: localIp ?? this.localIp,
      tunnelEndpoint: tunnelEndpoint ?? this.tunnelEndpoint,
      username: username ?? this.username,
      password: password ?? this.password,
      venueId: venueId ?? this.venueId,
      rosVersion: rosVersion ?? this.rosVersion,
      status: status ?? this.status,
      lastSeen: lastSeen ?? this.lastSeen,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'localIp': localIp,
        'tunnelEndpoint': tunnelEndpoint ?? '',
        'username': username,
        'password': password,
        'venueId': venueId,
        'rosVersion': rosVersion,
        'status': status,
        'lastSeen': lastSeen,
      };

  factory RouterProfile.fromJson(Map<String, dynamic> json) {
    final rawEndpoint = json['endpoint']?.toString() ?? '';
    var rawLocalIp = json['localIp']?.toString().trim() ?? '';
    var rawTunnel = json['tunnelEndpoint']?.toString().trim() ?? '';

    if (rawLocalIp.isEmpty && rawEndpoint.isNotEmpty) {
      final isTunnel = rawEndpoint.contains('tunnel') || rawEndpoint.contains('nexawavepass.com');
      if (isTunnel) {
        if (rawTunnel.isEmpty) rawTunnel = rawEndpoint;
        rawLocalIp = '192.168.88.1';
      } else {
        rawLocalIp = rawEndpoint
            .replaceAll('http://', '')
            .replaceAll('https://', '')
            .replaceAll('api://', '')
            .split('/')
            .first;
      }
    }
    if (rawLocalIp.isEmpty || RouterDiscoveryService.isForbiddenIspGateway(rawLocalIp)) {
      rawLocalIp = '192.168.88.1';
    }

    return RouterProfile(
      id: (json['id']?.toString().trim().isNotEmpty == true)
          ? json['id'].toString().trim()
          : 'router_${DateTime.now().millisecondsSinceEpoch}',
      name: (json['name']?.toString().trim().isNotEmpty == true)
          ? json['name'].toString().trim()
          : 'MikroTik Gateway',
      localIp: rawLocalIp,
      tunnelEndpoint: rawTunnel.isNotEmpty ? rawTunnel : null,
      username: (json['username']?.toString().trim().isNotEmpty == true)
          ? json['username'].toString().trim()
          : 'admin',
      password: json['password']?.toString() ?? '',
      venueId: json['venueId']?.toString(),
      rosVersion: json['rosVersion']?.toString(),
      status: (json['status']?.toString().toUpperCase() == 'ONLINE') ? 'ONLINE' : 'OFFLINE',
      lastSeen: json['lastSeen']?.toString(),
    );
  }
}

class DiscoveredRouter {
  final String ip;
  final String identity;
  final String version;
  final String cpuLoad;
  final String uptime;
  final String totalMemory;
  final bool isReachable;
  final String connectionType; // 'LAN' or 'Tunnel'
  final int? latencyMs;
  final bool authFailed;
  final String? errorMessage;
  final int? statusCode;
  final bool captivePortalIntercepted;
  final String? rawResponseSnippet;

  DiscoveredRouter({
    required this.ip,
    required this.identity,
    required this.version,
    required this.cpuLoad,
    required this.uptime,
    required this.totalMemory,
    required this.isReachable,
    this.connectionType = 'LAN',
    this.latencyMs,
    this.authFailed = false,
    this.errorMessage,
    this.statusCode,
    this.captivePortalIntercepted = false,
    this.rawResponseSnippet,
  });
}

class RouterDualConnectionStatus {
  final DiscoveredRouter? localRouter;
  final DiscoveredRouter? tunnelRouter;
  final bool isLocalOnline;
  final bool isTunnelOnline;
  final String? activeEndpoint;
  final String activeMode; // 'local', 'tunnel', or 'offline'
  final String? latencySummary;
  final String? errorMessage;
  final String? localDiagnosticDetail;
  final String? tunnelDiagnosticDetail;
  final String? deviceWifiIp;

  RouterDualConnectionStatus({
    this.localRouter,
    this.tunnelRouter,
    required this.isLocalOnline,
    required this.isTunnelOnline,
    this.activeEndpoint,
    required this.activeMode,
    this.latencySummary,
    this.errorMessage,
    this.localDiagnosticDetail,
    this.tunnelDiagnosticDetail,
    this.deviceWifiIp,
  });

  bool get isAnyOnline => isLocalOnline || isTunnelOnline;
}

class RouterDiscoveryService {
  // Preference keys for persistent router configuration (single + multi-MikroTik)
  static const String keyRouterLocalIp = 'wavepass_router_local_ip';
  static const String keyRouterTunnelEndpoint = 'wavepass_router_tunnel_endpoint';
  static const String keyRouterUsername = 'wavepass_router_username';
  static const String keyRouterPassword = 'wavepass_router_password';
  static const String keyRoutersList = 'wavepass_routers_list_v1';
  static const String keyActiveRouterId = 'wavepass_active_router_id';

  static final ValueNotifier<List<RouterProfile>> routersNotifier =
      ValueNotifier<List<RouterProfile>>([]);
  static final ValueNotifier<String?> activeRouterIdNotifier =
      ValueNotifier<String?>(null);

  /// Loads all MikroTik routers linked to the current account/venue.
  /// Automatically migrates legacy single-router SharedPreferences on first load.
  static Future<List<RouterProfile>> loadRouters({bool syncBackend = false}) async {
    final prefs = await SharedPreferences.getInstance();
    final List<RouterProfile> list = [];

    final raw = prefs.getString(keyRoutersList);
    if (raw != null && raw.isNotEmpty && raw != '[]') {
      try {
        final decoded = jsonDecode(raw);
        if (decoded is List) {
          for (final item in decoded) {
            if (item is Map) {
              list.add(RouterProfile.fromJson(Map<String, dynamic>.from(item)));
            }
          }
        }
      } catch (_) {}
    }

    // Migrate legacy single-router config if multi-router list is empty
    if (list.isEmpty) {
      final legacyIp = prefs.getString(keyRouterLocalIp);
      final legacyTunnel = prefs.getString(keyRouterTunnelEndpoint);
      final legacyUser = prefs.getString(keyRouterUsername) ?? 'admin';
      final legacyPass = prefs.getString(keyRouterPassword) ?? '';
      if ((legacyIp != null && legacyIp.isNotEmpty && !isForbiddenIspGateway(legacyIp)) ||
          (legacyTunnel != null && legacyTunnel.isNotEmpty)) {
        list.add(RouterProfile(
          id: 'primary-router',
          name: 'Primary MikroTik',
          localIp: (legacyIp != null && !isForbiddenIspGateway(legacyIp)) ? legacyIp : '192.168.88.1',
          tunnelEndpoint: (legacyTunnel != null && legacyTunnel.isNotEmpty) ? legacyTunnel : null,
          username: legacyUser,
          password: legacyPass,
          venueId: VenueStateService.instance.currentVenueId,
        ));
      }
    }

    // Optionally merge routers stored in Backend DB for this venue
    if (syncBackend) {
      final venueId = VenueStateService.instance.currentVenueId ??
          prefs.getString(VenueStateService.keyVenueId) ??
          prefs.getString(VenueStateService.keyLastKnownVenueId);
      if (venueId != null && venueId.isNotEmpty) {
        try {
          final remote = await WavePassApi.instance.listRouters(venueId: venueId);
          for (final r in remote) {
            if (r is! Map) continue;
            final map = Map<String, dynamic>.from(r);
            final ep = map['endpoint']?.toString() ?? '';
            if (ep.contains('localhost') || ep.contains('127.0.0.1')) continue;
            final parsed = RouterProfile.fromJson(map);
            final idx = list.indexWhere((e) =>
                e.id == parsed.id ||
                (e.localIp == parsed.localIp &&
                    (e.tunnelEndpoint ?? '') == (parsed.tunnelEndpoint ?? '') &&
                    e.name.toLowerCase() == parsed.name.toLowerCase()));
            if (idx >= 0) {
              final existing = list[idx];
              list[idx] = existing.copyWith(
                id: parsed.id,
                name: existing.name == 'Primary MikroTik' ? parsed.name : existing.name,
                status: parsed.status,
                rosVersion: parsed.rosVersion ?? existing.rosVersion,
                lastSeen: parsed.lastSeen ?? existing.lastSeen,
                username: existing.username.isNotEmpty ? existing.username : parsed.username,
                password: existing.password.isNotEmpty ? existing.password : parsed.password,
                venueId: parsed.venueId ?? existing.venueId,
              );
            } else {
              list.add(parsed);
            }
          }
        } catch (_) {}
      }
    }

    String? activeId = prefs.getString(keyActiveRouterId);
    if (list.isNotEmpty && (activeId == null || !list.any((r) => r.id == activeId))) {
      activeId = list.first.id;
      await prefs.setString(keyActiveRouterId, activeId);
    }

    await _persistLocalRouters(list, activeId: activeId);
    return list;
  }

  static Future<void> _persistLocalRouters(List<RouterProfile> list, {String? activeId}) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(keyRoutersList, jsonEncode(list.map((r) => r.toJson()).toList()));
    String? effectiveActiveId = activeId ?? prefs.getString(keyActiveRouterId);
    if (list.isNotEmpty && (effectiveActiveId == null || !list.any((r) => r.id == effectiveActiveId))) {
      effectiveActiveId = list.first.id;
    }
    if (effectiveActiveId != null) {
      await prefs.setString(keyActiveRouterId, effectiveActiveId);
      final active = list.where((r) => r.id == effectiveActiveId).firstOrNull;
      if (active != null) {
        if (!isForbiddenIspGateway(active.localIp)) {
          await prefs.setString(keyRouterLocalIp, active.localIp);
        }
        await prefs.setString(keyRouterUsername, active.username);
        await prefs.setString(keyRouterPassword, active.password);
        await prefs.setString(keyRouterTunnelEndpoint, active.tunnelEndpoint ?? '');
      }
    }
    routersNotifier.value = List<RouterProfile>.unmodifiable(list);
    activeRouterIdNotifier.value = effectiveActiveId;
  }

  /// Returns the currently selected active router (or default fallback).
  static Future<RouterProfile> getActiveRouter() async {
    final list = await loadRouters();
    final activeId = activeRouterIdNotifier.value;
    if (list.isNotEmpty) {
      return list.firstWhere((r) => r.id == activeId, orElse: () => list.first);
    }
    final prefs = await SharedPreferences.getInstance();
    return RouterProfile(
      id: 'primary-router',
      name: 'Primary MikroTik',
      localIp: await effectiveRouterTarget(),
      tunnelEndpoint: prefs.getString(keyRouterTunnelEndpoint),
      username: prefs.getString(keyRouterUsername) ?? 'admin',
      password: prefs.getString(keyRouterPassword) ?? '',
      venueId: VenueStateService.instance.currentVenueId,
    );
  }

  /// Adds or updates a MikroTik router on the current account/venue and syncs to cloud + backend.
  static Future<RouterProfile> saveRouter(
    RouterProfile router, {
    bool setActive = false,
    bool syncCloud = true,
  }) async {
    if (isForbiddenIspGateway(router.localIp)) {
      throw ArgumentError('${router.localIp} is a blacklisted upstream ISP gateway.');
    }

    final list = List<RouterProfile>.from(await loadRouters());
    RouterProfile saved = router;

    // Sync with Backend Router table if venueId is available
    final venueId = router.venueId ?? VenueStateService.instance.currentVenueId;
    if (syncCloud && venueId != null && venueId.isNotEmpty) {
      try {
        final isBackendUuid = router.id.contains('-') &&
            !router.id.startsWith('router_') &&
            router.id != 'primary-router';
        Map<String, dynamic> res;
        if (isBackendUuid) {
          res = await WavePassApi.instance.updateRouter(
            router.id,
            name: router.name,
            endpoint: router.effectiveEndpoint,
            connectionMode: router.connectionMode,
            rosVersion: router.rosVersion,
            localIp: router.localIp,
            username: router.username,
            password: router.password,
            tunnelEndpoint: router.tunnelEndpoint,
          );
        } else {
          res = await WavePassApi.instance.createRouter(
            venueId: venueId,
            name: router.name,
            endpoint: router.effectiveEndpoint,
            connectionMode: router.connectionMode,
            rosVersion: router.rosVersion,
            localIp: router.localIp,
            username: router.username,
            password: router.password,
            tunnelEndpoint: router.tunnelEndpoint,
          );
        }
        if (res['id'] != null && res['id'].toString().isNotEmpty) {
          saved = router.copyWith(
            id: res['id'].toString(),
            venueId: venueId,
            status: res['status']?.toString() ?? router.status,
            lastSeen: res['lastSeen']?.toString() ?? DateTime.now().toIso8601String(),
          );
        }
      } catch (e) {
        debugPrint('[RouterDiscoveryService] Backend router sync note: $e');
      }
    }

    final existingIdx = list.indexWhere((r) => r.id == router.id || r.id == saved.id);
    if (existingIdx >= 0) {
      list[existingIdx] = saved;
    } else {
      list.add(saved);
    }

    final activeId = setActive || list.length == 1 ? saved.id : activeRouterIdNotifier.value;
    await _persistLocalRouters(list, activeId: activeId);

    if (syncCloud) {
      UserAppStateService.instance.saveToCloud();
    }
    return saved;
  }

  /// Switches the active MikroTik router and updates legacy preference keys.
  static Future<void> setActiveRouter(String routerId) async {
    final list = await loadRouters();
    if (!list.any((r) => r.id == routerId)) return;
    await _persistLocalRouters(list, activeId: routerId);
    UserAppStateService.instance.saveToCloud();
  }

  /// Removes a MikroTik router from the account locally and on the backend.
  static Future<void> removeRouter(String routerId) async {
    final list = List<RouterProfile>.from(await loadRouters());
    list.removeWhere((r) => r.id == routerId);
    final newActive = list.isNotEmpty ? list.first.id : null;
    await _persistLocalRouters(list, activeId: newActive);

    final isBackendUuid = routerId.contains('-') &&
        !routerId.startsWith('router_') &&
        routerId != 'primary-router';
    if (isBackendUuid) {
      try {
        await WavePassApi.instance.deleteRouter(routerId);
      } catch (e) {
        debugPrint('[RouterDiscoveryService] Backend router delete note: $e');
      }
    }
    UserAppStateService.instance.saveToCloud();
  }

  /// Replaces the local multi-router cache (used during cloud UserAppState rehydration).
  static Future<void> hydrateRoutersFromCloud(
    List<RouterProfile> routers, {
    String? activeRouterId,
  }) async {
    if (routers.isEmpty) return;
    await _persistLocalRouters(routers, activeId: activeRouterId);
  }

  /// Concurrently probes all configured MikroTik routers and returns map of routerId -> status.
  static Future<Map<String, RouterDualConnectionStatus>> probeAllRouters() async {
    final routers = await loadRouters();
    final results = <String, RouterDualConnectionStatus>{};
    if (routers.isEmpty) return results;

    final entries = await Future.wait(routers.map((r) async {
      final status = await checkDualConnection(
        localIp: r.localIp,
        tunnelEndpoint: r.tunnelEndpoint,
        username: r.username,
        password: r.password,
      );
      return MapEntry(r, status);
    }));

    final updated = <RouterProfile>[];
    for (final entry in entries) {
      final r = entry.key;
      final st = entry.value;
      results[r.id] = st;
      updated.add(r.copyWith(
        status: st.isAnyOnline ? 'ONLINE' : 'OFFLINE',
        rosVersion: st.localRouter?.version ?? st.tunnelRouter?.version ?? r.rosVersion,
        lastSeen: st.isAnyOnline ? DateTime.now().toIso8601String() : r.lastSeen,
      ));
    }
    await _persistLocalRouters(updated, activeId: activeRouterIdNotifier.value);
    return results;
  }

  /// Blacklist of common upstream ISP / modem / WAN gateway addresses (e.g. Starlink dish,
  /// fiber ONTs, ADSL/LTE modems) that must NEVER be targeted or saved as the local MikroTik router.
  static const Set<String> blacklistedIspGateways = {
    '192.168.1.1',
    '192.168.0.1',
    '192.168.100.1',
    '10.0.0.1',
  };

  /// Returns true if the host is a known upstream ISP modem/gateway (e.g. Starlink dish at 192.168.1.1).
  static bool isForbiddenIspGateway(String? host) {
    if (host == null) return false;
    var clean = host.trim().toLowerCase();
    for (final prefix in ['http://', 'https://', 'api://']) {
      if (clean.startsWith(prefix)) clean = clean.substring(prefix.length);
    }
    if (clean.contains('/')) clean = clean.split('/').first;
    if (clean.contains(':')) clean = clean.split(':').first;
    return blacklistedIspGateways.contains(clean);
  }

  /// Automatically sanitizes SharedPreferences on startup or discovery.
  /// If keyRouterLocalIp contains a blacklisted ISP gateway, it is removed immediately.
  static Future<void> sanitizeCachedRouterTarget() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final saved = prefs.getString(keyRouterLocalIp);
      if (saved != null && isForbiddenIspGateway(saved)) {
        await prefs.remove(keyRouterLocalIp);
        debugPrint('[RouterDiscoveryService] Sanitized blacklisted ISP gateway ($saved) from cache.');
      }
    } catch (_) {}
  }

  /// Creates an HTTP client configured to accept self-signed certificates on local router hardware.
  static http.Client createRouterClient({Duration timeout = const Duration(seconds: 8)}) {
    if (kIsWeb) return http.Client();
    final ioHttpClient = HttpClient()
      ..badCertificateCallback = ((X509Certificate cert, String host, int port) => true)
      ..connectionTimeout = timeout;
    return IOClient(ioHttpClient);
  }

  /// Discovers the device's local Wi-Fi / LAN IPv4 address.
  static Future<String?> getLocalDeviceIp() async {
    if (kIsWeb) return null;
    try {
      final interfaces = await NetworkInterface.list(
        type: InternetAddressType.IPv4,
        includeLoopback: false,
      );
      for (final iface in interfaces) {
        final name = iface.name.toLowerCase();
        if (name.contains('wlan') || name.contains('wifi') || name.contains('en') || name.contains('eth')) {
          for (final addr in iface.addresses) {
            if (!addr.isLoopback && addr.address.isNotEmpty) {
              return addr.address;
            }
          }
        }
      }
      for (final iface in interfaces) {
        for (final addr in iface.addresses) {
          if (!addr.isLoopback && addr.address.isNotEmpty) {
            return addr.address;
          }
        }
      }
    } catch (_) {}
    return null;
  }

  /// Auto-discovers MikroTik router over local subnet.
  /// Uses default admin credentials (default empty password), without creating extra users.
  static Future<DiscoveredRouter?> discoverLocalRouter({
    String ip = "192.168.88.1",
    String username = "admin",
    String password = "",
  }) async {
    if (isForbiddenIspGateway(ip)) {
      return DiscoveredRouter(
        ip: ip,
        identity: 'Blocked ISP Gateway',
        version: 'N/A',
        cpuLoad: 'N/A',
        uptime: 'N/A',
        totalMemory: 'N/A',
        isReachable: false,
        connectionType: 'LAN',
        errorMessage: '$ip is an upstream ISP modem/dish gateway, not the MikroTik router.',
      );
    }

    // 1. Probe with supplied credentials
    DiscoveredRouter? router = await _probeRouter(ip, username, password, connectionType: "LAN");
    if (router != null && router.isReachable && !router.authFailed && !router.captivePortalIntercepted) {
      return router;
    }

    // If password was non-empty and probe returned authFailed or unreachable, try empty password fallback on same IP
    if (password.isNotEmpty && (router == null || router.authFailed)) {
      final emptyPassRouter = await _probeRouter(ip, username, "", connectionType: "LAN");
      if (emptyPassRouter != null && emptyPassRouter.isReachable && !emptyPassRouter.authFailed) {
        return emptyPassRouter;
      }
    }

    // Return the router with its diagnostic state (even if auth failed, captive portal, or unreachable)
    return router;
  }

  /// Probes any arbitrary HTTP/HTTPS endpoint or IP (LAN or WireGuard/Cloud tunnel).
  static Future<DiscoveredRouter?> probeEndpoint(
    String rawEndpoint, {
    String username = "admin",
    String password = "",
    String connectionType = "Endpoint",
  }) async {
    var normalized = rawEndpoint.trim();
    if (normalized.isEmpty) return null;
    if (isForbiddenIspGateway(normalized)) {
      return DiscoveredRouter(
        ip: normalized,
        identity: 'Blocked ISP Gateway',
        version: 'N/A',
        cpuLoad: 'N/A',
        uptime: 'N/A',
        totalMemory: 'N/A',
        isReachable: false,
        connectionType: connectionType,
        errorMessage: '$normalized is an upstream ISP modem/dish gateway, not the MikroTik router.',
      );
    }

    // Direct Port 8728 RouterOS API endpoint handling
    if (normalized.startsWith('api://') || normalized.contains(':8728')) {
      var clean = normalized;
      if (clean.startsWith('api://')) clean = clean.substring(6);
      if (clean.startsWith('http://')) clean = clean.substring(7);
      if (clean.startsWith('https://')) clean = clean.substring(8);
      int port = 8728;
      if (clean.contains(':')) {
        final parts = clean.split(':');
        clean = parts[0];
        port = int.tryParse(parts[1]) ?? 8728;
      }
      if (clean.contains('/')) clean = clean.split('/').first;

      return await _probeRouterOsApi(
        host: clean,
        port: port,
        username: username,
        password: password,
        connectionType: connectionType == 'Endpoint' ? 'Tunnel (API :$port)' : connectionType,
      );
    }

    final client = createRouterClient(timeout: const Duration(seconds: 8));
    try {
      if (!normalized.startsWith('http://') && !normalized.startsWith('https://')) {
        normalized = 'http://$normalized';
      }
      if (normalized.endsWith('/')) {
        normalized = normalized.substring(0, normalized.length - 1);
      }

      final uri = Uri.parse('$normalized/rest/system/resource');
      final authHeader = 'Basic ${base64Encode(utf8.encode('$username:$password'))}';

      final sw = Stopwatch()..start();
      final response = await client.get(
        uri,
        headers: {
          'Authorization': authHeader,
          'Accept': 'application/json',
        },
      ).timeout(const Duration(seconds: 8));
      sw.stop();

      final rawBody = response.body.trim();

      if (response.statusCode == 200) {
        if (rawBody.startsWith('<') || rawBody.toLowerCase().contains('<!doctype') || rawBody.toLowerCase().contains('<html')) {
          return DiscoveredRouter(
            ip: normalized,
            identity: 'Remote Web Endpoint',
            version: 'N/A',
            cpuLoad: 'N/A',
            uptime: 'N/A',
            totalMemory: 'N/A',
            isReachable: false,
            connectionType: connectionType,
            statusCode: 200,
            errorMessage: 'Cloud tunnel URL returned HTML instead of RouterOS REST API (WireGuard tunnel pending).',
          );
        }

        final dynamic decoded = jsonDecode(response.body);
        final Map<String, dynamic> data = decoded is List
            ? (decoded.isNotEmpty ? Map<String, dynamic>.from(decoded.first as Map) : <String, dynamic>{})
            : Map<String, dynamic>.from(decoded as Map);

        return DiscoveredRouter(
          ip: normalized,
          identity: data['board-name']?.toString() ?? data['platform']?.toString() ?? 'MikroTik Gateway',
          version: data['version']?.toString() ?? 'RouterOS v7',
          cpuLoad: '${data['cpu-load'] ?? 0}%',
          uptime: data['uptime']?.toString() ?? '0m',
          totalMemory: '${((data['total-memory'] ?? 0) / (1024 * 1024)).toStringAsFixed(0)} MB',
          isReachable: true,
          connectionType: connectionType,
          latencyMs: sw.elapsedMilliseconds,
          authFailed: false,
          statusCode: 200,
        );
      } else if (response.statusCode == 401 || response.statusCode == 403) {
        return DiscoveredRouter(
          ip: normalized,
          identity: 'MikroTik Gateway (Auth Failed)',
          version: 'RouterOS v7',
          cpuLoad: 'N/A',
          uptime: 'N/A',
          totalMemory: 'N/A',
          isReachable: true,
          connectionType: connectionType,
          latencyMs: sw.elapsedMilliseconds,
          authFailed: true,
          statusCode: response.statusCode,
          errorMessage: 'Login failed (HTTP ${response.statusCode}): Invalid password for user "$username"',
        );
      } else {
        return DiscoveredRouter(
          ip: normalized,
          identity: 'Tunnel Endpoint',
          version: 'N/A',
          cpuLoad: 'N/A',
          uptime: 'N/A',
          totalMemory: 'N/A',
          isReachable: false,
          connectionType: connectionType,
          statusCode: response.statusCode,
          errorMessage: 'Tunnel endpoint returned HTTP ${response.statusCode}',
        );
      }
    } catch (e) {
      return DiscoveredRouter(
        ip: rawEndpoint,
        identity: 'Tunnel Endpoint',
        version: 'N/A',
        cpuLoad: 'N/A',
        uptime: 'N/A',
        totalMemory: 'N/A',
        isReachable: false,
        connectionType: connectionType,
        errorMessage: 'Tunnel connection failed: $e',
      );
    } finally {
      client.close();
    }
  }

  /// Probes both Local Subnet (LAN Direct) and Remote Cloud/WireGuard Tunnel concurrently.
  static Future<RouterDualConnectionStatus> checkDualConnection({
    String localIp = "192.168.88.1",
    String? tunnelEndpoint,
    String username = "admin",
    String password = "",
  }) async {
    final futures = <Future<dynamic>>[
      discoverLocalRouter(ip: localIp, username: username, password: password),
      if (tunnelEndpoint != null && tunnelEndpoint.trim().isNotEmpty)
        probeEndpoint(tunnelEndpoint, username: username, password: password, connectionType: "Tunnel")
      else
        Future.value(null),
      getLocalDeviceIp(),
    ];

    final results = await Future.wait(futures);
    final localRouter = results[0] as DiscoveredRouter?;
    final tunnelRouter = (results.length > 1 ? results[1] : null) as DiscoveredRouter?;
    final deviceWifiIp = (results.length > 2 ? results[2] : null) as String?;

    final isLocalOnline = localRouter != null && localRouter.isReachable && !localRouter.authFailed && !localRouter.captivePortalIntercepted;
    final isTunnelOnline = tunnelRouter != null && tunnelRouter.isReachable && !tunnelRouter.authFailed;

    String? activeEndpoint;
    String activeMode = 'offline';

    // Prioritize local LAN if available (sub-millisecond latency, no internet reliance)
    if (isLocalOnline) {
      activeEndpoint = localRouter.ip.startsWith('http') ? localRouter.ip : 'http://${localRouter.ip}';
      activeMode = 'local';
    } else if (isTunnelOnline) {
      activeEndpoint = tunnelRouter.ip;
      activeMode = 'tunnel';
    }

    String? latency;
    if (isLocalOnline && localRouter.latencyMs != null) {
      latency = 'LAN: ${localRouter.latencyMs}ms';
    }
    if (isTunnelOnline && tunnelRouter.latencyMs != null) {
      final t = 'Tunnel: ${tunnelRouter.latencyMs}ms';
      latency = latency != null ? '$latency | $t' : t;
    }

    String? error;
    if (localRouter?.captivePortalIntercepted == true) {
      error = localRouter?.errorMessage;
    } else if (localRouter?.authFailed == true) {
      error = localRouter?.errorMessage;
    } else if (!isLocalOnline && localRouter?.errorMessage != null) {
      error = localRouter?.errorMessage;
    } else if (tunnelRouter?.authFailed == true) {
      error = tunnelRouter?.errorMessage;
    } else if (!isTunnelOnline && tunnelRouter?.errorMessage != null) {
      error = tunnelRouter?.errorMessage;
    }

    final localDetail = isLocalOnline
        ? '${localRouter.ip} • ${localRouter.latencyMs ?? 0}ms'
        : (localRouter?.errorMessage ?? 'Local LAN probe failed');

    final tunnelDetail = isTunnelOnline
        ? '${tunnelRouter.ip} • ${tunnelRouter.latencyMs ?? 0}ms'
        : (tunnelRouter?.errorMessage ?? 'Cloud tunnel offline');

    return RouterDualConnectionStatus(
      localRouter: localRouter,
      tunnelRouter: tunnelRouter,
      isLocalOnline: isLocalOnline,
      isTunnelOnline: isTunnelOnline,
      activeEndpoint: activeEndpoint,
      activeMode: activeMode,
      latencySummary: latency,
      errorMessage: error,
      localDiagnosticDetail: localDetail,
      tunnelDiagnosticDetail: tunnelDetail,
      deviceWifiIp: deviceWifiIp,
    );
  }

  /// Probes native MikroTik RouterOS binary API protocol on Port 8728.
  /// Not intercepted by HotSpot captive portals (unlike Port 80 HTTP).
  static Future<DiscoveredRouter?> _probeRouterOsApi({
    required String host,
    int port = 8728,
    required String username,
    required String password,
    String connectionType = 'LAN (API :8728)',
    Duration timeout = const Duration(seconds: 5),
  }) async {
    if (isForbiddenIspGateway(host)) {
      return DiscoveredRouter(
        ip: '$host:$port',
        identity: 'Blocked ISP Gateway',
        version: 'N/A',
        cpuLoad: 'N/A',
        uptime: 'N/A',
        totalMemory: 'N/A',
        isReachable: false,
        connectionType: connectionType,
        errorMessage: '$host is an upstream ISP gateway, not the MikroTik router.',
      );
    }
    final client = MikrotikApiClient(
      host: host,
      port: port,
      timeout: timeout,
    );
    final sw = Stopwatch()..start();
    try {
      final loginSuccess = await client.connectAndLogin(username, password);
      sw.stop();
      if (!loginSuccess) {
        return DiscoveredRouter(
          ip: '$host:$port',
          identity: 'MikroTik Gateway (API :$port)',
          version: 'RouterOS API',
          cpuLoad: 'N/A',
          uptime: 'N/A',
          totalMemory: 'N/A',
          isReachable: true,
          connectionType: connectionType,
          latencyMs: sw.elapsedMilliseconds,
          authFailed: true,
          errorMessage: 'Port $port responded, but authentication failed for user "$username". Check username and password.',
        );
      }

      final resource = await client.getSystemResource();
      final identity = await client.getSystemIdentity();
      final board = (identity != null && identity.isNotEmpty)
          ? identity
          : (resource['board-name'] ?? resource['platform'] ?? 'MikroTik Gateway');
      final version = resource['version'] ?? 'RouterOS API';
      final cpu = resource['cpu-load'] != null ? '${resource['cpu-load']}%' : 'N/A';
      final uptime = resource['uptime'] ?? 'N/A';
      final totalMemBytes = int.tryParse(resource['total-memory'] ?? '');
      final totalMem = totalMemBytes != null ? '${(totalMemBytes / (1024 * 1024)).toStringAsFixed(0)} MB' : 'N/A';

      return DiscoveredRouter(
        ip: '$host:$port',
        identity: board,
        version: version,
        cpuLoad: cpu,
        uptime: uptime,
        totalMemory: totalMem,
        isReachable: true,
        connectionType: connectionType,
        latencyMs: sw.elapsedMilliseconds,
        authFailed: false,
        statusCode: 200,
      );
    } on MikrotikAuthException catch (e) {
      sw.stop();
      return DiscoveredRouter(
        ip: '$host:$port',
        identity: 'MikroTik Gateway (Auth Failed)',
        version: 'RouterOS API',
        cpuLoad: 'N/A',
        uptime: 'N/A',
        totalMemory: 'N/A',
        isReachable: true,
        connectionType: connectionType,
        latencyMs: sw.elapsedMilliseconds,
        authFailed: true,
        errorMessage: 'Login failed on port $port: ${e.message}',
      );
    } on SocketException catch (e) {
      sw.stop();
      return DiscoveredRouter(
        ip: '$host:$port',
        identity: 'Unreachable Gateway',
        version: 'N/A',
        cpuLoad: 'N/A',
        uptime: 'N/A',
        totalMemory: 'N/A',
        isReachable: false,
        connectionType: connectionType,
        errorMessage: 'Port $port socket error: ${e.message}',
      );
    } on TimeoutException {
      sw.stop();
      return DiscoveredRouter(
        ip: '$host:$port',
        identity: 'Unreachable Gateway',
        version: 'N/A',
        cpuLoad: 'N/A',
        uptime: 'N/A',
        totalMemory: 'N/A',
        isReachable: false,
        connectionType: connectionType,
        errorMessage: 'Connection timed out (${timeout.inSeconds}s) to port $port at $host',
      );
    } catch (e) {
      sw.stop();
      return DiscoveredRouter(
        ip: '$host:$port',
        identity: 'Unreachable Gateway',
        version: 'N/A',
        cpuLoad: 'N/A',
        uptime: 'N/A',
        totalMemory: 'N/A',
        isReachable: false,
        connectionType: connectionType,
        errorMessage: 'Port $port probe error: $e',
      );
    } finally {
      await client.close();
    }
  }

  static Future<DiscoveredRouter?> _probeRouter(
    String ip,
    String username,
    String password, {
    String connectionType = 'LAN',
  }) async {
    var cleanHost = ip.trim();
    if (cleanHost.startsWith('api://')) cleanHost = cleanHost.substring(6);
    if (cleanHost.startsWith('http://')) cleanHost = cleanHost.substring(7);
    if (cleanHost.startsWith('https://')) cleanHost = cleanHost.substring(8);
    if (cleanHost.endsWith('/')) cleanHost = cleanHost.substring(0, cleanHost.length - 1);
    if (cleanHost.isEmpty) return null;
    if (isForbiddenIspGateway(cleanHost)) {
      return DiscoveredRouter(
        ip: cleanHost,
        identity: 'Blocked ISP Gateway',
        version: 'N/A',
        cpuLoad: 'N/A',
        uptime: 'N/A',
        totalMemory: 'N/A',
        isReachable: false,
        connectionType: connectionType,
        errorMessage: '$cleanHost is an upstream ISP gateway, not the MikroTik router.',
      );
    }

    // Direct Port 8728 or api scheme handling
    if (cleanHost.contains(':8728') || ip.trim().startsWith('api://')) {
      final hostOnly = cleanHost.contains(':') ? cleanHost.split(':').first : cleanHost;
      final port = cleanHost.contains(':') ? (int.tryParse(cleanHost.split(':').last) ?? 8728) : 8728;
      return await _probeRouterOsApi(
        host: hostOnly,
        port: port,
        username: username,
        password: password,
        connectionType: '$connectionType (API :$port)',
      );
    }

    final hostOnly = cleanHost.contains(':') ? cleanHost.split(':').first : cleanHost;
    final explicitPort = cleanHost.contains(':') ? cleanHost.split(':').last : null;
    final isExplicitHttps = cleanHost.contains(':443') || ip.trim().startsWith('https://');
    // Always permit https fallback when probing http (e.g. when rest-plain is disabled by default on RouterOS v7)
    final schemes = isExplicitHttps ? ['https'] : ['http', 'https'];
    DiscoveredRouter? conclusiveFailureRouter;

    for (final scheme in schemes) {
      final client = createRouterClient(timeout: const Duration(seconds: 6));
      try {
        final targetHost = scheme == 'https'
            ? ((explicitPort != null && explicitPort != '80') ? '$hostOnly:$explicitPort' : hostOnly)
            : cleanHost;
        final uri = Uri.parse("$scheme://$targetHost/rest/system/resource");
        final authHeader = 'Basic ${base64Encode(utf8.encode('$username:$password'))}';

        final sw = Stopwatch()..start();
        final response = await client.get(
          uri,
          headers: {
            'Authorization': authHeader,
            'Accept': 'application/json',
          },
        ).timeout(const Duration(seconds: 6));
        sw.stop();

        final rawBody = response.body.trim();

        // 1. Success (HTTP 200)
        if (response.statusCode == 200) {
          // Check if response is actually HTML (Hotspot captive portal redirect or WebFig)
          if (rawBody.startsWith('<') ||
              rawBody.toLowerCase().contains('<!doctype') ||
              rawBody.toLowerCase().contains('<html')) {
            final isHotspot = rawBody.toLowerCase().contains('hotspot') ||
                rawBody.toLowerCase().contains('login');
            final isWebfig = rawBody.toLowerCase().contains('webfig') ||
                rawBody.toLowerCase().contains('routeros');
            final snippet = rawBody.length > 80 ? rawBody.substring(0, 80).replaceAll('\n', ' ') : rawBody;

            final errorDesc = isHotspot
                ? 'HotSpot Captive Portal intercepted port 80 at $scheme://$targetHost. Your phone is on the router Wi-Fi, but captive portal redirected HTTP to login page. Log in to Wi-Fi HotSpot or set your phone IP as Bypassed in IP > HotSpot > IP Bindings.'
                : (isWebfig
                    ? 'MikroTik WebFig responded on Port 80 at $scheme://$targetHost, but REST API (/rest) returned HTML. Run in MikroTik Terminal: /ip/service/webserver/set rest-plain=yes'
                    : 'Host responded at $scheme://$targetHost on Port 80, but returned HTML instead of RouterOS REST API.');

            return DiscoveredRouter(
              ip: '$scheme://$targetHost',
              identity: isHotspot
                  ? 'MikroTik HotSpot Portal'
                  : (isWebfig ? 'MikroTik WebFig' : 'Web Server (HTML)'),
              version: isHotspot ? 'RouterOS (Captive Portal)' : (isWebfig ? 'RouterOS WebFig' : 'N/A'),
              cpuLoad: 'N/A',
              uptime: 'N/A',
              totalMemory: 'N/A',
              isReachable: isHotspot || isWebfig,
              connectionType: connectionType,
              latencyMs: sw.elapsedMilliseconds,
              authFailed: false,
              statusCode: 200,
              captivePortalIntercepted: isHotspot,
              rawResponseSnippet: snippet,
              errorMessage: errorDesc,
            );
          }

          try {
            final dynamic decoded = jsonDecode(response.body);
            final Map<String, dynamic> data = decoded is List
                ? (decoded.isNotEmpty ? Map<String, dynamic>.from(decoded.first as Map) : <String, dynamic>{})
                : Map<String, dynamic>.from(decoded as Map);

            return DiscoveredRouter(
              ip: '$scheme://$targetHost',
              identity: data['board-name']?.toString() ?? data['platform']?.toString() ?? 'MikroTik Gateway',
              version: data['version']?.toString() ?? 'RouterOS v7',
              cpuLoad: '${data['cpu-load'] ?? 0}%',
              uptime: data['uptime']?.toString() ?? '0m',
              totalMemory: '${((data['total-memory'] ?? 0) / (1024 * 1024)).toStringAsFixed(0)} MB',
              isReachable: true,
              connectionType: connectionType,
              latencyMs: sw.elapsedMilliseconds,
              authFailed: false,
              statusCode: 200,
            );
          } catch (e) {
            return DiscoveredRouter(
              ip: '$scheme://$targetHost',
              identity: 'MikroTik Gateway',
              version: 'RouterOS v7',
              cpuLoad: 'N/A',
              uptime: 'N/A',
              totalMemory: 'N/A',
              isReachable: true,
              connectionType: connectionType,
              latencyMs: sw.elapsedMilliseconds,
              authFailed: false,
              statusCode: 200,
              errorMessage: 'Received HTTP 200 from $scheme://$targetHost on Port 80, but failed to parse JSON: $e',
            );
          }
        } else if (response.statusCode == 401 || response.statusCode == 403) {
          return DiscoveredRouter(
            ip: '$scheme://$targetHost',
            identity: 'MikroTik Gateway (Auth Failed)',
            version: 'RouterOS v7',
            cpuLoad: 'N/A',
            uptime: 'N/A',
            totalMemory: 'N/A',
            isReachable: true,
            connectionType: connectionType,
            latencyMs: sw.elapsedMilliseconds,
            authFailed: true,
            statusCode: response.statusCode,
            errorMessage: 'Login failed (HTTP ${response.statusCode}) on Port 80: Invalid password for user "$username". Check admin password in Router LAN Settings.',
          );
        } else if (response.statusCode == 301 || response.statusCode == 302 || response.statusCode == 307) {
          final loc = response.headers['location'] ?? '';
          return DiscoveredRouter(
            ip: '$scheme://$targetHost',
            identity: 'MikroTik HotSpot (Redirect)',
            version: 'RouterOS (Captive Portal)',
            cpuLoad: 'N/A',
            uptime: 'N/A',
            totalMemory: 'N/A',
            isReachable: true,
            connectionType: connectionType,
            latencyMs: sw.elapsedMilliseconds,
            statusCode: response.statusCode,
            captivePortalIntercepted: true,
            errorMessage: 'HotSpot Captive Portal redirected HTTP to ${loc.isNotEmpty ? loc : "login page"}. Log in to Wi-Fi HotSpot or set phone IP as Bypassed in IP > HotSpot > IP Bindings.',
          );
        } else if (response.statusCode == 404) {
          // Check if system identity or root WebFig is reachable
          try {
            final idRes = await client.get(
              Uri.parse("$scheme://$targetHost/rest/system/identity"),
              headers: {
                'Authorization': authHeader,
                'Accept': 'application/json',
              },
            ).timeout(const Duration(seconds: 3));
            if (idRes.statusCode == 200) {
              final dynamic idDecoded = jsonDecode(idRes.body);
              final name = (idDecoded is Map) ? (idDecoded['name']?.toString() ?? 'MikroTik Gateway') : 'MikroTik Gateway';
              return DiscoveredRouter(
                ip: '$scheme://$targetHost',
                identity: name,
                version: 'RouterOS v7',
                cpuLoad: 'N/A',
                uptime: 'N/A',
                totalMemory: 'N/A',
                isReachable: true,
                connectionType: connectionType,
                latencyMs: sw.elapsedMilliseconds,
                authFailed: false,
                statusCode: 200,
              );
            }
          } catch (_) {}

          bool webfigFound = false;
          try {
            final webfigRes = await client.get(Uri.parse('$scheme://$targetHost/')).timeout(const Duration(seconds: 3));
            if (webfigRes.statusCode == 200 && (webfigRes.body.contains('RouterOS') || webfigRes.body.contains('WebFig'))) {
              webfigFound = true;
            }
          } catch (_) {}

          final failure404 = DiscoveredRouter(
            ip: '$scheme://$targetHost',
            identity: webfigFound ? 'MikroTik WebFig (REST 404)' : 'MikroTik Gateway (REST 404)',
            version: 'RouterOS v7 (REST Disabled)',
            cpuLoad: 'N/A',
            uptime: 'N/A',
            totalMemory: 'N/A',
            isReachable: webfigFound,
            connectionType: connectionType,
            latencyMs: sw.elapsedMilliseconds,
            statusCode: 404,
            errorMessage: 'RouterOS v7 REST API is disabled on Port 80 (HTTP 404). Run in MikroTik Terminal: /ip/service/webserver/set rest-plain=yes',
          );

          conclusiveFailureRouter = failure404;

          // If scheme is HTTP, continue to HTTPS (rest-secure on port 443) before returning failure
          if (scheme == 'http' && schemes.contains('https')) {
            continue;
          }

          return failure404;
        } else {
          return DiscoveredRouter(
            ip: '$scheme://$targetHost',
            identity: 'Gateway (HTTP ${response.statusCode})',
            version: 'N/A',
            cpuLoad: 'N/A',
            uptime: 'N/A',
            totalMemory: 'N/A',
            isReachable: false,
            connectionType: connectionType,
            statusCode: response.statusCode,
            errorMessage: 'Router returned HTTP ${response.statusCode} on Port 80: ${rawBody.length > 80 ? rawBody.substring(0, 80) : rawBody}',
          );
        }
      } catch (e) {
        String msg;
        if (e is TimeoutException) {
          msg = 'Connection timed out (6s) reaching $scheme://$cleanHost on Port 80. Router took too long to reply.';
        } else if (e is SocketException) {
          if (e.osError?.errorCode == 111 || e.message.toLowerCase().contains('connection refused')) {
            msg = 'Connection refused at $cleanHost:80. Port is closed or RouterOS www service is disabled.';
          } else if (e.osError?.errorCode == 101 ||
              e.message.toLowerCase().contains('network is unreachable') ||
              e.message.toLowerCase().contains('no route')) {
            msg = 'Network unreachable to $cleanHost. Verify your phone is connected to the router Wi-Fi.';
          } else {
            msg = 'Network socket error to $cleanHost: ${e.message}';
          }
        } else if (e is HandshakeException) {
          msg = 'TLS/SSL handshake error on $scheme://$cleanHost: ${e.message}';
        } else {
          msg = 'Probe error on $scheme://$cleanHost: $e';
        }

        conclusiveFailureRouter ??= DiscoveredRouter(
          ip: '$scheme://$cleanHost',
          identity: 'Unreachable Gateway',
          version: 'N/A',
          cpuLoad: 'N/A',
          uptime: 'N/A',
          totalMemory: 'N/A',
          isReachable: false,
          connectionType: connectionType,
          errorMessage: msg,
        );
      } finally {
        client.close();
      }
    }

    if (conclusiveFailureRouter != null && (conclusiveFailureRouter.statusCode == 404 || !conclusiveFailureRouter.isReachable)) {
      // If HTTP Port 80 returned 404 (HotSpot captive portal / wproxy interception) and HTTPS failed,
      // probe native RouterOS API on Port 8728 (Micro Voucher / Mikhmon parity).
      try {
        final apiRouter = await _probeRouterOsApi(
          host: hostOnly,
          port: 8728,
          username: username,
          password: password,
          connectionType: '$connectionType (API :8728)',
          timeout: const Duration(seconds: 4),
        );
        if (apiRouter != null && apiRouter.isReachable && !apiRouter.authFailed) {
          return apiRouter;
        } else if (apiRouter != null && apiRouter.authFailed) {
          // If port 8728 is open but password failed, surface the auth failed router
          return apiRouter;
        }
      } catch (_) {}
    }

    return conclusiveFailureRouter;
  }

  /// Computes the appropriate user profile name for a given duration in seconds.
  static String profileForDuration(int seconds) {
    if (seconds <= 1800) return 'profile_30m';
    if (seconds <= 3600) return 'profile_1h';
    if (seconds <= 7200) return 'profile_2h';
    if (seconds <= 10800) return 'profile_3h';
    if (seconds <= 21600) return 'profile_6h';
    if (seconds <= 43200) return 'profile_12h';
    if (seconds <= 86400) return 'profile_1d';
    if (seconds <= 604800) return 'profile_7d';
    return 'profile_30d';
  }

  /// Formats seconds into RouterOS standard time representation (e.g. 30m, 1h, 12h, 1d, 7d).
  static String formatRouterOsDuration(int seconds) {
    if (seconds <= 0) return '0s';
    if (seconds % 86400 == 0) return '${seconds ~/ 86400}d';
    if (seconds % 3600 == 0) return '${seconds ~/ 3600}h';
    if (seconds % 60 == 0) return '${seconds ~/ 60}m';

    final d = seconds ~/ 86400;
    var rem = seconds % 86400;
    final h = rem ~/ 3600;
    rem = rem % 3600;
    final m = rem ~/ 60;
    final s = rem % 60;

    final buf = StringBuffer();
    if (d > 0) buf.write('${d}d');
    if (h > 0) buf.write('${h}h');
    if (m > 0) buf.write('${m}m');
    if (s > 0) buf.write('${s}s');
    return buf.toString();
  }

  /// Normalizes human or database rate limit strings into RouterOS syntax (e.g. 50M/50M, 10M/5M, 512k/512k).
  static String? formatRouterOsRateLimit(String? raw) {
    if (raw == null) return null;
    var trimmed = raw.trim();
    if (trimmed.isEmpty) return null;
    final lower = trimmed.toLowerCase();
    if (lower == 'none' || lower == 'unlimited' || lower == 'null' || lower == '0' || lower == '0m/0m') return null;

    String normalizeToken(String token) {
      var t = token.trim().toLowerCase();
      if (t.endsWith('bps')) t = t.substring(0, t.length - 3).trim();
      if (t.endsWith('b')) t = t.substring(0, t.length - 1).trim();
      if (t.endsWith('m')) {
        final numPart = t.substring(0, t.length - 1).trim();
        return '${numPart.toUpperCase()}M';
      }
      if (t.endsWith('k')) {
        final numPart = t.substring(0, t.length - 1).trim();
        return '${numPart.toLowerCase()}k';
      }
      if (t.endsWith('g')) {
        final numPart = t.substring(0, t.length - 1).trim();
        return '${numPart.toUpperCase()}G';
      }
      final n = double.tryParse(t);
      if (n != null) {
        return n % 1 == 0 ? '${n.toInt()}M' : '${n}M';
      }
      return token.trim();
    }

    if (trimmed.contains('/')) {
      final parts = trimmed.split('/');
      final rx = normalizeToken(parts[0]);
      final tx = normalizeToken(parts[1]);
      return '$rx/$tx';
    }

    final single = normalizeToken(trimmed);
    return single.isNotEmpty ? '$single/$single' : null;
  }

  /// On-login script that:
  /// 1. Evicts active sessions from a DIFFERENT device/MAC when reconnecting with the same voucher,
  ///    while PRESERVING the active session and MAC cookie when the SAME device/MAC returns or reconnects.
  /// 2. Locks single-device vouchers to the redeeming MAC (without bypassed ip-binding, so
  ///    native RouterOS mac-cookie handles silent auto-rejoin while preserving live active sessions,
  ///    rate limits, uptime counters, and accurate voucher status).
  /// 3. Activates a per-voucher wall-clock expiration scheduler on RouterOS hardware upon first login.
  /// 4. Notifies WavePass Cloud (/api/v1/portal/voucher-login) so voucher status & MAC auto-rejoin
  ///    stay synced across reboots and multi-MikroTik setups.
  static const String onLoginScript =
      ':local u "\$user"; :local curMac \$"mac-address"; :local curIp \$address; '
      ':foreach i in=[/ip hotspot active find user=\$u] do={ '
      ':if ([/ip hotspot active get \$i mac-address] != \$curMac) do={ '
      '/ip hotspot active remove \$i; '
      '}; '
      '}; '
      ':local ur [/ip hotspot user find name=\$u]; '
      ':if ([:len \$ur] > 0) do={ '
      ':local uId [:pick \$ur 0]; '
      ':local existingMac [/ip hotspot user get \$uId mac-address]; '
      ':if ([:len \$curMac] > 0 && [:len \$existingMac] = 0) do={ '
      ':do { /ip hotspot user set \$uId mac-address=\$curMac; } on-error={}; '
      '}; '
      ':local lu [/ip hotspot user get \$uId limit-uptime]; '
      ':if ([:len \$lu] = 0 || \$lu = 0s) do={ '
      ':local pr [/ip hotspot user get \$uId profile]; '
      ':if ([:len \$pr] > 0) do={ :set lu [/ip hotspot user profile get [find name=\$pr] session-timeout]; }; '
      '}; '
      ':if ([:len \$lu] > 0 && \$lu != 0s) do={ '
      ':local sn ("exp_" . \$u); '
      ':if ([:len [/system scheduler find name=\$sn]] = 0) do={ '
      '/system scheduler add name=\$sn interval=\$lu on-event=("/ip hotspot active remove [find user=\\"" . \$u . "\\"]; /ip hotspot cookie remove [find user=\\"" . \$u . "\\"]; /ip hotspot user remove [find name=\\"" . \$u . "\\"]; /ip hotspot ip-binding remove [find comment=\\"WP:" . \$u . "\\"]; /system scheduler remove [find name=\\"" . \$sn . "\\"]"); '
      '}; '
      '}; '
      '}; '
      ':do { /tool fetch url=("https://api.nexawavepass.com/api/v1/portal/voucher-login?code=" . \$u . "&mac=" . \$curMac . "&ip=" . \$curIp) mode=https keep-result=no check-certificate=no; } on-error={};';

  /// Periodic 1-minute safety cleanup script that evicts expired uptime sessions,
  /// removes orphan cookies in /ip/hotspot/cookie, and cleans expired vouchers.
  static const String cleanupScriptSource =
      ':foreach a in=[/ip hotspot active find] do={ :local stl [/ip hotspot active get \$a session-time-left]; :if ([:len \$stl] > 0 && \$stl = 0s) do={ /ip hotspot active remove \$a; } }; '
      ':foreach u in=[/ip hotspot user find] do={ :local lup [/ip hotspot user get \$u limit-uptime]; :local upt [/ip hotspot user get \$u uptime]; :if ([:len \$lup] > 0 && \$lup != 0s && \$upt >= \$lup) do={ :local un [/ip hotspot user get \$u name]; /ip hotspot active remove [find user=\$un]; /ip hotspot cookie remove [find user=\$un]; /ip hotspot user remove \$u; /ip hotspot ip-binding remove [find comment=("WP:" . \$un)]; /system scheduler remove [find name=("exp_" . \$un)]; } }; '
      ':foreach c in=[/ip hotspot cookie find] do={ :local cu [/ip hotspot cookie get \$c user]; :if ([:len [/ip hotspot user find name=\$cu]] = 0) do={ /ip hotspot cookie remove \$c; } }; '
      ':foreach b in=[/ip hotspot ip-binding find type=bypassed] do={ :local bc [/ip hotspot ip-binding get \$b comment]; :if ([:len \$bc] > 3 && [:pick \$bc 0 3] = "WP:") do={ :local bu [:pick \$bc 3 [:len \$bc]]; :if ([:len [/ip hotspot user find name=\$bu]] = 0) do={ /ip hotspot ip-binding remove \$b; } } }; '
      '/ip hotspot user remove [find comment~"expired"]';

  /// Builds the 1-minute cloud voucher pull script so vouchers created or bought
  /// remotely from anywhere work automatically on LAN-only MikroTik routers.
  static String buildCloudSyncScript({
    required String venueSlug,
    String? venueId,
    String apiBaseUrl = 'https://api.nexawavepass.com',
  }) {
    final cleanBase = apiBaseUrl.endsWith('/') ? apiBaseUrl.substring(0, apiBaseUrl.length - 1) : apiBaseUrl;
    final cleanSlug = venueSlug.replaceAll(RegExp(r'[^a-zA-Z0-9_-]'), '');
    final cleanVenueId = (venueId ?? '').replaceAll(RegExp(r'[^a-zA-Z0-9_-]'), '');
    final query = cleanVenueId.isNotEmpty
        ? 'venueId=$cleanVenueId&venueSlug=${cleanSlug.isEmpty ? 'flagship' : cleanSlug}'
        : 'venueSlug=${cleanSlug.isEmpty ? 'flagship' : cleanSlug}';
    return ':do { /tool fetch url="$cleanBase/api/v1/portal/router-sync?$query" mode=https dst-path=wp_sync.rsc check-certificate=no; :delay 1s; /import file-name=wp_sync.rsc; /file remove wp_sync.rsc; } on-error={ :log warning "WavePass cloud sync failed" }';
  }

  /// Standard duration-based rate-limit profiles configured on RouterOS with hard timeouts,
  /// idle-timeout=none (no premature disconnect while phone sleeps), and mac-cookie auto-rejoin.
  static List<Map<String, String>> get standardDurationProfiles => [
    {
      'name': 'profile_30m',
      'rate-limit': '10M/5M',
      'shared-users': '2',
      'session-timeout': '30m',
      'keepalive-timeout': '10m',
      'idle-timeout': 'none',
      'status-autorefresh': '1m',
      'add-mac-cookie': 'yes',
      'mac-cookie-timeout': '3d',
      'on-login': onLoginScript,
      'comment': 'WavePass 30m',
    },
    {
      'name': 'profile_1h',
      'rate-limit': '10M/5M',
      'shared-users': '2',
      'session-timeout': '1h',
      'keepalive-timeout': '10m',
      'idle-timeout': 'none',
      'status-autorefresh': '1m',
      'add-mac-cookie': 'yes',
      'mac-cookie-timeout': '3d',
      'on-login': onLoginScript,
      'comment': 'WavePass 1h',
    },
    {
      'name': 'profile_2h',
      'rate-limit': '10M/5M',
      'shared-users': '2',
      'session-timeout': '2h',
      'keepalive-timeout': '10m',
      'idle-timeout': 'none',
      'status-autorefresh': '1m',
      'add-mac-cookie': 'yes',
      'mac-cookie-timeout': '3d',
      'on-login': onLoginScript,
      'comment': 'WavePass 2h',
    },
    {
      'name': 'profile_3h',
      'rate-limit': '15M/5M',
      'shared-users': '2',
      'session-timeout': '3h',
      'keepalive-timeout': '10m',
      'idle-timeout': 'none',
      'status-autorefresh': '1m',
      'add-mac-cookie': 'yes',
      'mac-cookie-timeout': '3d',
      'on-login': onLoginScript,
      'comment': 'WavePass 3h',
    },
    {
      'name': 'profile_6h',
      'rate-limit': '15M/5M',
      'shared-users': '2',
      'session-timeout': '6h',
      'keepalive-timeout': '10m',
      'idle-timeout': 'none',
      'status-autorefresh': '1m',
      'add-mac-cookie': 'yes',
      'mac-cookie-timeout': '3d',
      'on-login': onLoginScript,
      'comment': 'WavePass 6h',
    },
    {
      'name': 'profile_12h',
      'rate-limit': '15M/5M',
      'shared-users': '2',
      'session-timeout': '12h',
      'keepalive-timeout': '10m',
      'idle-timeout': 'none',
      'status-autorefresh': '1m',
      'add-mac-cookie': 'yes',
      'mac-cookie-timeout': '3d',
      'on-login': onLoginScript,
      'comment': 'WavePass 12h',
    },
    {
      'name': 'profile_1d',
      'rate-limit': '20M/10M',
      'shared-users': '2',
      'session-timeout': '1d',
      'keepalive-timeout': '10m',
      'idle-timeout': 'none',
      'status-autorefresh': '1m',
      'add-mac-cookie': 'yes',
      'mac-cookie-timeout': '3d',
      'on-login': onLoginScript,
      'comment': 'WavePass 24h',
    },
    {
      'name': 'profile_7d',
      'rate-limit': '20M/10M',
      'shared-users': '2',
      'session-timeout': '7d',
      'keepalive-timeout': '10m',
      'idle-timeout': 'none',
      'status-autorefresh': '1m',
      'add-mac-cookie': 'yes',
      'mac-cookie-timeout': '3d',
      'on-login': onLoginScript,
      'comment': 'WavePass 7d',
    },
    {
      'name': 'profile_30d',
      'rate-limit': '25M/10M',
      'shared-users': '2',
      'session-timeout': '30d',
      'keepalive-timeout': '10m',
      'idle-timeout': 'none',
      'status-autorefresh': '1m',
      'add-mac-cookie': 'yes',
      'mac-cookie-timeout': '3d',
      'on-login': onLoginScript,
      'comment': 'WavePass 30d',
    },
    {
      'name': 'wp-payment-trial',
      'rate-limit': '2M/2M',
      'shared-users': '2',
      'session-timeout': '2m',
      'keepalive-timeout': '2m',
      'idle-timeout': '1m',
      'status-autorefresh': '1m',
      'transparent-proxy': 'yes',
      'add-mac-cookie': 'yes',
      'mac-cookie-timeout': '3d',
      'on-login': onLoginScript,
      'comment': 'WavePass 2-Minute Payment Trial',
    },
  ];

  /// Synchronously provisions a HotSpot user/voucher directly onto the MikroTik router hardware
  /// via RouterOS REST API (/rest/ip/hotspot/user) or RouterOS binary API on Port 8728.
  /// Works over Local LAN (http://192.168.88.1, 192.168.88.1:8728) or Remote Tunnel.
  static Future<bool> createHotspotUserDirectly({
    required String endpoint,
    String username = "admin",
    String password = "",
    required String code,
    String? pass,
    String profile = "default",
    int? sessionTimeoutSeconds,
    int? limitBytesTotal,
    int? sharedUsers,
    String? macAddress,
    String comment = "wavepass-provisioned",
  }) async {
    var raw = endpoint.trim();
    if (raw.isEmpty) return false;

    // 1. If endpoint is explicit Port 8728 or api scheme, provision directly via native RouterOS API
    if (raw.contains(':8728') || raw.startsWith('api://')) {
      var host = raw;
      if (host.startsWith('api://')) host = host.substring(6);
      if (host.startsWith('http://')) host = host.substring(7);
      if (host.startsWith('https://')) host = host.substring(8);
      int port = 8728;
      if (host.contains(':')) {
        final parts = host.split(':');
        host = parts[0];
        port = int.tryParse(parts[1]) ?? 8728;
      }
      if (host.contains('/')) host = host.split('/').first;

      final client = MikrotikApiClient(host: host, port: port);
      try {
        final ok = await client.connectAndLogin(username, password);
        if (ok) {
          final created = await client.createHotspotUser(
            code: code,
            pass: pass,
            profile: profile,
            sessionTimeoutSeconds: sessionTimeoutSeconds,
            limitBytesTotal: limitBytesTotal,
            sharedUsers: sharedUsers,
            comment: comment,
          );
          if (created && macAddress != null && macAddress.isNotEmpty) {
            await client.addIpBinding(mac: macAddress, type: 'bypassed', comment: 'WP:$code');
          }
          return created;
        }
        return false;
      } catch (e) {
        debugPrint('Port $port API user add error: $e');
        return false;
      } finally {
        await client.close();
      }
    }

    // 2. Otherwise attempt HTTP REST API first
    final client = createRouterClient();
    bool httpSuccess = false;
    var normalized = raw;
    if (!normalized.startsWith('http://') && !normalized.startsWith('https://')) {
      normalized = 'http://$normalized';
    }
    if (normalized.endsWith('/')) {
      normalized = normalized.substring(0, normalized.length - 1);
    }

    final authHeader = 'Basic ${base64Encode(utf8.encode('$username:$password'))}';
    final headers = {
      'Authorization': authHeader,
      'Content-Type': 'application/json',
      'Accept': 'application/json',
    };
    try {
      final uptimeStr = sessionTimeoutSeconds != null && sessionTimeoutSeconds > 0
          ? formatRouterOsDuration(sessionTimeoutSeconds)
          : null;

      final payload = <String, dynamic>{
        'name': code,
        'password': pass ?? code,
        'profile': profile,
        if (uptimeStr != null && uptimeStr.isNotEmpty)
          'limit-uptime': uptimeStr,
        if (limitBytesTotal != null && limitBytesTotal > 0)
          'limit-bytes-total': limitBytesTotal.toString(),
        if (sharedUsers != null && sharedUsers > 0)
          'shared-users': (sharedUsers == 1 ? 2 : sharedUsers).toString(),
        'comment': comment,
      };

      // 2a. Standard RouterOS v7 PUT /rest/ip/hotspot/user
      final putUri = Uri.parse('$normalized/rest/ip/hotspot/user');
      http.Response res;
      try {
        res = await client.put(
          putUri,
          headers: headers,
          body: jsonEncode(payload),
        ).timeout(const Duration(seconds: 5));
      } catch (_) {
        res = http.Response('timeout', 504);
      }

      if (res.statusCode >= 200 && res.statusCode < 300) {
        httpSuccess = true;
      } else if (res.statusCode == 400 || res.statusCode == 409) {
        // If user already exists, find ID and update credentials/limits via PATCH (resetting uptime to 0s)
        try {
          final getUri = Uri.parse('$normalized/rest/ip/hotspot/user?name=$code');
          final getRes = await client.get(getUri, headers: headers).timeout(const Duration(seconds: 4));
          if (getRes.statusCode >= 200 && getRes.statusCode < 300) {
            final dynamic list = jsonDecode(getRes.body);
            if (list is List && list.isNotEmpty) {
              final id = list.first['.id'];
              if (id != null) {
                final patchUri = Uri.parse('$normalized/rest/ip/hotspot/user/$id');
                final patchPayload = Map<String, dynamic>.from(payload);
                patchPayload['uptime'] = '0s'; // Reset spent uptime for re-provisioned pass
                final patchRes = await client.patch(
                  patchUri,
                  headers: headers,
                  body: jsonEncode(patchPayload),
                ).timeout(const Duration(seconds: 4));
                if (patchRes.statusCode >= 200 && patchRes.statusCode < 300) {
                  httpSuccess = true;
                }
              }
            }
          }
        } catch (_) {}

        // If profile was custom and not yet installed, retry with 'default' profile
        if (!httpSuccess && profile != 'default') {
          payload['profile'] = 'default';
          try {
            final retryRes = await client.put(
              putUri,
              headers: headers,
              body: jsonEncode(payload),
            ).timeout(const Duration(seconds: 4));
            if (retryRes.statusCode >= 200 && retryRes.statusCode < 300) {
              httpSuccess = true;
            }
          } catch (_) {}
        }
      } else if (res.statusCode == 404 || res.statusCode == 405) {
        // 2b. Fallback to POST /rest/ip/hotspot/user/add
        final postUri = Uri.parse('$normalized/rest/ip/hotspot/user/add');
        try {
          final postRes = await client.post(
            postUri,
            headers: headers,
            body: jsonEncode(payload),
          ).timeout(const Duration(seconds: 5));
          if (postRes.statusCode >= 200 && postRes.statusCode < 300) {
            httpSuccess = true;
          }
        } catch (_) {}

        // 2c. Fallback to HTTPS /rest/ip/hotspot/user if HTTP returned 404 (rest-secure parity)
        if (!httpSuccess && normalized.startsWith('http://')) {
          var httpsHost = normalized.substring(7);
          if (httpsHost.endsWith(':80')) {
            httpsHost = httpsHost.substring(0, httpsHost.length - 3);
          }
          final httpsPutUri = Uri.parse('https://$httpsHost/rest/ip/hotspot/user');
          try {
            final httpsRes = await client.put(
              httpsPutUri,
              headers: headers,
              body: jsonEncode(payload),
            ).timeout(const Duration(seconds: 5));
            if (httpsRes.statusCode >= 200 && httpsRes.statusCode < 300) {
              httpSuccess = true;
            }
          } catch (_) {}
        }
      }
    } catch (e) {
      debugPrint('Direct router HTTP provisioning error: $e');
    } finally {
      if (httpSuccess && macAddress != null && macAddress.isNotEmpty) {
        try {
          final ipBindingPayload = {
            'mac-address': macAddress.toUpperCase().trim(),
            'type': 'bypassed',
            'comment': 'WP:$code',
          };
          await client.put(
            Uri.parse('$normalized/rest/ip/hotspot/ip-binding'),
            headers: headers,
            body: jsonEncode(ipBindingPayload),
          ).timeout(const Duration(seconds: 3));
        } catch (_) {}
      }
      client.close();
    }

    // 3. Fallback to native RouterOS API on Port 8728 (Micro Voucher parity when HotSpot intercepts Port 80)
    if (!httpSuccess) {
      var host = raw;
      if (host.startsWith('http://')) host = host.substring(7);
      if (host.startsWith('https://')) host = host.substring(8);
      if (host.contains(':')) host = host.split(':').first;
      if (host.contains('/')) host = host.split('/').first;

      final client8728 = MikrotikApiClient(host: host, port: 8728, timeout: const Duration(seconds: 5));
      try {
        final ok = await client8728.connectAndLogin(username, password);
        if (ok) {
          final created = await client8728.createHotspotUser(
            code: code,
            pass: pass,
            profile: profile,
            sessionTimeoutSeconds: sessionTimeoutSeconds,
            limitBytesTotal: limitBytesTotal,
            sharedUsers: sharedUsers,
            comment: comment,
          );
          if (created && macAddress != null && macAddress.isNotEmpty) {
            await client8728.addIpBinding(mac: macAddress, type: 'bypassed', comment: 'WP:$code');
          }
          return created;
        }
      } catch (e) {
        debugPrint('Fallback Port 8728 provisioning error: $e');
      } finally {
        await client8728.close();
      }
    }

    return httpSuccess;
  }

  /// Orchestrates direct router provisioning using cached router credentials & endpoints.
  /// Tries local LAN direct first; if unreachable, falls back to remote tunnel endpoint.
  static Future<Map<String, dynamic>> provisionVoucherDualRoute({
    required String code,
    String? pass,
    String profile = "default",
    int? sessionTimeoutSeconds,
    int? limitBytesTotal,
    int? sharedUsers,
    String? macAddress,
    String? localIp,
    String? tunnelEndpoint,
    String? username,
    String? password,
  }) async {
    final prefs = await SharedPreferences.getInstance();
    final savedIp = prefs.getString(keyRouterLocalIp);
    final rawLocalIp = localIp ?? savedIp ?? '192.168.88.1';
    final effectiveLocalIp = isForbiddenIspGateway(rawLocalIp) ? '192.168.88.1' : rawLocalIp;
    final effectiveTunnel = tunnelEndpoint ?? prefs.getString(keyRouterTunnelEndpoint);
    final effectiveUser = username ?? prefs.getString(keyRouterUsername) ?? 'admin';
    final effectivePass = password ?? prefs.getString(keyRouterPassword) ?? '';

    // 1. Try local LAN direct first
    final localSuccess = await createHotspotUserDirectly(
      endpoint: effectiveLocalIp,
      username: effectiveUser,
      password: effectivePass,
      code: code,
      pass: pass,
      profile: profile,
      sessionTimeoutSeconds: sessionTimeoutSeconds,
      limitBytesTotal: limitBytesTotal,
      sharedUsers: sharedUsers,
      macAddress: macAddress,
    );

    if (localSuccess) {
      return {'success': true, 'mode': 'local', 'endpoint': effectiveLocalIp};
    }

    // 2. Fallback to tunnel endpoint if configured
    if (effectiveTunnel != null && effectiveTunnel.isNotEmpty) {
      final tunnelSuccess = await createHotspotUserDirectly(
        endpoint: effectiveTunnel,
        username: effectiveUser,
        password: effectivePass,
        code: code,
        pass: pass,
        profile: profile,
        sessionTimeoutSeconds: sessionTimeoutSeconds,
        limitBytesTotal: limitBytesTotal,
        sharedUsers: sharedUsers,
        macAddress: macAddress,
      );

      if (tunnelSuccess) {
        return {'success': true, 'mode': 'tunnel', 'endpoint': effectiveTunnel};
      }
    }

    return {
      'success': false,
      'mode': 'failed',
      'endpoint': effectiveLocalIp,
      'error': 'Failed to reach router locally ($effectiveLocalIp) and via tunnel (${effectiveTunnel ?? 'not configured'}).',
    };
  }

  /// Provisions a voucher concurrently across multiple MikroTik routers linked to the account.
  /// Defaults to ALL saved routers if [targetRouters] is omitted.
  static Future<Map<String, dynamic>> provisionVoucherToRouters({
    required String code,
    String? pass,
    String profile = "default",
    int? sessionTimeoutSeconds,
    int? limitBytesTotal,
    int? sharedUsers,
    String? macAddress,
    List<RouterProfile>? targetRouters,
  }) async {
    final routers = (targetRouters != null && targetRouters.isNotEmpty)
        ? targetRouters
        : await loadRouters();

    if (routers.isEmpty) {
      final single = await provisionVoucherDualRoute(
        code: code,
        pass: pass,
        profile: profile,
        sessionTimeoutSeconds: sessionTimeoutSeconds,
        limitBytesTotal: limitBytesTotal,
        sharedUsers: sharedUsers,
        macAddress: macAddress,
      );
      return {
        ...single,
        'succeededCount': single['success'] == true ? 1 : 0,
        'totalCount': 1,
      };
    }

    final results = await Future.wait(routers.map((router) async {
      final res = await provisionVoucherDualRoute(
        code: code,
        pass: pass,
        profile: profile,
        sessionTimeoutSeconds: sessionTimeoutSeconds,
        limitBytesTotal: limitBytesTotal,
        sharedUsers: sharedUsers,
        macAddress: macAddress,
        localIp: router.localIp,
        tunnelEndpoint: router.tunnelEndpoint,
        username: router.username,
        password: router.password,
      );
      return {
        'routerId': router.id,
        'routerName': router.name,
        ...res,
      };
    }));

    final succeeded = results.where((r) => r['success'] == true).toList();
    final firstOk = succeeded.isNotEmpty ? succeeded.first : null;
    return {
      'success': succeeded.isNotEmpty,
      'mode': firstOk?['mode'] ?? 'failed',
      'endpoint': firstOk?['endpoint'] ?? routers.first.localIp,
      'succeededCount': succeeded.length,
      'totalCount': routers.length,
      'results': results,
    };
  }

  /// Reboot router via RouterOS REST API over local subnet or tunnel endpoint
  static Future<bool> rebootRouter({
    String? endpoint,
    String ip = "192.168.88.1",
    String username = "admin",
    String password = "",
  }) async {
    if (endpoint != null && (endpoint.contains(':8728') || endpoint.startsWith('api://'))) {
      var host = endpoint.trim();
      if (host.startsWith('api://')) host = host.substring(6);
      int port = 8728;
      if (host.contains(':')) {
        final parts = host.split(':');
        host = parts[0];
        port = int.tryParse(parts[1]) ?? 8728;
      }
      final api = MikrotikApiClient(host: host, port: port);
      try {
        if (await api.connectAndLogin(username, password)) {
          await api.executeSentence(['/system/reboot']);
          return true;
        }
      } catch (_) {
        return false;
      } finally {
        await api.close();
      }
    }

    final client = createRouterClient();
    try {
      var target = (endpoint != null && endpoint.trim().isNotEmpty) ? endpoint.trim() : 'http://$ip';
      if (!target.startsWith('http://') && !target.startsWith('https://')) {
        target = 'http://$target';
      }
      if (target.endsWith('/')) {
        target = target.substring(0, target.length - 1);
      }

      final uri = Uri.parse("$target/rest/system/reboot");
      final authHeader = 'Basic ${base64Encode(utf8.encode('$username:$password'))}';
      final response = await client.post(
        uri,
        headers: {
          'Authorization': authHeader,
          'Accept': 'application/json',
        },
      ).timeout(const Duration(seconds: 5));
      return response.statusCode == 200 || response.statusCode == 204;
    } catch (_) {
      return false;
    } finally {
      client.close();
    }
  }

  /// Provision via Box Barcode Serial Number
  static Future<bool> provisionWithSerial({
    required String serialNumber,
    required String venueId,
    required String routerName,
    String? localIp,
  }) async {
    try {
      final res = await WavePassApi.instance.createRouter(
        venueId: venueId,
        name: routerName.isNotEmpty ? routerName : 'MikroTik-$serialNumber',
        endpoint: localIp ?? 'http://192.168.88.1',
        connectionMode: 'local',
      );
      return res['id'] != null || res['status'] == 200 || res['status'] == 201;
    } catch (_) {
      return false;
    }
  }

  /// Hardware Execution: Installs the Hotspot profile, DNS captive portal,
  /// rate limits, and walled garden directly on the MikroTik router via RouterOS REST API or native API :8728.
  static Future<Map<String, dynamic>> installHotspotOnRouter({
    required String ip,
    required String username,
    required String password,
    required String slug,
    required String venueName,
    String? tunnelEndpoint,
  }) async {
    var hostOnly = ip.trim();
    if (hostOnly.startsWith('http://')) hostOnly = hostOnly.substring(7);
    if (hostOnly.startsWith('https://')) hostOnly = hostOnly.substring(8);
    if (hostOnly.startsWith('api://')) hostOnly = hostOnly.substring(6);
    int port = 80;
    if (hostOnly.contains(':')) {
      port = int.tryParse(hostOnly.split(':').last) ?? 80;
      hostOnly = hostOnly.split(':').first;
    }
    if (hostOnly.contains('/')) hostOnly = hostOnly.split('/').first;

    if (isForbiddenIspGateway(hostOnly)) {
      return {
        'ok': false,
        'message': '$hostOnly is an upstream ISP modem/dish gateway (e.g. Starlink) and cannot be configured as a MikroTik router.',
      };
    }

    // Unconditionally persist router credentials and endpoints locally and in cloud
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(keyRouterLocalIp, hostOnly);
      await prefs.setString(keyRouterUsername, username);
      await prefs.setString(keyRouterPassword, password);
      if (tunnelEndpoint != null && tunnelEndpoint.isNotEmpty) {
        await prefs.setString(keyRouterTunnelEndpoint, tunnelEndpoint);
      }
      UserAppStateService.instance.saveRouterConfig(
        localIp: hostOnly,
        username: username,
        password: password,
        tunnelEndpoint: tunnelEndpoint,
      );
    } catch (_) {}

    // If explicit Port 8728 or API scheme, configure via native RouterOS API directly
    if (port == 8728 || ip.trim().startsWith('api://') || ip.contains(':8728')) {
      final client8728 = MikrotikApiClient(host: hostOnly, port: 8728, timeout: const Duration(seconds: 6));
      try {
        final ok = await client8728.connectAndLogin(username, password);
        if (ok) {
          final res = await client8728.installHotspotConfig(slug: slug, venueName: venueName, localIp: hostOnly);
          return res;
        }
      } catch (e) {
        debugPrint('Port 8728 hotspot installation error: $e');
      } finally {
        await client8728.close();
      }
    }

    final client = createRouterClient();
    final authHeader = 'Basic ${base64Encode(utf8.encode('$username:$password'))}';
    final headers = {
      'Authorization': authHeader,
      'Content-Type': 'application/json',
      'Accept': 'application/json',
    };

    final results = <String, dynamic>{
      'identity': false,
      'profile': false,
      'walledGarden': false,
      'hotspot': false,
      'userProfiles': false,
      'cleanupScheduler': false,
      'errors': <String>[],
    };

    try {
      // 1. Set System Identity: WavePass-$slug
      try {
        final idUri = Uri.parse("http://$hostOnly:$port/rest/system/identity");
        final idRes = await client.patch(
          idUri,
          headers: headers,
          body: jsonEncode({'name': 'WavePass-$slug'}),
        ).timeout(const Duration(seconds: 4));
        results['identity'] = idRes.statusCode >= 200 && idRes.statusCode < 300;
      } catch (e) {
        (results['errors'] as List<String>).add('Identity: $e');
      }

      // Ensure wp-payment-trial user profile exists BEFORE creating/updating wavepass-profile
      try {
        await client.put(
          Uri.parse("http://$hostOnly:$port/rest/ip/hotspot/user/profile"),
          headers: headers,
          body: jsonEncode({
            'name': 'wp-payment-trial',
            'rate-limit': '2M/2M',
            'shared-users': '2',
            'session-timeout': '2m',
            'keepalive-timeout': '2m',
            'idle-timeout': '1m',
            'status-autorefresh': '1m',
            'transparent-proxy': 'true',
            'add-mac-cookie': 'yes',
            'mac-cookie-timeout': '3d',
            'on-login': onLoginScript,
            'comment': 'WavePass 2-Minute Payment Trial',
          }),
        ).timeout(const Duration(seconds: 3));
      } catch (_) {}

      // 2. Add / Update Hotspot Profile: wavepass-profile
      try {
        final profUri = Uri.parse("http://$hostOnly:$port/rest/ip/hotspot/profile");
        final profRes = await client.put(
          profUri,
          headers: headers,
          body: jsonEncode({
            'name': 'wavepass-profile',
            'dns-name': 'wavepass.local',
            'hotspot-address': hostOnly,
            'login-by': 'mac-cookie,cookie,http-chap,http-pap,trial',
            'http-cookie-lifetime': '3d',
            'trial-user-profile': 'wp-payment-trial',
            'trial-uptime': '2m/24h',
            'html-directory': 'hotspot',
          }),
        ).timeout(const Duration(seconds: 4));
        results['profile'] = profRes.statusCode >= 200 && profRes.statusCode < 300;
      } catch (e) {
        (results['errors'] as List<String>).add('Profile: $e');
      }

      // 3. Add Walled Garden Domains (HTTP & IP/HTTPS)
      try {
        final wgUri = Uri.parse("http://$hostOnly:$port/rest/ip/hotspot/walled-garden");
        final wgIpUri = Uri.parse("http://$hostOnly:$port/rest/ip/hotspot/walled-garden/ip");
        final domains = [
          'nexawavepass.com',
          '*.nexawavepass.com',
          'api.nexawavepass.com',
          '*paystack*',
          '*.paystack.co',
          '*.paystack.com',
          'api.paystack.co',
          'checkout.paystack.com',
          'checkout-v3.paystack.com',
          'standard.paystack.co',
          'assets.paystack.com',
          'js.paystack.co',
          '*.supabase.co',
        ];
        int wgSuccess = 0;
        for (final domain in domains) {
          try {
            final res = await client.put(
              wgUri,
              headers: headers,
              body: jsonEncode({'dst-host': domain, 'comment': 'WavePass Walled Garden'}),
            ).timeout(const Duration(seconds: 3));
            if (res.statusCode >= 200 && res.statusCode < 300) wgSuccess++;
          } catch (_) {}
          try {
            await client.put(
              wgIpUri,
              headers: headers,
              body: jsonEncode({'dst-host': domain, 'action': 'accept', 'comment': 'WavePass Walled Garden IP'}),
            ).timeout(const Duration(seconds: 3));
          } catch (_) {}
        }
        results['walledGarden'] = wgSuccess > 0;
      } catch (e) {
        (results['errors'] as List<String>).add('WalledGarden: $e');
      }

      // 4. Ensure HotSpot Server on wlan1 or default interface with addresses-per-mac=1
      try {
        final hsUri = Uri.parse("http://$hostOnly:$port/rest/ip/hotspot");
        final hsRes = await client.put(
          hsUri,
          headers: headers,
          body: jsonEncode({
            'name': 'wavepass-hotspot',
            'interface': 'wlan1',
            'profile': 'wavepass-profile',
            'addresses-per-mac': '1',
            'disabled': 'false',
          }),
        ).timeout(const Duration(seconds: 4));
        results['hotspot'] = hsRes.statusCode >= 200 && hsRes.statusCode < 300;
      } catch (e) {
        (results['errors'] as List<String>).add('HotSpot: $e');
      }

      // 4b. Configure DHCP server lease time to 1d to avoid IP churn and duplicate host table entries
      try {
        final dhcpUri = Uri.parse("http://$hostOnly:$port/rest/ip/dhcp-server");
        await client.patch(
          dhcpUri,
          headers: headers,
          body: jsonEncode({'lease-time': '1d'}),
        ).timeout(const Duration(seconds: 3));
      } catch (_) {}

      // 5. Configure Standard Rate-Limit User Profiles (with hard session timeouts)
      try {
        final userProfUri = Uri.parse("http://$hostOnly:$port/rest/ip/hotspot/user/profile");
        int tierSuccess = 0;
        for (final tier in standardDurationProfiles) {
          try {
            final tRes = await client.put(
              userProfUri,
              headers: headers,
              body: jsonEncode(tier),
            ).timeout(const Duration(seconds: 3));
            if (tRes.statusCode >= 200 && tRes.statusCode < 300) tierSuccess++;
          } catch (_) {}
        }
        // Enforce shared-users=2, keepalives, on-login, add-mac-cookie, and idle-timeout=none on 'default' profile
        try {
          await client.put(
            userProfUri,
            headers: headers,
            body: jsonEncode({
              'name': 'default',
              'shared-users': '2',
              'keepalive-timeout': '10m',
              'idle-timeout': 'none',
              'status-autorefresh': '1m',
              'add-mac-cookie': 'yes',
              'mac-cookie-timeout': '3d',
              'on-login': onLoginScript,
            }),
          ).timeout(const Duration(seconds: 3));
        } catch (_) {}
        results['userProfiles'] = tierSuccess > 0;
      } catch (e) {
        (results['errors'] as List<String>).add('UserProfiles: $e');
      }

      // 6. Inject Low-RAM Memory Auto-Cleanup Script & 1-Minute Limit Enforcer Scheduler
      try {
        final scriptUri = Uri.parse("http://$hostOnly:$port/rest/system/script");
        final scriptSource = cleanupScriptSource;
        await client.put(
          scriptUri,
          headers: headers,
          body: jsonEncode({
            'name': 'wavepass-cleanup',
            'source': scriptSource,
            'comment': 'WavePass user limit enforcer',
          }),
        ).timeout(const Duration(seconds: 3));

        final schedUri = Uri.parse("http://$hostOnly:$port/rest/system/scheduler");
        final schedRes = await client.put(
          schedUri,
          headers: headers,
          body: jsonEncode({
            'name': 'wavepass-cleanup',
            'interval': '1m',
            'on-event': 'wavepass-cleanup',
            'comment': 'WavePass 1-minute user limit enforcer',
          }),
        ).timeout(const Duration(seconds: 3));
        results['cleanupScheduler'] = schedRes.statusCode >= 200 && schedRes.statusCode < 300;
      } catch (e) {
        (results['errors'] as List<String>).add('CleanupScheduler: $e');
      }

      // 6b. Inject 1-Minute Cloud Voucher Auto-Sync Script & Scheduler (Remote Off-Network Vouchers)
      try {
        final cloudSyncSource = buildCloudSyncScript(venueSlug: slug);
        final scriptUri = Uri.parse("http://$hostOnly:$port/rest/system/script");
        final syncScriptRes = await client.put(
          scriptUri,
          headers: headers,
          body: jsonEncode({
            'name': 'wavepass-cloud-sync',
            'source': cloudSyncSource,
            'comment': 'WavePass remote cloud voucher sync',
          }),
        ).timeout(const Duration(seconds: 3));
        if (syncScriptRes.statusCode >= 400) {
          try {
            final listRes = await client.get(
              Uri.parse("http://$hostOnly:$port/rest/system/script?name=wavepass-cloud-sync"),
              headers: headers,
            ).timeout(const Duration(seconds: 3));
            if (listRes.statusCode >= 200 && listRes.statusCode < 300) {
              final dynamic list = jsonDecode(listRes.body);
              if (list is List && list.isNotEmpty && list.first['.id'] != null) {
                await client.patch(
                  Uri.parse("http://$hostOnly:$port/rest/system/script/${list.first['.id']}"),
                  headers: headers,
                  body: jsonEncode({'source': cloudSyncSource}),
                ).timeout(const Duration(seconds: 3));
              }
            }
          } catch (_) {}
        }

        final schedUri = Uri.parse("http://$hostOnly:$port/rest/system/scheduler");
        final syncSchedRes = await client.put(
          schedUri,
          headers: headers,
          body: jsonEncode({
            'name': 'wavepass-cloud-sync',
            'interval': '1m',
            'on-event': 'wavepass-cloud-sync',
            'comment': 'WavePass 1-minute cloud voucher pull',
          }),
        ).timeout(const Duration(seconds: 3));
        results['cloudSyncScheduler'] = syncSchedRes.statusCode >= 200 && syncSchedRes.statusCode < 300;
      } catch (e) {
        (results['errors'] as List<String>).add('CloudSyncScheduler: $e');
      }

      final anySuccess = results['identity'] == true ||
          results['profile'] == true ||
          results['walledGarden'] == true ||
          results['hotspot'] == true;

      results['success'] = anySuccess;

      // Enforce No Hotspot Sharing (1-device per voucher, client isolation, anti-tethering filter)
      try {
        await enforceNoHotspotSharing(
          endpoint: tunnelEndpoint,
          ip: ip,
          username: username,
          password: password,
        );
      } catch (_) {}

      // If HTTP REST failed or returned 404 (HotSpot wproxy interception), fallback to native Port 8728 API
      if (!anySuccess) {
        final client8728 = MikrotikApiClient(host: hostOnly, port: 8728, timeout: const Duration(seconds: 6));
        try {
          final ok = await client8728.connectAndLogin(username, password);
          if (ok) {
            final apiResults = await client8728.installHotspotConfig(slug: slug, venueName: venueName, localIp: hostOnly);
            if (apiResults['success'] == true) {
              return apiResults;
            }
          }
        } catch (e) {
          debugPrint('Fallback Port 8728 hotspot installation error: $e');
        } finally {
          await client8728.close();
        }
      }

      return results;
    } finally {
      client.close();
    }
  }

  /// Queries live active sessions directly from the MikroTik hardware (/rest/ip/hotspot/active or Port 8728 API).
  static Future<List<Map<String, dynamic>>> fetchActiveHotspotUsers({
    String? endpoint,
    String ip = "192.168.88.1",
    String username = "admin",
    String password = "",
  }) async {
    // 1. Try REST API
    final client = createRouterClient();
    try {
      var target = (endpoint != null && endpoint.trim().isNotEmpty) ? endpoint.trim() : 'http://$ip';
      if (!target.startsWith('http://') && !target.startsWith('https://')) {
        target = 'http://$target';
      }
      if (target.endsWith('/')) {
        target = target.substring(0, target.length - 1);
      }

      final uri = Uri.parse("$target/rest/ip/hotspot/active");
      final authHeader = 'Basic ${base64Encode(utf8.encode('$username:$password'))}';
      final res = await client.get(
        uri,
        headers: {
          'Authorization': authHeader,
          'Accept': 'application/json',
        },
      ).timeout(const Duration(seconds: 4));

      if (res.statusCode == 200) {
        final data = jsonDecode(res.body);
        if (data is List && data.isNotEmpty) {
          return data.map((e) => Map<String, dynamic>.from(e as Map)).toList();
        }
      }
    } catch (_) {
    } finally {
      client.close();
    }

    // 2. Fallback to RouterOS Binary API (Port 8728)
    try {
      var hostOnly = (endpoint != null && endpoint.isNotEmpty) ? endpoint : ip;
      hostOnly = hostOnly.replaceAll('http://', '').replaceAll('https://', '').split(':').first.split('/').first;
      if (hostOnly.isEmpty) hostOnly = ip;

      final client8728 = MikrotikApiClient(host: hostOnly, port: 8728, timeout: const Duration(seconds: 5));
      if (await client8728.connect()) {
        if (await client8728.login(username, password)) {
          final users = await client8728.getHotspotActiveUsers();
          await client8728.disconnect();
          return users.map((u) => Map<String, dynamic>.from(u)).toList();
        }
        await client8728.disconnect();
      }
    } catch (_) {}

    return [];
  }

  /// Disconnects an active hotspot client directly on the physical MikroTik router.
  static Future<bool> disconnectHotspotUser({
    String? endpoint,
    String ip = "192.168.88.1",
    String username = "admin",
    String password = "",
    required String activeIdOrUser,
  }) async {
    bool ok = false;
    final client = createRouterClient();
    try {
      var target = (endpoint != null && endpoint.trim().isNotEmpty) ? endpoint.trim() : 'http://$ip';
      if (!target.startsWith('http://') && !target.startsWith('https://')) {
        target = 'http://$target';
      }
      if (target.endsWith('/')) {
        target = target.substring(0, target.length - 1);
      }

      final uri = Uri.parse("$target/rest/ip/hotspot/active/$activeIdOrUser");
      final authHeader = 'Basic ${base64Encode(utf8.encode('$username:$password'))}';
      final res = await client.delete(
        uri,
        headers: {
          'Authorization': authHeader,
          'Accept': 'application/json',
        },
      ).timeout(const Duration(seconds: 4));
      if (res.statusCode == 200 || res.statusCode == 204) {
        ok = true;
      }
    } catch (_) {
    } finally {
      client.close();
    }

    // Fallback: RouterOS API Port 8728
    try {
      var hostOnly = (endpoint != null && endpoint.isNotEmpty) ? endpoint : ip;
      hostOnly = hostOnly.replaceAll('http://', '').replaceAll('https://', '').split(':').first.split('/').first;
      if (hostOnly.isEmpty) hostOnly = ip;

      final client8728 = MikrotikApiClient(host: hostOnly, port: 8728, timeout: const Duration(seconds: 5));
      if (await client8728.connect()) {
        if (await client8728.login(username, password)) {
          final removed = await client8728.disconnectActiveUser(activeIdOrUser);
          if (removed) ok = true;
        }
        await client8728.disconnect();
      }
    } catch (_) {}

    return ok;
  }

  /// Enforces no hotspot sharing on the router hardware:
  /// - 1 device per voucher (shared-users=1)
  /// - blocks hotspot tethering/repeaters (drops ttl 63, 127)
  /// - wireless client isolation (default-forwarding=no)
  static Future<Map<String, dynamic>> enforceNoHotspotSharing({
    String? endpoint,
    String ip = "192.168.88.1",
    String username = "admin",
    String password = "",
  }) async {
    // 1. Try Port 8728 RouterOS API first
    try {
      var hostOnly = (endpoint != null && endpoint.isNotEmpty) ? endpoint : ip;
      hostOnly = hostOnly.replaceAll('http://', '').replaceAll('https://', '').split(':').first.split('/').first;
      if (hostOnly.isEmpty) hostOnly = ip;

      final client8728 = MikrotikApiClient(host: hostOnly, port: 8728, timeout: const Duration(seconds: 6));
      if (await client8728.connect()) {
        if (await client8728.login(username, password)) {
          final res = await client8728.enforceNoHotspotSharing();
          await client8728.disconnect();
          return res;
        }
        await client8728.disconnect();
      }
    } catch (_) {}

    // 2. Fallback: REST API
    final results = <String, dynamic>{
      'success': false,
      'profiles': false,
      'isolation': false,
      'firewallFilter': false,
    };
    final client = createRouterClient();
    try {
      var target = (endpoint != null && endpoint.trim().isNotEmpty) ? endpoint.trim() : 'http://$ip';
      if (!target.startsWith('http://') && !target.startsWith('https://')) {
        target = 'http://$target';
      }
      if (target.endsWith('/')) {
        target = target.substring(0, target.length - 1);
      }

      final authHeader = 'Basic ${base64Encode(utf8.encode('$username:$password'))}';
      final headers = {
        'Authorization': authHeader,
        'Content-Type': 'application/json',
      };

      // Enforce shared-users=2 with on-login session kick and auto-expiry on all user profiles
      try {
        final profRes = await client.get(
          Uri.parse("$target/rest/ip/hotspot/user/profile"),
          headers: headers,
        ).timeout(const Duration(seconds: 4));
        if (profRes.statusCode == 200) {
          final list = jsonDecode(profRes.body);
          if (list is List) {
            for (final p in list) {
              final id = p['.id'];
              if (id != null) {
                await client.patch(
                  Uri.parse("$target/rest/ip/hotspot/user/profile/$id"),
                  headers: headers,
                  body: jsonEncode({
                    'shared-users': '2',
                    'keepalive-timeout': '10m',
                    'idle-timeout': 'none',
                    'add-mac-cookie': 'yes',
                    'mac-cookie-timeout': '3d',
                    'on-login': onLoginScript,
                  }),
                ).timeout(const Duration(seconds: 2));
              }
            }
            results['profiles'] = true;
          }
        }
      } catch (_) {}

      // Proactively ensure wp-payment-trial profile exists
      try {
        await client.put(
          Uri.parse("$target/rest/ip/hotspot/user/profile"),
          headers: headers,
          body: jsonEncode({
            'name': 'wp-payment-trial',
            'rate-limit': '2M/2M',
            'shared-users': '2',
            'session-timeout': '2m',
            'keepalive-timeout': '2m',
            'idle-timeout': '1m',
            'status-autorefresh': '1m',
            'transparent-proxy': 'true',
            'add-mac-cookie': 'yes',
            'mac-cookie-timeout': '3d',
            'on-login': onLoginScript,
            'comment': 'WavePass 2-Minute Payment Trial',
          }),
        ).timeout(const Duration(seconds: 3));
      } catch (_) {}

      // Hotspot server profiles: login-by with trial support
      try {
        final srvProfRes = await client.get(
          Uri.parse("$target/rest/ip/hotspot/profile"),
          headers: headers,
        ).timeout(const Duration(seconds: 4));
        if (srvProfRes.statusCode == 200) {
          final list = jsonDecode(srvProfRes.body);
          if (list is List) {
            for (final sp in list) {
              final id = sp['.id'];
              if (id != null) {
                await client.patch(
                  Uri.parse("$target/rest/ip/hotspot/profile/$id"),
                  headers: headers,
                  body: jsonEncode({
                    'login-by': 'mac-cookie,cookie,http-chap,http-pap,trial',
                    'http-cookie-lifetime': '3d',
                    'trial-user-profile': 'wp-payment-trial',
                    'trial-uptime': '2m/24h',
                  }),
                ).timeout(const Duration(seconds: 2));
              }
            }
            results['serverProfiles'] = true;
          }
        }
      } catch (_) {}

      // Hotspot server instance: addresses-per-mac=1
      try {
        final hsRes = await client.get(
          Uri.parse("$target/rest/ip/hotspot"),
          headers: headers,
        ).timeout(const Duration(seconds: 4));
        if (hsRes.statusCode == 200) {
          final list = jsonDecode(hsRes.body);
          if (list is List) {
            for (final hs in list) {
              final id = hs['.id'];
              if (id != null) {
                await client.patch(
                  Uri.parse("$target/rest/ip/hotspot/$id"),
                  headers: headers,
                  body: jsonEncode({
                    'addresses-per-mac': '1',
                  }),
                ).timeout(const Duration(seconds: 2));
              }
            }
          }
        }
      } catch (_) {}

      // DHCP server lease time: 1d (prevents IP churn and duplicate host table entries)
      try {
        final dhcpRes = await client.get(
          Uri.parse("$target/rest/ip/dhcp-server"),
          headers: headers,
        ).timeout(const Duration(seconds: 4));
        if (dhcpRes.statusCode == 200) {
          final list = jsonDecode(dhcpRes.body);
          if (list is List) {
            for (final ds in list) {
              final id = ds['.id'];
              if (id != null) {
                await client.patch(
                  Uri.parse("$target/rest/ip/dhcp-server/$id"),
                  headers: headers,
                  body: jsonEncode({
                    'lease-time': '1d',
                  }),
                ).timeout(const Duration(seconds: 2));
              }
            }
          }
        }
      } catch (_) {}

      // Wireless client isolation
      try {
        final wlanRes = await client.get(
          Uri.parse("$target/rest/interface/wireless"),
          headers: headers,
        ).timeout(const Duration(seconds: 4));
        if (wlanRes.statusCode == 200) {
          final list = jsonDecode(wlanRes.body);
          if (list is List) {
            for (final w in list) {
              final id = w['.id'];
              if (id != null) {
                await client.patch(
                  Uri.parse("$target/rest/interface/wireless/$id"),
                  headers: headers,
                  body: jsonEncode({'default-forwarding': 'false'}),
                ).timeout(const Duration(seconds: 2));
              }
            }
            results['isolation'] = true;
          }
        }
      } catch (_) {}

      // Disable FastTrack connection rules because FastTrack bypasses mangle and filter rules
      try {
        final ftRes = await client.get(
          Uri.parse("$target/rest/ip/firewall/filter?action=fasttrack-connection"),
          headers: headers,
        ).timeout(const Duration(seconds: 3));
        if (ftRes.statusCode == 200) {
          final list = jsonDecode(ftRes.body);
          if (list is List) {
            for (final ft in list) {
              final id = ft['.id'];
              if (id != null) {
                await client.patch(
                  Uri.parse("$target/rest/ip/firewall/filter/$id"),
                  headers: headers,
                  body: jsonEncode({'disabled': 'true'}),
                ).timeout(const Duration(seconds: 2));
              }
            }
          }
        }
      } catch (_) {}

      // WAN-Safe Mangle: Change TTL to 1 for HotSpot client subnets only (never match WAN / Starlink 192.168.1.1)
      try {
        final mangleRes = await client.get(
          Uri.parse("$target/rest/ip/firewall/mangle"),
          headers: headers,
        ).timeout(const Duration(seconds: 4));
        if (mangleRes.statusCode == 200) {
          final list = jsonDecode(mangleRes.body);
          if (list is List) {
            for (final m in list) {
              final comment = m['comment']?.toString() ?? '';
              if (comment.contains('WavePass Anti-Tethering')) {
                final id = m['.id'];
                if (id != null) {
                  await client.delete(
                    Uri.parse("$target/rest/ip/firewall/mangle/$id"),
                    headers: headers,
                  ).timeout(const Duration(seconds: 2));
                }
              }
            }
          }
        }

        // Scope strictly to local HotSpot client subnets to avoid Starlink WAN (192.168.1.1)
        final subnets = ['192.168.88.0/24', '10.5.50.0/24', '172.16.10.0/24'];
        for (final subnet in subnets) {
          await client.put(
            Uri.parse("$target/rest/ip/firewall/mangle"),
            headers: headers,
            body: jsonEncode({
              'chain': 'postrouting',
              'dst-address': subnet,
              'action': 'change-ttl',
              'new-ttl': 'set:1',
              'passthrough': 'true',
              'comment': 'WavePass Anti-Tethering: set TTL=1 for $subnet (blocks iOS, Windows, Android, Linux sharing)',
            }),
          ).timeout(const Duration(seconds: 3));
        }
        results['mangleTtl'] = true;
      } catch (_) {}

      // Block IPv6 bypass across RouterOS (HotSpot only controls IPv4; Linux automatically shares IPv6 if active)
      try {
        await client.patch(
          Uri.parse("$target/rest/ipv6/settings"),
          headers: headers,
          body: jsonEncode({'disable-ipv6': 'true'}),
        ).timeout(const Duration(seconds: 2));
      } catch (_) {}
      try {
        await client.put(
          Uri.parse("$target/rest/ipv6/firewall/raw"),
          headers: headers,
          body: jsonEncode({
            'chain': 'prerouting',
            'action': 'drop',
            'comment': 'WavePass Anti-Sharing: Block IPv6 bypass',
          }),
        ).timeout(const Duration(seconds: 2));
      } catch (_) {}
      try {
        await client.put(
          Uri.parse("$target/rest/ipv6/firewall/filter"),
          headers: headers,
          body: jsonEncode({
            'chain': 'forward',
            'action': 'drop',
            'comment': 'WavePass Anti-Sharing: Block IPv6 hotspot bypass',
          }),
        ).timeout(const Duration(seconds: 2));
      } catch (_) {}

      // Clean up legacy Anti-Tethering filter drop rules that dropped forwarded WAN/Starlink packets
      try {
        final filterRes = await client.get(
          Uri.parse("$target/rest/ip/firewall/filter"),
          headers: headers,
        ).timeout(const Duration(seconds: 4));
        if (filterRes.statusCode == 200) {
          final list = jsonDecode(filterRes.body);
          if (list is List) {
            for (final f in list) {
              final comment = f['comment']?.toString() ?? '';
              if (comment.contains('WavePass Anti-Tethering')) {
                final id = f['.id'];
                if (id != null) {
                  await client.delete(
                    Uri.parse("$target/rest/ip/firewall/filter/$id"),
                    headers: headers,
                  ).timeout(const Duration(seconds: 2));
                }
              }
            }
          }
        }
        results['firewallFilter'] = true;
      } catch (_) {}

      results['success'] = results['profiles'] == true ||
          results['serverProfiles'] == true ||
          results['isolation'] == true ||
          results['mangleTtl'] == true ||
          results['firewallFilter'] == true;
    } catch (_) {
    } finally {
      client.close();
    }

    return results;
  }

  /// Updates the router admin password both on the hardware (if reachable) and locally in SharedPreferences.
  static Future<Map<String, dynamic>> updateRouterAdminPassword({
    required String newPassword,
    String? currentPassword,
    String? ip,
    String? username,
    String? endpoint,
  }) async {
    final prefs = await SharedPreferences.getInstance();
    final savedIp = prefs.getString(keyRouterLocalIp);
    final rawIp = (ip != null && ip.isNotEmpty) ? ip : (savedIp ?? '192.168.88.1');
    final effectiveIp = isForbiddenIspGateway(rawIp) ? '192.168.88.1' : rawIp;
    final effectiveUser = (username != null && username.isNotEmpty) ? username : (prefs.getString(keyRouterUsername) ?? 'admin');
    final effectivePass = (currentPassword != null) ? currentPassword : (prefs.getString(keyRouterPassword) ?? '');
    final effectiveEndpoint = endpoint ?? prefs.getString(keyRouterTunnelEndpoint);

    bool hardwareUpdated = false;
    String? hardwareError;

    // 1. Try updating via Port 8728 API
    try {
      var hostOnly = (effectiveEndpoint != null && effectiveEndpoint.isNotEmpty) ? effectiveEndpoint : effectiveIp;
      hostOnly = hostOnly.replaceAll('http://', '').replaceAll('https://', '').split(':').first.split('/').first;
      if (hostOnly.isEmpty) hostOnly = effectiveIp;

      final client8728 = MikrotikApiClient(host: hostOnly, port: 8728, timeout: const Duration(seconds: 4));
      if (await client8728.connect()) {
        if (await client8728.login(effectiveUser, effectivePass)) {
          hardwareUpdated = await client8728.updateUserPassword(username: effectiveUser, newPassword: newPassword);
        }
        await client8728.disconnect();
      }
    } catch (e) {
      hardwareError = e.toString();
    }

    // 2. Try REST API if 8728 didn't succeed
    if (!hardwareUpdated) {
      final client = createRouterClient();
      try {
        var target = (effectiveEndpoint != null && effectiveEndpoint.trim().isNotEmpty) ? effectiveEndpoint.trim() : 'http://$effectiveIp';
        if (!target.startsWith('http://') && !target.startsWith('https://')) target = 'http://$target';
        if (target.endsWith('/')) target = target.substring(0, target.length - 1);

        final authHeader = 'Basic ${base64Encode(utf8.encode('$effectiveUser:$effectivePass'))}';
        final headers = {'Authorization': authHeader, 'Content-Type': 'application/json'};

        final userRes = await client.get(
          Uri.parse('$target/rest/user?name=$effectiveUser'),
          headers: headers,
        ).timeout(const Duration(seconds: 4));

        if (userRes.statusCode == 200) {
          final list = jsonDecode(userRes.body);
          if (list is List && list.isNotEmpty) {
            final id = list.first['.id'];
            if (id != null) {
              final patchRes = await client.patch(
                Uri.parse('$target/rest/user/$id'),
                headers: headers,
                body: jsonEncode({'password': newPassword}),
              ).timeout(const Duration(seconds: 3));
              if (patchRes.statusCode >= 200 && patchRes.statusCode < 300) {
                hardwareUpdated = true;
              }
            }
          }
        }
      } catch (e) {
        hardwareError ??= e.toString();
      } finally {
        client.close();
      }
    }

    // 3. Always save locally to SharedPreferences and sync to cloud
    await prefs.setString(keyRouterPassword, newPassword);
    await prefs.setString(keyRouterUsername, effectiveUser);
    final finalIp = !isForbiddenIspGateway(effectiveIp) ? effectiveIp : '192.168.88.1';
    await prefs.setString(keyRouterLocalIp, finalIp);
    UserAppStateService.instance.saveRouterConfig(
      localIp: finalIp,
      username: effectiveUser,
      password: newPassword,
      tunnelEndpoint: effectiveEndpoint,
    );

    return {
      'ok': true,
      'hardwareUpdated': hardwareUpdated,
      'hardwareError': hardwareError,
    };
  }

  /// Native Dart FTP client to upload files directly to MikroTik router on port 21.
  /// Standard FTP protocol (RFC 959) using passive mode (PASV) and STOR command.
  static Future<bool> _uploadViaFtp({
    required String host,
    required String username,
    required String password,
    required String remotePath,
    required String content,
  }) async {
    Socket? ctrl;
    Socket? data;
    try {
      ctrl = await Socket.connect(host, 21, timeout: const Duration(seconds: 4));
      final stream = ctrl.cast<List<int>>().transform(utf8.decoder).transform(const LineSplitter()).asBroadcastStream();

      Future<String> waitForCodes(List<String> codePrefixes, [Duration timeout = const Duration(seconds: 5)]) {
        final c = Completer<String>();
        final sub = stream.listen((line) {
          if (codePrefixes.any((prefix) => line.startsWith(prefix))) {
            if (!c.isCompleted) c.complete(line);
          }
        });
        return c.future.timeout(timeout, onTimeout: () {
          sub.cancel();
          throw TimeoutException('Timed out waiting for FTP codes $codePrefixes');
        }).whenComplete(() => sub.cancel());
      }

      await waitForCodes(['220']);

      ctrl.write('USER $username\r\n');
      await ctrl.flush();
      await waitForCodes(['331', '230']);

      if (password.isNotEmpty) {
        ctrl.write('PASS $password\r\n');
        await ctrl.flush();
        await waitForCodes(['230']);
      }

      ctrl.write('TYPE I\r\n');
      await ctrl.flush();
      await waitForCodes(['200']);

      ctrl.write('PASV\r\n');
      await ctrl.flush();
      final pasvLine = await waitForCodes(['227']);

      final pasvMatch = RegExp(r'\((\d+),(\d+),(\d+),(\d+),(\d+),(\d+)\)').firstMatch(pasvLine);
      if (pasvMatch == null) throw Exception('Invalid PASV response: $pasvLine');

      final h1 = pasvMatch.group(1)!;
      final h2 = pasvMatch.group(2)!;
      final h3 = pasvMatch.group(3)!;
      final h4 = pasvMatch.group(4)!;
      final pasvIp = '$h1.$h2.$h3.$h4';

      final p1 = int.parse(pasvMatch.group(5)!);
      final p2 = int.parse(pasvMatch.group(6)!);
      final dataPort = (p1 * 256) + p2;

      final connectHost = (pasvIp != '0.0.0.0' && !pasvIp.startsWith('127.')) ? pasvIp : host;
      data = await Socket.connect(connectHost, dataPort, timeout: const Duration(seconds: 4));

      ctrl.write('STOR $remotePath\r\n');
      await ctrl.flush();
      await waitForCodes(['150', '125']);

      data.add(utf8.encode(content));
      await data.flush();
      await data.close();

      await waitForCodes(['226', '250'], const Duration(seconds: 12));

      try {
        ctrl.write('QUIT\r\n');
        await ctrl.flush();
      } catch (_) {}

      return true;
    } catch (e) {
      debugPrint('[FTP Upload] $remotePath failed: $e');
      return false;
    } finally {
      try { await data?.close(); } catch (_) {}
      try { await ctrl?.close(); } catch (_) {}
    }
  }

  /// Uploads captive portal files (login.html, status.html, logout.html) directly to MikroTik router.
  /// Uses native FTP (port 21) first (fastest and standard for RouterOS), with REST API fallback.
  /// Supports both standard `hotspot/` and `flash/hotspot/` directory layouts.
  static Future<Map<String, bool>> uploadPortalFiles({
    required String ip,
    required String username,
    required String password,
    required Map<String, String> files,
    String? endpoint,
  }) async {
    final results = <String, bool>{};
    var cleanHost = (endpoint != null && endpoint.trim().isNotEmpty) ? endpoint.trim() : ip.trim();
    cleanHost = cleanHost.replaceAll('http://', '').replaceAll('https://', '').split(':').first.split('/').first;
    if (cleanHost.isEmpty) cleanHost = ip.trim();

    // If endpoint is a cloud tunnel, FTP must connect via direct local LAN IP
    final ftpHost = (cleanHost.contains('.') && !cleanHost.contains('nexawavepass.com'))
        ? cleanHost
        : ip.trim().isNotEmpty
            ? ip.trim()
            : '192.168.88.1';

    var target = (endpoint != null && endpoint.trim().isNotEmpty) ? endpoint.trim() : ip.trim();
    if (!target.startsWith('http://') && !target.startsWith('https://')) {
      target = 'http://$target';
    }
    if (target.endsWith('/')) {
      target = target.substring(0, target.length - 1);
    }

    final client = createRouterClient();
    final authHeader = 'Basic ${base64Encode(utf8.encode('$username:$password'))}';

    // 0. Proactively ensure FTP service is enabled on MikroTik (in case it is disabled by default)
    try {
      await client.patch(
        Uri.parse('$target/rest/ip/service/ftp'),
        headers: {
          'Authorization': authHeader,
          'Content-Type': 'application/json',
        },
        body: jsonEncode({'disabled': 'false'}),
      ).timeout(const Duration(seconds: 2));
    } catch (_) {}

    // Proactively configure hotspot profile to accept HTTP-PAP alongside HTTP-CHAP and trial so plain, MD5, and trial logins work
    try {
      // Ensure wp-payment-trial profile exists first
      await client.put(
        Uri.parse('$target/rest/ip/hotspot/user/profile'),
        headers: {
          'Authorization': authHeader,
          'Content-Type': 'application/json',
        },
        body: jsonEncode({
          'name': 'wp-payment-trial',
          'rate-limit': '2M/2M',
          'shared-users': '2',
          'session-timeout': '2m',
          'keepalive-timeout': '2m',
          'idle-timeout': '1m',
          'status-autorefresh': '1m',
          'transparent-proxy': 'true',
          'add-mac-cookie': 'yes',
          'mac-cookie-timeout': '3d',
          'on-login': onLoginScript,
          'comment': 'WavePass 2-Minute Payment Trial',
        }),
      ).timeout(const Duration(seconds: 2));

      await client.patch(
        Uri.parse('$target/rest/ip/hotspot/profile/wavepass-profile'),
        headers: {
          'Authorization': authHeader,
          'Content-Type': 'application/json',
        },
        body: jsonEncode({
          'login-by': 'mac-cookie,cookie,http-chap,http-pap,trial',
          'http-cookie-lifetime': '3d',
          'trial-user-profile': 'wp-payment-trial',
          'trial-uptime': '2m/24h',
        }),
      ).timeout(const Duration(seconds: 2));

      try {
        await client.patch(
          Uri.parse('$target/rest/ip/hotspot/wavepass-hotspot'),
          headers: {
            'Authorization': authHeader,
            'Content-Type': 'application/json',
          },
          body: jsonEncode({
            'addresses-per-mac': '1',
          }),
        ).timeout(const Duration(seconds: 2));
      } catch (_) {}

      try {
        await client.patch(
          Uri.parse('$target/rest/ip/dhcp-server'),
          headers: {
            'Authorization': authHeader,
            'Content-Type': 'application/json',
          },
          body: jsonEncode({
            'lease-time': '1d',
          }),
        ).timeout(const Duration(seconds: 2));
      } catch (_) {}
    } catch (_) {}

    try {
      final api = MikrotikApiClient(host: ftpHost);
      if (await api.connectAndLogin(username, password)) {
        try {
          final svcs = await api.executeSentence(['/ip/service/print', '?name=ftp']);
          for (final s in svcs) {
            if (s['.id'] != null) {
              await api.executeSentence(['/ip/service/set', '=.id=${s['.id']}', '=disabled=no']);
            }
          }
        } catch (_) {}
        try {
          await api.executeSentence([
            '/ip/hotspot/user/profile/add',
            '=name=wp-payment-trial',
            '=rate-limit=2M/2M',
            '=shared-users=2',
            '=session-timeout=2m',
            '=keepalive-timeout=2m',
            '=idle-timeout=1m',
            '=status-autorefresh=1m',
            '=transparent-proxy=yes',
            '=add-mac-cookie=yes',
            '=mac-cookie-timeout=3d',
            '=on-login=$onLoginScript',
            '=comment=WavePass 2-Minute Payment Trial',
          ]);
        } catch (_) {}
        try {
          final profiles = await api.executeSentence(['/ip/hotspot/profile/print']);
          for (final p in profiles) {
            if (p['.id'] != null) {
              await api.executeSentence([
                '/ip/hotspot/profile/set',
                '=.id=${p['.id']}',
                '=login-by=mac-cookie,cookie,http-chap,http-pap,trial',
                '=http-cookie-lifetime=3d',
                '=trial-user-profile=wp-payment-trial',
                '=trial-uptime=2m/24h',
              ]);
            }
          }
        } catch (_) {}
        try {
          final servers = await api.executeSentence(['/ip/hotspot/print']);
          for (final hs in servers) {
            if (hs['.id'] != null) {
              await api.executeSentence([
                '/ip/hotspot/set',
                '=.id=${hs['.id']}',
                '=addresses-per-mac=1',
              ]);
            }
          }
        } catch (_) {}
        try {
          final dhcps = await api.executeSentence(['/ip/dhcp-server/print']);
          for (final ds in dhcps) {
            if (ds['.id'] != null) {
              await api.executeSentence([
                '/ip/dhcp-server/set',
                '=.id=${ds['.id']}',
                '=lease-time=1d',
              ]);
            }
          }
        } catch (_) {}
        await api.close();
      }
    } catch (_) {}

    for (final entry in files.entries) {
      final fileName = entry.key;
      final content = entry.value;
      bool success = false;

      // 1. Primary Method: Native FTP Upload on Port 21 (Industry Standard for MikroTik)
      for (final folder in ['hotspot', 'flash/hotspot']) {
        if (success) break;
        try {
          success = await _uploadViaFtp(
            host: ftpHost,
            username: username,
            password: password,
            remotePath: '$folder/$fileName',
            content: content,
          );
        } catch (_) {}
      }

      // 2. Secondary Method: REST API Fallback
      if (!success) {
        for (final folder in ['hotspot', 'flash/hotspot']) {
          if (success) break;
          try {
            final uri = Uri.parse('$target/rest/file/$folder/$fileName');
            final res = await client.put(
              uri,
              headers: {
                'Authorization': authHeader,
                'Content-Type': 'text/html; charset=utf-8',
              },
              body: content,
            ).timeout(const Duration(seconds: 4));
            if (res.statusCode >= 200 && res.statusCode < 300) {
              success = true;
            }
          } catch (_) {}

          if (!success) {
            try {
              final uri = Uri.parse('$target/rest/file');
              final res = await client.post(
                uri,
                headers: {
                  'Authorization': authHeader,
                  'Content-Type': 'application/json',
                },
                body: jsonEncode({
                  'name': '$folder/$fileName',
                  'contents': content,
                }),
              ).timeout(const Duration(seconds: 4));
              if (res.statusCode >= 200 && res.statusCode < 300) {
                success = true;
              }
            } catch (_) {}
          }
        }
      }

      results[fileName] = success;
    }
    client.close();
    return results;
  }

  /// Validates that a target host is actually a reachable MikroTik before it
  /// is trusted for provisioning/monitoring. Prevents stale entries (e.g. an
  /// ISP gateway at 192.168.1.1) from silently poisoning all router ops.
  /// Returns {ok, identity, via, message}.
  static Future<Map<String, dynamic>> validateRouterTarget({
    required String ip,
    required String username,
    required String password,
  }) async {
    var host = ip.trim();
    for (final prefix in ['http://', 'https://', 'api://']) {
      if (host.startsWith(prefix)) host = host.substring(prefix.length);
    }
    if (host.contains('/')) host = host.split('/').first;
    if (host.contains(':')) host = host.split(':').first;
    if (host.isEmpty) {
      return {'ok': false, 'message': 'Empty router address'};
    }
    if (isForbiddenIspGateway(host)) {
      return {
        'ok': false,
        'message': '$host is a reserved upstream ISP/modem gateway (e.g. Starlink dish) and cannot be used as the MikroTik router.',
      };
    }

    // 1. Native RouterOS API (:8728) with identity proof.
    try {
      final api = MikrotikApiClient(host: host, port: 8728, timeout: const Duration(seconds: 5));
      if (await api.connectAndLogin(username, password)) {
        try {
          final res = await api.getSystemResource();
          final board = (res['board-name'] ?? res['platform'] ?? '').toString().trim();
          if (board.isNotEmpty) {
            return {'ok': true, 'identity': board, 'via': 'api-8728', 'host': host};
          }
        } finally {}
      }
    } catch (_) {}

    // 2. REST identity probe as fallback.
    try {
      final creds = base64Encode(utf8.encode('$username:$password'));
      final res = await http.get(
        Uri.parse('http://$host/rest/system/resource'),
        headers: {'Authorization': 'Basic $creds', 'Accept': 'application/json'},
      ).timeout(const Duration(seconds: 5));
      if (res.statusCode == 200 && !res.body.trim().startsWith('<')) {
        final dynamic decoded = jsonDecode(res.body);
        final Map<String, dynamic> data = decoded is List
            ? (decoded.isNotEmpty ? Map<String, dynamic>.from(decoded.first as Map) : <String, dynamic>{})
            : Map<String, dynamic>.from(decoded as Map);
        final board = (data['board-name'] ?? data['platform'] ?? '').toString().trim();
        if (board.isNotEmpty) {
          return {'ok': true, 'identity': board, 'via': 'rest-80', 'host': host};
        }
      }
      if (res.statusCode == 401 || res.statusCode == 403) {
        return {'ok': false, 'message': 'Reachable but credentials rejected — update username/password'};
      }
    } catch (_) {}

    return {'ok': false, 'message': 'No MikroTik found at $host — check the address and Wi-Fi'};
  }

  /// Clears any saved router target so all router ops fall back to 192.168.88.1.
  static Future<void> resetRouterTarget() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(keyRouterLocalIp);
      await prefs.remove(keyRouterTunnelEndpoint);
    } catch (_) {}
  }

  /// Effective router target currently in use (saved value or default).
  static Future<String> effectiveRouterTarget() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final saved = prefs.getString(keyRouterLocalIp);
      if (saved != null) {
        if (isForbiddenIspGateway(saved)) {
          await prefs.remove(keyRouterLocalIp);
          return '192.168.88.1';
        }
        return saved;
      }
      return '192.168.88.1';
    } catch (_) {
      return '192.168.88.1';
    }
  }
}
