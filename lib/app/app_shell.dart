import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import '../core/models.dart';
import '../data/app_controller.dart';
import '../data/app_store.dart';
import '../data/node_view.dart';
import '../platform/kernel_channel.dart';
import '../data/update_service.dart';
import '../ui/widgets/common_widgets.dart';
import '../ui/mock_data.dart';
import '../ui/pages/dashboard_page.dart';
import '../ui/pages/insights_page.dart';
import '../ui/pages/strategy_page.dart';
import '../ui/pages/subscriptions_page.dart';
import '../ui/pages/tools_page.dart';
import '../ui/widgets/exit_node_tile.dart';
import '../ui/widgets/numbered_nav_item.dart';
import '../ui/widgets/status_dot.dart';
import 'app_config.dart';
import 'l10n.dart';
import 'engine_controller.dart';
import 'app_theme.dart';

/// App shell: five-tab navigation （首页 / 代理 / 策略 / 洞察 / 工具）
/// plus shared UI state (connection switch, current exit, per-group
/// exit selections, import-scope prompt preference). Settings live
/// inside the tools tab as a bottom drawer.
///
/// Wide screens (>= [wideBreakpoint]) get a left navigation rail;
/// narrow screens go straight to the page content (no top brand bar;
/// connection status lives on the home tab) with a floating
/// frosted-glass bottom navigation (70px tall, 26px radius,
/// 12px side margins).
/// Pages are lazy-mounted on first visit and then kept alive in an
/// [IndexedStack], so unvisited tabs cost nothing at startup while
/// visited tabs keep their state across switches. Switching plays a
/// 350ms fade-in + rise entrance (skipped under reduced motion).
class AppShell extends StatefulWidget {
  const AppShell({
    super.key,
    required this.appController,
    required this.engine,
  });

  final AppController appController;
  final EngineController engine;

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
  _Module('01', '首页', Icons.home_outlined),
  _Module('02', '代理', Icons.swap_horiz_outlined),
  _Module('03', '策略', Icons.alt_route_outlined),
  _Module('04', '洞察', Icons.insights_outlined),
  _Module('05', '工具', Icons.build_outlined),
];

class _AppShellState extends State<AppShell> with WidgetsBindingObserver {
  AppController get _controller => widget.appController;
  EngineController get _engine => widget.engine;
  int _selectedIndex = 0;

  /// 洞察 → 链路追踪 deep link (domain + request counter).
  String? _simDomain;
  int _simRequestId = 0;

  /// 首页 → 洞察 deep link (target + request counter). The
  /// counter makes every tap a fresh request even when it asks
  /// for the same target/decision as the previous one, so the
  /// insights page re-applies it instead of treating it as a
  /// rebuild with unchanged props.
  InsightsOpenRequest? _insightsOpenRequest;
  int _insightsOpenRequestId = 0;

  /// 洞察 → 加入规则 deep link (prefill + request counter).
  /// Single and batch prefills clear each other: whichever entry
  /// the user used last is the one the editor opens with, never
  /// a stale mix of both.
  InsightRulePrefill? _rulePrefill;
  InsightRuleBatchPrefill? _ruleBatchPrefill;
  int _ruleRequestId = 0;

  /// Tabs mounted so far. Only these get a real page in the stack;
  /// the rest are placeholders until first selected (lazy mount).
  final Set<int> _visited = <int>{0};

  /// Keeps page state alive when the layout flips between the wide
  /// rail and the narrow floating bar (the stack is reparented).
  final GlobalKey _bodyKey = GlobalKey();

  /// False until the first tab switch, so the home page does not
  /// play the entrance animation on cold start.
  bool _switchedOnce = false;

  bool get _connected => _engine.connected;

  void _selectTab(int index) {
    if (index == _selectedIndex && _visited.contains(index)) return;
    setState(() {
      _selectedIndex = index;
      _visited.add(index);
      _switchedOnce = true;
    });
  }

  /// Load-time notices (data migration / salvage / backup
  /// restore) are shown exactly once per shell lifetime.
  bool _loadNoticesShown = false;

  void _maybeShowLoadNotices() {
    if (_loadNoticesShown || !mounted) return;
    final List<String> notices = _controller.loadNotices;
    if (notices.isEmpty) return;
    _loadNoticesShown = true;
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted) return;
      await showDialog<void>(
        context: context,
        builder: (BuildContext dialogContext) => AlertDialog(
          title: Text(context.pick('本地数据提示', 'Local data notice')),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                for (final String notice in notices)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: Text('• $notice'),
                  ),
                Text(
                  context.pick(
                    '详情已记录在日志中心。',
                    'Details are recorded in the log center.',
                  ),
                ),
              ],
            ),
          ),
          actions: <Widget>[
            FilledButton(
              onPressed: () => Navigator.of(dialogContext).pop(),
              child: Text(context.pick('知道了', 'Got it')),
            ),
          ],
        ),
      );
    });
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _maybeShowLoadNotices();
      _maybeAutoCheckUpdate();
      _consumeLaunchAction();
    });
    _engine.addListener(_onEngineChanged);
    WidgetsBinding.instance.addObserver(this);
    _controller.addListener(_onEngineChanged);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _engine.setAppForeground(state == AppLifecycleState.resumed);
    if (state == AppLifecycleState.resumed) _consumeLaunchAction();
  }

  /// App-shortcut deep links （洞察 / 工具）: MainActivity stashes
  /// the action, we consume it on cold start and on resume
  /// (shortcut tap while the app is already running).
  Future<void> _consumeLaunchAction() async {
    final String? action = await KernelChannel.consumeLaunchAction();
    if (!mounted || action == null) return;
    switch (action) {
      case 'insights':
        _selectTab(3);
      case 'tools':
        _selectTab(4);
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _engine.removeListener(_onEngineChanged);
    _controller.removeListener(_onEngineChanged);
    super.dispose();
  }

  /// Last shell-relevant signature (see [_shellSignature]). The
  /// engine notifies on every traffic/log event; rebuilding the
  /// whole shell (and re-deriving every exit) for those is waste
  /// because each page listens to the engine/controller itself.
  /// The shell only rebuilds when something it actually renders
  /// or passes down changed: connection state, nodes, latency
  /// identities, subscriptions, profile, or display settings.
  int? _lastShellSignature;

  void _onEngineChanged() {
    if (!mounted) return;
    _maybeShowLoadNotices();
    final int signature = _shellSignature();
    if (signature == _lastShellSignature) return;
    _lastShellSignature = signature;
    setState(() {});
  }

  int _shellSignature() {
    final settings = _controller.settings;
    return Object.hash(
      _engine.connected,
      _engine.busy,
      _engine.kernelState,
      _engine.kernelVersion,
      identityHashCode(_engine.profile),
      settings.selectedNodeId,
      // Kernel auto-selection moves without a profile change;
      // the power subtitle / rail status read it via
      // currentExitOf, so it belongs in the shell signature.
      Object.hashAll(_engine.groupSelections.entries
          .map((e) => Object.hash(e.key, e.value))),
      settings.askImportScope,
      settings.language,
      settings.themeMode,
      settings.themeId,
      settings.customThemeSeed,
      Object.hashAll(_controller.subscriptions.map(
        (sub) => Object.hash(sub.id, sub.name),
      )),
      // Node fields + detours via the engine fingerprint and
      // latency via its revision counter: hashing every node
      // here ran on every traffic/log notification.
      _engine.nodesFingerprint,
      _controller.latencyRevision,
    );
  }

  /// Auto update check: on startup, when enabled and the last
  /// check is over a day old. Silent unless a newer release
  /// exists; the settings drawer then offers download + install.
  Future<void> _maybeAutoCheckUpdate() async {
    final AppSettings settings = _controller.settings;
    if (!settings.autoCheckUpdate) return;
    final DateTime? last = DateTime.tryParse(settings.lastUpdateCheckAt);
    if (last != null &&
        DateTime.now().difference(last) < const Duration(hours: 24)) {
      return;
    }
    final UpdateCheckResult result = await UpdateService().checkLatest();
    if (!mounted) return;
    _controller.updateSettings((AppSettings s) {
      s.lastUpdateCheckAt = DateTime.now().toIso8601String();
      s.lastUpdateCheckResult = result.summary;
    });
    if (result.info != null && result.info!.isNewer) {
      showSkySnackBar(
        context,
        '发现新版本 ${result.info!.tag}，到工具 → 设置里下载安装',
      );
    }
  }

  Future<void> _toggleConnection() async {
    await _engine.toggleConnection();
    if (!mounted) return;
    final String? error = _engine.lastError;
    if (error != null && !_engine.connected) {
      showSkySnackBar(context, error);
    }
  }

  /// Whether importing a subscription that carries strategy data
  /// prompts for the import scope (settings switch; off = reuse the
  /// last chosen scope silently).
  bool get _askImportScope => _controller.settings.askImportScope;

  void _setAskImportScope(bool value) {
    _controller.setAskImportScope(value);
    setState(() {});
  }

  /// Real exits from imported nodes (empty until the user imports).
  /// Info pseudo-nodes （剩余流量/到期/官网…) are excluded so they can
  /// never become the current/default exit; latency comes from the
  /// shared persisted store the proxy page's speed test writes.
  /// Cached exit list: rebuilt only when the shell signature
  /// changes, so [DashboardPage] receives a stable list identity
  /// across traffic events (its card signatures key off it) and
  /// the per-node source lookup is one map build, not a linear
  /// subscription scan per node.
  List<ExitNode>? _cachedExits;
  int? _cachedExitsSignature;

  List<ExitNode> get _exits {
    final int signature = _lastShellSignature ??= _shellSignature();
    final List<ExitNode>? cached = _cachedExits;
    if (cached != null && _cachedExitsSignature == signature) return cached;
    final Map<String, String> sourceNames = <String, String>{
      for (final sub in _controller.subscriptions) sub.id: sub.name,
    };
    final List<ExitNode> exits = _engine.nodes
        .where((ProxyNode node) => node.isUsableExit)
        .map((ProxyNode node) => exitNodeOf(
              node,
              sourceName: sourceNames[node.subscriptionId] ?? '手动添加',
              latency: _controller.latencyOf(node.id),
            ))
        .toList();
    _cachedExits = exits;
    _cachedExitsSignature = signature;
    return exits;
  }

  String _sourceNameOf(ProxyNode node) {
    for (final sub in _controller.subscriptions) {
      if (sub.id == node.subscriptionId) return sub.name;
    }
    return '手动添加';
  }

  /// Pool the home current-exit card governs — the engine's
  /// one definition, shared with the dashboard and proxy page.
  ExitPool? get _primaryPool => _engine.primaryPool;

  ExitNode? get _selectedExit {
    final List<ExitNode> exits = _exits;
    if (exits.isEmpty) return null;
    // One truth source: the engine resolver (manual pin /
    // kernel current / predicted / chain last hop). Direct,
    // reject and empty pools have no node — never fall back to
    // the legacy persisted pick and dress it up as current.
    final ExitPool? pool = _primaryPool;
    if (pool == null) return null;
    final String? currentId = _engine.currentExitOf(pool).node?.id;
    for (final ExitNode exit in exits) {
      if (exit.id == currentId) return exit;
    }
    return null;
  }

  void _selectExit(ExitNode node) {
    if (node.isInfo) return;
    _controller.setSelectedNodeId(node.id);
    // Manual exit choice also pins the primary pool to that node
    // (engine persists + hot-reloads while connected).
    final ExitPool? pool = _primaryPool;
    if (pool == null) return;
    _engine.setPoolSelector(
      pool.id,
      selectorType: SelectorType.manual,
      selectedNodeId: node.id,
    );
  }

  /// Last built page widget per tab + its input key. The shell
  /// rebuilds on structural changes (connection, latency
  /// records, kernel selection); returning the identical page
  /// widget for tabs whose inputs did not change keeps their
  /// elements from rebuilding behind the visible tab — each
  /// page refreshes itself from engine/controller listeners
  /// (deferred while offstage), and theme/locale changes still
  /// reach them through inherited-widget dependencies.
  final Map<int, (int, Widget)> _pageCache = <int, (int, Widget)>{};

  Widget _pageAt(int index) {
    // Language/theme ride in every key: some pages read them
    // from settings in build without an inherited dependency
    // or a controller listener to rebuild them.
    final settings = _controller.settings;
    final int display = Object.hash(
      settings.language,
      settings.themeMode,
      settings.themeId,
      settings.customThemeSeed,
    );
    final int key = switch (index) {
      0 => Object.hash(display, identityHashCode(_exits), _selectedExit?.id,
          _selectedIndex == 0),
      1 => Object.hash(display, _askImportScope, _selectedIndex == 1),
      2 => Object.hash(display, _ruleRequestId, _selectedIndex == 2),
      3 => Object.hash(display, _insightsOpenRequestId, _selectedIndex == 3),
      _ => Object.hash(display, _simDomain, _simRequestId, _selectedIndex == 4),
    };
    final (int, Widget)? hit = _pageCache[index];
    if (hit != null && hit.$1 == key) return hit.$2;
    final Widget page = _buildPage(index);
    _pageCache[index] = (key, page);
    return page;
  }

  /// Builds one tab page. Only called for visited tabs, so an
  /// unvisited tab's page (and its initState work) never runs.
  Widget _buildPage(int index) {
    switch (index) {
      case 0:
        return DashboardPage(
          engine: _engine,
          controller: _controller,
          exits: _exits,
          selectedExit: _selectedExit,
          onToggleConnection: _toggleConnection,
          onExitSelected: _selectExit,
          // 首页 traffic/session entries jump to 洞察 pre-aimed at
          // the tapped target (and decision filter, when given).
          onOpenInsights: (InsightsOpenRequest request) {
            setState(() {
              _insightsOpenRequest = request;
              _insightsOpenRequestId++;
            });
            _selectTab(3);
          },
          // Lets the home page pause its ring pulse + 1s ticker
          // while another tab is in front (IndexedStack keeps it
          // mounted, so without this it animates off-screen).
          active: _selectedIndex == 0,
        );
      case 1:
        return SubscriptionsPage(
          controller: _controller,
          engine: _engine,
          askImportScope: _askImportScope,
          onAskImportScopeChanged: _setAskImportScope,
          active: _selectedIndex == 1,
        );
      case 2:
        return StrategyPage(
          engine: _engine,
          controller: _controller,
          sourceNameOf: _sourceNameOf,
          rulePrefillDomain: _rulePrefill?.domain,
          rulePrefillPackage: _rulePrefill?.packageName,
          rulePrefillDomains: _ruleBatchPrefill?.domains ?? const <String>[],
          rulePrefillPackages:
              _ruleBatchPrefill?.packageNames ?? const <String>[],
          rulePrefillName: _ruleBatchPrefill?.name ?? _rulePrefill?.name,
          ruleRequestId: _ruleRequestId,
          onOpenInsights: () => _selectTab(3),
          onOpenTrace: () {
            setState(() {
              _simDomain = null;
              _simRequestId++;
            });
            _selectTab(4);
          },
          active: _selectedIndex == 2,
        );
      case 3:
        return InsightsPage(
          engine: _engine,
          controller: _controller,
          active: _selectedIndex == 3,
          openRequest: _insightsOpenRequest,
          openRequestId: _insightsOpenRequestId,
          onSimulateDomain: (String domain) {
            setState(() {
              _simDomain = domain;
              _simRequestId++;
            });
            _selectTab(4);
          },
          onAddRule: (InsightRulePrefill prefill) {
            setState(() {
              _rulePrefill = prefill;
              _ruleBatchPrefill = null;
              _ruleRequestId++;
            });
            _selectTab(2);
          },
          onAddRules: (InsightRuleBatchPrefill prefill) {
            setState(() {
              _ruleBatchPrefill = prefill;
              _rulePrefill = null;
              _ruleRequestId++;
            });
            _selectTab(2);
          },
        );
      default:
        // Tools/settings redraw: the page now takes the controller
        // directly (settings + automation persistence) instead of
        // individual callbacks; network grouping entry was removed.
        return ToolsPage(
          engine: _engine,
          controller: _controller,
          active: _selectedIndex == 4,
          // Real navigation for tools entries that point at the
          // proxy tab （去代理页添加 / 导入节点修复）, instead of a
          // drawer that only closes itself.
          onOpenProxy: () => _selectTab(1),
          simDomain: _simDomain,
          simRequestId: _simRequestId,
        );
    }
  }

  List<Widget> _pages() {
    return <Widget>[
      for (int i = 0; i < _modules.length; i++)
        if (_visited.contains(i))
          _PageEntrance(
            key: ValueKey<int>(i),
            active: i == _selectedIndex,
            entranceOnMount: _switchedOnce,
            child: _pageAt(i),
          )
        else
          SizedBox.shrink(key: ValueKey<int>(i)),
    ];
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        final bool wide = constraints.maxWidth >= AppShell.wideBreakpoint;
        // Read the real keyboard inset here, above the Scaffold:
        // the Scaffold strips viewInsets from its body (it
        // resizes around the keyboard itself), so pages checking
        // `MediaQuery.viewInsetsOf(context).bottom > 0` to hide
        // floating elements / adjust toast margins would always
        // see zero. _RestoredViewInsets puts the true value back
        // for the page subtree; reading it here also rebuilds
        // the shell when the keyboard opens/closes.
        final EdgeInsets viewInsets = MediaQuery.viewInsetsOf(context);
        final Widget body = _RestoredViewInsets(
          viewInsets: viewInsets,
          child: IndexedStack(
            key: _bodyKey,
            index: _selectedIndex,
            children: _pages(),
          ),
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
          extendBody: true,
          body: SafeArea(bottom: false, child: body),
          bottomNavigationBar: _floatingNavBar(),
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
                        Text(AppConfig.tagline,
                            style: AppText.of(context).caption()),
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
                      label: context.tr(_modules[i].label),
                      icon: _modules[i].icon,
                      selected: i == _selectedIndex,
                      onTap: () => _selectTab(i),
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
    final ExitNode? node = _selectedExit;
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
            color: _connected ? context.palette.success : AppColors.neutral,
            label: context.tr(_connected ? '已连接' : '未连接'),
          ),
          const SizedBox(height: AppSpacing.sm),
          Row(
            children: <Widget>[
              RegionBadge(code: node?.regionCode ?? '--', size: 30),
              const SizedBox(width: AppSpacing.sm),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(
                      node?.name ?? context.tr('尚未导入节点'),
                      style: AppText.of(context)
                          .bodySmall(context.palette.textPrimary)
                          .copyWith(fontWeight: FontWeight.w600),
                    ),
                    Text(
                      _connected && node != null
                          ? '${node.protocol} · '
                              '${node.latencyLabel}'
                          : (node?.protocol ?? context.tr('导入订阅后开始')),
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
                onChanged: (bool value) => _toggleConnection(),
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.sm),
          Text(
            '${AppConfig.appName} ${AppConfig.versionLabel}',
            style: AppText.of(context)
                .mono(size: 10.5, color: context.palette.textMuted),
          ),
        ],
      ),
    );
  }

  // ------------------------------------------------------------------
  // Narrow: floating glass navigation
  // ------------------------------------------------------------------
  /// Floating frosted-glass bottom navigation: 70px tall, 26px
  /// radius, 12px side margins, hovering above the safe area.
  Widget _floatingNavBar() {
    final SkyPalette palette = context.palette;
    // The bar grows with the system text scale so tab labels
    // wrap at normal size instead of FittedBox-shrinking
    // (e.g. "Insights" at 2x in a ~59px tab). 94px at 2x still
    // clears the pages' 110px bottom padding with the gap.
    final double textScale = MediaQuery.textScalerOf(context).scale(1);
    final double navHeight = AppSpacing.floatingNavHeight(textScale);
    return SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(
            AppSpacing.md, 0, AppSpacing.md, AppSpacing.floatingNavBottomGap),
        child: Container(
          height: navHeight,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(AppRadius.nav),
            boxShadow: <BoxShadow>[
              BoxShadow(
                color: palette.shadowColor,
                // Blur downgraded 30 → 18, backdrop sigma
                // 18 → 12 (same colours / shape): the frosted
                // bar reads the same, but the backdrop blur —
                // re-rasterised over scrolling content every
                // frame — and the shadow are cheaper.
                blurRadius: 18,
                offset: const Offset(0, 10),
                spreadRadius: -12,
              ),
            ],
          ),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(AppRadius.nav),
            child: BackdropFilter(
              filter: ui.ImageFilter.blur(sigmaX: 12, sigmaY: 12),
              child: Container(
                decoration: BoxDecoration(
                  color: palette.glassBackground,
                  borderRadius: BorderRadius.circular(AppRadius.nav),
                  border: Border.all(color: palette.border),
                ),
                child: Row(
                  children: <Widget>[
                    for (int i = 0; i < _modules.length; i++) _navTab(i),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _navTab(int index) {
    final _Module module = _modules[index];
    final bool selected = index == _selectedIndex;
    final Color primary = context.palette.primarySolid;
    final Color color = selected ? primary : context.palette.textMuted;
    return Expanded(
      child: Semantics(
        button: true,
        selected: selected,
        label: context.tr(module.label),
        onTap: () => _selectTab(index),
        child: ExcludeSemantics(
          child: InkWell(
            onTap: () => _selectTab(index),
            borderRadius: BorderRadius.circular(AppRadius.nav),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: <Widget>[
                Container(
                  width: 56,
                  height: 34,
                  decoration: BoxDecoration(
                    color: selected
                        ? primary.withValues(alpha: 0.16)
                        : AppColors.transparent,
                    borderRadius: BorderRadius.circular(AppRadius.pill),
                  ),
                  child: Icon(module.icon, size: 22, color: color),
                ),
                const SizedBox(height: AppSpacing.xxs),
                Padding(
                  padding:
                      const EdgeInsets.symmetric(horizontal: AppSpacing.xxs),
                  child: Text(
                    context.tr(module.label),
                    maxLines: 2,
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: AppType.label,
                      fontWeight: selected ? FontWeight.w700 : FontWeight.w600,
                      color: selected
                          ? context.palette.textPrimary
                          : context.palette.textMuted,
                    ),
                  ),
                ),
              ],
            ),
          ),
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
          colors: <Color>[AppColors.navGradientStart, AppColors.navGradientEnd],
        ),
        borderRadius: BorderRadius.circular(AppRadius.sm + 2),
        border: Border.all(color: AppColors.accent.withValues(alpha: 0.5)),
      ),
      child: CustomPaint(painter: _BrandMarkPainter()),
    );
  }
}

/// Restores the true [MediaQueryData.viewInsets] (keyboard) for
/// the page subtree. The shell Scaffold removes viewInsets from
/// its body because it resizes around the keyboard itself, which
/// left every in-page `viewInsets.bottom > 0` check (hide the
/// 定位当前 capsule, toast margins) permanently false. Only
/// viewInsets is restored: padding/viewPadding keep the
/// Scaffold's values, where padding.bottom already encodes the
/// floating nav's top edge (see `bottomAboveFloatingNav`).
class _RestoredViewInsets extends StatelessWidget {
  const _RestoredViewInsets({
    required this.viewInsets,
    required this.child,
  });

  final EdgeInsets viewInsets;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return MediaQuery(
      data: MediaQuery.of(context).copyWith(viewInsets: viewInsets),
      child: child,
    );
  }
}

/// Tab-switch entrance: 350ms fade-in with a slight rise, replayed
/// each time the page becomes the active tab. The page itself stays
/// mounted in the stack, so its state is untouched. Under reduced
/// motion (`MediaQuery.disableAnimations`) the page appears settled
/// with no animation.
///
/// Animation budget / first frame:
/// * a non-active page sits under `TickerMode(enabled: false)`,
///   so every ticker inside it (orb pulse, packet streams,
///   previews, expansion animations) is muted off-tab instead
///   of burning frames in the stack; it resumes on return;
/// * the page is raster-cached behind a [RepaintBoundary], so
///   the fade + rise composites the cached page instead of
///   repainting it every entrance frame;
/// * the entrance starts on the frame after the switch, so the
///   switch frame itself only mounts / lays out the incoming
///   page and the animation ticks do not pile onto that same
///   first frame. Switching away mid-entrance stops the
///   controller instead of letting it tick offstage.
class _PageEntrance extends StatefulWidget {
  const _PageEntrance({
    super.key,
    required this.active,
    required this.entranceOnMount,
    required this.child,
  });

  final bool active;

  /// Play the entrance when first mounted (first visit via a tab
  /// switch). False for the cold-start home page.
  final bool entranceOnMount;

  final Widget child;

  @override
  State<_PageEntrance> createState() => _PageEntranceState();
}

class _PageEntranceState extends State<_PageEntrance>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: AppMotion.pageSwitch,
    value: widget.active && widget.entranceOnMount ? 0 : 1,
  );

  late final Animation<double> _fade = CurvedAnimation(
    parent: _controller,
    curve: AppMotion.pageSwitchCurve,
  );

  late final Animation<Offset> _rise = Tween<Offset>(
    begin: const Offset(0, AppMotion.pageSwitchRise),
    end: Offset.zero,
  ).animate(_fade);

  bool _reduceMotion = false;

  /// Invalidates a scheduled entrance start when the page is
  /// switched away (or reduced motion lands) before it fires.
  int _entranceGeneration = 0;

  void _scheduleEntrance() {
    final int generation = ++_entranceGeneration;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || generation != _entranceGeneration) return;
      if (!widget.active || _reduceMotion) return;
      _controller.forward(from: 0);
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reduceMotion = MediaQuery.disableAnimationsOf(context);
    if (_reduceMotion) {
      _entranceGeneration++;
      _controller.value = 1;
    } else if (widget.active && _controller.value == 0) {
      // First visit (mounted by the switch that selected this
      // tab): start after the mount frame, see class doc.
      _scheduleEntrance();
    }
  }

  @override
  void didUpdateWidget(_PageEntrance oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.active && !oldWidget.active) {
      if (_reduceMotion) {
        _controller.value = 1;
      } else {
        // Settled-invisible for the switch frame; the entrance
        // ticks start next frame.
        _controller.value = 0;
        _scheduleEntrance();
      }
    } else if (!widget.active && oldWidget.active) {
      // Switched away mid-entrance: do not tick offstage. The
      // next activation replays from 0 anyway.
      _entranceGeneration++;
      if (_controller.isAnimating) _controller.stop();
      _controller.value = 1;
    }
  }

  @override
  void dispose() {
    _entranceGeneration++;
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return FadeTransition(
      opacity: _fade,
      child: SlideTransition(
        position: _rise,
        child: TickerMode(
          enabled: widget.active,
          child: RepaintBoundary(child: widget.child),
        ),
      ),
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
