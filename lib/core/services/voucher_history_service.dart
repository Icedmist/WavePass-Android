import 'dart:async';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'mikrotik_api_client.dart';
import 'notification_service.dart';
import 'router_discovery_service.dart';
import 'supabase_service.dart';
import 'system_admin_service.dart';
import 'venue_state_service.dart';
import 'wavepass_api.dart';
import '../utils/sha256_util.dart';

class VoucherRecord {
  final String code;
  String? password;
  final String planTitle;
  final String price;
  final int durationSeconds;
  final DateTime createdAt;
  DateTime? expiresAt;
  String status; // 'unused', 'in_use', 'expired'
  bool sold;
  bool provisioned;
  bool isOnline;
  String? directMode;
  DateTime? usedAt;
  String? mac;
  String? ip;
  String? uptime;
  int? bytesIn;
  int? bytesOut;
  String? source; // 'local', 'router', 'supabase'
  String? routerName;

  VoucherRecord({
    required this.code,
    this.password,
    required this.planTitle,
    required this.price,
    required this.durationSeconds,
    required this.createdAt,
    this.expiresAt,
    this.status = 'unused',
    this.sold = false,
    this.provisioned = true,
    this.isOnline = false,
    this.directMode,
    this.usedAt,
    this.mac,
    this.ip,
    this.uptime,
    this.bytesIn,
    this.bytesOut,
    this.source,
    this.routerName,
  });

  String get effectivePassword => (password != null && password!.isNotEmpty) ? password! : code;
  bool get isDualCredential => password != null && password!.isNotEmpty && password != code;

  String get dataTransferredFormatted {
    final totalBytes = (bytesIn ?? 0) + (bytesOut ?? 0);
    if (totalBytes <= 0) return '0 KB';
    if (totalBytes < 1024 * 1024) {
      return '${(totalBytes / 1024).toStringAsFixed(1)} KB';
    }
    if (totalBytes < 1024 * 1024 * 1024) {
      return '${(totalBytes / (1024 * 1024)).toStringAsFixed(1)} MB';
    }
    return '${(totalBytes / (1024 * 1024 * 1024)).toStringAsFixed(2)} GB';
  }

  /// Formats a duration in months, days, or clock time (never raw multi-day hours).
  /// - >= 30 days: `1 month`, `1 month 5 days`, `2 months`
  /// - 1..29 days: `7 days` (or `6 days 23:45` when [includeClock] is true and sub-day time remains)
  /// - < 1 day: `HH:MM:SS` for >= 1 hour (e.g. `02:00:00`), `Xm Ys` / `Xm` for < 1 hour, `Xs` for < 1 min
  static String formatLifecycleDuration(Duration duration, {bool includeClock = true}) {
    final totalSec = duration.inSeconds;
    if (totalSec <= 0) return '0s';

    const secPerDay = 86400;
    const secPerMonth = 30 * secPerDay;

    final months = totalSec ~/ secPerMonth;
    final afterMonths = totalSec % secPerMonth;
    final days = afterMonths ~/ secPerDay;
    final afterDays = afterMonths % secPerDay;
    final hours = afterDays ~/ 3600;
    final mins = (afterDays % 3600) ~/ 60;
    final secs = afterDays % 60;

    String two(int n) => n.toString().padLeft(2, '0');

    if (months > 0) {
      final monthLabel = months == 1 ? '1 month' : '$months months';
      if (days > 0) {
        final dayLabel = days == 1 ? '1 day' : '$days days';
        return '$monthLabel $dayLabel';
      }
      return monthLabel;
    }

    if (days > 0) {
      final dayLabel = days == 1 ? '1 day' : '$days days';
      if (includeClock && (hours > 0 || mins > 0)) {
        return '$dayLabel ${two(hours)}:${two(mins)}';
      }
      return dayLabel;
    }

    if (hours > 0) {
      return '${two(hours)}:${two(mins)}:${two(secs)}';
    }
    if (mins > 0) {
      return (includeClock && secs > 0) ? '${mins}m ${two(secs)}s' : '${mins}m';
    }
    return '${secs}s';
  }

  /// Total configured life of this voucher pass in months, days, or time (never raw hours).
  String get passLifeFormatted =>
      formatLifecycleDuration(Duration(seconds: durationSeconds), includeClock: false);

  String get uptimeFormatted {
    if (uptime != null && uptime!.isNotEmpty && uptime != '0s') return uptime!;
    if (usedAt == null) return '0s';
    final elapsed = DateTime.now().difference(usedAt!).inSeconds;
    if (elapsed <= 0) return '0s';
    return formatLifecycleDuration(Duration(seconds: elapsed));
  }

  Duration? get remainingTime {
    final eff = effectiveStatus;
    if (eff == 'expired') return Duration.zero;
    if (eff == 'in_use') {
      if (usedAt != null) {
        final rem = Duration(seconds: durationSeconds) - DateTime.now().difference(usedAt!);
        return rem.isNegative ? Duration.zero : rem;
      }
      if (expiresAt != null) {
        final rem = expiresAt!.difference(DateTime.now());
        if (rem.isNegative) return Duration.zero;
        final cap = Duration(seconds: durationSeconds);
        return rem > cap ? cap : rem;
      }
      return Duration(seconds: durationSeconds);
    }
    if (eff == 'unused' && expiresAt != null) {
      final rem = expiresAt!.difference(DateTime.now());
      return rem.isNegative ? Duration.zero : rem;
    }
    return null;
  }

  String get remainingTimeFormatted {
    final rem = remainingTime;
    if (rem == null) return '';
    if (rem.inSeconds <= 0) return 'Expired';
    return formatLifecycleDuration(rem);
  }

  bool get isExpired {
    final s = status.toLowerCase().trim();
    if (s == 'expired' || s == 'consumed' || s == 'revoked') return true;
    if (expiresAt != null && DateTime.now().isAfter(expiresAt!)) {
      return true;
    }
    if (usedAt != null) {
      final elapsed = DateTime.now().difference(usedAt!).inSeconds;
      return elapsed >= durationSeconds;
    }
    return false;
  }

  String get effectiveStatus {
    if (isExpired) return 'expired';
    final s = status.toLowerCase().trim();
    if (s == 'in_use' || s == 'active' || s == 'redeemed' || usedAt != null) return 'in_use';
    return 'unused';
  }

  int get remainingSeconds {
    if (status == 'expired' || isExpired) return 0;
    if (usedAt == null) return durationSeconds;
    final elapsed = DateTime.now().difference(usedAt!).inSeconds;
    final rem = durationSeconds - elapsed;
    return rem > 0 ? rem : 0;
  }

  Map<String, dynamic> toJson() => {
        'code': code,
        'password': password,
        'planTitle': planTitle,
        'price': price,
        'durationSeconds': durationSeconds,
        'createdAt': createdAt.toIso8601String(),
        'expiresAt': expiresAt?.toIso8601String(),
        'status': isExpired ? 'expired' : status,
        'sold': sold,
        'provisioned': provisioned,
        'isOnline': isOnline,
        'directMode': directMode,
        'usedAt': usedAt?.toIso8601String(),
        'mac': mac,
        'ip': ip,
        'uptime': uptime,
        'bytesIn': bytesIn,
        'bytesOut': bytesOut,
        'source': source,
        'routerName': routerName,
      };

  factory VoucherRecord.fromJson(Map<String, dynamic> json) {
    final expStr = json['expiresAt']?.toString();
    final exp = expStr != null ? DateTime.tryParse(expStr) : null;
    final rawStatus = json['status']?.toString() ?? 'unused';
    final isStale = exp != null && DateTime.now().isAfter(exp);

    return VoucherRecord(
      code: json['code']?.toString() ?? '',
      password: json['password']?.toString(),
      planTitle: json['planTitle']?.toString() ?? 'Pass',
      price: json['price']?.toString() ?? '₦0',
      durationSeconds: (json['durationSeconds'] as num?)?.toInt() ?? 3600,
      createdAt: json['createdAt'] != null
          ? DateTime.tryParse(json['createdAt'].toString()) ?? DateTime.now()
          : DateTime.now(),
      expiresAt: exp,
      status: isStale ? 'expired' : rawStatus,
      sold: json['sold'] == true,
      provisioned: json['provisioned'] == null ? true : json['provisioned'] == true,
      isOnline: json['isOnline'] == true,
      directMode: json['directMode']?.toString(),
      usedAt: json['usedAt'] != null ? DateTime.tryParse(json['usedAt'].toString()) : null,
      mac: json['mac']?.toString(),
      ip: json['ip']?.toString(),
      uptime: json['uptime']?.toString(),
      bytesIn: (json['bytesIn'] as num?)?.toInt(),
      bytesOut: (json['bytesOut'] as num?)?.toInt(),
      source: json['source']?.toString(),
      routerName: json['routerName']?.toString(),
    );
  }
}

/// Service to store voucher sales history, monitor real-time lifecycle on router,
/// trigger in-app/device notifications, and periodically clean up expired vouchers.
class VoucherHistoryService {
  VoucherHistoryService._();
  static final VoucherHistoryService instance = VoucherHistoryService._();

  static const String _keyHistory = 'wavepass_voucher_history_v1';
  Timer? _monitorTimer;
  bool _isChecking = false;

  /// Starts periodic monitoring of voucher lifecycle on hardware (every 20 seconds)
  void startMonitoring([BuildContext? context]) {
    _monitorTimer?.cancel();
    _monitorTimer = Timer.periodic(const Duration(seconds: 20), (_) {
      checkVoucherLifecycle(context);
    });
    // Immediate first check
    checkVoucherLifecycle(context);
  }

  void stopMonitoring() {
    _monitorTimer?.cancel();
    _monitorTimer = null;
  }

  Timer? _periodicSyncTimer;

  /// Starts persistent background synchronization and hardware reconciliation.
  /// Runs periodically across the entire application lifecycle, sweeping active users,
  /// expiring exhausted vouchers, purging hardware accounts and orphan IP bindings.
  void startPeriodicSync({Duration interval = const Duration(minutes: 2)}) {
    if (_periodicSyncTimer?.isActive == true) return;
    _periodicSyncTimer = Timer.periodic(interval, (_) async {
      try {
        await checkVoucherLifecycle();
        await purgeExpiredVouchers();
      } catch (_) {}
    });
    // Trigger initial background check
    checkVoucherLifecycle();
  }

  void stopPeriodicSync() {
    _periodicSyncTimer?.cancel();
    _periodicSyncTimer = null;
  }

  /// Wipes the local cached voucher history and stops monitoring timers
  Future<void> clearCache() async {
    try {
      stopMonitoring();
      stopPeriodicSync();
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(_keyHistory);
    } catch (_) {}
  }

  /// Records a newly generated / sold voucher into history
  Future<void> recordVoucher({
    required String code,
    String? password,
    required String planTitle,
    required String price,
    required int durationSeconds,
    DateTime? expiresAt,
    String? directMode,
    String? source,
    bool sold = false,
    bool provisioned = true,
  }) async {
    try {
      final history = await getHistory();
      // Avoid duplicate entries
      history.removeWhere((v) => v.code.toUpperCase() == code.toUpperCase());

      final isPastExpiry = expiresAt != null && DateTime.now().isAfter(expiresAt);

      final record = VoucherRecord(
        code: code,
        password: password,
        planTitle: planTitle,
        price: price,
        durationSeconds: durationSeconds,
        createdAt: DateTime.now(),
        expiresAt: expiresAt,
        status: isPastExpiry ? 'expired' : 'unused',
        sold: sold,
        provisioned: provisioned,
        directMode: directMode,
        source: source ?? 'local',
      );

      history.insert(0, record);

      // Keep recent 500 vouchers
      if (history.length > 500) {
        history.removeRange(500, history.length);
      }

      await _saveHistory(history);

      // Asynchronously ensure voucher is persisted into Supabase database
      _persistVoucherToCloud(
        code: code,
        password: password,
        planTitle: planTitle,
        durationSeconds: durationSeconds,
        expiresAt: expiresAt,
        directMode: directMode,
        source: source,
        sold: sold,
      );
    } catch (e) {
      debugPrint('Error recording voucher history: $e');
    }
  }

  Future<void> _persistVoucherToCloud({
    required String code,
    String? password,
    required String planTitle,
    required int durationSeconds,
    DateTime? expiresAt,
    String? directMode,
    String? source,
    bool sold = false,
  }) async {
    try {
      if (!SupabaseService.isInitialized) return;
      final vid = VenueStateService.instance.currentVenueId;
      if (vid == null || vid.isEmpty) return;

      // Find or match plan
      String? pId;
      final plans = VenueStateService.instance.plansNotifier.value;
      for (final p in plans) {
        if ((p['name']?.toString().toLowerCase() == planTitle.toLowerCase()) ||
            (p['title']?.toString().toLowerCase() == planTitle.toLowerCase()) ||
            ((p['durationSeconds'] as num?)?.toInt() == durationSeconds)) {
          pId = p['id']?.toString();
          break;
        }
      }
      pId ??= (plans.isNotEmpty ? plans.first['id']?.toString() : null);
      if (pId == null || pId.isEmpty) return;

      final norm = code.trim().toUpperCase().replaceAll(' ', '');
      final codeHash = Sha256Util.hash(norm);

      await SupabaseService.instance.client.from('Voucher').upsert({
        'venueId': vid,
        'planId': pId,
        'codeHash': codeHash,
        'displayCodeEnc': norm,
        'password': password ?? norm,
        'sold': sold,
        if (sold) 'soldAt': DateTime.now().toIso8601String(),
        'source': source ?? 'pos',
        // ignore: use_null_aware_elements
        if (directMode != null) 'directMode': directMode,
        'status': 'GENERATED',
        'issuedAt': DateTime.now().toIso8601String(),
        // ignore: use_null_aware_elements
        if (expiresAt != null) 'expiresAt': expiresAt.toIso8601String(),
      }, onConflict: 'codeHash', ignoreDuplicates: true);
    } catch (e) {
      debugPrint('[VoucherHistoryService] Cloud voucher sync note: $e');
    }
  }
  /// Patches the provisioned flag in place (retry flows) without resetting
  /// timestamps or status.
  Future<bool> updateProvisioned(String code, bool provisioned, {String? directMode}) async {
    try {
      final history = await getHistory();
      final idx = history.indexWhere((v) => v.code.toUpperCase() == code.toUpperCase());
      if (idx < 0) return false;
      history[idx].provisioned = provisioned;
      if (directMode != null) history[idx].directMode = directMode;
      await _saveHistory(history);
      return true;
    } catch (e) {
      debugPrint('Error updating voucher provisioned flag: $e');
      return false;
    }
  }

  /// Toggles the sold marker staff use to distinguish handed-out passes.
  Future<bool> markSold(String code, bool sold) async {
    try {
      final history = await getHistory();
      final idx = history.indexWhere((v) => v.code.toUpperCase() == code.toUpperCase());
      if (idx < 0) return false;
      history[idx].sold = sold;
      await _saveHistory(history);

      // Persist sold state to Supabase
      if (SupabaseService.isInitialized) {
        final vid = VenueStateService.instance.currentVenueId;
        final norm = code.trim().toUpperCase().replaceAll(' ', '');
        if (vid != null) {
          SupabaseService.instance.client.from('Voucher').update({
            'sold': sold,
            'soldAt': sold ? DateTime.now().toIso8601String() : null,
          }).eq('venueId', vid).eq('displayCodeEnc', norm).catchError((_) => {});
        }
      }
      return true;
    } catch (e) {
      debugPrint('Error marking voucher sold: $e');
      return false;
    }
  }

  @visibleForTesting
  MikrotikApiClient? mockClient;

  /// Connects to a specific [RouterProfile] using local LAN first, then tunnel fallback.
  Future<MikrotikApiClient?> _connectToProfile(RouterProfile router) async {
    Future<MikrotikApiClient?> tryHost(String raw) async {
      try {
        var host = raw.trim();
        if (host.isEmpty || RouterDiscoveryService.isForbiddenIspGateway(host)) return null;
        int port = 8728;
        if (host.startsWith('api://')) host = host.substring(6);
        if (host.startsWith('http://')) host = host.substring(7);
        if (host.startsWith('https://')) host = host.substring(8);
        if (host.contains(':')) {
          final p = host.split(':');
          host = p[0];
          port = int.tryParse(p[1]) ?? 8728;
        }
        if (host.contains('/')) host = host.split('/').first;
        if (host.isEmpty) return null;
        final client = MikrotikApiClient(host: host, port: port, timeout: const Duration(seconds: 4));
        if (await client.connectAndLogin(router.username, router.password)) {
          return client;
        }
        await client.close();
      } catch (_) {}
      return null;
    }

    final local = await tryHost(router.localIp);
    if (local != null) return local;
    if (router.tunnelEndpoint != null && router.tunnelEndpoint!.trim().isNotEmpty) {
      return tryHost(router.tunnelEndpoint!);
    }
    return null;
  }

  /// Connects concurrently to ALL configured MikroTik routers on the account.
  /// Respects [mockClient] in unit tests.
  Future<List<MapEntry<RouterProfile, MikrotikApiClient>>> _getConnectedClients() async {
    if (mockClient != null) {
      return [
        MapEntry(
          const RouterProfile(id: 'mock', name: 'Mock Router', localIp: '192.168.88.1'),
          mockClient!,
        ),
      ];
    }

    final routers = await RouterDiscoveryService.loadRouters();
    final List<RouterProfile> targets = routers.isNotEmpty
        ? routers
        : [await RouterDiscoveryService.getActiveRouter()];

    final connected = <MapEntry<RouterProfile, MikrotikApiClient>>[];
    final results = await Future.wait(targets.map((r) async {
      final c = await _connectToProfile(r);
      return c != null ? MapEntry(r, c) : null;
    }));
    for (final entry in results) {
      if (entry != null) connected.add(entry);
    }
    return connected;
  }

  /// Pushes voucher status changes (ACTIVE/in_use, EXPIRED, MAC/IP/usedAt) back to the
  /// cloud backend so multi-device views and `wavepass-cloud-sync` stay consistent
  /// and expired passes are never resurrected onto routers.
  Future<void> _syncRecordsToCloud(String? venueId, List<VoucherRecord> changed) async {
    if (venueId == null || venueId.isEmpty || changed.isEmpty) return;
    try {
      final payload = changed.map((r) {
        final eff = r.effectiveStatus;
        final cloudStatus = eff == 'expired'
            ? 'EXPIRED'
            : (eff == 'in_use' ? 'ACTIVE' : 'ISSUED');
        return <String, dynamic>{
          'code': r.code,
          if (r.password != null && r.password!.isNotEmpty) 'password': r.password,
          'planTitle': r.planTitle,
          'durationSeconds': r.durationSeconds,
          'status': cloudStatus,
          'sold': r.sold,
          if (r.source != null) 'source': r.source,
          if (r.usedAt != null) 'usedAt': r.usedAt!.toIso8601String(),
          if (r.expiresAt != null) 'expiresAt': r.expiresAt!.toIso8601String(),
          if (r.mac != null && r.mac!.isNotEmpty && r.mac != '—') 'mac': r.mac,
          if (r.ip != null && r.ip!.isNotEmpty && r.ip != '—') 'ip': r.ip,
        };
      }).toList();
      await WavePassApi.instance
          .syncVouchers(venueId: venueId, vouchers: payload)
          .timeout(const Duration(seconds: 8));
    } catch (e) {
      debugPrint('[VoucherHistoryService] Cloud status sync note: $e');
    }
  }

  Future<List<VoucherRecord>> _getLocalHistory() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_keyHistory);
      if (raw == null || raw.isEmpty || raw == '[]') return [];
      final List decoded = jsonDecode(raw);
      return decoded.map((item) => VoucherRecord.fromJson(Map<String, dynamic>.from(item))).toList();
    } catch (e) {
      return [];
    }
  }

  /// Retrieves all recorded vouchers from local cache, rehydrating from cloud if empty.
  Future<List<VoucherRecord>> getHistory() async {
    try {
      final local = await _getLocalHistory();
      if (local.isNotEmpty) return local;

      // Rehydrate from cloud if local cache is empty (app reinstall or fresh login)
      if (SupabaseService.isInitialized) {
        final cloud = await fetchFullVoucherActivity();
        if (cloud.isNotEmpty) return cloud;
      }
      return [];
    } catch (e) {
      debugPrint('Error loading voucher history: $e');
      return [];
    }
  }

  /// Fetches comprehensive voucher activity by consolidating:
  /// 1. Local device sales & batch vouchers history
  /// 2. Live router hardware user accounts & active sessions
  /// 3. Supabase cloud vouchers and session records
  Future<List<VoucherRecord>> fetchFullVoucherActivity([BuildContext? context]) async {
    final localList = await _getLocalHistory();
    final Map<String, VoucherRecord> consolidated = {
      for (final v in localList) v.code.toUpperCase(): v,
    };

    final currentVenue = VenueStateService.instance.currentVenue;
    final venueId = currentVenue?['id']?.toString() ?? VenueStateService.instance.currentVenueId;
    final prefs = await SharedPreferences.getInstance();
    final currentEmail = (SupabaseService.instance.currentUser?.email ?? prefs.getString('sb-user-email') ?? '').toLowerCase().trim();
    final isSuperAdmin = (currentEmail == SupabaseService.superAdminEmail)
        ? true
        : await SystemAdminService.instance.isSystemAdmin();

    // 1. Query ALL connected MikroTik routers on this account via MikrotikApiClient
    final List<VoucherRecord> cloudSyncBatch = [];
    if (currentVenue != null || isSuperAdmin) {
      try {
        final clients = await _getConnectedClients();
        if (clients.isNotEmpty) {
          final now = DateTime.now();
          final Set<String> seenActiveKeys = {};
          final Set<String> seenHotspotUserKeys = {};

          for (final entry in clients) {
            final routerProfile = entry.key;
            final client = entry.value;
            try {
              final activeUsers = await client.getHotspotActiveUsers();
              final hotspotUsers = await client.getHotspotUsers();

              final Map<String, Map<String, String>> activeMap = {};
              for (final a in activeUsers) {
                final u = a['user']?.toString().toUpperCase();
                if (u != null && u.isNotEmpty) {
                  activeMap[u] = a;
                  seenActiveKeys.add(u);
                }
              }

              for (final hu in hotspotUsers) {
                final name = hu['name']?.toString();
                if (name == null || name.isEmpty || name.toLowerCase() == 'admin') continue;

                final key = name.toUpperCase();
                seenHotspotUserKeys.add(key);
                final password = hu['password']?.toString() ?? name;
                final uptimeStr = hu['uptime']?.toString() ?? '0s';
                final limitUptimeStr = hu['limit-uptime']?.toString() ?? '';
                final bytesIn = int.tryParse(hu['bytes-in']?.toString() ?? '0') ?? 0;
                final bytesOut = int.tryParse(hu['bytes-out']?.toString() ?? '0') ?? 0;
                final uptimeSec = parseRouterOsUptimeSeconds(uptimeStr);
                final limitSec = parseRouterOsUptimeSeconds(limitUptimeStr);

                final isActive = activeMap.containsKey(key);
                final activeData = activeMap[key];
                final activeUptimeStr = activeData?['uptime']?.toString() ?? uptimeStr;
                final activeUptimeSec = parseRouterOsUptimeSeconds(activeUptimeStr);
                final effectiveUptimeSec = activeUptimeSec > uptimeSec ? activeUptimeSec : uptimeSec;

                String status = 'unused';
                if (limitSec > 0 && effectiveUptimeSec >= limitSec) {
                  status = 'expired';
                } else if (isActive || effectiveUptimeSec > 0) {
                  status = 'in_use';
                }

                final mac = activeData?['mac-address']?.toString() ?? hu['mac-address']?.toString();
                final ip = activeData?['address']?.toString() ?? hu['address']?.toString();

                if (consolidated.containsKey(key)) {
                  final existing = consolidated[key]!;
                  final prevStatus = existing.effectiveStatus;
                  if (isActive) {
                    existing.isOnline = true;
                    existing.routerName = routerProfile.name;
                  }
                  // Do NOT resurrect already expired vouchers on router reboot
                  if (status == 'expired' || existing.isExpired) {
                    existing.status = 'expired';
                    existing.isOnline = false;
                  } else if (status == 'in_use') {
                    existing.status = 'in_use';
                    existing.usedAt ??= now.subtract(Duration(seconds: effectiveUptimeSec));
                    final sessionExp = existing.usedAt!.add(Duration(seconds: existing.durationSeconds));
                    if (existing.expiresAt == null || existing.expiresAt!.isAfter(sessionExp)) {
                      existing.expiresAt = sessionExp;
                    }
                  }
                  if (mac != null && mac.isNotEmpty && mac != '—') existing.mac = mac;
                  if (ip != null && ip.isNotEmpty && ip != '—') existing.ip = ip;
                  if (effectiveUptimeSec > 0 || existing.uptime == null) {
                    existing.uptime = activeUptimeStr;
                  }
                  if (bytesIn > 0) existing.bytesIn = bytesIn;
                  if (bytesOut > 0) existing.bytesOut = bytesOut;
                  if (existing.password == null || existing.password!.isEmpty) {
                    existing.password = password;
                  }
                  if (existing.effectiveStatus != prevStatus) {
                    cloudSyncBatch.add(existing);
                  }
                } else {
                  final usedAt = (status == 'in_use' || status == 'expired')
                      ? now.subtract(Duration(seconds: effectiveUptimeSec))
                      : null;
                  final durSec = limitSec > 0 ? limitSec : 3600;
                  consolidated[key] = VoucherRecord(
                    code: name,
                    password: password,
                    planTitle: hu['profile']?.toString() ?? 'Hotspot Pass',
                    price: '₦0',
                    durationSeconds: durSec,
                    createdAt: now.subtract(Duration(seconds: effectiveUptimeSec)),
                    expiresAt: usedAt?.add(Duration(seconds: durSec)),
                    usedAt: usedAt,
                    status: status,
                    isOnline: isActive && status != 'expired',
                    mac: mac,
                    ip: ip,
                    uptime: activeUptimeStr,
                    bytesIn: bytesIn,
                    bytesOut: bytesOut,
                    source: 'router',
                    routerName: routerProfile.name,
                  );
                }
              }
            } finally {
              if (mockClient == null) {
                await client.close();
              }
            }
          }

          // Mark records not in any router's active list as offline, and expire if past duration
          for (final rec in consolidated.values) {
            final key = rec.code.toUpperCase();
            if (!seenActiveKeys.contains(key)) {
              rec.isOnline = false;
            }
            if (rec.isExpired && rec.status != 'expired') {
              rec.status = 'expired';
              rec.isOnline = false;
              cloudSyncBatch.add(rec);
            } else if (rec.status == 'in_use' &&
                rec.usedAt != null &&
                !seenHotspotUserKeys.contains(key) &&
                now.difference(rec.usedAt!).inSeconds >= rec.durationSeconds) {
              rec.status = 'expired';
              rec.isOnline = false;
              cloudSyncBatch.add(rec);
            }
          }
        }
      } catch (routerErr) {
        debugPrint('[VoucherHistoryService] Hardware sync note: $routerErr');
      }
    }

    if (cloudSyncBatch.isNotEmpty) {
      await _syncRecordsToCloud(venueId, cloudSyncBatch);
    }

    // 2. Query Supabase Cloud Vouchers & Sessions
    if ((venueId != null && venueId.isNotEmpty) || isSuperAdmin) {
      try {
        final supabase = SupabaseService.instance.client;
        var query = supabase.from('Voucher').select('*, plan:Plan(*), sessions:Session(*)');
        if (venueId != null && venueId.isNotEmpty) {
          query = query.eq('venueId', venueId);
        }
        final cloudVouchers = await query.order('issuedAt', ascending: false).limit(1000);

      for (final raw in cloudVouchers) {
        final vMap = Map<String, dynamic>.from(raw as Map);
        final code = vMap['displayCodeEnc']?.toString() ?? vMap['id']?.toString() ?? '';
        if (code.isEmpty) continue;

        final key = code.toUpperCase();
        final plan = vMap['plan'] as Map<String, dynamic>?;
        final planName = plan?['name']?.toString() ?? 'Pass';
        final priceMinor = (plan?['priceMinor'] as num?)?.toInt() ?? 0;
        final durationSec = (plan?['durationSeconds'] as num?)?.toInt() ?? 3600;
        final cloudStatus = vMap['status']?.toString().toUpperCase();
        final expiresAtStr = vMap['expiresAt']?.toString();
        final cloudExpiresAt = expiresAtStr != null ? DateTime.tryParse(expiresAtStr) : null;
        final sessions = List<Map<String, dynamic>>.from(vMap['sessions'] as List? ?? []);
        Map<String, dynamic>? latestSession;
        if (sessions.isNotEmpty) {
          latestSession = sessions.first;
        }
        final usedAtDt = DateTime.tryParse(vMap['firstLoginAt']?.toString() ?? '') ??
            DateTime.tryParse(vMap['redeemedAt']?.toString() ?? '') ??
            (latestSession != null ? DateTime.tryParse(latestSession['startedAt']?.toString() ?? '') : null);
        final sessionExpiry = usedAtDt?.add(Duration(seconds: durationSec));
        final effectiveCloudExpiry = (sessionExpiry != null &&
                (cloudExpiresAt == null || cloudExpiresAt.isAfter(sessionExpiry)))
            ? sessionExpiry
            : cloudExpiresAt;
        final isPastExpiry = effectiveCloudExpiry != null && DateTime.now().isAfter(effectiveCloudExpiry);
        final hasRedeemed = usedAtDt != null;

        String status = 'unused';
        if (cloudStatus == 'EXPIRED' || cloudStatus == 'CONSUMED' || cloudStatus == 'REVOKED' || isPastExpiry) {
          status = 'expired';
        } else if (cloudStatus == 'ACTIVE' || cloudStatus == 'REDEEMED' || cloudStatus == 'IN_USE' || hasRedeemed) {
          status = 'in_use';
        }

        final isSessionActive = latestSession?['status']?.toString().toUpperCase() == 'ACTIVE';
        final sessionMac = latestSession?['mac']?.toString() ?? vMap['redeemedMac']?.toString();
        final sessionIp = latestSession?['ip']?.toString() ?? vMap['redeemedIp']?.toString();
        final cloudPassword = vMap['password']?.toString();
        final cloudSold = vMap['sold'] == true;

        if (consolidated.containsKey(key)) {
          final existing = consolidated[key]!;
          if (effectiveCloudExpiry != null) {
            if (existing.expiresAt == null || effectiveCloudExpiry.isBefore(existing.expiresAt!)) {
              existing.expiresAt = effectiveCloudExpiry;
            }
          }
          if (existing.isExpired || status == 'expired') {
            existing.status = 'expired';
            existing.isOnline = false;
          } else if (status == 'in_use') {
            existing.status = 'in_use';
          }
          if (isSessionActive && existing.status != 'expired' && !existing.isOnline) {
            existing.isOnline = true;
          }
          if (cloudSold) existing.sold = true;
          if (cloudPassword != null && cloudPassword.isNotEmpty && (existing.password == null || existing.password!.isEmpty)) {
            existing.password = cloudPassword;
          }
          if (usedAtDt != null) existing.usedAt ??= usedAtDt;
          if (sessionMac != null && sessionMac.isNotEmpty && sessionMac != '—') {
            existing.mac ??= sessionMac;
          }
          if (sessionIp != null && sessionIp.isNotEmpty && sessionIp != '—') {
            existing.ip ??= sessionIp;
          }
          if (latestSession != null) {
            existing.bytesIn ??= (latestSession['bytesIn'] as num?)?.toInt();
            existing.bytesOut ??= (latestSession['bytesOut'] as num?)?.toInt();
          }
        } else {
          consolidated[key] = VoucherRecord(
            code: code,
            password: cloudPassword,
            planTitle: planName,
            price: '₦${priceMinor ~/ 100}',
            durationSeconds: durationSec,
            createdAt: DateTime.tryParse(vMap['issuedAt']?.toString() ?? '') ?? DateTime.now(),
            expiresAt: effectiveCloudExpiry,
            status: isPastExpiry ? 'expired' : status,
            sold: cloudSold,
            isOnline: isSessionActive && !isPastExpiry && status == 'in_use',
            usedAt: usedAtDt,
            mac: sessionMac,
            ip: sessionIp,
            bytesIn: (latestSession?['bytesIn'] as num?)?.toInt(),
            bytesOut: (latestSession?['bytesOut'] as num?)?.toInt(),
            source: vMap['source']?.toString() ?? 'supabase',
          );
        }
      }
    } catch (cloudErr) {
      debugPrint('[VoucherHistoryService] Cloud vouchers fetch note: $cloudErr');
    }
    }

    final result = consolidated.values.toList();
    result.sort((a, b) => b.createdAt.compareTo(a.createdAt));

    // Save consolidated sync state to SharedPreferences
    await _saveHistory(result);

    return result;
  }

  Future<void> _saveHistory(List<VoucherRecord> history) async {
    final prefs = await SharedPreferences.getInstance();
    final jsonList = history.map((v) => v.toJson()).toList();
    await prefs.setString(_keyHistory, jsonEncode(jsonList));
  }

  /// Parses RouterOS uptime string (e.g. "01:15:30", "1d02:30:00", "1h30m", "45s") into seconds
  static int parseRouterOsUptimeSeconds(String raw) {
  if (raw.isEmpty) return 0;
  raw = raw.trim();
  if (raw.contains(':')) {
    var days = 0;
    if (raw.contains('d')) {
      final parts = raw.split('d');
      days = int.tryParse(parts[0]) ?? 0;
      raw = parts.length > 1 ? parts[1].trim() : '';
    }
    final colons = raw.split(':');
    if (colons.length == 3) {
      final h = int.tryParse(colons[0]) ?? 0;
      final m = int.tryParse(colons[1]) ?? 0;
      final s = int.tryParse(colons[2]) ?? 0;
      return days * 86400 + h * 3600 + m * 60 + s;
    } else if (colons.length == 2) {
      final m = int.tryParse(colons[0]) ?? 0;
      final s = int.tryParse(colons[1]) ?? 0;
      return days * 86400 + m * 60 + s;
    }
  }

  int total = 0;
  final dMatch = RegExp(r'(\d+)d').firstMatch(raw);
  if (dMatch != null) total += (int.tryParse(dMatch.group(1)!) ?? 0) * 86400;
  final hMatch = RegExp(r'(\d+)h').firstMatch(raw);
  if (hMatch != null) total += (int.tryParse(hMatch.group(1)!) ?? 0) * 3600;
  final mMatch = RegExp(r'(\d+)m').firstMatch(raw);
  if (mMatch != null) total += (int.tryParse(mMatch.group(1)!) ?? 0) * 60;
  final sMatch = RegExp(r'(\d+)s').firstMatch(raw);
  if (sMatch != null) total += int.tryParse(sMatch.group(1)!) ?? 0;
  return total > 0 ? total : (int.tryParse(raw) ?? 0);
}

  /// Checks the router hardware for active vouchers, marks them in use,
  /// detects expirations, sends notifications, and removes expired accounts.
  Future<void> checkVoucherLifecycle([BuildContext? context]) async {
    if (_isChecking) return;
    _isChecking = true;

    try {
      final history = await getHistory();
      if (history.isEmpty) return;

      final currentVenue = VenueStateService.instance.currentVenue;
      final effectiveVenueId = currentVenue?['id']?.toString() ?? VenueStateService.instance.currentVenueId;
      if (currentVenue == null) {
        final prefs = await SharedPreferences.getInstance();
        final currentEmail = (SupabaseService.instance.currentUser?.email ?? prefs.getString('sb-user-email') ?? '').toLowerCase().trim();
        final isSuperAdmin = (currentEmail == SupabaseService.superAdminEmail)
            ? true
            : await SystemAdminService.instance.isSystemAdmin();
        if (!isSuperAdmin) return;
      }

      // 1. Fetch active users & configured accounts across ALL connected MikroTik routers
      final clients = await _getConnectedClients();
      final List<Map<String, String>> activeUsers = [];
      final List<Map<String, String>> hotspotUsers = [];
      final Map<String, String> activeRouterNames = {};
      final bool routerConnected = clients.isNotEmpty;

      for (final entry in clients) {
        final routerName = entry.key.name;
        final c = entry.value;
        try {
          final aList = await c.getHotspotActiveUsers();
          for (final a in aList) {
            final u = a['user']?.toString().toUpperCase();
            if (u != null && u.isNotEmpty) activeRouterNames[u] = routerName;
          }
          activeUsers.addAll(aList);
          hotspotUsers.addAll(await c.getHotspotUsers());
        } catch (_) {}
      }

      bool stateChanged = false;
      final List<VoucherRecord> cloudChanged = [];
      final now = DateTime.now();

      // 2. Cross-reference active users with history (accurately backdating usedAt)
      if (routerConnected) {
        final activeCodeMap = <String, Map<String, String>>{};
        for (final active in activeUsers) {
          final u = active['user']?.toString().toUpperCase();
          if (u != null && u.isNotEmpty) {
            activeCodeMap[u] = active;
          }
        }

        for (final record in history) {
          final key = record.code.toUpperCase();
          final isCurrentlyOnline = activeCodeMap.containsKey(key) && record.status != 'expired';
          if (record.isOnline != isCurrentlyOnline) {
            record.isOnline = isCurrentlyOnline;
            stateChanged = true;
          }
          if (isCurrentlyOnline && activeRouterNames.containsKey(key)) {
            record.routerName = activeRouterNames[key];
          }
        }

        for (final active in activeUsers) {
          final activeCode = active['user']?.toString().toUpperCase();
          final mac = active['mac-address']?.toString() ?? '—';
          final ip = active['address']?.toString() ?? '—';
          final uptimeStr = active['uptime']?.toString() ?? '';
          final uptimeSec = parseRouterOsUptimeSeconds(uptimeStr);

          if (activeCode == null || activeCode.isEmpty) continue;

          for (final record in history) {
            if (record.code.toUpperCase() == activeCode) {
              if (record.status == 'unused') {
                record.status = 'in_use';
                // Backdate usedAt based on actual router elapsed uptime
                record.usedAt = now.subtract(Duration(seconds: uptimeSec));
                final sessionExp = record.usedAt!.add(Duration(seconds: record.durationSeconds));
                if (record.expiresAt == null || record.expiresAt!.isAfter(sessionExp)) {
                  record.expiresAt = sessionExp;
                }
                record.mac = mac;
                record.ip = ip;
                record.uptime = uptimeStr;
                stateChanged = true;
                cloudChanged.add(record);

                // In-app and device notification for owner
                AppNotifier.instance.notify(
                  type: NotifyType.success,
                  title: 'Voucher In Use',
                  message: 'Pass ${record.code} (${record.planTitle}) is now active on $mac ($ip).',
                  venueId: effectiveVenueId,
                  reference: 'VOUCHER_IN_USE:${record.code}',
                );
              } else if (record.status == 'in_use') {
                if (mac != '—' && (record.mac == null || record.mac!.isEmpty || record.mac == '—')) {
                  record.mac = mac;
                  stateChanged = true;
                  cloudChanged.add(record);
                }
                if (ip != '—' && (record.ip == null || record.ip!.isEmpty || record.ip == '—')) {
                  record.ip = ip;
                  stateChanged = true;
                }
                if (uptimeStr.isNotEmpty) record.uptime = uptimeStr;
              }
            }
          }
        }
      }

      // 2b. Cloud fallback: router unreachable (wrong target, offline box,
      // or operator on mobile data) — confirm usage via cloud records so
      // retrieval keeps working and used vouchers still expire on schedule.
      if (!routerConnected) {
        try {
          final venueId = currentVenue?['id']?.toString();
          for (final record in history) {
            if (record.status != 'unused') continue;
            Map<String, dynamic>? cloud;
            try {
              cloud = await WavePassApi.instance.retrieveVoucher(
                mac: (record.mac ?? '').isNotEmpty ? record.mac : null,
                query: record.code,
                venueId: venueId,
              ).timeout(const Duration(seconds: 6));
            } catch (_) {
              continue;
            }
            final found = cloud['found'] == true;
            final status = (cloud['status']?.toString() ?? '').toUpperCase();
            if (found && (status == 'ACTIVE' || status == 'REDEEMED' || status == 'IN_USE')) {
              record.status = 'in_use';
              final remainingSeconds = (cloud['remainingSeconds'] as num?)?.toInt() ??
                  (cloud['voucher']?['remainingSeconds'] as num?)?.toInt();
              if (remainingSeconds != null && remainingSeconds > 0 && remainingSeconds <= record.durationSeconds) {
                record.usedAt = now.subtract(Duration(seconds: record.durationSeconds - remainingSeconds));
              } else {
                record.usedAt = record.usedAt ?? now;
              }
              record.expiresAt = record.usedAt!.add(Duration(seconds: record.durationSeconds));
              stateChanged = true;
              AppNotifier.instance.notify(
                type: NotifyType.info,
                title: 'Voucher In Use (cloud)',
                message: 'Pass ${record.code} (${record.planTitle}) is active per cloud records.',
                venueId: effectiveVenueId,
                reference: 'VOUCHER_IN_USE:${record.code}',
              );
            }
          }
        } catch (_) {}
      }

      // 2c. Re-push vouchers that never landed on the router (sold as
      // "cloud-confirmed" while the box was unreachable) across all connected routers.
      if (routerConnected) {
        for (final record in history) {
          if (record.provisioned || record.status == 'expired') continue;
          bool pushedAny = false;
          for (final entry in clients) {
            try {
              final ok = await entry.value.createHotspotUser(
                code: record.code,
                pass: record.effectivePassword,
                profile: RouterDiscoveryService.profileForDuration(record.durationSeconds),
                sessionTimeoutSeconds: record.durationSeconds,
                sharedUsers: 1,
                comment: 'wavepass-provisioned',
              );
              if (ok) pushedAny = true;
            } catch (_) {}
          }
          if (pushedAny) {
            record.provisioned = true;
            stateChanged = true;
          }
        }
      }

      // 3. Detect expired vouchers from elapsed duration or expiresAt date and delete from all routers
      for (final record in history) {
        if (record.status != 'expired') {
          bool shouldExpire = false;
          if (record.expiresAt != null && now.isAfter(record.expiresAt!)) {
            shouldExpire = true;
          } else if (record.status == 'in_use' && record.usedAt != null) {
            final elapsed = now.difference(record.usedAt!).inSeconds;
            if (elapsed >= record.durationSeconds) {
              shouldExpire = true;
            }
          }

          if (shouldExpire) {
            record.status = 'expired';
            record.isOnline = false;
            stateChanged = true;
            cloudChanged.add(record);

            // Notify owner of expiration
            AppNotifier.instance.notify(
              type: NotifyType.warning,
              title: 'Voucher Expired',
              message: 'Pass ${record.code} (${record.planTitle}) has expired and was removed.',
              venueId: effectiveVenueId,
              reference: 'VOUCHER_EXPIRED:${record.code}',
            );

            // Remove expired user from all connected routers
            if (routerConnected) {
              for (final entry in clients) {
                try {
                  await entry.value.disconnectActiveUser(record.code);
                  await entry.value.removeHotspotUser(record.code);
                  if (record.mac != null && record.mac!.isNotEmpty && record.mac != '—') {
                    await entry.value.removeIpBinding(record.mac!);
                  }
                } catch (_) {}
              }
            }
          }
        }
      }

      // 4. Proactively check router user accounts that reached limit-uptime,
      // and backdate first-use for accounts with consumed uptime that the
      // active-user sweep missed (so they expire on schedule afterwards).
      if (routerConnected && hotspotUsers.isNotEmpty) {
        for (final u in hotspotUsers) {
          final uName = u['name']?.toString();
          if (uName == null || uName.isEmpty || uName.toLowerCase() == 'admin') continue;

          final limitUptime = u['limit-uptime']?.toString() ?? '';
          final currentUptime = u['uptime']?.toString() ?? '';

          if (limitUptime.isNotEmpty && limitUptime != '0s') {
            final limitSec = parseRouterOsUptimeSeconds(limitUptime);
            final currentSec = parseRouterOsUptimeSeconds(currentUptime);

            if (limitSec > 0 && currentSec >= limitSec) {
              for (final entry in clients) {
                try {
                  await entry.value.disconnectActiveUser(uName);
                  await entry.value.removeHotspotUser(uName);
                } catch (_) {}
              }

              for (final record in history) {
                if (record.code.toUpperCase() == uName.toUpperCase() && record.status != 'expired') {
                  record.status = 'expired';
                  record.isOnline = false;
                  stateChanged = true;
                  cloudChanged.add(record);
                  AppNotifier.instance.notify(
                    type: NotifyType.warning,
                    title: 'Voucher Expired',
                    message: 'Pass ${record.code} (${record.planTitle}) reached uptime limit and expired.',
                    venueId: effectiveVenueId,
                    reference: 'VOUCHER_EXPIRED:${record.code}',
                  );
                  if (record.mac != null && record.mac!.isNotEmpty && record.mac != '—') {
                    for (final entry in clients) {
                      try {
                        await entry.value.removeIpBinding(record.mac!);
                      } catch (_) {}
                    }
                  }
                }
              }
            } else if (currentSec > 0) {
              // Consumed but not exhausted: ensure history knows first use.
              for (final record in history) {
                if (record.code.toUpperCase() == uName.toUpperCase() &&
                    record.status == 'unused') {
                  record.status = 'in_use';
                  record.usedAt = now.subtract(Duration(seconds: currentSec));
                  record.expiresAt = record.usedAt!.add(Duration(seconds: record.durationSeconds));
                  stateChanged = true;
                  cloudChanged.add(record);
                  AppNotifier.instance.notify(
                    type: NotifyType.success,
                    title: 'Voucher In Use',
                    message: 'Pass ${record.code} (${record.planTitle}) is active on router (consumed ${record.uptimeFormatted}).',
                    venueId: effectiveVenueId,
                    reference: 'VOUCHER_IN_USE:${record.code}',
                  );
                }
              }
            }
          }
        }
      }

      // 5. Purge any remaining expired vouchers in history from all connected routers
      if (routerConnected) {
        for (final record in history) {
          if (record.status == 'expired') {
            for (final entry in clients) {
              try {
                await entry.value.removeHotspotUser(record.code);
                if (record.mac != null && record.mac!.isNotEmpty && record.mac != '—') {
                  await entry.value.removeIpBinding(record.mac!);
                }
              } catch (_) {}
            }
          }
        }
      }

      if (mockClient == null) {
        for (final entry in clients) {
          try {
            await entry.value.close();
          } catch (_) {}
        }
      }

      if (cloudChanged.isNotEmpty) {
        await _syncRecordsToCloud(effectiveVenueId, cloudChanged);
      }

      if (stateChanged) {
        await _saveHistory(history);
      }
    } catch (e) {
      debugPrint('Error checking voucher lifecycle: $e');
    } finally {
      _isChecking = false;
    }
  }

  /// Manually marks a voucher as expired and removes it from all connected routers & cloud
  Future<void> expireVoucher(String code) async {
    final history = await getHistory();
    String? mac;
    VoucherRecord? matched;
    for (final v in history) {
      if (v.code.toUpperCase() == code.toUpperCase()) {
        v.status = 'expired';
        v.isOnline = false;
        mac = v.mac;
        matched = v;
        break;
      }
    }
    await _saveHistory(history);

    // Sync expiry state to Backend & Supabase so wavepass-cloud-sync never resurrects it
    final vid = VenueStateService.instance.currentVenueId;
    if (matched != null) {
      await _syncRecordsToCloud(vid, [matched]);
    }
    if (SupabaseService.isInitialized) {
      final norm = code.trim().toUpperCase().replaceAll(' ', '');
      if (vid != null) {
        SupabaseService.instance.client.from('Voucher').update({
          'status': 'EXPIRED',
          'consumedAt': DateTime.now().toIso8601String(),
        }).eq('venueId', vid).eq('displayCodeEnc', norm).catchError((_) => {});
      }
    }

    try {
      final clients = await _getConnectedClients();
      for (final entry in clients) {
        try {
          await entry.value.disconnectActiveUser(code);
          await entry.value.removeHotspotUser(code);
          if (mac != null && mac.isNotEmpty && mac != '—') {
            await entry.value.removeIpBinding(mac);
          }
        } catch (_) {}
        if (mockClient == null) {
          await entry.value.close();
        }
      }
    } catch (_) {}
  }

  /// Purges all expired vouchers from storage and all connected router hardware, keeping history clean
  Future<int> purgeExpiredVouchers() async {
    final history = await getHistory();
    final expired = history.where((v) => v.effectiveStatus == 'expired').toList();
    if (expired.isEmpty) return 0;

    history.removeWhere((v) => v.effectiveStatus == 'expired');
    await _saveHistory(history);

    // Sync EXPIRED status to cloud before removing locally
    await _syncRecordsToCloud(VenueStateService.instance.currentVenueId, expired);

    // Clean up across ALL connected routers
    try {
      final clients = await _getConnectedClients();
      for (final entry in clients) {
        for (final v in expired) {
          try {
            await entry.value.disconnectActiveUser(v.code);
            await entry.value.removeHotspotUser(v.code);
            if (v.mac != null && v.mac!.isNotEmpty && v.mac != '—') {
              await entry.value.removeIpBinding(v.mac!);
            }
          } catch (_) {}
        }
        if (mockClient == null) {
          await entry.value.close();
        }
      }
    } catch (_) {}

    return expired.length;
  }
}
