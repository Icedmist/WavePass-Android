import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../theme/app_theme.dart';
import 'wavepass_api.dart';
import 'supabase_service.dart';
import 'venue_state_service.dart';
import 'router_discovery_service.dart';

enum NotifyType { success, error, warning, info }

extension NotifyTypeExtension on NotifyType {
  Color get color {
    switch (this) {
      case NotifyType.success:
        return AppColors.accentGreen;
      case NotifyType.error:
        return AppColors.accentRed;
      case NotifyType.warning:
        return const Color(0xFFD97706);
      case NotifyType.info:
        return AppColors.primary;
    }
  }
}

class AppNotification {
  AppNotification({
    required this.type,
    required this.title,
    required this.message,
    DateTime? at,
    String? remoteId,
    this.reference,
    this.orderId,
    this.mac,
    this.planId,
    this.venueId,
    this.isApproval = false,
    this.read = false,
  })  : id = remoteId ?? DateTime.now().microsecondsSinceEpoch.toString(),
        at = at ?? DateTime.now();

  final String id;
  final NotifyType type;
  final String title;
  final String message;
  final DateTime at;
  final String? reference;
  final String? orderId;
  final String? mac;
  final String? planId;
  final String? venueId;
  final bool isApproval;
  bool read;
}

class AppNotifier with WidgetsBindingObserver {
  AppNotifier._();
  static final AppNotifier instance = AppNotifier._();
  static const String _androidSmallIcon = '@drawable/ic_stat_wavepass';

  final ValueNotifier<List<AppNotification>> feed = ValueNotifier([]);
  final ValueNotifier<bool?> permissionGranted = ValueNotifier(null);
  final FlutterLocalNotificationsPlugin _bar = FlutterLocalNotificationsPlugin();
  bool _barReady = false;
  bool _observerAttached = false;
  int _nextNotifId = 1000;
  String? lastBarError;
  Timer? _pollTimer;
  String? _pollVenueId;
  bool _isRefreshingPayments = false;
  bool get isRefreshingPayments => _isRefreshingPayments;
  final Set<String> _seenRemoteIds = {};
  GlobalKey<ScaffoldMessengerState>? _messengerKey;
  RealtimeChannel? _realtimeChannel;

  /// Bound once from main.dart so background pollers can render the exact
  /// same in-app modal as foreground callers without a BuildContext.
  void bindMessenger(GlobalKey<ScaffoldMessengerState> key) {
    _messengerKey = key;
  }

  /// Initializes the local notifications plugin, sets up high-importance channels,
  /// checks notification permission status, and attaches lifecycle observer.
  Future<void> init() async {
    if (!_observerAttached) {
      try {
        WidgetsBinding.instance.addObserver(this);
        _observerAttached = true;
      } catch (_) {}
    }
    await _ensureBar();
    await checkPermission();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      checkPermission();
      final vid = _pollVenueId ?? VenueStateService.instance.currentVenueId;
      if (vid != null && vid.isNotEmpty) {
        _subscribeRealtime(vid);
        refreshPayments(vid, showBar: true, showModal: true);
      }
    }
  }

  int get unread => feed.value.where((n) => !n.read).length;

  void _add(AppNotification n) {
    if (_seenRemoteIds.contains(n.id)) return;
    _seenRemoteIds.add(n.id);
    feed.value = [n, ...feed.value];
  }

  /// In-feed only (or optional device bar) — used by backend payment polling.
  void push({
    required NotifyType type,
    required String title,
    required String message,
    String? remoteId,
    DateTime? at,
    bool showDeviceBar = false,
    String? reference,
    String? orderId,
    String? mac,
    String? planId,
    String? venueId,
    bool isApproval = false,
    bool read = false,
    bool persistToCloud = false,
  }) {
    final effectiveVenueId = venueId ?? _pollVenueId ?? VenueStateService.instance.currentVenueId;
    final n = AppNotification(
      type: type,
      title: title,
      message: message,
      remoteId: remoteId,
      at: at,
      reference: reference,
      orderId: orderId,
      mac: mac,
      planId: planId,
      venueId: effectiveVenueId,
      isApproval: isApproval,
      read: read,
    );
    _add(n);
    if (persistToCloud && effectiveVenueId != null) {
      _persistToCloud(
        id: n.id,
        venueId: effectiveVenueId,
        type: type,
        title: title,
        message: message,
        reference: reference,
        createdAt: n.at,
      );
    }
    if (showDeviceBar) {
      _showBar(
        title: title,
        message: message,
        type: type,
        payload: reference,
        isApproval: isApproval,
      );
    }
  }

  Future<void> _persistToCloud({
    required String id,
    required String venueId,
    required NotifyType type,
    required String title,
    required String message,
    String? reference,
    int? amountMinor,
    DateTime? createdAt,
  }) async {
    if (!SupabaseService.isInitialized) return;
    final cleanVenueId = venueId.trim();
    if (cleanVenueId.isEmpty || cleanVenueId == 'null' || !cleanVenueId.contains('-') || cleanVenueId.length < 20) {
      return;
    }
    try {
      final dbType = (type == NotifyType.info)
          ? 'VOUCHER'
          : (type == NotifyType.warning ? 'SYSTEM' : 'PAYMENT');
      await SupabaseService.instance.client.from('Notification').upsert({
        'id': id,
        'venueId': cleanVenueId,
        'type': dbType,
        'title': title,
        'body': message,
        'reference': reference,
        'amountMinor': amountMinor,
        'read': false,
        'createdAt': (createdAt ?? DateTime.now()).toIso8601String(),
      });
    } catch (e) {
      debugPrint('[AppNotifier] Supabase notification persist error: $e');
    }
  }

  /// The single in-app modal renderer (floating white SnackBar). Both
  /// foreground `show()` and background poll alerts use this, so a payment
  /// alert looks exactly like the "Voucher In Use" modal.
  SnackBar _buildModal({
    required NotifyType type,
    required String title,
    required String message,
    String? actionLabel,
    VoidCallback? onAction,
  }) {
    final colors = {
      NotifyType.success: AppColors.accentGreen,
      NotifyType.error: AppColors.accentRed,
      NotifyType.warning: const Color(0xFFD97706),
      NotifyType.info: AppColors.primary,
    };
    final icons = {
      NotifyType.success: Icons.check_circle,
      NotifyType.error: Icons.error,
      NotifyType.warning: Icons.warning_amber_rounded,
      NotifyType.info: Icons.info,
    };
    return SnackBar(
      behavior: SnackBarBehavior.floating,
      margin: const EdgeInsets.fromLTRB(16, 0, 16, 90),
      backgroundColor: Colors.white,
      elevation: 8,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16), side: BorderSide(color: colors[type]!.withValues(alpha: 0.2))),
      duration: const Duration(seconds: 4),
      content: Row(children: [
        Container(padding: const EdgeInsets.all(8), decoration: BoxDecoration(color: colors[type]!.withValues(alpha: 0.12), borderRadius: BorderRadius.circular(10)), child: Icon(icons[type], color: colors[type], size: 20)),
        const SizedBox(width: 12),
        Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(title, style: TextStyle(fontWeight: FontWeight.w800, fontSize: 13, color: colors[type])),
          Text(message, style: const TextStyle(fontSize: 12, color: AppColors.textLight), maxLines: 2, overflow: TextOverflow.ellipsis),
        ])),
      ]),
      action: actionLabel != null ? SnackBarAction(label: actionLabel, textColor: colors[type], onPressed: () => onAction?.call()) : null,
    );
  }
  void markAllRead() {
    for (final n in feed.value) {
      n.read = true;
    }
    feed.value = List.from(feed.value);
    if (SupabaseService.isInitialized && _pollVenueId != null) {
      try {
        SupabaseService.instance.client
            .from('Notification')
            .update({'read': true})
            .eq('venueId', _pollVenueId!);
      } catch (_) {}
    }
    if (_pollVenueId != null) {
      WavePassApi.instance.markAllNotificationsRead(_pollVenueId!).catchError((_) => <String, dynamic>{});
    }
  }

  void show(BuildContext context,
      {required NotifyType type,
      required String title,
      required String message,
      String? actionLabel,
      VoidCallback? onAction,
      bool showDeviceBar = true,
      String? venueId,
      String? reference,
      bool persistToCloud = false}) {
    final effectiveVenueId = venueId ?? _pollVenueId ?? VenueStateService.instance.currentVenueId;
    final n = AppNotification(type: type, title: title, message: message, reference: reference, venueId: effectiveVenueId);
    _add(n);
    if (persistToCloud && effectiveVenueId != null) {
      _persistToCloud(
        id: n.id,
        venueId: effectiveVenueId,
        type: type,
        title: title,
        message: message,
        reference: reference,
        createdAt: n.at,
      );
    }
    try {
      ScaffoldMessenger.of(context).hideCurrentSnackBar();
      ScaffoldMessenger.of(context).showSnackBar(
        _buildModal(type: type, title: title, message: message, actionLabel: actionLabel, onAction: onAction),
      );
    } catch (_) {
      try {
        _messengerKey?.currentState?.hideCurrentSnackBar();
        _messengerKey?.currentState?.showSnackBar(
          _buildModal(type: type, title: title, message: message, actionLabel: actionLabel, onAction: onAction),
        );
      } catch (_) {}
    }
    if (showDeviceBar) {
      _showBar(title: title, message: message, type: type, payload: reference);
    }
  }

  /// Same modal as [show], for callers without a BuildContext (payment poll).
  /// Always records into the app feed, triggers device notification bar, and displays
  /// SnackBar if messengerKey is mounted.
  void showViaKey({
    required NotifyType type,
    required String title,
    required String message,
    bool showDeviceBar = true,
    String? venueId,
    String? reference,
    bool persistToCloud = false,
  }) {
    final effectiveVenueId = venueId ?? _pollVenueId ?? VenueStateService.instance.currentVenueId;
    final n = AppNotification(type: type, title: title, message: message, reference: reference, venueId: effectiveVenueId);
    _add(n);
    if (persistToCloud && effectiveVenueId != null) {
      _persistToCloud(
        id: n.id,
        venueId: effectiveVenueId,
        type: type,
        title: title,
        message: message,
        reference: reference,
        createdAt: n.at,
      );
    }
    try {
      _messengerKey?.currentState?.hideCurrentSnackBar();
      _messengerKey?.currentState?.showSnackBar(
        _buildModal(type: type, title: title, message: message),
      );
    } catch (_) {}
    if (showDeviceBar) {
      _showBar(title: title, message: message, type: type, payload: reference);
    }
  }

  /// Unified notifier that reliably dispatches to either the active BuildContext
  /// or the fallback global messenger key, guaranteeing that in-app notification feed,
  /// SnackBar, and system device bar notifications fire even if context is null or unmounted.
  void notify({
    BuildContext? context,
    required NotifyType type,
    required String title,
    required String message,
    String? actionLabel,
    VoidCallback? onAction,
    bool showDeviceBar = true,
    String? venueId,
    String? reference,
    bool persistToCloud = true,
  }) {
    final effectiveVenueId = venueId ?? _pollVenueId ?? VenueStateService.instance.currentVenueId;
    final n = AppNotification(
      type: type,
      title: title,
      message: message,
      reference: reference,
      venueId: effectiveVenueId,
    );
    _add(n);
    if (persistToCloud && effectiveVenueId != null) {
      _persistToCloud(
        id: n.id,
        venueId: effectiveVenueId,
        type: type,
        title: title,
        message: message,
        reference: reference,
        createdAt: n.at,
      );
    }

    if (context != null && context.mounted) {
      try {
        ScaffoldMessenger.of(context).hideCurrentSnackBar();
        ScaffoldMessenger.of(context).showSnackBar(
          _buildModal(type: type, title: title, message: message, actionLabel: actionLabel, onAction: onAction),
        );
      } catch (_) {
        try {
          _messengerKey?.currentState?.hideCurrentSnackBar();
          _messengerKey?.currentState?.showSnackBar(
            _buildModal(type: type, title: title, message: message, actionLabel: actionLabel, onAction: onAction),
          );
        } catch (_) {}
      }
    } else {
      try {
        _messengerKey?.currentState?.hideCurrentSnackBar();
        _messengerKey?.currentState?.showSnackBar(
          _buildModal(type: type, title: title, message: message),
        );
      } catch (_) {}
    }

    if (showDeviceBar) {
      _showBar(title: title, message: message, type: type, payload: reference);
    }
  }
  void success(BuildContext c, String title, String msg, {String? action, VoidCallback? onAction, bool showDeviceBar = true, String? venueId, bool persistToCloud = false}) =>
      show(c, type: NotifyType.success, title: title, message: msg, actionLabel: action, onAction: onAction, showDeviceBar: showDeviceBar, venueId: venueId, persistToCloud: persistToCloud);
  void error(BuildContext c, String title, String msg, {String? action, VoidCallback? onAction, bool showDeviceBar = true, String? venueId, bool persistToCloud = false}) =>
      show(c, type: NotifyType.error, title: title, message: msg, actionLabel: action, onAction: onAction, showDeviceBar: showDeviceBar, venueId: venueId, persistToCloud: persistToCloud);
  void warning(BuildContext c, String title, String msg, {bool showDeviceBar = true, String? venueId, bool persistToCloud = false}) =>
      show(c, type: NotifyType.warning, title: title, message: msg, showDeviceBar: showDeviceBar, venueId: venueId, persistToCloud: persistToCloud);
  void info(BuildContext c, String title, String msg, {bool showDeviceBar = true, String? venueId, bool persistToCloud = false}) =>
      show(c, type: NotifyType.info, title: title, message: msg, showDeviceBar: showDeviceBar, venueId: venueId, persistToCloud: persistToCloud);

  // ── Device notification bar (venue-owner payment alerts & system bar) ───
  Future<bool> checkPermission() async {
    try {
      await _ensureBar();
      final androidPlugin = _bar.resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>();
      if (androidPlugin != null) {
        final enabled = await androidPlugin.areNotificationsEnabled();
        permissionGranted.value = enabled;
        return enabled ?? false;
      }
    } catch (e) {
      debugPrint('Error checking notification permission: $e');
    }
    return false;
  }

  Future<bool> requestPermission() async {
    try {
      await _ensureBar();
      final androidPlugin = _bar.resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>();
      if (androidPlugin != null) {
        final res = await androidPlugin.requestNotificationsPermission();
        final enabled = res ?? await androidPlugin.areNotificationsEnabled() ?? false;
        permissionGranted.value = enabled;
        return enabled;
      }
    } catch (e) {
      debugPrint('Error requesting notification permission: $e');
    }
    return false;
  }

  /// Sends a live test notification to verify Android permission, channel, sound,
  /// vibration, and status bar icon. Returns null on success or error message on failure.
  Future<String?> sendTestNotification({BuildContext? context}) async {
    lastBarError = null;
    final granted = await requestPermission();
    await _ensureBar();
    if (!_barReady) {
      return lastBarError ?? 'Notification service could not initialize on this device.';
    }
    if (!granted) {
      return 'Notifications are blocked in Android settings for Wavepass. Enable them in App Info → Notifications.';
    }
    await _showBar(
      title: 'WavePass Notifications Active',
      message: 'Device status bar alerts, sound, and vibration are working properly.',
      type: NotifyType.success,
    );
    if (lastBarError != null) {
      return lastBarError;
    }
    final n = AppNotification(
      type: NotifyType.success,
      title: 'WavePass Notifications Active',
      message: 'Test alert delivered to your device notification bar.',
      venueId: _pollVenueId ?? VenueStateService.instance.currentVenueId,
    );
    _add(n);
    if (context != null && context.mounted) {
      try {
        ScaffoldMessenger.of(context).hideCurrentSnackBar();
        ScaffoldMessenger.of(context).showSnackBar(
          _buildModal(
            type: NotifyType.success,
            title: 'Test Notification Sent',
            message: 'Check your Android notification bar above.',
          ),
        );
      } catch (_) {}
    }
    return null;
  }

  Future<void> _ensureBar() async {
    if (_barReady) return;
    try {
      const android = AndroidInitializationSettings(_androidSmallIcon);
      await _bar.initialize(
        const InitializationSettings(android: android),
        onDidReceiveNotificationResponse: (NotificationResponse response) async {
          await _handleNotificationAction(response);
        },
      );
      final androidPlugin = _bar.resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>();
      if (androidPlugin != null) {
        const channelPayments = AndroidNotificationChannel(
          'wavepass_payments',
          'Venue payments',
          description: 'Alerts when a guest pays your venue',
          importance: Importance.max,
          enableVibration: true,
          playSound: true,
        );
        const channelAlerts = AndroidNotificationChannel(
          'wavepass_alerts',
          'WavePass Alerts',
          description: 'System alerts and voucher activity',
          importance: Importance.high,
          enableVibration: true,
          playSound: true,
        );
        await androidPlugin.createNotificationChannel(channelPayments);
        await androidPlugin.createNotificationChannel(channelAlerts);
      }
      _barReady = true;
      lastBarError = null;
    } catch (e) {
      lastBarError = e.toString();
      debugPrint('Error initializing notification bar: $e');
    }
  }

  Future<void> _handleNotificationAction(NotificationResponse response) async {
    final payload = response.payload ?? '';
    final actionId = response.actionId ?? '';

    if (actionId == 'approve_access' || payload.startsWith('TRANSFER_APPROVAL:')) {
      final parts = payload.split(':');
      if (parts.length >= 4) {
        final orderId = parts[1];
        final mac = parts[2];
        final planId = parts[3];
        final venueId = parts.length >= 5 ? parts[4] : (_pollVenueId ?? VenueStateService.instance.currentVenueId ?? '');

        final existing = feed.value.where((item) => item.reference == payload).firstOrNull;
        final n = existing ?? AppNotification(
          type: NotifyType.warning,
          title: 'Transfer Approval',
          message: 'Approval request for $mac',
          reference: payload,
          orderId: orderId,
          mac: mac,
          planId: planId,
          venueId: venueId.isNotEmpty ? venueId : null,
          isApproval: true,
        );

        try {
          await approveTransfer(n);
        } catch (e) {
          debugPrint('Error approving access from notification action: $e');
        }
      }
    }
  }

  Future<bool> approveTransfer(AppNotification n) async {
    final venueId = n.venueId ?? _pollVenueId ?? VenueStateService.instance.currentVenueId;
    final mac = n.mac;
    if (venueId == null || mac == null) {
      throw Exception('Approval is missing venue or device details — reopen the notification and retry.');
    }

    try {
      final res = await WavePassApi.instance.approveAccess(
        venueId: venueId,
        orderId: n.orderId,
        mac: mac,
        planId: n.planId,
        reference: n.reference,
      ).timeout(const Duration(seconds: 5));
      if (res['ok'] == false) {
        throw Exception(
          res['error']?.toString() ?? res['message']?.toString() ?? 'Approval failed on server.',
        );
      }

      final vCode = res['voucherCode']?.toString() ?? 'ACTIVE';

      n.read = true;
      feed.value = List.from(feed.value);

      if (SupabaseService.isInitialized && n.id.isNotEmpty) {
        try {
          await SupabaseService.instance.client
              .from('Notification')
              .update({'read': true})
              .eq('id', n.id);
        } catch (_) {}
      }

      await _showBar(
        title: '✅ Wi-Fi Access Approved',
        message: 'Access granted for $mac (Voucher $vCode).',
        type: NotifyType.success,
      );

      showViaKey(
        type: NotifyType.success,
        title: '✅ Access Granted',
        message: 'Wi-Fi access approved for $mac (Pass: $vCode).',
        showDeviceBar: false,
      );
      return true;
    } catch (e) {
      debugPrint('Cloud approveAccess failed ($e), executing local router fallback...');
      try {
        final vCode = 'WP-${DateTime.now().millisecondsSinceEpoch.toString().substring(7)}';
        const durationSec = 3600;
        final directRes = await RouterDiscoveryService.provisionVoucherDualRoute(
          code: vCode,
          pass: vCode,
          profile: RouterDiscoveryService.profileForDuration(durationSec),
          sessionTimeoutSeconds: durationSec,
        );

        if (SupabaseService.isInitialized) {
          try {
            await SupabaseService.instance.client.from('Voucher').insert({
              'id': 'vch_${DateTime.now().millisecondsSinceEpoch}',
              'venueId': venueId,
              'planId': n.planId ?? 'plan_transfer_approved',
              'codeHash': vCode,
              'displayCodeEnc': vCode,
              'status': 'ACTIVE',
              'redeemedMac': mac,
              'issuedAt': DateTime.now().toIso8601String(),
              'redeemedAt': DateTime.now().toIso8601String(),
              'sold': true,
              'directMode': directRes['mode']?.toString() ?? 'local',
            });
          } catch (sbVchErr) {
            debugPrint('[approveTransfer] Supabase voucher insert fallback note: $sbVchErr');
          }
        }

        n.read = true;
        feed.value = List.from(feed.value);

        if (SupabaseService.isInitialized && n.id.isNotEmpty) {
          try {
            await SupabaseService.instance.client
                .from('Notification')
                .update({'read': true})
                .eq('id', n.id);
          } catch (_) {}
        }

        await _showBar(
          title: '✅ Wi-Fi Access Approved (Direct)',
          message: 'Access granted on router for $mac (Pass: $vCode).',
          type: NotifyType.success,
        );

        showViaKey(
          type: NotifyType.success,
          title: '✅ Access Granted',
          message: 'Wi-Fi access approved on router for $mac (Pass: $vCode).',
          showDeviceBar: false,
        );
        return true;
      } catch (fallbackErr) {
        debugPrint('Direct router approval fallback failed: $fallbackErr');
        throw Exception('Approval failed: $e (Router fallback: $fallbackErr)');
      }
    }
  }

  Future<void> _showBar({
    required String title,
    required String message,
    NotifyType type = NotifyType.info,
    String? payload,
    bool isApproval = false,
  }) async {
    try {
      await _ensureBar();
      if (!_barReady) return;
      final isPayment = type == NotifyType.success || isApproval;
      final channelId = isPayment ? 'wavepass_payments' : 'wavepass_alerts';
      final channelName = isPayment ? 'Venue payments' : 'WavePass Alerts';

      final List<AndroidNotificationAction> actions = [];
      if (isApproval) {
        actions.add(const AndroidNotificationAction(
          'approve_access',
          '✅ Approve Access',
          showsUserInterface: true,
          cancelNotification: true,
        ));
      }

      final notifId = _nextNotifId++;
      try {
        await _bar.show(
          notifId,
          title,
          message,
          NotificationDetails(
            android: AndroidNotificationDetails(
              channelId,
              channelName,
              importance: isPayment ? Importance.max : Importance.high,
              priority: Priority.high,
              icon: _androidSmallIcon,
              channelShowBadge: true,
              playSound: true,
              enableVibration: true,
              actions: actions.isNotEmpty ? actions : null,
            ),
          ),
          payload: payload,
        );
        lastBarError = null;
      } catch (iconErr) {
        // Fallback without explicit icon override if device resolves default init icon
        debugPrint('Retrying bar notification with default icon after error: $iconErr');
        await _bar.show(
          notifId,
          title,
          message,
          NotificationDetails(
            android: AndroidNotificationDetails(
              channelId,
              channelName,
              importance: isPayment ? Importance.max : Importance.high,
              priority: Priority.high,
              channelShowBadge: true,
              playSound: true,
              enableVibration: true,
              actions: actions.isNotEmpty ? actions : null,
            ),
          ),
          payload: payload,
        );
        lastBarError = null;
      }
    } catch (e) {
      lastBarError = e.toString();
      debugPrint('Error showing bar notification: $e');
    }
  }

  void _subscribeRealtime(String venueId) {
    if (!SupabaseService.isInitialized) return;
    try {
      _realtimeChannel?.unsubscribe();
      _realtimeChannel = SupabaseService.instance.client
          .channel('public:Notification:$venueId')
          .onPostgresChanges(
            event: PostgresChangeEvent.all,
            schema: 'public',
            table: 'Notification',
            filter: PostgresChangeFilter(
              type: PostgresChangeFilterType.eq,
              column: 'venueId',
              value: venueId,
            ),
            callback: (payload) {
              final newRecord = payload.newRecord;
              if (newRecord.isNotEmpty) {
                if (payload.eventType == PostgresChangeEvent.update) {
                  final id = newRecord['id']?.toString();
                  final isRead = newRecord['read'] == true;
                  if (id != null && isRead) {
                    for (final n in feed.value) {
                      if (n.id == id) n.read = true;
                    }
                    feed.value = List.from(feed.value);
                  }
                } else {
                  _processNotificationRecord(newRecord, venueId, showBar: true, showModal: true);
                }
              }
            },
          )
          .subscribe();
    } catch (e) {
      debugPrint('[AppNotifier] Realtime subscription error: $e');
    }
  }

  /// Polls GET /notifications for the active venue. New alerts land in the
  /// in-app feed (Notifications tab) and — except on the silent first fill —
  /// render the identical in-app modal plus the Android notification bar.
  void startPaymentPolling(String venueId, {Duration interval = const Duration(seconds: 15)}) {
    if (_pollVenueId == venueId && _pollTimer?.isActive == true) return;
    final switchingVenue = _pollVenueId != null && _pollVenueId != venueId;
    stopPaymentPolling();
    if (switchingVenue) {
      _seenRemoteIds.clear();
      feed.value = [];
    }
    _pollVenueId = venueId;
    _subscribeRealtime(venueId);
    _pollTimer = Timer.periodic(interval, (_) => refreshPayments(venueId, showBar: true, showModal: true));
    refreshPayments(venueId, showBar: false, showModal: false);
  }

  void stopPaymentPolling() {
    _pollTimer?.cancel();
    _pollTimer = null;
    try {
      _realtimeChannel?.unsubscribe();
    } catch (_) {}
    _realtimeChannel = null;
    _pollVenueId = null;
    _isRefreshingPayments = false;
  }

  /// Processes a raw notification row from Supabase Realtime or the backend API.
  /// Exposed as [processRemoteNotification] for deterministic unit testing.
  void processRemoteNotification(
    Map<String, dynamic> r,
    String venueId, {
    required bool showBar,
    required bool showModal,
  }) =>
      _processNotificationRecord(r, venueId, showBar: showBar, showModal: showModal);

  void _processNotificationRecord(Map<String, dynamic> r, String venueId, {required bool showBar, required bool showModal}) {
    final id = r['id']?.toString();
    if (id == null || _seenRemoteIds.contains(id)) return;
    final isRead = r['read'] == true;
    final typeRaw = (r['type']?.toString() ?? 'PAYMENT').toUpperCase();
    final NotifyType type;
    if (typeRaw == 'VOUCHER' || typeRaw.contains('VOUCHER')) {
      type = NotifyType.info;
    } else if (typeRaw == 'ERROR' || typeRaw.contains('FAIL')) {
      type = NotifyType.error;
    } else if (typeRaw == 'SYSTEM' || typeRaw == 'WARNING' || typeRaw == 'ALERT' || typeRaw.contains('PROVISION')) {
      type = NotifyType.warning;
    } else {
      type = NotifyType.success;
    }
    final title = r['title']?.toString() ?? 'Payment received';
    final message = r['body']?.toString() ?? '';
    final ref = r['reference']?.toString();
    final isApproval = ref != null && ref.startsWith('TRANSFER_APPROVAL:');
    String? orderId;
    String? mac;
    String? planId;
    if (isApproval) {
      final parts = ref.split(':');
      if (parts.length >= 4) {
        orderId = parts[1];
        mac = parts[2];
        planId = parts[3];
      }
    }

    DateTime? at;
    try {
      if (r['createdAt'] != null) at = DateTime.parse(r['createdAt'].toString());
    } catch (_) {}

    final effectiveType = isApproval ? NotifyType.warning : type;
    push(
      type: effectiveType,
      title: title,
      message: message,
      remoteId: id,
      at: at,
      reference: ref,
      orderId: orderId,
      mac: mac,
      planId: planId,
      venueId: venueId,
      isApproval: isApproval,
      read: isRead,
    );

    // Fire modal and Android status bar alerts for all unread incoming events
    // (PAYMENT, VOUCHER, SYSTEM, WARNING, ERROR, and TRANSFER_APPROVAL).
    if (!isRead) {
      if (showModal) {
        try {
          _messengerKey?.currentState?.hideCurrentSnackBar();
          _messengerKey?.currentState?.showSnackBar(
            _buildModal(
              type: effectiveType,
              title: title,
              message: message,
            ),
          );
        } catch (_) {}
      }
      if (showBar) {
        _showBar(
          title: title,
          message: message,
          type: effectiveType,
          payload: isApproval ? ref : null,
          isApproval: isApproval,
        );
      }
    }
  }

  Future<void> refreshPayments(String venueId, {bool showBar = true, bool showModal = true}) async {
    if (_isRefreshingPayments) return;
    _isRefreshingPayments = true;
    try {
      List<dynamic> rows = [];
      // 1. Direct Supabase query (instant, resilient, unblocked)
      if (SupabaseService.isInitialized) {
        try {
          final res = await SupabaseService.instance.client
              .from('Notification')
              .select('*')
              .eq('venueId', venueId)
              .order('createdAt', ascending: false)
              .limit(50);
          if (res.isNotEmpty) {
            rows = res;
          }
        } catch (sbErr) {
          debugPrint('[AppNotifier] Supabase notification fetch error: $sbErr');
        }
      }

      // 2. Fallback to WavePass backend API if Supabase returned nothing or is uninitialized
      if (rows.isEmpty) {
        try {
          rows = await WavePassApi.instance.listNotifications(venueId).timeout(const Duration(seconds: 4));
        } catch (_) {}
      }

      for (final r in rows) {
        if (r is! Map) continue;
        _processNotificationRecord(Map<String, dynamic>.from(r), venueId, showBar: showBar, showModal: showModal);
      }
    } catch (e) {
      debugPrint('[AppNotifier] refreshPayments error: $e');
    } finally {
      _isRefreshingPayments = false;
    }
  }

  /// Interactive pop-up dialog upon adding or activating a venue to prompt enabling notifications.
  static Future<void> promptEnableNotifications(BuildContext context) async {
    if (!context.mounted) return;
    await showDialog(
      context: context,
      barrierDismissible: true,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
        backgroundColor: Colors.white,
        titlePadding: const EdgeInsets.fromLTRB(22, 22, 22, 10),
        contentPadding: const EdgeInsets.symmetric(horizontal: 22, vertical: 6),
        actionsPadding: const EdgeInsets.fromLTRB(16, 12, 16, 18),
        title: Row(
          children: [
            Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: AppColors.primary.withValues(alpha: 0.1),
                borderRadius: BorderRadius.circular(14),
              ),
              child: const Icon(Icons.notifications_active_rounded, color: AppColors.primary, size: 24),
            ),
            const SizedBox(width: 12),
            const Expanded(
              child: Text(
                "Enable Notifications",
                style: TextStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.w900,
                  color: AppColors.primary,
                ),
              ),
            ),
          ],
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              "Stay instantly alerted about your venue customers even when the app is closed:",
              style: TextStyle(fontSize: 12.5, color: AppColors.textLight, height: 1.4),
            ),
            const SizedBox(height: 16),
            _buildNotificationFeature(
              Icons.check_circle_rounded,
              AppColors.accentGreen,
              "Bank Transfer Approvals",
              "Confirm & grant Wi-Fi access with 1 tap directly from the notification panel.",
            ),
            const SizedBox(height: 12),
            _buildNotificationFeature(
              Icons.payments_rounded,
              AppColors.primary,
              "Online Store Payments",
              "Instant device chime when customers buy passes online via Paystack.",
            ),
            const SizedBox(height: 12),
            _buildNotificationFeature(
              Icons.router_rounded,
              Colors.amber.shade800,
              "Router & Voucher Alerts",
              "Immediate notice if your MikroTik router goes offline or passes expire.",
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text("Maybe Later", style: TextStyle(color: AppColors.textLight, fontWeight: FontWeight.w700)),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: AppColors.primary,
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
              padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
            ),
            onPressed: () async {
              Navigator.of(ctx).pop();
              await AppNotifier.instance.requestPermission();
              await AppNotifier.instance.init();
              if (context.mounted) {
                AppNotifier.instance.success(
                  context,
                  "Notifications Active",
                  "Device alerts are enabled. You will receive notifications for customer transfers and sales.",
                );
              }
            },
            child: const Text("Enable Notifications", style: TextStyle(fontWeight: FontWeight.w900)),
          ),
        ],
      ),
    );
  }

  static Widget _buildNotificationFeature(IconData icon, Color color, String title, String desc) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Container(
          padding: const EdgeInsets.all(6),
          decoration: BoxDecoration(
            color: color.withValues(alpha: 0.12),
            borderRadius: BorderRadius.circular(8),
          ),
          child: Icon(icon, color: color, size: 16),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w800, color: AppColors.primary),
              ),
              const SizedBox(height: 1),
              Text(
                desc,
                style: const TextStyle(fontSize: 11, color: AppColors.textLight, height: 1.3),
              ),
            ],
          ),
        ),
      ],
    );
  }
}
