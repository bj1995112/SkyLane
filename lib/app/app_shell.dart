import 'package:flutter/material.dart';

import '../ui/mock_data.dart';
import '../ui/pages/dashboard_page.dart';
import '../ui/pages/insights_page.dart';
import '../ui/pages/network_page.dart';
import '../ui/pages/settings_page.dart';
import '../ui/pages/strategy_page.dart';
import '../ui/pages/subscriptions_page.dart';
import '../ui/pages/tools_page.dart';
import '../ui/widgets/exit_node_tile.dart';
import '../ui/widgets/numbered_nav_item.dart';
import '../ui/widgets/status_dot.dart';
import 'app_config.dart';
import 'app_theme.dart';

/// App shell: numbered module navigation (01-07) plus shared UI state
/// (connection switch, current exit, per-group exit selections).
///
/// Wide screens (>= [wideBreakpoint]) get a left navigation rail;
/// narrow screens get a top brand bar and a bottom navigation bar.
/// Pages keep their state across tab switches via [IndexedStack].
class AppShell extends StatefulWidget {
  const AppShell({
    super.key,
    required this.themeMode,
    required this.onThemeModeChanged,
  });

  final ThemeMode themeMode;
  final ValueChanged<ThemeMode> onThemeModeChanged;

  /// Width at/above which the left rail layout is used.
  static const double wideBreakpoint = 840;

  @override
  State<AppShell> createState() => _AppShellState();
}

class _Module {
  const _Module(this.number, this.label, this.icon);

  final String number;
  final String label;
  final IconData icon;
}

const List<_Module> _modules = <_Module>[
  _Module('01', '仪表盘', Icons.dashboard_outlined),
  _Module('02', '网络', Icons.hub_outlined),
  _Module('03', '订阅', Icons.rss_feed_outlined),
  _Module('04', '策略', Icons.alt_route_outlined),
  _Module('05', '洞察', Icons.insights_outlined),
  _Module('06', '工具', Icons.build_outlined),
  _Module('07', '设置', Icons.settings_outlined),
];

class _AppShellState extends State<AppShell> {
  int _selectedIndex = 0;
  bool _connected = true;
  String _selectedExitId = 'hk-01';
  final Map<String, String> _groupSelections = <String, String>{
    for (final ExitGroup group in MockData.groups)
      group.id: group.selectedExitId,
  };

  ExitNode get _selectedExit => MockData.exitById(_selectedExitId);

  List<Widget> _pages() {
    return <Widget>[
      DashboardPage(
        connected: _connected,
        onConnectedChanged: (bool value) =>
            setState(() => _connected = value),
        selectedExit: _selectedExit,
        onExitSelected: (ExitNode node) =>
            setState(() => _selectedExitId = node.id),
      ),
      NetworkPage(
        groupSelections: _groupSelections,
        onGroupSelected: (String groupId, String exitId) {
          setState(() => _groupSelections[groupId] = exitId);
        },
      ),
      const SubscriptionsPage(),
      const StrategyPage(),
      const InsightsPage(),
      const ToolsPage(),
      SettingsPage(
        themeMode: widget.themeMode,
        onThemeModeChanged: widget.onThemeModeChanged,
      ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        final bool wide = constraints.maxWidth >= AppShell.wideBreakpoint;
        final Widget body = IndexedStack(
          index: _selectedIndex,
          children: _pages(),
        );
        if (wide) {
          return Scaffold(
            body: Row(
              children: <Widget>[
                _navigationRail(),
                VerticalDivider(
                  width: 1,
                  thickness: 1,
                  color: context.palette.border,
                ),
                Expanded(child: _centered(body)),
              ],
            ),
          );
        }
        return Scaffold(
          body: SafeArea(
            bottom: false,
            child: Column(
              children: <Widget>[
                _topBrandBar(),
                Divider(height: 1, color: context.palette.border),
                Expanded(child: body),
              ],
            ),
          ),
          bottomNavigationBar: _bottomBar(),
        );
      },
    );
  }

  /// Caps content width on very wide windows and centers it.
  Widget _centered(Widget child) {
    return Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 1240),
        child: child,
      ),
    );
  }

  // ------------------------------------------------------------------
  // Wide: left numbered rail
  // ------------------------------------------------------------------
  Widget _navigationRail() {
    return Container(
      width: 236,
      color: context.palette.backgroundRaised,
      child: SafeArea(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Padding(
              padding: const EdgeInsets.fromLTRB(
                AppSpacing.lg,
                AppSpacing.xl,
                AppSpacing.lg,
                AppSpacing.lg,
              ),
              child: Row(
                children: <Widget>[
                  _brandMark(),
                  const SizedBox(width: AppSpacing.md),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Text(
                          AppConfig.appName,
                          style: AppText.of(context).numeric(size: 19),
                        ),
                        Text(AppConfig.tagline, style: AppText.of(context).caption()),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            Padding(
              padding: EdgeInsets.symmetric(horizontal: AppSpacing.lg),
              child: Divider(height: 1, color: context.palette.border),
            ),
            const SizedBox(height: AppSpacing.md),
            Expanded(
              child: ListView(
                padding: EdgeInsets.zero,
                children: <Widget>[
                  for (int i = 0; i < _modules.length; i++)
                    NumberedNavItem(
                      number: _modules[i].number,
                      label: _modules[i].label,
                      icon: _modules[i].icon,
                      selected: i == _selectedIndex,
                      onTap: () => setState(() => _selectedIndex = i),
                    ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.all(AppSpacing.md),
              child: _railStatusCard(),
            ),
          ],
        ),
      ),
    );
  }

  Widget _railStatusCard() {
    final ExitNode node = _selectedExit;
    return Container(
      padding: const EdgeInsets.all(AppSpacing.md),
      decoration: BoxDecoration(
        color: context.palette.surface,
        borderRadius: BorderRadius.circular(AppRadius.md),
        border: Border.all(color: context.palette.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          StatusLabel(
            color: _connected ? AppColors.success : AppColors.neutral,
            label: _connected ? '已连接' : '未连接',
          ),
          const SizedBox(height: AppSpacing.sm),
          Row(
            children: <Widget>[
              RegionBadge(code: node.regionCode, size: 30),
              const SizedBox(width: AppSpacing.sm),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(
                      node.name,
                      style: AppText.of(context).bodySmall(context.palette.textPrimary)
                          .copyWith(fontWeight: FontWeight.w600),
                      overflow: TextOverflow.ellipsis,
                    ),
                    Text(
                      _connected
                          ? '${node.protocol} · ${node.latencyMs} ms'
                          : node.protocol,
                      style: AppText.of(context).mono(
                        size: 11,
                        color: context.palette.textMuted,
                      ),
                    ),
                  ],
                ),
              ),
              Switch(
                value: _connected,
                onChanged: (bool value) =>
                    setState(() => _connected = value),
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.sm),
          Text(
            '${AppConfig.appName} ${AppConfig.versionLabel}',
            style: AppText.of(context).mono(size: 10.5, color: context.palette.textMuted),
          ),
        ],
      ),
    );
  }

  // ------------------------------------------------------------------
  // Narrow: top brand bar + bottom navigation
  // ------------------------------------------------------------------
  Widget _topBrandBar() {
    return Padding(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.lg,
        vertical: AppSpacing.md,
      ),
      child: Row(
        children: <Widget>[
          _brandMark(size: 34),
          const SizedBox(width: AppSpacing.md),
          Text(AppConfig.appName, style: AppText.of(context).numeric(size: 18)),
          const Spacer(),
          StatusLabel(
            color: _connected ? AppColors.success : AppColors.neutral,
            label: _connected
                ? '${_selectedExit.name} · ${_selectedExit.latencyMs} ms'
                : '未连接',
            textColor: context.palette.textSecondary,
          ),
        ],
      ),
    );
  }

  Widget _bottomBar() {
    return Container(
      decoration: const BoxDecoration(
        color: context.palette.backgroundRaised,
        border: Border(
          top: BorderSide(color: context.palette.border),
        ),
      ),
      child: SafeArea(
        top: false,
        child: Row(
          children: <Widget>[
            for (int i = 0; i < _modules.length; i++)
              NumberedNavItem(
                number: _modules[i].number,
                label: _modules[i].label,
                icon: _modules[i].icon,
                selected: i == _selectedIndex,
                compact: true,
                onTap: () => setState(() => _selectedIndex = i),
              ),
          ],
        ),
      ),
    );
  }

  /// SkyLane's own brand mark: a simple drawn "lane" glyph (two rising
  /// strokes with a node dot), not copied artwork.
  Widget _brandMark({double size = 40}) {
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        gradient: const LinearGradient(
          begin: Alignment.bottomLeft,
          end: Alignment.topRight,
          colors: <Color>[Color(0xFF0E3A4A), Color(0xFF123E33)],
        ),
        borderRadius: BorderRadius.circular(AppRadius.sm + 2),
        border: Border.all(color: AppColors.accent.withValues(alpha: 0.5)),
      ),
      child: CustomPaint(painter: _BrandMarkPainter()),
    );
  }
}

class _BrandMarkPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final double w = size.width;
    final double h = size.height;
    final Paint lanePaint = Paint()
      ..color = AppColors.accent
      ..style = PaintingStyle.stroke
      ..strokeWidth = w * 0.09
      ..strokeCap = StrokeCap.round;
    final Paint lanePaint2 = Paint()
      ..color = AppColors.accentMint
      ..style = PaintingStyle.stroke
      ..strokeWidth = w * 0.09
      ..strokeCap = StrokeCap.round;

    // Two converging "lanes" rising to an exit node.
    canvas.drawLine(
      Offset(w * 0.24, h * 0.78),
      Offset(w * 0.58, h * 0.34),
      lanePaint,
    );
    canvas.drawLine(
      Offset(w * 0.46, h * 0.82),
      Offset(w * 0.74, h * 0.40),
      lanePaint2,
    );
    canvas.drawCircle(
      Offset(w * 0.66, h * 0.28),
      w * 0.09,
      Paint()..color = AppColors.accentMint,
    );
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}
