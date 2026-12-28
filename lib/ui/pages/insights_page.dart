import 'package:flutter/material.dart';

import '../../app/app_theme.dart';
import '../mock_data.dart';
import '../widgets/common_widgets.dart';
import '../widgets/metric_tile.dart';
import '../widgets/section_card.dart';
import '../widgets/status_dot.dart';

/// 05 洞察 — live connections, traffic ranking and per-exit share.
class InsightsPage extends StatefulWidget {
  const InsightsPage({super.key});

  @override
  State<InsightsPage> createState() => _InsightsPageState();
}

class _InsightsPageState extends State<InsightsPage> {
  int _refreshCount = 0;
  String _sortMode = '流量';

  static const List<Color> _shareColors = <Color>[
    AppColors.accent,
    AppColors.accentMint,
    AppColors.accentBlue,
    AppColors.accentViolet,
    AppColors.warning,
    AppColors.neutral,
  ];

  List<ConnectionRecord> get _sortedConnections {
    final List<ConnectionRecord> list =
        List<ConnectionRecord>.of(MockData.connections);
    switch (_sortMode) {
      case '时长':
        list.sort(
          (ConnectionRecord a, ConnectionRecord b) =>
              b.durationSec.compareTo(a.durationSec),
        );
        break;
      case '应用':
        list.sort(
          (ConnectionRecord a, ConnectionRecord b) =>
              a.appName.compareTo(b.appName),
        );
        break;
      default:
        list.sort(
          (ConnectionRecord a, ConnectionRecord b) =>
              (b.downloadKb + b.uploadKb)
                  .compareTo(a.downloadKb + a.uploadKb),
        );
    }
    return list;
  }

  @override
  Widget build(BuildContext context) {
    final double totalDown = MockData.connections.fold<double>(
      0,
      (double sum, ConnectionRecord c) => sum + c.downloadKb,
    );
    final double totalUp = MockData.connections.fold<double>(
      0,
      (double sum, ConnectionRecord c) => sum + c.uploadKb,
    );
    return ListView(
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.page,
        AppSpacing.page,
        AppSpacing.page,
        110,
      ),
      children: <Widget>[
        PageHeader(
          number: '04',
          title: '洞察',
          subtitle: '实时连接、流量排行与出口占比',
          trailing: OutlinedButton.icon(
            onPressed: () {
              setState(() => _refreshCount++);
              showSkySnackBar(context, '连接列表已刷新（模拟）');
            },
            icon: const Icon(Icons.refresh, size: 17),
            label: Text(_refreshCount == 0 ? '刷新' : '刷新 · $_refreshCount'),
            style: OutlinedButton.styleFrom(
              foregroundColor: context.palette.textSecondary,
              side: BorderSide(color: context.palette.borderStrong),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(AppRadius.pill),
              ),
            ),
          ),
        ),
        const SizedBox(height: AppSpacing.xl),
        ResponsiveGrid(
          minTileWidth: 170,
          maxColumns: 4,
          children: <Widget>[
            MetricTile(
              label: '活动连接',
              value: '${MockData.connections.length}',
              unit: '条',
              detail: 'TCP / UDP 混合',
              accentColor: AppColors.accent,
              icon: Icons.cable_outlined,
            ),
            MetricTile(
              label: '连接下行总量',
              value: (totalDown / 1024).toStringAsFixed(1),
              unit: 'MB',
              detail: '当前连接累计',
              accentColor: AppColors.accent,
              icon: Icons.arrow_downward,
            ),
            MetricTile(
              label: '连接上行总量',
              value: (totalUp / 1024).toStringAsFixed(2),
              unit: 'MB',
              detail: '当前连接累计',
              accentColor: AppColors.accentMint,
              icon: Icons.arrow_upward,
            ),
            const MetricTile(
              label: '今日总流量',
              value: '26.6',
              unit: 'GB',
              detail: '下行 24.1 · 上行 2.5 GB',
              accentColor: AppColors.accentBlue,
              icon: Icons.data_usage_outlined,
            ),
          ],
        ),
        const SizedBox(height: AppSpacing.md),
        _connectionsCard(),
        const SizedBox(height: AppSpacing.md),
        ResponsiveGrid(
          minTileWidth: 360,
          maxColumns: 2,
          children: <Widget>[
            _rankingCard(),
            _shareCard(),
          ],
        ),
      ],
    );
  }

  Widget _connectionsCard() {
    final List<ConnectionRecord> rows = _sortedConnections;
    return SectionCard(
      title: '实时连接',
      subtitle: '每条连接命中的规则与实际出口',
      accentColor: AppColors.accent,
      trailing: ChoiceChips(
        options: const <String>['流量', '时长', '应用'],
        selected: _sortMode,
        onSelected: (String value) => setState(() => _sortMode = value),
      ),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: DataTable(
          headingRowColor: WidgetStateProperty.all<Color>(
            context.palette.surfaceMuted,
          ),
          dividerThickness: 0.6,
          columnSpacing: 28,
          horizontalMargin: AppSpacing.md,
          headingTextStyle: AppText.of(context).caption(context.palette.textSecondary)
              .copyWith(fontWeight: FontWeight.w600),
          columns: const <DataColumn>[
            DataColumn(label: Text('目标主机')),
            DataColumn(label: Text('应用')),
            DataColumn(label: Text('命中规则')),
            DataColumn(label: Text('出口')),
            DataColumn(label: Text('协议')),
            DataColumn(label: Text('上行'), numeric: true),
            DataColumn(label: Text('下行'), numeric: true),
            DataColumn(label: Text('时长'), numeric: true),
          ],
          rows: rows.map((ConnectionRecord record) {
            return DataRow(
              cells: <DataCell>[
                DataCell(
                  Text(
                    record.host,
                    style: AppText.of(context).mono(size: 12.5),
                  ),
                ),
                DataCell(Text(record.appName, style: AppText.of(context).bodySmall())),
                DataCell(TagChip(label: record.ruleName)),
                DataCell(
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      const StatusDot(color: AppColors.success, size: 7),
                      const SizedBox(width: 6),
                      Text(record.exitName, style: AppText.of(context).bodySmall()),
                    ],
                  ),
                ),
                DataCell(
                  Text(
                    record.protocol,
                    style: AppText.of(context).mono(
                      size: 11.5,
                      color: context.palette.textSecondary,
                    ),
                  ),
                ),
                DataCell(
                  Text(
                    formatKb(record.uploadKb),
                    style: AppText.of(context).mono(
                      size: 12,
                      color: AppColors.accentMint,
                    ),
                  ),
                ),
                DataCell(
                  Text(
                    formatKb(record.downloadKb),
                    style: AppText.of(context).mono(size: 12, color: AppColors.accent),
                  ),
                ),
                DataCell(
                  Text(
                    formatDuration(record.durationSec),
                    style: AppText.of(context).mono(
                      size: 12,
                      color: context.palette.textSecondary,
                    ),
                  ),
                ),
              ],
            );
          }).toList(),
        ),
      ),
    );
  }

  Widget _rankingCard() {
    final double maxGb = MockData.trafficRanking.first.gigabytes;
    return SectionCard(
      title: '流量排行',
      subtitle: '今日按目标主机统计',
      accentColor: AppColors.accentMint,
      child: Column(
        children: <Widget>[
          for (int i = 0; i < MockData.trafficRanking.length; i++) ...<Widget>[
            _rankRow(i, MockData.trafficRanking[i], maxGb),
            if (i != MockData.trafficRanking.length - 1)
              const SizedBox(height: AppSpacing.md),
          ],
        ],
      ),
    );
  }

  Widget _rankRow(int index, TrafficRank rank, double maxGb) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Row(
          children: <Widget>[
            Text(
              '${index + 1}',
              style: AppText.of(context).mono(
                size: 12,
                color: context.palette.textMuted,
                weight: FontWeight.w700,
              ),
            ),
            const SizedBox(width: AppSpacing.sm),
            Expanded(
              child: Text(
                rank.name,
                style: AppText.of(context).mono(size: 12.5),
                overflow: TextOverflow.ellipsis,
              ),
            ),
            TagChip(label: rank.category),
            const SizedBox(width: AppSpacing.sm),
            Text(
              '${rank.gigabytes.toStringAsFixed(2)} GB',
              style: AppText.of(context).mono(size: 12.5, weight: FontWeight.w700),
            ),
            const SizedBox(width: AppSpacing.sm),
            SizedBox(
              width: 48,
              child: Text(
                '${rank.sharePercent.toStringAsFixed(1)}%',
                textAlign: TextAlign.right,
                style: AppText.of(context).mono(
                  size: 12,
                  color: context.palette.textSecondary,
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 6),
        SkyProgressBar(
          fraction: maxGb <= 0 ? 0 : rank.gigabytes / maxGb,
          color: index == 0 ? AppColors.accent : AppColors.accentBlue,
        ),
      ],
    );
  }

  Widget _shareCard() {
    return SectionCard(
      title: '出口流量占比',
      subtitle: '今日各出口承载的流量份额',
      accentColor: AppColors.accentViolet,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          ClipRRect(
            borderRadius: BorderRadius.circular(AppRadius.pill),
            child: SizedBox(
              height: 14,
              child: Row(
                children: <Widget>[
                  for (int i = 0; i < MockData.exitShares.length; i++)
                    Expanded(
                      flex:
                          (MockData.exitShares[i].sharePercent * 10).round(),
                      child: Container(
                        color: _shareColors[i % _shareColors.length],
                      ),
                    ),
                ],
              ),
            ),
          ),
          const SizedBox(height: AppSpacing.lg),
          for (int i = 0; i < MockData.exitShares.length; i++) ...<Widget>[
            Row(
              children: <Widget>[
                Container(
                  width: 10,
                  height: 10,
                  decoration: BoxDecoration(
                    color: _shareColors[i % _shareColors.length],
                    borderRadius: BorderRadius.circular(3),
                  ),
                ),
                const SizedBox(width: AppSpacing.sm),
                Expanded(
                  child: Text(
                    MockData.exitShares[i].exitName,
                    style: AppText.of(context).bodySmall(context.palette.textPrimary),
                  ),
                ),
                Text(
                  '${MockData.exitShares[i].sharePercent.toStringAsFixed(1)}%',
                  style: AppText.of(context).mono(size: 13, weight: FontWeight.w700),
                ),
              ],
            ),
            if (i != MockData.exitShares.length - 1)
              const SizedBox(height: AppSpacing.sm),
          ],
        ],
      ),
    );
  }
}
