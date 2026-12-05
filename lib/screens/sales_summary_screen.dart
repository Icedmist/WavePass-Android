import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';
import 'package:share_plus/share_plus.dart';
import '../core/services/activation_code_service.dart';
import '../core/services/venue_state_service.dart';
import '../core/services/voucher_history_service.dart';
import '../core/services/wavepass_api.dart';
import '../core/theme/app_theme.dart';

/// Daily / Weekly / Monthly Sales Summary & Reports screen (4c).
/// Shows Cash vs. Paystack revenue, top-selling plans, voucher health,
/// and router utilization with 1-tap PDF export and WhatsApp/text share.
class SalesSummaryScreen extends StatefulWidget {
  const SalesSummaryScreen({super.key});

  @override
  State<SalesSummaryScreen> createState() => _SalesSummaryScreenState();
}

class _SalesSummaryScreenState extends State<SalesSummaryScreen> {
  String _period = 'weekly'; // 'daily', 'weekly', 'monthly'
  bool _loading = true;
  bool _exportingPdf = false;
  Map<String, dynamic>? _summary;

  @override
  void initState() {
    super.initState();
    _loadSummary();
  }

  Future<void> _loadSummary() async {
    setState(() => _loading = true);
    final vid = VenueStateService.instance.currentVenueId;
    Map<String, dynamic>? cloud;
    if (vid != null && vid.isNotEmpty) {
      try {
        final res = await WavePassApi.instance.fetchSalesSummary(vid, period: _period);
        if (res['ok'] == true) {
          cloud = res;
        }
      } catch (_) {}
    }

    // Fallback: compute locally from VoucherHistoryService if offline/unreachable
    cloud ??= await _buildLocalFallbackSummary();

    if (mounted) {
      setState(() {
        _summary = cloud;
        _loading = false;
      });
    }
  }

  Future<Map<String, dynamic>> _buildLocalFallbackSummary() async {
    final days = _period == 'daily' ? 1 : (_period == 'monthly' ? 30 : 7);
    final since = DateTime.now().subtract(Duration(days: days));
    final history = await VoucherHistoryService.instance.getHistory();
    final filtered = history.where((v) => v.createdAt.isAfter(since)).toList();

    int cashNgn = 0;
    int cashCount = 0;
    int unused = 0, active = 0, expired = 0;
    final planMap = <String, Map<String, dynamic>>{};

    for (final v in filtered) {
      final st = v.effectiveStatus;
      if (st == 'in_use') {
        active++;
      } else if (st == 'expired') {
        expired++;
      } else {
        unused++;
      }
      if (v.sold || st == 'in_use' || st == 'expired') {
        final price = int.tryParse(v.price.replaceAll(RegExp(r'[^0-9]'), '')) ?? 0;
        cashNgn += price;
        cashCount++;
        final cur = planMap.putIfAbsent(
          v.planTitle,
          () => {'planName': v.planTitle, 'count': 0, 'revenueNgn': 0},
        );
        cur['count'] = (cur['count'] as int) + 1;
        cur['revenueNgn'] = (cur['revenueNgn'] as int) + price;
      }
    }

    final topPlans = planMap.values.toList()
      ..sort((a, b) => (b['revenueNgn'] as int).compareTo(a['revenueNgn'] as int));
    for (final p in topPlans) {
      p['sharePercent'] = cashNgn > 0 ? (((p['revenueNgn'] as int) / cashNgn) * 100).round() : 0;
    }

    return {
      'ok': true,
      'venueName': VenueStateService.instance.currentVenue?['name']?.toString() ?? 'WavePass Venue',
      'period': _period,
      'days': days,
      'revenue': {'totalNgn': cashNgn, 'onlineNgn': 0, 'cashNgn': cashNgn},
      'salesCount': {'total': cashCount, 'online': 0, 'cash': cashCount},
      'vouchers': {'total': filtered.length, 'unused': unused, 'active': active, 'expired': expired},
      'topPlans': topPlans,
      'routers': {'total': 0, 'online': 0, 'offline': 0, 'items': []},
      'isOfflineFallback': true,
    };
  }

  String _periodTitle(String p) {
    if (p == 'daily') return 'Daily (Last 24h)';
    if (p == 'monthly') return 'Monthly (Last 30 Days)';
    return 'Weekly (Last 7 Days)';
  }

  String _buildShareText() {
    final s = _summary ?? {};
    final rev = (s['revenue'] as Map?) ?? {};
    final cnt = (s['salesCount'] as Map?) ?? {};
    final vch = (s['vouchers'] as Map?) ?? {};
    final rtr = (s['routers'] as Map?) ?? {};
    final plans = (s['topPlans'] as List?) ?? [];

    final buf = StringBuffer()
      ..writeln('📊 *WavePass Sales Summary*')
      ..writeln('Venue: ${s['venueName'] ?? 'Venue'}')
      ..writeln('Period: ${_periodTitle(_period)}')
      ..writeln('────────────────────')
      ..writeln('💰 Total Revenue: ${ActivationCodeService.formatNaira((rev['totalNgn'] as num?)?.toInt() ?? 0)} (${cnt['total'] ?? 0} sales)')
      ..writeln('💳 Paystack Online: ${ActivationCodeService.formatNaira((rev['onlineNgn'] as num?)?.toInt() ?? 0)} (${cnt['online'] ?? 0})')
      ..writeln('💵 Cash / Counter: ${ActivationCodeService.formatNaira((rev['cashNgn'] as num?)?.toInt() ?? 0)} (${cnt['cash'] ?? 0})')
      ..writeln('')
      ..writeln('🎟️ Vouchers: ${vch['active'] ?? 0} active • ${vch['unused'] ?? 0} unused • ${vch['expired'] ?? 0} expired')
      ..writeln('📡 Routers: ${rtr['online'] ?? 0}/${rtr['total'] ?? 0} online');

    if (plans.isNotEmpty) {
      buf.writeln('\n🏆 Top Plans:');
      for (final p in plans.take(5)) {
        final pm = p as Map;
        buf.writeln(
          '• ${pm['planName']}: ${pm['count']} sold (${ActivationCodeService.formatNaira((pm['revenueNgn'] as num?)?.toInt() ?? 0)}, ${pm['sharePercent'] ?? 0}%)',
        );
      }
    }
    return buf.toString();
  }

  Future<void> _shareSummary() async {
    if (_summary == null) return;
    await SharePlus.instance.share(
      ShareParams(
        text: _buildShareText(),
        subject: 'WavePass ${_periodTitle(_period)} Sales Summary',
      ),
    );
  }

  Future<void> _exportPdf() async {
    final s = _summary;
    if (s == null) return;
    setState(() => _exportingPdf = true);
    try {
      final rev = (s['revenue'] as Map?) ?? {};
      final cnt = (s['salesCount'] as Map?) ?? {};
      final vch = (s['vouchers'] as Map?) ?? {};
      final rtr = (s['routers'] as Map?) ?? {};
      final plans = (s['topPlans'] as List?) ?? [];

      final doc = pw.Document();
      doc.addPage(
        pw.Page(
          pageFormat: PdfPageFormat.a4,
          margin: const pw.EdgeInsets.all(28),
          build: (_) => pw.Column(
            crossAxisAlignment: pw.CrossAxisAlignment.start,
            children: [
              pw.Text('WavePass Sales Report', style: pw.TextStyle(fontSize: 22, fontWeight: pw.FontWeight.bold)),
              pw.SizedBox(height: 4),
              pw.Text('${s['venueName'] ?? 'Venue'}  •  ${_periodTitle(_period)}', style: const pw.TextStyle(fontSize: 12)),
              pw.Divider(height: 24),
              pw.Row(
                mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                children: [
                  pw.Text('Total Revenue: NGN ${rev['totalNgn'] ?? 0}', style: pw.TextStyle(fontSize: 15, fontWeight: pw.FontWeight.bold)),
                  pw.Text('Total Sales: ${cnt['total'] ?? 0}'),
                ],
              ),
              pw.SizedBox(height: 8),
              pw.Text('Paystack Online: NGN ${rev['onlineNgn'] ?? 0} (${cnt['online'] ?? 0} sales)'),
              pw.Text('Cash / Counter: NGN ${rev['cashNgn'] ?? 0} (${cnt['cash'] ?? 0} sales)'),
              pw.SizedBox(height: 16),
              pw.Text('Vouchers: ${vch['active'] ?? 0} Active | ${vch['unused'] ?? 0} Unused | ${vch['expired'] ?? 0} Expired'),
              pw.Text('Routers: ${rtr['online'] ?? 0} Online / ${rtr['total'] ?? 0} Total'),
              pw.SizedBox(height: 20),
              pw.Text('Top Plans', style: pw.TextStyle(fontSize: 14, fontWeight: pw.FontWeight.bold)),
              pw.SizedBox(height: 8),
              if (plans.isEmpty)
                pw.Text('No plan sales recorded in this period.')
              else
                ...plans.map((p) {
                  final pm = p as Map;
                  return pw.Padding(
                    padding: const pw.EdgeInsets.only(bottom: 6),
                    child: pw.Row(
                      mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                      children: [
                        pw.Text('${pm['planName']} (${pm['count']} sold)'),
                        pw.Text('NGN ${pm['revenueNgn']} (${pm['sharePercent'] ?? 0}%)'),
                      ],
                    ),
                  );
                }),
            ],
          ),
        ),
      );

      final bytes = await doc.save();
      await Printing.sharePdf(bytes: bytes, filename: 'wavepass_sales_$_period.pdf');
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('PDF export error: $e'), backgroundColor: AppColors.accentRed),
        );
      }
    } finally {
      if (mounted) setState(() => _exportingPdf = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = _summary;
    final rev = (s?['revenue'] as Map?) ?? {};
    final cnt = (s?['salesCount'] as Map?) ?? {};
    final vch = (s?['vouchers'] as Map?) ?? {};
    final rtr = (s?['routers'] as Map?) ?? {};
    final plans = (s?['topPlans'] as List?) ?? [];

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
          'Sales Summary',
          style: TextStyle(fontSize: 18, fontWeight: FontWeight.w900, color: AppColors.primary),
        ),
        actions: [
          IconButton(
            key: const Key('sales_summary_share_btn'),
            onPressed: _summary == null ? null : _shareSummary,
            icon: const Icon(Icons.share_rounded, color: AppColors.primary),
            tooltip: 'Share via WhatsApp / Text',
          ),
          IconButton(
            key: const Key('sales_summary_pdf_btn'),
            onPressed: (_summary == null || _exportingPdf) ? null : _exportPdf,
            icon: _exportingPdf
                ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                : const Icon(Icons.picture_as_pdf_rounded, color: AppColors.primary),
            tooltip: 'Export PDF',
          ),
        ],
      ),
      body: Column(
        children: [
          // Period switcher
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 8, 20, 12),
            child: Row(
              children: [
                _periodChip('daily', 'Daily'),
                const SizedBox(width: 8),
                _periodChip('weekly', 'Weekly'),
                const SizedBox(width: 8),
                _periodChip('monthly', 'Monthly'),
              ],
            ),
          ),

          Expanded(
            child: _loading
                ? const Center(child: CircularProgressIndicator())
                : RefreshIndicator(
                    onRefresh: _loadSummary,
                    child: ListView(
                      padding: const EdgeInsets.fromLTRB(20, 4, 20, 28),
                      children: [
                        // Total Revenue Hero Card
                        Container(
                          padding: const EdgeInsets.all(20),
                          decoration: BoxDecoration(
                            color: AppColors.primary,
                            borderRadius: BorderRadius.circular(22),
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                '${_periodTitle(_period).toUpperCase()} REVENUE',
                                style: const TextStyle(fontSize: 10, fontWeight: FontWeight.w800, color: Colors.white70, letterSpacing: 1),
                              ),
                              const SizedBox(height: 8),
                              Text(
                                ActivationCodeService.formatNaira((rev['totalNgn'] as num?)?.toInt() ?? 0),
                                key: const Key('sales_summary_total_revenue'),
                                style: const TextStyle(fontSize: 30, fontWeight: FontWeight.w900, color: Colors.white),
                              ),
                              const SizedBox(height: 6),
                              Text(
                                '${cnt['total'] ?? 0} total sales  •  ${vch['active'] ?? 0} active vouchers',
                                style: const TextStyle(fontSize: 12, color: Colors.white70),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(height: 14),

                        // Cash vs Paystack Breakdown
                        Row(
                          children: [
                            Expanded(
                              child: _metricCard(
                                title: 'Paystack Online',
                                value: ActivationCodeService.formatNaira((rev['onlineNgn'] as num?)?.toInt() ?? 0),
                                subtitle: '${cnt['online'] ?? 0} online orders',
                                icon: Icons.credit_card_rounded,
                                color: AppColors.accentGreen,
                              ),
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: _metricCard(
                                title: 'Cash / Counter',
                                value: ActivationCodeService.formatNaira((rev['cashNgn'] as num?)?.toInt() ?? 0),
                                subtitle: '${cnt['cash'] ?? 0} counter passes',
                                icon: Icons.payments_rounded,
                                color: const Color(0xFFD97706),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 14),

                        // Voucher & Router Health Row
                        Row(
                          children: [
                            Expanded(
                              child: _metricCard(
                                title: 'Vouchers',
                                value: '${vch['total'] ?? 0}',
                                subtitle: '${vch['active'] ?? 0} active • ${vch['unused'] ?? 0} unused',
                                icon: Icons.confirmation_number_rounded,
                                color: AppColors.primary,
                              ),
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: _metricCard(
                                title: 'Routers Online',
                                value: '${rtr['online'] ?? 0}/${rtr['total'] ?? 0}',
                                subtitle: '${rtr['offline'] ?? 0} offline',
                                icon: Icons.router_rounded,
                                color: AppColors.accentGreen,
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 20),

                        // Top Plans
                        const Text(
                          'TOP SELLING PLANS',
                          style: TextStyle(fontSize: 11, fontWeight: FontWeight.w800, color: AppColors.textLight, letterSpacing: 0.8),
                        ),
                        const SizedBox(height: 10),
                        if (plans.isEmpty)
                          Container(
                            padding: const EdgeInsets.all(18),
                            decoration: BoxDecoration(
                              color: AppColors.containerBg,
                              borderRadius: BorderRadius.circular(16),
                              border: Border.all(color: AppColors.cardBorder),
                            ),
                            child: const Text(
                              'No sales recorded in this period yet.',
                              style: TextStyle(fontSize: 12, color: AppColors.textLight),
                            ),
                          )
                        else
                          ...plans.map((p) {
                            final pm = p as Map;
                            final pct = ((pm['sharePercent'] as num?)?.toDouble() ?? 0) / 100.0;
                            return Container(
                              margin: const EdgeInsets.only(bottom: 10),
                              padding: const EdgeInsets.all(14),
                              decoration: BoxDecoration(
                                color: AppColors.containerBg,
                                borderRadius: BorderRadius.circular(16),
                                border: Border.all(color: AppColors.cardBorder),
                              ),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Row(
                                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                                    children: [
                                      Expanded(
                                        child: Text(
                                          pm['planName']?.toString() ?? 'Pass',
                                          style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w800, color: AppColors.primary),
                                        ),
                                      ),
                                      Text(
                                        ActivationCodeService.formatNaira((pm['revenueNgn'] as num?)?.toInt() ?? 0),
                                        style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w900, color: AppColors.accentGreen),
                                      ),
                                    ],
                                  ),
                                  const SizedBox(height: 4),
                                  Text(
                                    '${pm['count'] ?? 0} sold  •  ${pm['sharePercent'] ?? 0}% of revenue',
                                    style: const TextStyle(fontSize: 11, color: AppColors.textLight),
                                  ),
                                  const SizedBox(height: 8),
                                  ClipRRect(
                                    borderRadius: BorderRadius.circular(6),
                                    child: LinearProgressIndicator(
                                      value: pct.clamp(0.0, 1.0),
                                      minHeight: 6,
                                      backgroundColor: AppColors.cardBorder,
                                      color: AppColors.accentGreen,
                                    ),
                                  ),
                                ],
                              ),
                            );
                          }),

                        const SizedBox(height: 14),
                        Row(
                          children: [
                            Expanded(
                              child: OutlinedButton.icon(
                                onPressed: _shareSummary,
                                icon: const Icon(Icons.share_rounded, size: 16),
                                label: const Text('Share WhatsApp', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 12)),
                                style: OutlinedButton.styleFrom(
                                  padding: const EdgeInsets.symmetric(vertical: 12),
                                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                                ),
                              ),
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: ElevatedButton.icon(
                                onPressed: _exportingPdf ? null : _exportPdf,
                                icon: const Icon(Icons.picture_as_pdf_rounded, size: 16, color: Colors.white),
                                label: const Text('Export PDF', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 12, color: Colors.white)),
                                style: ElevatedButton.styleFrom(
                                  backgroundColor: AppColors.primary,
                                  padding: const EdgeInsets.symmetric(vertical: 12),
                                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
          ),
        ],
      ),
    );
  }

  Widget _periodChip(String key, String label) {
    final active = _period == key;
    return Expanded(
      child: GestureDetector(
        key: Key('sales_period_$key'),
        onTap: () {
          if (_period != key) {
            setState(() => _period = key);
            _loadSummary();
          }
        },
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 10),
          decoration: BoxDecoration(
            color: active ? AppColors.primary : AppColors.containerBg,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: active ? AppColors.primary : AppColors.cardBorder),
          ),
          alignment: Alignment.center,
          child: Text(
            label,
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w800,
              color: active ? Colors.white : AppColors.primary,
            ),
          ),
        ),
      ),
    );
  }

  Widget _metricCard({
    required String title,
    required String value,
    required String subtitle,
    required IconData icon,
    required Color color,
  }) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: AppColors.containerBg,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: AppColors.cardBorder),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(icon, size: 16, color: color),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  title,
                  style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: AppColors.textLight),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Text(value, style: TextStyle(fontSize: 18, fontWeight: FontWeight.w900, color: color)),
          const SizedBox(height: 2),
          Text(subtitle, style: const TextStyle(fontSize: 10, color: AppColors.textLight)),
        ],
      ),
    );
  }
}
