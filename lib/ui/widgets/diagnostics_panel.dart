/// 工具页顶部诊断区：三图标（链路追踪 / 泄漏检测 / 解锁检测）
/// + 选中面板，形态借鉴参考截图，功能全部自写真实。网络诊断
/// 不再占一个纯预告 tab（点开只是「打开网络诊断」按钮），入口
/// 收敛到工具页「诊断」分组的网络诊断行直达全页：
///
/// - 链路追踪：真实 DNS 解析计时 + 按实际编译规则判定
///   （复用 match_simulator）+ 出口节点直连握手计时；路径一跳
///   Android 无 traceroute API，如实标注不支持。
/// - 泄漏检测：经本地混合端口 vs 不经混合端口的出口 IP / IPv6
///   出口对比（与直连不同为正常、一致才疑似泄漏，与首页徽章
///   同一套判定）；EDNS 只作节点解析器信息展示（经所选路径
///   看到的是节点侧解析器、不是内核 DNS 出口，不判 DNS
///   泄漏）；WebRTC 原生无法实测，只报防泄漏开关状态。
/// - 解锁检测：服务 HTTP 可达性（可达/不可达+耗时，可达 ≠ 解锁，明示）；
///   站点与候选域名同源于 net_diagnostics 的单一注册表。
library;

import 'dart:async';

import 'package:flutter/material.dart';

import '../../app/app_theme.dart';
import '../../app/engine_controller.dart';
import '../../app/l10n.dart';
import '../../core/compiler.dart';
import '../../core/match_simulator.dart';
import '../../core/models.dart';
import '../../data/app_controller.dart';
import '../../data/geo_names_zh.dart';
import '../../data/net_diagnostics.dart';
import '../../data/node_probe.dart';
import 'common_widgets.dart';

enum _DiagTab { trace, leak, unlock }

/// Candidate-domain input shared by 链路追踪 / 网络诊断 /
/// 匹配模拟: candidates live inside the field behind a dropdown
/// button instead of铺满一屏 chips. The panel groups 国内 /
/// 国外 presets, user-saved customs (deletable) and optional
/// history; typing while it is open filters, and a new domain
/// can be saved from the panel's first row.
class ProbeDomainField extends StatefulWidget {
  const ProbeDomainField({
    super.key,
    required this.controller,
    required this.customs,
    required this.onAddCustom,
    required this.onDeleteCustom,
    this.onPick,
    this.onChanged,
    this.onSubmitted,
    this.hintText,
    this.style,
    this.keyboardType = TextInputType.url,
    this.minLines = 1,
    this.maxLines = 1,
    this.history = const <String>[],
    this.onClearHistory,
  });

  final TextEditingController controller;
  final List<String> customs;
  final ValueChanged<String> onAddCustom;
  final ValueChanged<String> onDeleteCustom;

  /// Extra action after a candidate is picked (the field text
  /// is already set); e.g. 匹配模拟 runs immediately.
  final ValueChanged<String>? onPick;
  final ValueChanged<String>? onChanged;
  final ValueChanged<String>? onSubmitted;
  final String? hintText;
  final TextStyle? style;
  final TextInputType keyboardType;
  final int minLines;
  final int maxLines;
  final List<String> history;
  final VoidCallback? onClearHistory;

  @override
  State<ProbeDomainField> createState() => _ProbeDomainFieldState();
}

class _ProbeDomainFieldState extends State<ProbeDomainField> {
  bool _open = false;

  /// True once the user types with the panel open: the list
  /// then filters by the input instead of showing everything.
  bool _filtering = false;

  void _pick(String domain) {
    widget.controller.text = domain;
    widget.controller.selection =
        TextSelection.collapsed(offset: domain.length);
    setState(() {
      _open = false;
      _filtering = false;
    });
    widget.onChanged?.call(domain);
    widget.onPick?.call(domain);
  }

  @override
  Widget build(BuildContext context) {
    final SkyPalette palette = context.palette;
    final String current = widget.controller.text;
    final String? normalized = normalizeProbeDomain(current);
    final List<String> customDomains = <String>[
      for (final String domain in <String>{...widget.customs})
        if (!isPresetProbeDomain(domain)) domain,
    ];
    final bool alreadyKnown = normalized != null &&
        (widget.customs.contains(normalized) ||
            isPresetProbeDomain(normalized));
    final String query = current.trim().toLowerCase();
    bool matches(String domain) =>
        !_filtering || query.isEmpty || domain.contains(query);

    Widget header(String label, {Widget? trailing}) => Padding(
          padding: const EdgeInsets.fromLTRB(
              AppSpacing.md, AppSpacing.sm, AppSpacing.sm, 0),
          child: Row(
            children: <Widget>[
              Expanded(
                child: Text(label,
                    style: AppText.of(context).caption(palette.textSecondary)),
              ),
              if (trailing != null) trailing,
            ],
          ),
        );

    Widget row(String domain, IconData icon, {bool deletable = false}) {
      final bool selected = normalized == domain;
      return ListTile(
        dense: true,
        visualDensity: VisualDensity.compact,
        minTileHeight: 44,
        leading: Icon(icon,
            size: 18,
            color: selected ? palette.primarySolid : palette.textMuted),
        title: Text(domain,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: AppType.bodyCompact,
              fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
              color: palette.textPrimary,
            )),
        trailing: deletable
            ? IconButton(
                tooltip: context.pick('删除候选', 'Delete candidate'),
                constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
                icon: const Icon(Icons.close, size: 18),
                onPressed: () {
                  widget.onDeleteCustom(domain);
                  setState(() {});
                },
              )
            : selected
                ? Icon(Icons.check, size: 18, color: palette.primarySolid)
                : null,
        onTap: () => _pick(domain),
      );
    }

    final List<Widget> panel = <Widget>[];
    if (normalized != null && !alreadyKnown) {
      panel.add(ListTile(
        dense: true,
        visualDensity: VisualDensity.compact,
        minTileHeight: 44,
        leading: Icon(Icons.add, size: 18, color: palette.primarySolid),
        title: Text(
            context.pick('存为候选：$normalized', 'Save as candidate: $normalized'),
            style: TextStyle(
                fontSize: AppType.bodyCompact,
                fontWeight: FontWeight.w600,
                color: palette.primarySolid)),
        onTap: () {
          widget.onAddCustom(normalized);
          setState(() {});
        },
      ));
    }
    final List<String> history =
        widget.history.where(matches).take(10).toList();
    if (history.isNotEmpty) {
      panel.add(header(context.pick('历史', 'History'),
          trailing: widget.onClearHistory == null
              ? null
              : TextButton(
                  style: TextButton.styleFrom(
                    minimumSize: const Size(0, 44),
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  onPressed: () {
                    widget.onClearHistory!();
                    setState(() {});
                  },
                  child: Text(context.pick('清空历史', 'Clear history')),
                )));
      panel.addAll(history.map((String d) => row(d, Icons.history)));
    }
    for (final MapEntry<String, List<String>> entry
        in kProbeDomainPresets.entries) {
      final List<String> domains = entry.value.where(matches).toList();
      if (domains.isEmpty) continue;
      panel.add(header(switch (entry.key) {
        '国内' => context.pick('国内', 'Domestic'),
        '国外' => context.pick('国外', 'International'),
        _ => entry.key
      }));
      panel.addAll(domains.map((String d) => row(d, Icons.public_outlined)));
    }
    final List<String> customs = customDomains.where(matches).toList();
    if (customs.isNotEmpty) {
      panel.add(header(context.pick('自定义', 'Custom')));
      panel.addAll(customs
          .map((String d) => row(d, Icons.star_outline, deletable: true)));
    }
    if (panel.isEmpty) {
      panel.add(Padding(
        padding: const EdgeInsets.all(AppSpacing.md),
        child: Text(context.pick('没有匹配的候选网址', 'No matching candidate domains'),
            style: AppText.of(context).caption(palette.textSecondary)),
      ));
    }

    OutlineInputBorder border(Color color) => OutlineInputBorder(
          borderRadius: BorderRadius.circular(AppRadius.lg),
          borderSide: BorderSide(color: color),
        );
    // Icons are overlaid, not InputDecoration prefix/suffix:
    // the decorator centres those vertically, so in the
    // multiline (batch) field they floated mid-field while the
    // text started at the top, and an Align workaround
    // stretched the field height. Overlay tops are derived
    // from the scaled first-line height so icon, dropdown
    // button and first text line share a centre at any text
    // scale.
    final double fontSize = widget.style?.fontSize ?? AppType.body;
    final double lineHeight = MediaQuery.textScalerOf(context).scale(fontSize) *
        (widget.style?.height ?? 1.45);
    final double iconTop =
        AppSpacing.s14 + ((lineHeight - 19) / 2).clamp(0, 24);
    final double buttonTop =
        AppSpacing.s14 + ((lineHeight - 44) / 2).clamp(-10, 24);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Stack(
          children: <Widget>[
            TextField(
              controller: widget.controller,
              keyboardType: widget.keyboardType,
              autocorrect: false,
              minLines: widget.minLines,
              maxLines: widget.maxLines,
              style: widget.style,
              textAlignVertical:
                  widget.maxLines > 1 ? TextAlignVertical.top : null,
              decoration: InputDecoration(
                hintText: widget.hintText,
                // A wrapping hint used to stretch the empty
                // field to two/three lines tall (abnormal
                // height, icons centred against wrapped hint
                // text). One line, ellipsised; callers keep
                // hints short and put explanations in helper
                // copy below the field.
                hintMaxLines: 1,
                filled: true,
                fillColor: palette.background,
                border: border(palette.borderStrong),
                enabledBorder: border(palette.borderStrong),
                focusedBorder: border(palette.primarySolid),
                contentPadding: const EdgeInsets.fromLTRB(
                  44,
                  AppSpacing.s14,
                  52,
                  AppSpacing.s14,
                ),
              ),
              onChanged: (String value) {
                if (_open) setState(() => _filtering = true);
                widget.onChanged?.call(value);
              },
              onSubmitted: widget.onSubmitted,
            ),
            Positioned(
              left: AppSpacing.md,
              top: iconTop,
              child: IgnorePointer(
                child: Icon(Icons.public_outlined,
                    size: 19, color: palette.textMuted),
              ),
            ),
            Positioned(
              right: AppSpacing.xs,
              top: buttonTop,
              child: IconButton(
                tooltip: context.pick('候选网址', 'Candidate domains'),
                constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
                padding: EdgeInsets.zero,
                icon: Icon(_open ? Icons.arrow_drop_up : Icons.arrow_drop_down),
                onPressed: () => setState(() {
                  _open = !_open;
                  _filtering = false;
                }),
              ),
            ),
          ],
        ),
        AnimatedSize(
          duration: MediaQuery.of(context).disableAnimations
              ? Duration.zero
              : AppMotion.micro,
          alignment: Alignment.topCenter,
          child: !_open
              ? const SizedBox.shrink()
              : Container(
                  margin: const EdgeInsets.only(top: AppSpacing.xs),
                  decoration: BoxDecoration(
                    color: palette.surface,
                    borderRadius: BorderRadius.circular(AppRadius.lg),
                    border: Border.all(color: palette.border),
                  ),
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxHeight: 320),
                    child: Material(
                      color: Colors.transparent,
                      clipBehavior: Clip.antiAlias,
                      borderRadius: BorderRadius.circular(AppRadius.lg),
                      child: ListView(
                        shrinkWrap: true,
                        padding: const EdgeInsets.only(bottom: AppSpacing.sm),
                        children: panel,
                      ),
                    ),
                  ),
                ),
        ),
      ],
    );
  }
}

/// One row of the reachability list, built-in or custom.
class _UnlockRowData {
  const _UnlockRowData({
    required this.target,
    required this.enabled,
    required this.onChanged,
    this.result,
    this.onDelete,
  });

  final UnlockTarget target;
  final bool enabled;
  final ValueChanged<bool> onChanged;
  final FetchResult? result;
  final VoidCallback? onDelete;
}

/// One measured path in the leak diagram （出口 IP / DNS 解析器
/// 出口+地区 / IPv6 出口）; null fields are failed fetches.
class _LeakPathValues {
  const _LeakPathValues({this.ip, this.dns, this.dnsGeo, this.v6});

  final String? ip;
  final String? dns;
  final String? dnsGeo;
  final String? v6;
}

class DiagnosticsPanel extends StatefulWidget {
  const DiagnosticsPanel({
    super.key,
    required this.engine,
    required this.controller,
  });

  final EngineController engine;
  final AppController controller;

  @override
  State<DiagnosticsPanel> createState() => _DiagnosticsPanelState();
}

class _TraceStep {
  const _TraceStep({
    required this.title,
    required this.detail,
    this.trailing = '',
    this.ok = true,
  });

  final String title;
  final String detail;
  final String trailing;
  final bool ok;
}

class _DiagnosticsPanelState extends State<DiagnosticsPanel> {
  _DiagTab _tab = _DiagTab.trace;

  EngineController get _engine => widget.engine;

  // -- trace state -----------------------------------------------------------
  final TextEditingController _traceController =
      TextEditingController(text: 'openai.com');
  bool _tracing = false;
  List<_TraceStep>? _traceSteps;
  String? _traceError;

  // -- leak state ------------------------------------------------------------
  bool _leakRunning = false;
  int _leakDone = 0;
  int _leakTotal = 6;
  List<LeakItem>? _leakItems;
  String? _leakNote;

  /// Raw per-path measurements behind the diagram; null before
  /// the first run, individual fields null when that fetch
  /// failed. [_leakProxyNote] says why the mixed-port path was
  /// not measured (disconnected / mixed port closed) instead of
  /// silently showing a second direct fetch as the proxy path.
  _LeakPathValues? _leakDirect;
  _LeakPathValues? _leakProxy;
  String? _leakProxyNote;

  // -- unlock state ----------------------------------------------------------
  bool _unlockRunning = false;
  final Map<String, FetchResult> _unlockResultByName = <String, FetchResult>{};
  final Set<String> _unlockRunningNames = <String>{};
  final TextEditingController _customNameController = TextEditingController();
  final TextEditingController _customUrlController = TextEditingController();
  String? _customError;

  /// Unlock categories whose not-enabled items are expanded.
  /// Default empty: only enabled items (and items holding a
  /// result) are listed, the rest fold under their category
  /// header instead of铺满一屏开关.
  final Set<String> _unlockExpandedCategories = <String>{};

  /// Items switched off during this session stay listed (folding
  /// them away mid-tap would make the row vanish under the
  /// user's finger); the fold applies again next visit.
  final Set<String> _unlockKeptVisibleNames = <String>{};

  @override
  void dispose() {
    _traceController.dispose();
    _customNameController.dispose();
    _customUrlController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // >=44 tap targets for in-panel buttons (Material text
    // button default is 40); per-button styles merge over.
    return Theme(
      data: Theme.of(context).copyWith(
        textButtonTheme: TextButtonThemeData(
          style: TextButton.styleFrom(minimumSize: const Size(0, 44)),
        ),
        outlinedButtonTheme: OutlinedButtonThemeData(
          style: OutlinedButton.styleFrom(minimumSize: const Size(0, 44)),
        ),
        iconButtonTheme: IconButtonThemeData(
          style: IconButton.styleFrom(minimumSize: const Size(44, 44)),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          // Compact segmented control: the three probes share one
          // surface instead of three tall icon tiles pushing the
          // rest of the tools page below the fold.
          Container(
            padding: const EdgeInsets.all(AppSpacing.xxs),
            decoration: BoxDecoration(
              color: context.palette.surface,
              borderRadius: BorderRadius.circular(AppRadius.innerCard),
              border: Border.all(color: context.palette.border),
            ),
            child: Row(
              children: <Widget>[
                for (final (_DiagTab tab, IconData icon, String label)
                    in <(_DiagTab, IconData, String)>[
                  (_DiagTab.trace, Icons.route_outlined, '链路追踪'),
                  (_DiagTab.leak, Icons.water_drop_outlined, '泄漏检测'),
                  (_DiagTab.unlock, Icons.lock_open_outlined, '解锁检测'),
                ])
                  Expanded(child: _tabButton(tab, icon, label)),
              ],
            ),
          ),
          const SizedBox(height: AppSpacing.sm),
          AnimatedSwitcher(
            duration: MediaQuery.of(context).disableAnimations
                ? Duration.zero
                : AppMotion.emphasized,
            switchInCurve: AppMotion.easeOut,
            switchOutCurve: AppMotion.easeIn,
            transitionBuilder: (Widget child, Animation<double> animation) {
              return FadeTransition(
                opacity: animation,
                child: SlideTransition(
                  position: Tween<Offset>(
                    begin: const Offset(0, 0.04),
                    end: Offset.zero,
                  ).animate(animation),
                  child: child,
                ),
              );
            },
            child: Container(
              key: ValueKey<_DiagTab>(_tab),
              padding: const EdgeInsets.all(AppSpacing.cardPadding),
              decoration: BoxDecoration(
                color: context.palette.surface,
                borderRadius: BorderRadius.circular(AppRadius.card),
                border: Border.all(color: context.palette.border),
                boxShadow: <BoxShadow>[
                  BoxShadow(
                    color: context.palette.textPrimary.withValues(alpha: 0.04),
                    blurRadius: 16,
                    offset: const Offset(0, 6),
                  ),
                ],
              ),
              child: switch (_tab) {
                _DiagTab.trace => _tracePanel(context),
                _DiagTab.leak => _leakPanel(context),
                _DiagTab.unlock => _unlockPanel(context),
              },
            ),
          ),
        ],
      ),
    );
  }

  Widget _tabButton(_DiagTab tab, IconData icon, String label) {
    final bool selected = _tab == tab;
    final SkyPalette palette = context.palette;
    return Semantics(
      button: true,
      selected: selected,
      label: context.tr(label),
      child: InkWell(
        onTap: () => setState(() => _tab = tab),
        borderRadius: BorderRadius.circular(AppRadius.md),
        child: AnimatedContainer(
          duration: MediaQuery.of(context).disableAnimations
              ? Duration.zero
              : AppMotion.micro,
          constraints: const BoxConstraints(minHeight: 44),
          padding: const EdgeInsets.symmetric(
            horizontal: AppSpacing.xs,
            vertical: AppSpacing.sm,
          ),
          decoration: BoxDecoration(
            color: selected
                ? palette.primarySolid.withValues(alpha: 0.14)
                : AppColors.transparent,
            borderRadius: BorderRadius.circular(AppRadius.md),
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: <Widget>[
              Icon(
                icon,
                size: 18,
                color: selected ? palette.primarySolid : palette.textMuted,
              ),
              const SizedBox(width: AppSpacing.xs),
              Flexible(
                child: Text(
                  context.tr(label),
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: AppType.bodyCompact,
                    fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                    color:
                        selected ? palette.textPrimary : palette.textSecondary,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// Unified empty state for the four panels before first run.
  Widget _emptyHint(IconData icon, String text) {
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.md,
        vertical: AppSpacing.lg,
      ),
      decoration: BoxDecoration(
        color: context.palette.background,
        borderRadius: BorderRadius.circular(AppRadius.innerCard),
        border: Border.all(color: context.palette.border),
      ),
      child: Row(
        children: <Widget>[
          Icon(icon, size: 22, color: context.palette.textMuted),
          const SizedBox(width: AppSpacing.md),
          Expanded(child: Text(text, style: AppText.of(context).bodySmall())),
        ],
      ),
    );
  }

  /// Unified loading bar shown while any panel probe runs.
  Widget _loadingBar(String label) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        const SizedBox(height: AppSpacing.md),
        const LinearProgressIndicator(minHeight: 3),
        const SizedBox(height: AppSpacing.sm),
        Text(label, style: AppText.of(context).caption()),
      ],
    );
  }

  /// Unified status pill (正常/注意/异常/未判定）.
  Widget _statusPill(String label, Color color) {
    return Container(
      padding: const EdgeInsets.symmetric(
          horizontal: AppSpacing.sm, vertical: AppSpacing.xxs),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(AppRadius.pill),
      ),
      child: Text(
        label,
        style: TextStyle(
          fontSize: AppType.labelLarge,
          fontWeight: FontWeight.w700,
          color: color,
        ),
      ),
    );
  }

  // -------------------------------------------------------------------------
  // 链路追踪
  // -------------------------------------------------------------------------

  Widget _tracePanel(BuildContext context) {
    final bool stacked = MediaQuery.textScalerOf(context).scale(1) > 1.25 ||
        MediaQuery.sizeOf(context).width < 360;
    final Widget domainField = ProbeDomainField(
      controller: _traceController,
      hintText: '域名，如 openai.com',
      // Merged view: custom reachability targets also
      // appear as candidates here, one custom site
      // everywhere.
      customs: mergedCustomProbeDomains(
        customProbeDomains: widget.controller.settings.customProbeDomains,
        customUnlockTargets: widget.controller.settings.customUnlockTargets,
      ),
      onChanged: (_) => setState(() {}),
      onSubmitted: (_) => _runTrace(),
      onAddCustom: (String domain) {
        widget.controller.updateSettings((settings) {
          if (!settings.customProbeDomains.contains(domain)) {
            settings.customProbeDomains.add(domain);
          }
          // Same site in the reachability list too,
          // disabled until the user opts it into a
          // run there.
          final bool represented = siteEntryForDomain(domain) != null ||
              settings.customUnlockTargets.any(
                (CustomUnlockTarget t) => customTargetDomain(t) == domain,
              );
          if (!represented) {
            settings.customUnlockTargets.add(CustomUnlockTarget(
              name: domain,
              url: 'https://$domain',
              enabled: false,
            ));
          }
        });
        setState(() {});
      },
      onDeleteCustom: (String domain) {
        // Deleting the custom site removes it from
        // both lists, so it does not resurface via
        // the merge.
        widget.controller.updateSettings((settings) {
          settings.customProbeDomains.remove(domain);
          settings.customUnlockTargets.removeWhere(
            (CustomUnlockTarget t) => customTargetDomain(t) == domain,
          );
        });
        setState(() {});
      },
    );
    final Widget traceButton = FilledButton(
      onPressed: _tracing ? null : _runTrace,
      style: FilledButton.styleFrom(
        backgroundColor: context.palette.capsuleSelected,
        foregroundColor: context.palette.capsuleSelectedText,
        minimumSize: const Size(0, 44),
        padding: const EdgeInsets.symmetric(
            horizontal: AppSpacing.s22, vertical: AppSpacing.s14),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppRadius.md),
        ),
      ),
      child: Text(_tracing ? '追踪中…' : '追踪'),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        if (stacked) ...<Widget>[
          domainField,
          const SizedBox(height: AppSpacing.sm),
          Align(alignment: Alignment.centerRight, child: traceButton),
        ] else
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Expanded(child: domainField),
              const SizedBox(width: AppSpacing.sm),
              traceButton,
            ],
          ),
        if (_tracing) _loadingBar('正在解析 DNS、判定规则并测出口握手…'),
        if (!_tracing &&
            _traceSteps == null &&
            _traceError == null) ...<Widget>[
          const SizedBox(height: AppSpacing.md),
          _emptyHint(Icons.route_outlined, '输入域名后点「追踪」，逐跳看 DNS、流分类、流策略与出口。'),
        ],
        if (_traceError != null) ...<Widget>[
          const SizedBox(height: AppSpacing.sm),
          Text(
            _traceError!,
            style: TextStyle(
                color: context.palette.danger, fontSize: AppType.bodyCompact),
          ),
        ],
        if (_traceSteps != null) ...<Widget>[
          const SizedBox(height: AppSpacing.lg),
          for (int i = 0; i < _traceSteps!.length; i++)
            _staggeredStep(i, _traceSteps!.length),
          const SizedBox(height: AppSpacing.sm),
          Text(
            '判定按 TCP 443 / TLS、连接时实际编译的 route.rules 逐条进行；'
            'DNS 为系统解析器实测（已连接时经 TUN，可能是 FakeIP）；'
            '出口握手为直连节点地址的 TCP 建连耗时，不代表经代理延迟。',
            style: AppText.of(context).caption(),
          ),
        ],
      ],
    );
  }

  /// Steps light up one by one (fade + rise + dot scale) so the
  /// chain reads in order; instant when animations are disabled.
  Widget _staggeredStep(int index, int total) {
    final bool reduce = MediaQuery.of(context).disableAnimations;
    return TweenAnimationBuilder<double>(
      tween: Tween<double>(begin: 0, end: 1),
      duration: reduce
          ? Duration.zero
          : Duration(milliseconds: 320 + index * AppMotion.staggerStepLongMs),
      curve: AppMotion.easeOut,
      builder: (BuildContext context, double value, Widget? child) {
        final double totalMs = 320 + index * 260;
        final double t =
            ((value * totalMs - index * 260) / 320).clamp(0.0, 1.0);
        return Opacity(
          opacity: t,
          child: Transform.translate(
            offset: Offset(0, (1 - t) * 12),
            child: child,
          ),
        );
      },
      child: _timelineRow(
        _traceSteps![index],
        last: index == total - 1,
        stepIndex: index,
      ),
    );
  }

  /// Trailing label with count-up for the ms figure it carries.
  Widget _countUpTrailing(String trailing, Color color, int stepIndex) {
    final RegExpMatch? match = RegExp(r'(\d+)\s*ms').firstMatch(trailing);
    final TextStyle style = TextStyle(
      fontSize: AppType.bodyCompact,
      fontWeight: FontWeight.w600,
      color: color,
    );
    if (match == null || MediaQuery.of(context).disableAnimations) {
      return Text(trailing, style: style, textAlign: TextAlign.right);
    }
    final int target = int.parse(match.group(1)!);
    return TweenAnimationBuilder<int>(
      tween: IntTween(begin: 0, end: target),
      duration:
          Duration(milliseconds: 500 + stepIndex * AppMotion.staggerStepLongMs),
      curve: AppMotion.easeOut,
      builder: (BuildContext context, int value, Widget? child) {
        return Text(
          trailing.replaceFirst(match.group(0)!, '$value ms'),
          style: style,
        );
      },
    );
  }

  Widget _timelineRow(_TraceStep step,
      {required bool last, int stepIndex = 0}) {
    final SkyPalette palette = context.palette;
    final Color dot = step.ok ? palette.success : palette.warning;
    return IntrinsicHeight(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Column(
            children: <Widget>[
              Container(
                width: 13,
                height: 13,
                margin: const EdgeInsets.only(top: AppSpacing.s3),
                decoration: BoxDecoration(
                  color: dot,
                  shape: BoxShape.circle,
                  boxShadow: <BoxShadow>[
                    BoxShadow(
                      color: dot.withValues(alpha: 0.35),
                      blurRadius: 6,
                    ),
                  ],
                ),
              ),
              if (!last)
                Expanded(
                  child: Container(width: 2, color: palette.border),
                ),
            ],
          ),
          const SizedBox(width: AppSpacing.md),
          Expanded(
            child: Padding(
              padding: EdgeInsets.only(bottom: last ? 0 : AppSpacing.lg),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Expanded(
                        child: Text(
                          step.title,
                          style: const TextStyle(
                            fontSize: AppType.title,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                      if (step.trailing.isNotEmpty) ...<Widget>[
                        const SizedBox(width: AppSpacing.sm),
                        Flexible(
                          child:
                              _countUpTrailing(step.trailing, dot, stepIndex),
                        ),
                      ],
                    ],
                  ),
                  if (step.detail.isNotEmpty) ...<Widget>[
                    const SizedBox(height: AppSpacing.xxs),
                    Text(
                      step.detail,
                      style: AppText.of(context).bodySmall(),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _runTrace() async {
    if (_tracing) return;
    final SimInput? parsed = parseSimTarget(_traceController.text);
    if (parsed == null || parsed.domain == null) {
      setState(() {
        _traceError = '请输入完整域名，例如 openai.com';
        _traceSteps = null;
      });
      return;
    }
    final String domain = parsed.domain!;
    setState(() {
      _tracing = true;
      _traceError = null;
    });
    try {
      final bool connected = _engine.connected;
      final RoutingProfile profile = _engine.profile;

      // Real DNS resolution, timed.
      final TimedLookup lookup = await lookupTimed(domain);

      // Routing verdict from the actual compiled rules.
      final SimOutcome outcome = await simulateCompiledConfig(
        _engine.compiledConfigForSimulation(),
        profile,
        SimInput(
          domain: domain,
          port: parsed.port ?? 443,
          network: 'tcp',
          protocol: 'tls',
          // Feed the real DNS answers in so geoip/private-IP
          // rules decide for real, not as unknown.
          resolvedIps: lookup.addresses,
          dnsMs: lookup.ms,
          dnsError: lookup.error,
        ),
      );
      final String outboundTag = outcome.outboundTag;
      final tags = compileTags(profile, _engine.nodes);

      // Map the outbound tag back to pool / policy / node.
      ExitPool? pool;
      for (final ExitPool p in profile.pools) {
        if (tags.poolTags[p.id] == outboundTag) pool = p;
      }
      FlowPolicy? policy;
      if (pool != null) {
        for (final FlowPolicy p in profile.policies) {
          if (p.enabled && p.poolId == pool.id) {
            policy = p;
            break;
          }
        }
      }
      ProxyNode? exitNode;
      String exitHow = '';
      if (pool != null) {
        final String? kernelId = _engine.kernelSelectedNodeId(pool);
        final String? manualId = policy?.selectedNodeId ?? pool.selectedNodeId;
        final List<ProxyNode> members = _engine.poolMembers(pool);
        ProxyNode? byId(String? id) {
          if (id == null) return null;
          for (final ProxyNode n in members) {
            if (n.id == id) return n;
          }
          return null;
        }

        exitNode = byId(kernelId) ?? byId(manualId);
        if (exitNode != null) {
          exitHow = kernelId != null ? '组内选中（内核上报）' : '手动指定';
        } else if (members.isNotEmpty) {
          // No selection reported: show a member for the handshake
          // probe but label it as a sample, not the chosen exit.
          exitNode = members.first;
          exitHow = connected ? '由内核自动选择（以下为成员样本）' : '未连接（以下为成员样本）';
        }
      } else {
        final String? nodeId = tags.tagToNodeId[outboundTag];
        if (nodeId != null) {
          for (final ProxyNode n in _engine.nodes) {
            if (n.id == nodeId) exitNode = n;
          }
          exitHow = '策略直达节点';
        }
      }

      // Exit handshake timing (direct socket, labelled as such).
      HandshakeResult? handshake;
      if (exitNode != null) {
        handshake = isTcpProbeable(exitNode.protocol)
            ? await tcpHandshakeTimed(exitNode.server, exitNode.port)
            : const HandshakeResult(unsupported: true);
      } else if (outboundTag == 'direct' && lookup.firstV4 != null) {
        handshake = await tcpHandshakeTimed(
          lookup.firstV4!,
          parsed.port ?? 443,
        );
      }

      final SimRuleStep? hit = outcome.hit;
      final String classDetail = hit == null
          ? '无策略命中，落到兜底 route.final'
          : '第 ${hit.index + 1} 条规则命中'
              '${hit.detail.isEmpty ? '' : ' · ${hit.detail}'}'
              '${outcome.certain ? '' : '（更靠前有无法判定规则，为候选结果）'}';
      final String policyDetail = switch (outboundTag) {
        'direct' => '本地直连',
        'reject' => '拦截',
        'hijack-dns' => 'DNS 劫持',
        _ => policy != null
            ? '${policy.name} · 分类「${policy.flowClass.name}」'
            : '出口组：${pool?.name ?? outboundTag}',
      };
      final String exitDetail = switch (outboundTag) {
        'direct' => '直连目标 ${lookup.firstV4 ?? domain}:${parsed.port ?? 443}',
        'reject' => '连接将被拒绝，无出口',
        'hijack-dns' => 'DNS 请求由内核接管处理',
        _ => exitNode == null
            ? '出口组无可用成员'
            : '${exitNode.name} · $exitHow\n'
                '${exitNode.server}:${exitNode.port}',
      };

      if (!mounted) return;
      setState(() {
        _tracing = false;
        _traceSteps = <_TraceStep>[
          _TraceStep(
            title: '入站',
            detail: 'TUN · VpnService',
            trailing: connected ? '已连接' : '未连接',
            ok: connected,
          ),
          _TraceStep(
            title: 'DNS',
            detail: lookup.ok
                ? '$domain → ${lookup.addresses.take(3).join('、')}'
                    '${connected ? '（经 TUN 解析）' : ''}'
                : '解析失败：${lookup.error ?? '未知错误'}',
            trailing: lookup.ms != null ? '${lookup.ms} ms' : '',
            ok: lookup.ok,
          ),
          _TraceStep(
            title: '流分类',
            detail: classDetail,
            trailing: outcome.certain ? '确定' : '候选',
            ok: outcome.certain,
          ),
          _TraceStep(
            title: '流策略',
            detail: policyDetail,
            trailing: pool != null ? '出口组：${pool.name}' : '',
          ),
          _TraceStep(
            title: '出口',
            detail: exitDetail,
            trailing: handshake == null
                ? ''
                : handshake.unsupported
                    ? 'UDP 协议无 TCP 握手'
                    : handshake.ok
                        ? '直连握手 ${handshake.ms} ms'
                        : '握手失败 · ${handshake.error}',
            ok: handshake?.ok ?? outboundTag != 'reject',
          ),
          const _TraceStep(
            title: '路径',
            detail: '不支持当前平台（Android 无 traceroute 接口，无法逐跳探测）',
            ok: false,
          ),
        ];
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _tracing = false;
        _traceError = '追踪失败：$e';
      });
    }
  }

  // -------------------------------------------------------------------------
  // 泄漏检测
  // -------------------------------------------------------------------------

  Widget _leakPanel(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Text(
          '对比经本地混合端口（内核路由决定出口）与不经混合端口（直连基线）'
          '两条路径的出口 IP 与 IPv6 出口：与直连不同为正常，一致才疑似'
          '泄漏（与首页徽章同一口径）。节点解析器（EDNS）只作信息展示，'
          '不判定 DNS 泄漏。',
          style: AppText.of(context).bodySmall(),
        ),
        const SizedBox(height: AppSpacing.md),
        SkyPrimaryButton(
          label: _leakRunning ? '检测中…' : '开始检测',
          onPressed: _leakRunning ? null : _runLeak,
        ),
        if (_leakRunning) ...<Widget>[
          const SizedBox(height: AppSpacing.md),
          Row(
            children: <Widget>[
              SizedBox(
                width: 44,
                height: 44,
                child: Stack(
                  alignment: Alignment.center,
                  children: <Widget>[
                    CircularProgressIndicator(
                      value: _leakTotal == 0 ? null : _leakDone / _leakTotal,
                      strokeWidth: 4,
                    ),
                    Text(
                      '$_leakDone/$_leakTotal',
                      style: const TextStyle(
                        fontSize: AppType.labelLarge,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: AppSpacing.md),
              Expanded(
                child: Text(
                  '正在对比两条路径的出口 IP、DNS 与 IPv6…',
                  style: AppText.of(context).bodySmall(),
                ),
              ),
            ],
          ),
        ],
        const SizedBox(height: AppSpacing.md),
        _leakDiagram(context),
        if (!_leakRunning && _leakItems == null) ...<Widget>[
          const SizedBox(height: AppSpacing.md),
          _emptyHint(Icons.water_drop_outlined,
              '尚未检测。点「开始检测」对比真实 IP、IPv6 与 WebRTC，节点解析器作信息展示。'),
        ],
        if (_leakNote != null) ...<Widget>[
          const SizedBox(height: AppSpacing.sm),
          Text(_leakNote!, style: AppText.of(context).caption()),
        ],
        if (_leakItems != null) ...<Widget>[
          const SizedBox(height: AppSpacing.md),
          for (final LeakItem item in _leakItems!) _leakRow(item),
        ],
      ],
    );
  }

  Widget _leakRow(LeakItem item) {
    final SkyPalette palette = context.palette;
    final (IconData icon, Color color, String label) = switch (item.verdict) {
      LeakVerdict.ok => (Icons.check_circle_outline, palette.success, '正常'),
      LeakVerdict.warn => (Icons.warning_amber_outlined, palette.warning, '注意'),
      LeakVerdict.unknown => (Icons.help_outline, palette.textMuted, '无法判定'),
      LeakVerdict.info => (Icons.info_outline, palette.textMuted, '信息'),
    };
    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpacing.md),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Icon(icon, size: 20, color: color),
          const SizedBox(width: AppSpacing.sm),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Wrap(
                  spacing: AppSpacing.sm,
                  runSpacing: AppSpacing.xs,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: <Widget>[
                    Text(
                      item.title,
                      style: const TextStyle(
                        fontSize: AppType.body,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    _statusPill(label, color),
                  ],
                ),
                const SizedBox(height: AppSpacing.xxs),
                Text(item.detail, style: AppText.of(context).bodySmall()),
              ],
            ),
          ),
        ],
      ),
    );
  }

  /// Two-path diagram: 本机 -> 不经混合端口 / 经混合端口 ->
  /// 出口 IP、DNS 解析器、IPv6 实测值. Shown before the first
  /// run with 未测 placeholders so the comparison being made is
  /// visible, and filled with the actual values (DNS geo
  /// included) afterwards; an unmeasured proxy path says why
  /// instead of mirroring the direct values.
  Widget _leakDiagram(BuildContext context) {
    final SkyPalette palette = context.palette;
    final bool measured = _leakItems != null;
    final String? proxyNote = _leakProxyNote ??
        (!_engine.connected
            ? '未连接，未测'
            : _engine.profile.mixedPort <= 0
                ? '混合端口关闭，未测'
                : null);

    // Full-width info rows (same shape as network_card's detail
    // _row): fixed-width label, value in Expanded so long values
    // (IPv6 exit, DNS resolver + geo) wrap instead of being
    // ellipsised inside a capped-width chip. DNS geo rides as a
    // second, smaller grey line under the resolver value.
    Widget infoRow(String label, String? value, {String? subValue}) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: AppSpacing.xxs),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            SizedBox(
              width: 88,
              child: Text(
                label,
                style: AppText.of(context).bodySmall(palette.textSecondary),
              ),
            ),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(
                    value ?? (measured ? '未测到' : '未测'),
                    style: AppText.of(context).body().copyWith(
                          fontSize: AppType.bodyCompact,
                          fontWeight: FontWeight.w600,
                          color: value == null
                              ? palette.textMuted
                              : palette.textPrimary,
                        ),
                  ),
                  if (subValue != null && subValue.trim().isNotEmpty)
                    Text(
                      subValue.trim(),
                      style: AppText.of(context).caption(palette.textSecondary),
                    ),
                ],
              ),
            ),
          ],
        ),
      );
    }

    Widget pathRow({
      required IconData icon,
      required String title,
      required String subtitle,
      required _LeakPathValues? values,
      String? note,
    }) {
      return Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Column(
            children: <Widget>[
              Icon(icon, size: 20, color: palette.primarySolid),
              Container(
                width: 2,
                height: 28,
                margin: const EdgeInsets.only(top: AppSpacing.xxs),
                color: palette.border,
              ),
            ],
          ),
          const SizedBox(width: AppSpacing.sm),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Wrap(
                  spacing: AppSpacing.sm,
                  runSpacing: AppSpacing.xs,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: <Widget>[
                    Text(
                      title,
                      style: const TextStyle(
                        fontSize: AppType.bodyCompact,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    if (note != null) _statusPill(note, palette.textMuted),
                  ],
                ),
                Text(subtitle, style: AppText.of(context).caption()),
                const SizedBox(height: AppSpacing.xs),
                infoRow('出口 IP', values?.ip),
                infoRow(
                  '节点解析器',
                  values?.dns,
                  // EDNS geo follows the UI language, same
                  // mapping as the home network card.
                  subValue: values?.dns == null
                      ? null
                      : geoFreeformLabel(values!.dnsGeo,
                          chinese: !context.l10n.isEnglish),
                ),
                infoRow('IPv6 出口', values?.v6),
              ],
            ),
          ),
        ],
      );
    }

    return Container(
      padding: const EdgeInsets.all(AppSpacing.md),
      decoration: BoxDecoration(
        color: palette.background,
        borderRadius: BorderRadius.circular(AppRadius.innerCard),
        border: Border.all(color: palette.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Row(
            children: <Widget>[
              Icon(Icons.phone_android_outlined,
                  size: 18, color: palette.textSecondary),
              const SizedBox(width: AppSpacing.xs),
              Text(
                '本机两条路径实测',
                style: TextStyle(
                  fontSize: AppType.bodyCompact,
                  fontWeight: FontWeight.w700,
                  color: palette.textPrimary,
                ),
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.md),
          pathRow(
            icon: Icons.alt_route_outlined,
            title: '不经混合端口',
            subtitle: _engine.connected ? '本机直连基线（本应用排除出 TUN）' : '本机直连（基线）',
            values: _leakDirect,
          ),
          const SizedBox(height: AppSpacing.md),
          pathRow(
            icon: Icons.hub_outlined,
            title: '经本地混合端口',
            subtitle: '内核路由决定出口；与直连不同为正常，一致才疑似泄漏',
            values: _leakProxy,
            note: measured || _leakRunning ? _leakProxyNote : proxyNote,
          ),
        ],
      ),
    );
  }

  Future<void> _runLeak() async {
    if (_leakRunning) return;
    final int mixedPort = _engine.profile.mixedPort;
    final bool connected = _engine.connected;
    // The mixed-port path only exists while connected with the
    // port open; fetching it otherwise would either fail against
    // a dead port or (port 0) silently repeat the direct path
    // and read as a perfect match.
    final bool mixedAvailable = connected && mixedPort > 0;
    setState(() {
      _leakRunning = true;
      _leakDone = 0;
      _leakTotal = mixedAvailable ? 6 : 3;
      _leakProxyNote = mixedAvailable
          ? null
          : connected
              ? '混合端口关闭，未测'
              : '未连接，未测';
      _leakNote = !connected
          ? '当前未连接，以下为本机真实出口基线；连接后再测才能判定泄漏。'
          : mixedAvailable
              ? null
              : '本地混合端口已关闭，只能测不经混合端口一条路径，'
                  '无法对比判定；请在设置中开启混合端口后重测。';
    });
    try {
      Future<FetchResult> tracked(Future<FetchResult> future) {
        return future.whenComplete(() {
          if (mounted) setState(() => _leakDone++);
        });
      }

      // Each EDNS fetch reads kEdnsUrl afresh, minting a unique
      // random subdomain per path so neither resolution can be
      // answered from the other path's cache.
      final List<FetchResult> results = await Future.wait(<Future<FetchResult>>[
        tracked(fetchText(kPublicIpUrl)),
        if (mixedAvailable)
          tracked(fetchText(kPublicIpUrl, proxyPort: mixedPort)),
        tracked(fetchText(kEdnsUrl)),
        if (mixedAvailable) tracked(fetchText(kEdnsUrl, proxyPort: mixedPort)),
        tracked(fetchText(kPublicIp6Url)),
        if (mixedAvailable)
          tracked(fetchText(kPublicIp6Url, proxyPort: mixedPort)),
      ]);
      final FetchResult directIpResult = results[0];
      final FetchResult? proxyIpResult = mixedAvailable ? results[1] : null;
      final int dnsIndex = mixedAvailable ? 2 : 1;
      final ({String ip, String geo})? directDns =
          parseEdnsDns(results[dnsIndex].body);
      final ({String ip, String geo})? proxyDns =
          mixedAvailable ? parseEdnsDns(results[3].body) : null;
      final String? directV6 =
          parseIpifyIp(results[mixedAvailable ? 4 : 2].body);
      final String? proxyV6 =
          mixedAvailable ? parseIpifyIp(results[5].body) : null;
      if (!mounted) return;
      setState(() {
        _leakRunning = false;
        _leakDirect = _LeakPathValues(
          ip: parseIpifyIp(directIpResult.body),
          dns: directDns?.ip,
          dnsGeo: directDns?.geo,
          v6: directV6,
        );
        _leakProxy = mixedAvailable
            ? _LeakPathValues(
                ip: parseIpifyIp(proxyIpResult!.body),
                dns: proxyDns?.ip,
                dnsGeo: proxyDns?.geo,
                v6: proxyV6,
              )
            : null;
        _leakItems = leakVerdicts(
          connected: connected,
          mixedAvailable: mixedAvailable,
          directIp: _leakDirect!.ip,
          proxyIp: _leakProxy?.ip,
          directDns: directDns?.ip,
          proxyDns: proxyDns?.ip,
          directDnsGeo: directDns?.geo,
          proxyDnsGeo: proxyDns?.geo,
          directV6: directV6,
          proxyV6: proxyV6,
          ipv6Mode: widget.controller.settings.ipv6Mode,
          webrtcProtection: widget.controller.settings.webrtcLeakProtection,
          chinese: !context.l10n.isEnglish,
        );
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _leakRunning = false;
        _leakNote = '检测失败：$e';
      });
    }
  }

  // -------------------------------------------------------------------------
  // 解锁检测
  // -------------------------------------------------------------------------

  Widget _unlockPanel(BuildContext context) {
    final int mixedPort = _engine.profile.mixedPort;
    final settings = widget.controller.settings;
    // Candidate domains saved elsewhere appear here too
    // (disabled until opted in); see mergedCustomUnlockTargets.
    final List<CustomUnlockTarget> customTargets = mergedCustomUnlockTargets(
      customUnlockTargets: settings.customUnlockTargets,
      customProbeDomains: settings.customProbeDomains,
    );
    final List<UnlockTarget> enabled = enabledUnlockTargets(
      disabledNames: settings.disabledUnlockTargets,
      extraEnabledNames: settings.extraEnabledUnlockTargets,
      custom: customTargets,
    );
    final Map<String, FetchResult> resultByName = _unlockResultByName;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Text(
          _engine.connected
              ? '经本地混合端口（当前出口）请求已开启的服务，只测 HTTP 可达性：'
                  '可达不等于内容解锁，地区判定以服务实际播放为准。'
              : '当前未连接，将以本机直连出口检测已开启的服务；'
                  '连接后可测代理出口的可达性。可达不等于内容解锁。',
          style: AppText.of(context).bodySmall(),
        ),
        const SizedBox(height: AppSpacing.md),
        SkyPrimaryButton(
          label: _unlockRunning ? '检测中…' : '开始检测（已开启 ${enabled.length} 项）',
          onPressed: _unlockRunning || enabled.isEmpty
              ? null
              : () => _runUnlock(_engine.connected ? mixedPort : 0, enabled),
        ),
        if (_unlockRunning)
          _loadingBar(
            '正在逐项检测… 已完成 ${enabled.length - _unlockRunningNames.length}'
            '/${enabled.length}',
          ),
        if (enabled.isEmpty) ...<Widget>[
          const SizedBox(height: AppSpacing.sm),
          Text('没有开启的检测项，展开下方分类打开任意一项后再测。',
              style: AppText.of(context).caption()),
        ],
        const SizedBox(height: AppSpacing.md),
        // Only enabled items are listed by default; each
        // category folds its not-enabled items behind the
        // header's expand toggle.
        for (final String category in kUnlockCategories)
          _unlockCategorySection(
            category,
            <_UnlockRowData>[
              for (final UnlockTarget target in kUnlockTargets
                  .where((UnlockTarget t) => t.category == category))
                _UnlockRowData(
                  target: target,
                  enabled: builtinUnlockEnabled(
                    target,
                    disabledNames: settings.disabledUnlockTargets,
                    extraEnabledNames: settings.extraEnabledUnlockTargets,
                  ),
                  result: resultByName[target.name],
                  onChanged: (bool value) => _setBuiltinUnlock(target, value),
                ),
            ],
          ),
        if (customTargets.isNotEmpty)
          _unlockCategorySection(
            '自定义',
            <_UnlockRowData>[
              for (final CustomUnlockTarget custom in customTargets)
                _UnlockRowData(
                  target: UnlockTarget(custom.name, custom.url),
                  enabled: custom.enabled,
                  result: resultByName[custom.name],
                  onChanged: (bool value) => _setCustomUnlock(custom, value),
                  onDelete: () => _deleteCustomUnlock(custom),
                ),
            ],
          ),
        const SizedBox(height: AppSpacing.md),
        Text('添加自定义检测', style: AppText.of(context).bodySmall()),
        const SizedBox(height: AppSpacing.sm),
        // Stacked on narrow width / large text: name + url +
        // add button in one row truncated both hints.
        LayoutBuilder(
          builder: (BuildContext context, BoxConstraints constraints) {
            final bool stacked =
                MediaQuery.textScalerOf(context).scale(1) > 1.25 ||
                    constraints.maxWidth < 300;
            InputDecoration decoration(String hint) => InputDecoration(
                  hintText: hint,
                  hintMaxLines: 1,
                  isDense: true,
                  constraints: const BoxConstraints(minHeight: 44),
                  filled: true,
                  fillColor: context.palette.background,
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(AppRadius.md),
                    borderSide: BorderSide(color: context.palette.borderStrong),
                  ),
                );
            final Widget nameField = TextField(
              controller: _customNameController,
              decoration: decoration('名称'),
            );
            final Widget urlField = TextField(
              controller: _customUrlController,
              keyboardType: TextInputType.url,
              autocorrect: false,
              decoration: decoration('网址，如 example.com'),
              onSubmitted: (_) => _addCustomUnlock(),
            );
            final Widget addButton = FilledButton(
              onPressed: _addCustomUnlock,
              style: FilledButton.styleFrom(
                minimumSize: const Size(0, 44),
              ),
              child: const Text('添加'),
            );
            if (stacked) {
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  nameField,
                  const SizedBox(height: AppSpacing.sm),
                  urlField,
                  const SizedBox(height: AppSpacing.sm),
                  Align(
                    alignment: Alignment.centerRight,
                    child: addButton,
                  ),
                ],
              );
            }
            return Row(
              children: <Widget>[
                Expanded(flex: 2, child: nameField),
                const SizedBox(width: AppSpacing.sm),
                Expanded(flex: 3, child: urlField),
                const SizedBox(width: AppSpacing.sm),
                addButton,
              ],
            );
          },
        ),
        if (_customError != null) ...<Widget>[
          const SizedBox(height: AppSpacing.sm),
          Text(
            _customError!,
            style: TextStyle(
                color: context.palette.danger, fontSize: AppType.bodyCompact),
          ),
        ],
      ],
    );
  }

  /// One category of the reachability list: enabled items (plus
  /// any holding a result, still running, or just switched off)
  /// are listed compactly; the rest fold behind the header.
  Widget _unlockCategorySection(String category, List<_UnlockRowData> rows) {
    bool isVisible(_UnlockRowData row) =>
        row.enabled ||
        row.result != null ||
        _unlockRunningNames.contains(row.target.name) ||
        _unlockKeptVisibleNames.contains(row.target.name);
    final List<_UnlockRowData> visible = rows.where(isVisible).toList();
    final List<_UnlockRowData> hidden =
        rows.where((_UnlockRowData r) => !isVisible(r)).toList();
    final bool expanded = _unlockExpandedCategories.contains(category);
    final int enabledCount = rows.where((_UnlockRowData r) => r.enabled).length;
    Widget rowOf(_UnlockRowData row) => _unlockRow(
          row.target,
          enabled: row.enabled,
          result: row.result,
          onChanged: row.onChanged,
          onDelete: row.onDelete,
        );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Container(
          constraints: const BoxConstraints(minHeight: 44),
          alignment: Alignment.centerLeft,
          child: Wrap(
            spacing: AppSpacing.sm,
            runSpacing: AppSpacing.xs,
            crossAxisAlignment: WrapCrossAlignment.center,
            alignment: WrapAlignment.spaceBetween,
            children: <Widget>[
              Text(category,
                  style: AppText.of(context)
                      .caption(context.palette.textSecondary)),
              Text('已开启 $enabledCount/${rows.length}',
                  style: AppText.of(context).caption()),
              if (hidden.isNotEmpty)
                TextButton(
                  style: TextButton.styleFrom(
                    minimumSize: const Size(0, 44),
                    padding:
                        const EdgeInsets.symmetric(horizontal: AppSpacing.sm),
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    visualDensity: VisualDensity.compact,
                  ),
                  onPressed: () => setState(() {
                    if (expanded) {
                      _unlockExpandedCategories.remove(category);
                    } else {
                      _unlockExpandedCategories.add(category);
                    }
                  }),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      Flexible(
                        child:
                            Text(expanded ? '收起' : '展开未开启 ${hidden.length} 项'),
                      ),
                      Icon(
                        expanded ? Icons.expand_less : Icons.expand_more,
                        size: 16,
                      ),
                    ],
                  ),
                ),
            ],
          ),
        ),
        for (final _UnlockRowData row in visible) rowOf(row),
        if (expanded)
          for (final _UnlockRowData row in hidden) rowOf(row),
      ],
    );
  }

  /// Compact row: name, 可达/不可达 + 耗时 result (wraps when it
  /// carries a long error), small switch. The result never
  /// claims region unlocking.
  Widget _unlockRow(
    UnlockTarget target, {
    required bool enabled,
    required ValueChanged<bool> onChanged,
    FetchResult? result,
    VoidCallback? onDelete,
  }) {
    final bool running = _unlockRunningNames.contains(target.name);
    final bool reachable = result != null &&
        result.ok &&
        (result.statusCode ?? 0) >= 200 &&
        (result.statusCode ?? 0) < 400;
    final Color resultColor =
        reachable ? context.palette.success : context.palette.warning;
    return Container(
      constraints: const BoxConstraints(minHeight: 44),
      alignment: Alignment.center,
      child: Row(
        children: <Widget>[
          Expanded(
            child: Text(
              target.name,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: AppType.body,
                fontWeight: FontWeight.w600,
                color: enabled
                    ? context.palette.textPrimary
                    : context.palette.textMuted,
              ),
            ),
          ),
          if (running) ...<Widget>[
            const SizedBox(
              width: 14,
              height: 14,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
            const SizedBox(width: AppSpacing.xs),
            Text('检测中…', style: AppText.of(context).bodySmall()),
          ] else if (result != null) ...<Widget>[
            Icon(
              reachable
                  ? Icons.check_circle_outline
                  : Icons.warning_amber_outlined,
              size: 15,
              color: resultColor,
            ),
            const SizedBox(width: AppSpacing.xs),
            // No maxLines/ellipsis: an unreachable result carries
            // the raw error text, and truncating it here would
            // drop the only diagnostic detail on the row.
            Flexible(
              child: Text(
                '${unlockStatusLabel(result)}'
                '${result.ms != null ? ' · ${result.ms} ms' : ''}',
                style: AppText.of(context).bodySmall(resultColor),
              ),
            ),
          ],
          if (onDelete != null)
            IconButton(
              icon: const Icon(Icons.delete_outline, size: 18),
              tooltip: '删除自定义检测',
              padding: EdgeInsets.zero,
              constraints: const BoxConstraints.tightFor(width: 44, height: 44),
              onPressed: onDelete,
            ),
          SizedBox(
            width: 44,
            child: Transform.scale(
              scale: 0.82,
              child: Switch(
                value: enabled,
                onChanged: onChanged,
                materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
            ),
          ),
        ],
      ),
    );
  }

  void _setBuiltinUnlock(UnlockTarget target, bool enabled) {
    widget.controller.updateSettings((settings) {
      if (target.defaultEnabled) {
        settings.disabledUnlockTargets.remove(target.name);
        if (!enabled) settings.disabledUnlockTargets.add(target.name);
      } else {
        settings.extraEnabledUnlockTargets.remove(target.name);
        if (enabled) settings.extraEnabledUnlockTargets.add(target.name);
      }
    });
    if (!enabled) _unlockKeptVisibleNames.add(target.name);
    setState(() {});
  }

  void _setCustomUnlock(CustomUnlockTarget entry, bool enabled) {
    widget.controller.updateSettings((settings) {
      final int index = settings.customUnlockTargets.indexWhere(
        (CustomUnlockTarget t) => t.name == entry.name && t.url == entry.url,
      );
      if (index >= 0) {
        settings.customUnlockTargets[index] =
            settings.customUnlockTargets[index].copyWith(enabled: enabled);
      } else {
        // Candidate-derived entry: materialise it on first toggle.
        settings.customUnlockTargets.add(entry.copyWith(enabled: enabled));
      }
      if (enabled) {
        // Same site as a probe candidate everywhere else.
        final String? domain = customTargetDomain(entry);
        if (domain != null &&
            siteEntryForDomain(domain) == null &&
            !settings.customProbeDomains.contains(domain)) {
          settings.customProbeDomains.add(domain);
        }
      }
    });
    if (!enabled) _unlockKeptVisibleNames.add(entry.name);
    setState(() {});
  }

  void _deleteCustomUnlock(CustomUnlockTarget entry) {
    widget.controller.updateSettings((settings) {
      settings.customUnlockTargets.removeWhere(
        (CustomUnlockTarget t) => t.name == entry.name && t.url == entry.url,
      );
      // Remove the candidate domain too, so the merged view does
      // not resurrect the deleted site.
      final String? domain = customTargetDomain(entry);
      if (domain != null) settings.customProbeDomains.remove(domain);
    });
    _unlockKeptVisibleNames.remove(entry.name);
    setState(() {});
  }

  void _addCustomUnlock() {
    final String name = _customNameController.text.trim();
    final String? url = normalizeUnlockUrl(_customUrlController.text);
    final settings = widget.controller.settings;
    final bool duplicate = kUnlockTargets.any(
          (UnlockTarget t) => t.name == name || t.url == url,
        ) ||
        settings.customUnlockTargets.any(
          // A disabled candidate placeholder (name == its domain,
          // synced from 存为候选） is not a duplicate: adding the
          // site here upgrades it to a named, enabled target.
          (CustomUnlockTarget t) =>
              (t.enabled || t.name != customTargetDomain(t)) &&
              (t.name == name || normalizeUnlockUrl(t.url) == url),
        );
    if (name.isEmpty || url == null) {
      setState(() => _customError = '名称不能为空，网址需为有效域名或 http(s) 地址');
      return;
    }
    if (duplicate) {
      setState(() => _customError = '已有同名或同网址的检测项');
      return;
    }
    widget.controller.updateSettings((settings) {
      settings.customUnlockTargets.removeWhere(
        (CustomUnlockTarget t) =>
            !t.enabled &&
            t.name == customTargetDomain(t) &&
            normalizeUnlockUrl(t.url) == url,
      );
      settings.customUnlockTargets
          .add(CustomUnlockTarget(name: name, url: url));
      // One custom site everywhere: also a probe candidate in
      // 链路追踪 / 网络诊断 / 匹配模拟 (unless a built-in owns it).
      final String? domain = normalizeProbeDomain(url);
      if (domain != null &&
          siteEntryForDomain(domain) == null &&
          !settings.customProbeDomains.contains(domain)) {
        settings.customProbeDomains.add(domain);
      }
    });
    _customNameController.clear();
    _customUrlController.clear();
    setState(() => _customError = null);
  }

  Future<void> _runUnlock(int proxyPort, List<UnlockTarget> targets) async {
    if (_unlockRunning || targets.isEmpty) return;
    setState(() {
      _unlockRunning = true;
      _unlockResultByName.clear();
      _unlockRunningNames
        ..clear()
        ..addAll(targets.map((UnlockTarget t) => t.name));
    });
    try {
      // Each target lands independently so rows flip from 检测中
      // to their verdict as soon as their own response arrives.
      await Future.wait(
        targets.map((UnlockTarget t) async {
          final FetchResult result =
              await fetchText(t.url, proxyPort: proxyPort);
          if (!mounted) return;
          setState(() {
            _unlockResultByName[t.name] = result;
            _unlockRunningNames.remove(t.name);
          });
        }),
      );
    } catch (e) {
      if (mounted) showSkySnackBar(context, '解锁检测失败：$e');
    } finally {
      if (mounted) {
        setState(() {
          _unlockRunning = false;
          _unlockRunningNames.clear();
        });
      }
    }
  }
}
