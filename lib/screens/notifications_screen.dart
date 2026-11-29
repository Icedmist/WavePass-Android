import 'package:flutter/material.dart';
import '../core/services/notification_service.dart';
import '../core/services/venue_state_service.dart';
import '../core/services/wavepass_api.dart';
import '../core/theme/app_theme.dart';

class NotificationsScreen extends StatefulWidget {
  const NotificationsScreen({super.key});
  @override
  State<NotificationsScreen> createState() => _NState();
}

class _NState extends State<NotificationsScreen> {
  /// Strips Dart exception wrappers so owners see the server's real message.
  String _friendlyApproveError(Object e) {
    var msg = e.toString().replaceFirst('Exception: ', '');
    if (msg.contains('Failed host lookup') || msg.contains('Connection refused') || msg.contains('Connection timed out') || msg.contains('Network is unreachable')) {
      return 'Could not reach the WavePass server. Check your internet connection and retry.';
    }
    if (msg.contains('TimeoutException') || msg.contains('timed out')) {
      return 'Server took too long to respond. The approval may still go through — wait a moment and check again.';
    }
    return msg.isEmpty ? 'Approval failed. Please retry.' : msg;
  }

  @override
  void initState() {
    super.initState();
    // Pull latest device notifications so the tab is complete even after a
    // restart or before the background poll runs. Silent: no modal/bar burst.
    AppNotifier.instance.checkPermission();
    _syncFromBackend();
  }

  Future<void> _sendTestAlert() async {
    final err = await AppNotifier.instance.sendTestNotification(context: context);
    if (err != null && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(err),
          backgroundColor: AppColors.accentRed,
          duration: const Duration(seconds: 5),
        ),
      );
    }
  }

  Future<void> _syncFromBackend() async {
    try {
      final vid = VenueStateService.instance.currentVenueId;
      if (vid == null || vid.isEmpty) return;
      await AppNotifier.instance.refreshPayments(vid, showBar: false, showModal: false);
    } catch (_) {}
  }

  Future<void> _markAllRead() async {
    AppNotifier.instance.markAllRead();
    try {
      final vid = VenueStateService.instance.currentVenueId;
      if (vid != null && vid.isNotEmpty) {
        await WavePassApi.instance.markAllNotificationsRead(vid);
      }
    } catch (_) {}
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
          onPressed: () => Navigator.of(context).maybePop(),
        ),
        title: const Text('Notifications', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w900, color: AppColors.primary)),
        actions: [
          IconButton(
            icon: const Icon(Icons.notifications_active_outlined, color: AppColors.primary),
            onPressed: _sendTestAlert,
            tooltip: 'Send test notification',
          ),
          TextButton(onPressed: _markAllRead, child: const Text('Mark all read')),
          IconButton(
            icon: const Icon(Icons.delete_outline, color: AppColors.textLight),
            onPressed: () {
              AppNotifier.instance.feed.value = [];
            },
            tooltip: 'Clear all',
          ),
        ],
      ),
      body: Column(
        children: [
          ValueListenableBuilder<bool?>(
            valueListenable: AppNotifier.instance.permissionGranted,
            builder: (context, granted, _) {
              if (granted != false) return const SizedBox.shrink();
              return Container(
                width: double.infinity,
                margin: const EdgeInsets.fromLTRB(16, 8, 16, 4),
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                decoration: BoxDecoration(
                  color: const Color(0xFFFEF3C7),
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: const Color(0xFFF59E0B).withValues(alpha: 0.4)),
                ),
                child: Row(
                  children: [
                    const Icon(Icons.notifications_off_rounded, color: Color(0xFFD97706), size: 20),
                    const SizedBox(width: 10),
                    const Expanded(
                      child: Text(
                        'Device notifications are turned off. Enable them to get payment and voucher alerts.',
                        style: TextStyle(fontSize: 12, color: Color(0xFF92400E), fontWeight: FontWeight.w600),
                      ),
                    ),
                    TextButton(
                      onPressed: () async {
                        await AppNotifier.instance.requestPermission();
                      },
                      child: const Text('Enable', style: TextStyle(fontWeight: FontWeight.w800, color: AppColors.primary)),
                    ),
                  ],
                ),
              );
            },
          ),
          Expanded(
            child: RefreshIndicator(
              onRefresh: _syncFromBackend,
              child: ValueListenableBuilder<List<AppNotification>>(
                valueListenable: AppNotifier.instance.feed,
                builder: (c, items, _) {
                  if (items.isEmpty) {
                    return ListView(
                      physics: const AlwaysScrollableScrollPhysics(),
                      children: [
                        SizedBox(
                          height: MediaQuery.of(c).size.height * 0.55,
                          child: Center(
                            child: Column(
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                const Icon(Icons.notifications_none_rounded, size: 48, color: AppColors.textLight),
                                const SizedBox(height: 12),
                                const Text('No notifications yet', style: TextStyle(color: AppColors.textLight)),
                                const SizedBox(height: 4),
                                const Text('Device alerts, voucher usage and cashouts will appear here.', style: TextStyle(fontSize: 12, color: AppColors.textLight)),
                                const SizedBox(height: 16),
                                OutlinedButton.icon(
                                  onPressed: _sendTestAlert,
                                  icon: const Icon(Icons.notifications_active_rounded, size: 16),
                                  label: const Text('Send Test Notification'),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ],
                    );
                  }
                  return ListView.separated(
                    physics: const AlwaysScrollableScrollPhysics(),
                    padding: const EdgeInsets.fromLTRB(16, 12, 16, 20),
                    itemCount: items.length,
                    separatorBuilder: (_, _) => const SizedBox(height: 10),
                    itemBuilder: (c, i) {
                      final n = items[i];
                      final color = {NotifyType.success: AppColors.accentGreen, NotifyType.error: AppColors.accentRed, NotifyType.warning: const Color(0xFFD97706), NotifyType.info: AppColors.primary}[n.type]!;
                      final icon = {NotifyType.success: Icons.check_circle_rounded, NotifyType.error: Icons.error_rounded, NotifyType.warning: Icons.warning_amber_rounded, NotifyType.info: Icons.info_rounded}[n.type]!;
                      return Container(
                        padding: const EdgeInsets.all(14),
                        decoration: BoxDecoration(color: n.read ? Colors.white : AppColors.containerBg, borderRadius: BorderRadius.circular(16), border: Border.all(color: AppColors.cardBorder)),
                        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                          Container(padding: const EdgeInsets.all(8), decoration: BoxDecoration(color: color.withValues(alpha: 0.12), borderRadius: BorderRadius.circular(10)), child: Icon(icon, color: color, size: 18)),
                          const SizedBox(width: 12),
                          Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                            Text(n.title, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13, color: AppColors.primary)),
                            const SizedBox(height: 2),
                            Text(n.message, style: const TextStyle(fontSize: 12, color: AppColors.textLight, height: 1.4)),
                            const SizedBox(height: 6),
                            Text('${n.at.hour.toString().padLeft(2, '0')}:${n.at.minute.toString().padLeft(2, '0')} • ${n.at.day}/${n.at.month}', style: const TextStyle(fontSize: 10, color: AppColors.textLight)),
                            if (n.isApproval && !n.read) ...[
                              const SizedBox(height: 10),
                              FilledButton.icon(
                                style: FilledButton.styleFrom(
                                  backgroundColor: AppColors.accentGreen,
                                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                                ),
                                icon: const Icon(Icons.check_circle_rounded, size: 16),
                                label: const Text('Approve Access', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w800)),
                                onPressed: () async {
                                  try {
                                    final ok = await AppNotifier.instance.approveTransfer(n);
                                    if (ok && context.mounted) {
                                      setState(() {});
                                    }
                                  } catch (e) {
                                    if (context.mounted) {
                                      ScaffoldMessenger.of(context).showSnackBar(
                                        SnackBar(
                                          content: Text(_friendlyApproveError(e)),
                                          backgroundColor: AppColors.accentRed,
                                          duration: const Duration(seconds: 5),
                                        ),
                                      );
                                    }
                                  }
                                },
                              ),
                            ],
                          ])),
                          if (!n.read) Container(width: 8, height: 8, margin: const EdgeInsets.only(top: 6), decoration: BoxDecoration(color: color, shape: BoxShape.circle)),
                        ]),
                      );
                    },
                  );
                },
              ),
            ),
          ),
        ],
      ),
    );
  }
}
