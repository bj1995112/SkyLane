import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

import '../../app/app_config.dart';
import '../../app/app_theme.dart';
import '../../app/engine_controller.dart';
import '../../app/l10n.dart';
import '../../core/compiler.dart' show dnsEffectiveState, isValidCidr;
import '../../core/models.dart';
import '../../core/probe_auth.dart'
    show generateRandomPassword, kLocalProxyUsername, localProxyPassword;
import '../../data/app_controller.dart';
import '../../data/app_store.dart';
import '../../data/exit_probe_cache.dart' show ExitProbeRetention;
import '../../data/home_cards.dart';
import '../../data/strategy_layout.dart';
import '../../data/tools_layout.dart';
import '../../data/exit_risk.dart'
    show kExitRiskDefaultSourceIds, sanitizeExitRiskSourceIds;
import '../../data/update_service.dart';
import '../../platform/device_state.dart';
import '../../platform/kernel_channel.dart';
import '../widgets/app_picker_sheet.dart';
import '../widgets/card_style_picker.dart';
import '../widgets/card_system.dart';
import '../widgets/common_widgets.dart';
import '../widgets/connection_orb.dart';
import '../widgets/exit_risk_settings.dart';
import '../widgets/home_card_style_menu.dart'
    show
        homeCardCollapsedStyleLabel,
        homeCardExpandedStyleLabel,
        homeTrafficCollapsedStyleLabel;
import '../widgets/log_center.dart';
import '../widgets/manual_failover_switch.dart';
import '../widgets/probe_url_field.dart';
import '../widgets/scroll_card.dart';

/// 设置抽屉 + 工具页共用的行/卡片/抽屉原语（clean-room 自写文案）。
///
/// 接线原则：方案级开关走 [EngineController.setProfile]；全局开关
/// 写入 [AppSettings]，引擎监听后经 CompileOptions 编译进内核
/// 配置并在运行中热重载（Stack/MTU/TLS/局域网/分应用/防泄漏等），
/// 开机自连同步到平台 BootState。没有消费者的开关不放进来。

/// Persist [AppController.settings] after an in-place mutation
/// done by the caller (tools page drawers mutate fields directly).
void persistAppSettings(AppController controller) {
  controller.updateSettings((AppSettings _) {});
}

/// Small 「恢复推荐」 text link in a settings group header (main
/// settings groups and the DNS drawer sub-groups). The prominent
/// one-tap entry lives once at the top of the page/drawer
/// (「一键全部推荐」); per-group restore stays deliberately quiet.
/// One tap applies that group's recommended defaults through the
/// same save paths as the individual rows (so a running kernel
/// hot-reloads), and the confirmation snackbar carries an undo
/// that restores the exact pre-apply values of that group only.
class _RecommendedButton extends StatelessWidget {
  const _RecommendedButton({required this.group, required this.onPressed});

  /// Group name: keys the button and names it for assistive tech.
  final String group;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    // 44dp tap target with a quiet pill drawn inside it, so the
    // link reads as a small chip on the group header card without
    // shrinking the touch area. Width-capped so the long English
    // label wraps inside the pill instead of overflowing the
    // header row (the Chinese label is far below the cap).
    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 156),
      child: TextButton(
        key: ValueKey<String>('recommended-$group'),
        style: TextButton.styleFrom(
          minimumSize: const Size(0, 44),
          padding: EdgeInsets.zero,
          foregroundColor: context.palette.textMuted,
          textStyle: AppText.of(context)
              .bodySmall()
              .copyWith(fontSize: AppType.caption, fontWeight: FontWeight.w600),
        ),
        onPressed: onPressed,
        child: Container(
          padding: const EdgeInsets.symmetric(
            horizontal: AppSpacing.s10,
            vertical: AppSpacing.s6,
          ),
          decoration: BoxDecoration(
            color: context.palette.surfaceMuted,
            borderRadius: BorderRadius.circular(AppRadius.pill),
          ),
          // Wrap rather than ellipsize the action label when the
          // header row is squeezed (narrow width / large text).
          child: Text(context.pick('恢复推荐', 'Restore recommended settings'),
              textAlign: TextAlign.center),
        ),
      ),
    );
  }
}

/// The single prominent 「一键全部推荐」 entry at the top of the
/// settings page / DNS drawer: applies every group's recommended
/// defaults at once (one confirmation, one undo for all).
class _AllRecommendedButton extends StatelessWidget {
  const _AllRecommendedButton({required this.onPressed, this.label});

  final VoidCallback onPressed;

  /// Defaults to 一键全部推荐； the DNS drawer passes its own.
  final String? label;

  @override
  Widget build(BuildContext context) {
    return FilledButton.icon(
      key: const ValueKey<String>('recommended-all'),
      style: FilledButton.styleFrom(
        minimumSize: const Size.fromHeight(44),
        backgroundColor: context.palette.primarySolid,
        foregroundColor: context.palette.onPrimary,
        textStyle:
            AppText.of(context).body().copyWith(fontWeight: FontWeight.w700),
      ),
      onPressed: onPressed,
      icon: const Icon(Icons.auto_fix_high_outlined, size: 18),
      label: Text(label ?? context.pick('一键全部推荐', 'Apply all recommended')),
    );
  }
}

/// Confirmation for a one-tap recommended apply, with undo. The
/// window is longer than a plain toast so the undo is reachable.
void _showRecommendedApplied(
  BuildContext context,
  String group,
  VoidCallback undo,
) {
  final ScaffoldMessengerState messenger = ScaffoldMessenger.of(context);
  final bool keyboardUp = MediaQuery.viewInsetsOf(context).bottom > 0;
  final double bottomMargin = keyboardUp
      ? AppSpacing.lg
      : AppSpacing.floatingNavClearance +
          MediaQuery.viewPaddingOf(context).bottom;
  messenger.clearSnackBars();
  messenger.showSnackBar(
    SnackBar(
      content: Text(context.pick(
        '「$group」已应用推荐设置，立即生效（连接中热重载）',
        'Recommended $group settings applied (hot-reloads while connected)',
      )),
      duration: const Duration(seconds: 6),
      persist: false, // action snackbars persist by default
      behavior: SnackBarBehavior.floating,
      margin: EdgeInsets.fromLTRB(
        AppSpacing.lg,
        0,
        AppSpacing.lg,
        bottomMargin,
      ),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppRadius.seg),
      ),
      action: SnackBarAction(
        label: context.pick('撤销', 'Undo'),
        onPressed: undo,
      ),
    ),
  );
}

/// One recommended-value change for the diff preview.
typedef RecommendedChange = ({
  String label,
  String current,
  String recommended,
});

/// Diff preview dialog shared by the settings page and the
/// DNS drawer: lists every change (current → recommended) by
/// group; returns true only when the user confirms applying.
/// [note] carries a caveat the diff lines alone would hide
/// (e.g. the global probe URL returns to the default without
/// the reachability test manual saves go through).
Future<bool?> showRecommendedDiffDialog(
  BuildContext context, {
  required String title,
  required List<(String, List<RecommendedChange>)> sections,
  String? note,
}) {
  return showDialog<bool>(
    context: context,
    builder: (BuildContext dialogContext) => AlertDialog(
      title: Text(title),
      content: SizedBox(
        width: double.maxFinite,
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Text(
                context.pick(
                  '将修改以下设置，确认后立即生效（连接中热重载），应用后仍可撤销：',
                  'These settings will change and apply immediately '
                      '(hot-reload while connected); undo stays available:',
                ),
                style: AppText.of(context).bodySmall(),
              ),
              if (note != null) ...<Widget>[
                const SizedBox(height: AppSpacing.sm),
                Text(
                  note,
                  style: AppText.of(context).bodySmall().copyWith(
                        color: context.palette.warning,
                        fontWeight: FontWeight.w600,
                      ),
                ),
              ],
              for (final (String group, List<RecommendedChange> changes)
                  in sections) ...<Widget>[
                const SizedBox(height: AppSpacing.md),
                Text(
                  context.tr(group),
                  style: AppText.of(context)
                      .body()
                      .copyWith(fontWeight: FontWeight.w700),
                ),
                for (final RecommendedChange change in changes)
                  Padding(
                    padding: const EdgeInsets.only(top: AppSpacing.xs),
                    child: Text(
                      '${change.label}：${change.current} → '
                      '${change.recommended}',
                      style: AppText.of(context).bodySmall(),
                    ),
                  ),
              ],
            ],
          ),
        ),
      ),
      actions: <Widget>[
        TextButton(
          onPressed: () => Navigator.of(dialogContext).pop(false),
          child: Text(context.pick('取消', 'Cancel')),
        ),
        FilledButton(
          key: const ValueKey<String>('recommended-confirm'),
          onPressed: () => Navigator.of(dialogContext).pop(true),
          child: Text(context.pick('应用推荐', 'Apply')),
        ),
      ],
    ),
  );
}

/// White grouped card holding divider-separated rows.
class SkyGroupCard extends StatelessWidget {
  const SkyGroupCard({super.key, required this.children});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final List<Widget> rows = <Widget>[];
    for (int i = 0; i < children.length; i++) {
      if (i > 0) {
        rows.add(
          Divider(
            height: 1,
            // iconTile (32) + row gap (12)
            indent: 44,
            color: context.palette.border,
          ),
        );
      }
      rows.add(children[i]);
    }
    return Container(
      decoration: BoxDecoration(
        color: context.palette.surface,
        borderRadius: BorderRadius.circular(AppRadius.card),
        border: Border.all(color: context.palette.border),
        boxShadow: <BoxShadow>[
          BoxShadow(
            color: context.palette.shadowColor,
            blurRadius: 24,
            offset: const Offset(0, 8),
            spreadRadius: -14,
          ),
        ],
      ),
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.cardPadding,
        vertical: AppSpacing.xs,
      ),
      child: Column(children: rows),
    );
  }
}

/// Small group heading above a [SkyGroupCard]. Pass
/// [onRecommended] to add the group's small 「恢复推荐」 link;
/// [recommendedGroup] names the group for the button when the
/// visible [title] is not distinctive enough (e.g. DNS 高级).
class SkyGroupTitle extends StatelessWidget {
  const SkyGroupTitle(
    this.title, {
    super.key,
    this.onRecommended,
    this.recommendedGroup,
    this.deviation,
  });

  final String title;
  final VoidCallback? onRecommended;
  final String? recommendedGroup;

  /// Values currently off their recommended default; shown as
  /// a quiet marker next to the title when non-null.
  final int? deviation;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.xs,
        AppSpacing.sm,
        AppSpacing.xs,
        AppSpacing.xs,
      ),
      child: Row(
        children: <Widget>[
          Expanded(
            child: Text(
              deviation == null || deviation == 0
                  ? context.tr(title)
                  : '${context.tr(title)} · '
                      '${context.pick('偏离推荐 $deviation 项', '$deviation off recommended')}',
              style: AppText.of(context).caption().copyWith(
                    fontSize: AppType.bodyCompact,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 0.4,
                  ),
            ),
          ),
          if (onRecommended != null)
            _RecommendedButton(
              group: recommendedGroup ?? title,
              onPressed: onRecommended!,
            ),
        ],
      ),
    );
  }
}

/// Colourful rounded-square icon tile used by every settings row.
class SkyIconTile extends StatelessWidget {
  const SkyIconTile({super.key, required this.icon, required this.color});

  final IconData icon;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: AppSpacing.iconTile,
      height: AppSpacing.iconTile,
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(AppRadius.iconTile),
      ),
      child: Icon(icon, size: 18, color: color),
    );
  }
}

/// Settings search locate scope: rows register a [GlobalKey]
/// by title so a search result can scroll to the exact row and
/// highlight it. Installed only by the main settings content;
/// rows elsewhere (tools, DNS drawer) render unchanged.
class _SettingsSearchScope extends InheritedWidget {
  const _SettingsSearchScope({
    required this.rowKeys,
    required this.highlightTitle,
    required super.child,
  });

  final Map<String, GlobalKey> rowKeys;
  final String? highlightTitle;

  GlobalKey keyFor(String title) =>
      rowKeys.putIfAbsent(title, () => GlobalKey());

  static _SettingsSearchScope? of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_SettingsSearchScope>();

  @override
  bool updateShouldNotify(_SettingsSearchScope oldWidget) =>
      highlightTitle != oldWidget.highlightTitle;
}

/// Wraps a settings row with its search anchor + highlight.
Widget _anchoredRow(
  BuildContext context,
  String title,
  Widget child,
) {
  final _SettingsSearchScope? scope = _SettingsSearchScope.of(context);
  if (scope == null) return child;
  final bool highlighted = scope.highlightTitle == title;
  return AnimatedContainer(
    key: scope.keyFor(title),
    duration: AppMotion.effective(context, AppMotion.standard),
    decoration: BoxDecoration(
      color: highlighted
          ? context.palette.primarySolid.withValues(alpha: 0.12)
          : AppColors.transparent,
      borderRadius: BorderRadius.circular(AppRadius.innerCard),
      border: Border.all(
        color: highlighted
            ? context.palette.primarySolid.withValues(alpha: 0.45)
            : AppColors.transparent,
      ),
    ),
    child: child,
  );
}

/// One settings row in the bilingual search index: the group it
/// lives in, its Chinese title (the row anchor), its English
/// title, and extra keywords in both languages. Search matches
/// zh + en + keywords regardless of the UI language, and a tap
/// on a result expands the group and scrolls to the exact row.
typedef _SettingsIndexEntry = ({
  String group,
  String zh,
  String en,
  String keywords,
});

const List<_SettingsIndexEntry> _settingsIndex = <_SettingsIndexEntry>[
  // 测速规则
  (
    group: '测速规则',
    zh: '连接后自动测速',
    en: 'Probe after connecting',
    keywords: 'connect probe 自动测速 连接后 auto smart'
  ),
  (
    group: '测速规则',
    zh: '自动',
    en: 'Auto mode probe rules',
    keywords: 'auto urltest 测试间隔 切换容差 自动选优 interval tolerance'
  ),
  (
    group: '测速规则',
    zh: '智能',
    en: 'Smart mode probe rules',
    keywords: 'smart urltest 测试间隔 切换容差 interval tolerance'
  ),
  (
    group: '测速规则',
    zh: '手动',
    en: 'Manual mode probe rules',
    keywords: 'manual failover 手动故障切换 固定节点 fault switch'
  ),
  (
    group: '测速规则',
    zh: '故障转移',
    en: 'Failover probe rules',
    keywords: 'failover 检查间隔 故障切换 check interval'
  ),
  (
    group: '测速规则',
    zh: '负载均衡',
    en: 'Load balance probe rules',
    keywords: 'load balance 检查间隔 切换容差 check interval tolerance'
  ),
  (
    group: '测速规则',
    zh: '全局测速网址',
    en: 'Global probe URL',
    keywords: 'probe url generate_204 测速网址 urltest url 一键应用 定时应用 清空跟随全局 每池'
  ),
  // 显示与省电
  (
    group: '显示与省电',
    zh: '流量刷新',
    en: 'Traffic refresh',
    keywords: 'traffic refresh 网速刷新'
  ),
  (
    group: '显示与省电',
    zh: '后台流量统计',
    en: 'Background traffic stats',
    keywords: 'background sampling 后台采样 省电'
  ),
  (
    group: '显示与省电',
    zh: '首页动画',
    en: 'Home animation',
    keywords: 'animation pulse 光环动画 省电'
  ),
  (
    group: '显示与省电',
    zh: '连接圆环样式',
    en: 'Connection orb style',
    keywords: 'connection orb ring rainbow glass cloud deep space earth route '
        'minimal breathing colour color speed particles 圆环 彩虹粒子 玻璃云球 '
        '深空粒子 地球航线 极简呼吸 自定义颜色 速度 粒子'
  ),
  (
    group: '显示与省电',
    zh: '圆环节点信息',
    en: 'Orb node information',
    keywords: 'orb node name pool mode latency protocol region probe time '
        '节点名 池名 模式 延迟 协议 地区 测速时间'
  ),
  (
    group: '显示与省电',
    zh: '卡片样式',
    en: 'Card style',
    keywords: 'card style appearance template cream gradient flow scroll '
        'preset 卡片 外观 模板 奶油渐变 流式卡 滚动卡 滚动屏 开关顺序 '
        '自定义 我的样式 全局 首页 策略 洞察 工具 流量 网络 规则 代理 订阅 单卡'
  ),
  // 连接
  (
    group: '连接',
    zh: '开机自连',
    en: 'Auto-connect on boot',
    keywords: 'boot autostart 开机'
  ),
  (
    group: '连接',
    zh: '严格路由（Kill switch）',
    en: 'Strict route (kill switch)',
    keywords: 'kill switch strict route 严格路由'
  ),
  (
    group: '连接',
    zh: '切节点中断已有连接',
    en: 'Interrupt existing connections on switch',
    keywords: 'interrupt_exist_connections interrupt existing connections '
        '切节点 中断 已有连接'
  ),
  (
    group: '连接',
    zh: '允许局域网连接',
    en: 'Allow LAN connections',
    keywords: 'lan share 局域网共享'
  ),
  (group: '连接', zh: '局域网端口', en: 'LAN port', keywords: 'lan port 端口'),
  (group: '连接', zh: '连接认证', en: 'LAN authentication', keywords: 'lan auth 认证'),
  // 分应用与 Wi-Fi
  (
    group: '分应用与 Wi-Fi',
    zh: '分应用代理',
    en: 'Per-app proxy',
    keywords: 'per-app split 应用分流 排除 仅所选'
  ),
  (
    group: '分应用与 Wi-Fi',
    zh: '选择应用',
    en: 'Select apps',
    keywords: 'per-app packages 选择应用'
  ),
  (
    group: '分应用与 Wi-Fi',
    zh: 'Wi-Fi 名称（SSID）',
    en: 'Wi-Fi name (SSID)',
    keywords: 'wifi ssid 定位'
  ),
  // TUN
  (
    group: 'TUN',
    zh: 'TUN 模式',
    en: 'TUN mode',
    keywords: 'tun virtual interface 虚拟网卡'
  ),
  (group: 'TUN', zh: 'TUN MTU', en: 'TUN MTU', keywords: 'mtu 最大传输单元'),
  (
    group: 'TUN',
    zh: '混合入站端口',
    en: 'Mixed inbound port',
    keywords: 'mixed port http socks 端口'
  ),
  // 防泄漏
  (
    group: '防泄漏',
    zh: '防泄漏预设',
    en: 'Leak guard preset',
    keywords: 'leak preset 均衡 严格 兼容'
  ),
  (
    group: '防泄漏',
    zh: 'DNS 设置',
    en: 'DNS settings',
    keywords: 'dns doh fakeip 解析 服务器 泄漏 高级 ecs 缓存'
  ),
  (
    group: '防泄漏',
    zh: 'IPv6 处理',
    en: 'IPv6 handling',
    keywords: 'ipv6 tunnel block direct'
  ),
  (
    group: '防泄漏',
    zh: 'WebRTC 防泄漏',
    en: 'WebRTC leak guard',
    keywords: 'webrtc stun'
  ),
  (group: '防泄漏', zh: 'QUIC 拦截', en: 'QUIC block', keywords: 'quic udp 443'),
  (
    group: '防泄漏',
    zh: '始终开启 VPN（真 Kill switch）',
    en: 'Always-on VPN',
    keywords: 'always-on lockdown kill switch 系统'
  ),
  // 出口风险检测
  (
    group: '出口风险检测',
    zh: '出口风险检测数据源',
    en: 'Exit risk sources',
    keywords: 'ip 风险 纯净度 机房 vpn 代理 tor ipapi proxycheck key'
  ),
  (
    group: '出口风险检测',
    zh: '出口检测保留时长',
    en: 'Exit check retention',
    keywords: '出口 保留 缓存 滑动 重复检测 手动刷新 retention'
  ),
  // 内核
  (
    group: '内核',
    zh: 'sing-box 内核',
    en: 'sing-box core',
    keywords: 'core kernel version 内核版本'
  ),
  (group: '内核', zh: '协议嗅探', en: 'Protocol sniffing', keywords: 'sniff 嗅探'),
  // 内核高级
  (
    group: '内核高级',
    zh: '内核缓存文件',
    en: 'Core cache file',
    keywords: 'cache_file 缓存文件'
  ),
  (
    group: '内核高级',
    zh: 'Clash API 兼容',
    en: 'Clash API',
    keywords: 'clash api 面板'
  ),
  (
    group: '内核高级',
    zh: '多路复用 Multiplex',
    en: 'Multiplex',
    keywords: 'multiplex mux 复用'
  ),
  (
    group: '内核高级',
    zh: 'TCP Fast Open',
    en: 'TCP Fast Open',
    keywords: 'tfo tcp_fast_open'
  ),
  (
    group: '内核高级',
    zh: 'UDP 分片',
    en: 'UDP fragment',
    keywords: 'udp_fragment 分片'
  ),
  (
    group: '内核高级',
    zh: 'TLS 握手分片',
    en: 'TLS fragment',
    keywords: 'tls fragment sni 分片'
  ),
  (
    group: '内核高级',
    zh: '网络选择策略',
    en: 'Network strategy',
    keywords: 'default_network_strategy wifi 蜂窝'
  ),
  (
    group: '内核高级',
    zh: 'Clash API 端口',
    en: 'Clash API port',
    keywords: 'clash port 端口'
  ),
  (
    group: '内核高级',
    zh: 'SOCKS 入站端口',
    en: 'SOCKS inbound port',
    keywords: 'socks inbound 端口'
  ),
  (
    group: '内核高级',
    zh: 'HTTP 入站端口',
    en: 'HTTP inbound port',
    keywords: 'http inbound 端口'
  ),
  (
    group: '内核高级',
    zh: '拨号连接超时（秒）',
    en: 'Dial connect timeout',
    keywords: 'connect_timeout 超时'
  ),
  (
    group: '内核高级',
    zh: '嗅探超时（毫秒）',
    en: 'Sniff timeout',
    keywords: 'sniff timeout 超时'
  ),
  // 日志与级别
  (group: '日志与级别', zh: '日志中心', en: 'Log center', keywords: 'log center 日志 导出'),
  (group: '日志与级别', zh: '日志级别', en: 'Log level', keywords: 'log level 级别'),
  (
    group: '日志与级别',
    zh: '详细内核日志',
    en: 'Verbose core logs',
    keywords: 'verbose debug trace 详细'
  ),
  // TLS
  (
    group: 'TLS',
    zh: 'TLS 全局指纹',
    en: 'TLS fingerprint',
    keywords: 'utls fingerprint 指纹 证书 验证 certificate verify'
  ),
  // 更新
  (
    group: '更新',
    zh: '检查更新',
    en: 'Check for updates',
    keywords: 'update version 更新 版本'
  ),
  (group: '更新', zh: '规则集更新', en: 'Ruleset update', keywords: 'ruleset 规则集'),
  (
    group: '更新',
    zh: '自动检查更新',
    en: 'Auto-check updates',
    keywords: 'auto update 自动更新'
  ),
  (
    group: '更新',
    zh: '规则集自动更新',
    en: 'Ruleset auto-update',
    keywords: 'ruleset auto 规则集自动'
  ),
  (
    group: '更新',
    zh: '连接时走代理下载规则集',
    en: 'Download rulesets via proxy',
    keywords: 'ruleset proxy download 代理下载'
  ),
  // 订阅与关于
  (
    group: '订阅与关于',
    zh: '导入时询问范围',
    en: 'Ask import scope',
    keywords: 'import scope 导入范围'
  ),
];

/// One tappable / informational row: icon tile, title, subtitle and
/// a trailing widget (chevron by default when [onTap] is set).
class SkyRow extends StatelessWidget {
  const SkyRow({
    super.key,
    required this.icon,
    required this.color,
    required this.title,
    this.subtitle,
    this.trailing,
    this.onTap,
  });

  final IconData icon;
  final Color color;
  final String title;
  final String? subtitle;
  final Widget? trailing;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final Widget row = ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 44),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: AppSpacing.md),
        child: Row(
          children: <Widget>[
            SkyIconTile(icon: icon, color: color),
            const SizedBox(width: AppSpacing.md),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(
                    context.tr(title),
                    style: AppText.of(context)
                        .body()
                        .copyWith(fontWeight: FontWeight.w600),
                  ),
                  if (subtitle != null) ...<Widget>[
                    const SizedBox(height: AppSpacing.s1),
                    // No maxLines cap: a wide trailing control
                    // (switch / dropdown / field) narrows this
                    // column, and a capped subtitle silently
                    // ellipsized its tail (e.g. 「推荐…· 热重载」).
                    // Wrap in full; the row just grows taller.
                    Text(
                      context.tr(subtitle!),
                      style: AppText.of(context).bodySmall().copyWith(
                          fontSize: AppType.bodyCompact, height: 1.35),
                    ),
                  ],
                ],
              ),
            ),
            if (trailing != null) ...<Widget>[
              const SizedBox(width: AppSpacing.sm),
              Flexible(
                child: Align(
                  alignment: Alignment.centerRight,
                  widthFactor: 1,
                  child: trailing!,
                ),
              ),
            ] else if (onTap != null) ...<Widget>[
              const SizedBox(width: AppSpacing.sm),
              Icon(
                Icons.chevron_right,
                size: 20,
                color: context.palette.textMuted,
              ),
            ],
          ],
        ),
      ),
    );
    final Widget content = onTap == null
        ? row
        : Material(
            type: MaterialType.transparency,
            child: InkWell(
              onTap: onTap,
              borderRadius: BorderRadius.circular(AppRadius.innerCard),
              child: row,
            ),
          );
    return _anchoredRow(context, title, content);
  }
}

/// iOS-style switch: white thumb on both states, indigo track when
/// on, muted track with a hairline outline when off. (The theme's
/// default off-thumb is brown-grey, which reads as a dirty knob.)
Widget skyIosSwitch(
  BuildContext context, {
  required bool value,
  required ValueChanged<bool>? onChanged,
  bool compact = false,
}) {
  return Switch(
    value: value,
    onChanged: onChanged,
    // Compact only where the surrounding row is itself the
    // >=44 tap target (SkySwitchRow / automation rule row);
    // standalone switches keep the padded 48px target.
    materialTapTargetSize: compact ? MaterialTapTargetSize.shrinkWrap : null,
    activeThumbColor: AppColors.white,
    activeTrackColor: context.palette.primarySolid,
    inactiveThumbColor: AppColors.white,
    inactiveTrackColor: context.palette.surfaceMuted,
    trackOutlineColor: WidgetStateProperty.resolveWith<Color>(
      (Set<WidgetState> states) => states.contains(WidgetState.selected)
          ? AppColors.transparent
          : context.palette.borderStrong,
    ),
  );
}

/// White/cream outlined input (reference simulator + search fields),
/// instead of the beige filled default. [fill] defaults to the card
/// surface; pass the page background tint for fields sitting on a
/// white card so they stay visible.
InputDecoration skyOutlineInputDecoration(
  BuildContext context, {
  String? hint,
  IconData? icon,
  Color? fill,
  double radius = 16,
  bool dense = false,
}) {
  OutlineInputBorder border(Color color) => OutlineInputBorder(
        borderRadius: BorderRadius.circular(radius),
        borderSide: BorderSide(color: color),
      );
  return InputDecoration(
    hintText: hint,
    prefixIcon: icon == null
        ? null
        : Icon(icon, size: 19, color: context.palette.textMuted),
    filled: true,
    fillColor: fill ?? context.palette.surface,
    hintStyle: AppText.of(context).bodySmall(context.palette.textMuted),
    border: border(context.palette.borderStrong),
    enabledBorder: border(context.palette.borderStrong),
    focusedBorder: border(context.palette.primarySolid),
    isDense: dense,
    contentPadding: EdgeInsets.symmetric(
      horizontal: AppSpacing.md,
      vertical: dense ? AppSpacing.s10 : AppSpacing.s14,
    ),
  );
}

/// Row with a trailing switch.
class SkySwitchRow extends StatelessWidget {
  const SkySwitchRow({
    super.key,
    required this.icon,
    required this.color,
    required this.title,
    required this.value,
    required this.onChanged,
    this.subtitle,
  });

  final IconData icon;
  final Color color;
  final String title;
  final String? subtitle;
  final bool value;
  final ValueChanged<bool>? onChanged;

  @override
  Widget build(BuildContext context) {
    return SkyRow(
      icon: icon,
      color: color,
      title: title,
      subtitle: subtitle,
      trailing: skyIosSwitch(context,
          value: value, onChanged: onChanged, compact: true),
      // Whole row is the tap target, not just the switch.
      onTap: onChanged == null ? null : () => onChanged!(!value),
    );
  }
}

/// Row with a trailing dropdown. [options] are (value, label) pairs;
/// a [value] outside the list falls back to the first option so the
/// dropdown never asserts on stale persisted data. The whole row
/// opens the menu (not just the trailing value), and the trailing
/// control is at least 44px tall.
class SkyDropdownRow extends StatelessWidget {
  const SkyDropdownRow({
    super.key,
    required this.icon,
    required this.color,
    required this.title,
    required this.options,
    required this.value,
    required this.onChanged,
    this.subtitle,
  });

  final IconData icon;
  final Color color;
  final String title;
  final String? subtitle;
  final List<(String, String)> options;
  final String value;
  final ValueChanged<String>? onChanged;

  @override
  Widget build(BuildContext context) {
    final String effective = options.any(((String, String) o) => o.$1 == value)
        ? value
        : options.first.$1;
    final String effectiveLabel =
        options.firstWhere(((String, String) o) => o.$1 == effective).$2;
    final GlobalKey<PopupMenuButtonState<String>> menuKey =
        GlobalKey<PopupMenuButtonState<String>>();
    return SkyRow(
      icon: icon,
      color: color,
      title: title,
      subtitle: subtitle,
      onTap: onChanged == null
          ? null
          : () => menuKey.currentState?.showButtonMenu(),
      trailing: PopupMenuButton<String>(
        key: menuKey,
        enabled: onChanged != null,
        initialValue: effective,
        color: context.palette.surface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppRadius.md),
        ),
        onSelected: (String v) => onChanged?.call(v),
        itemBuilder: (BuildContext context) => <PopupMenuEntry<String>>[
          for (final (String, String) o in options)
            PopupMenuItem<String>(
              value: o.$1,
              height: 44,
              child: Row(
                children: <Widget>[
                  // Wrap, never ellipsize: option labels can be
                  // user-named (目标模板) and must stay readable.
                  Expanded(child: Text(context.tr(o.$2))),
                  if (o.$1 == effective)
                    Icon(Icons.check,
                        size: 18, color: context.palette.primarySolid),
                ],
              ),
            ),
        ],
        // maxWidth caps the trailing slot so it cannot squeeze
        // the title/subtitle column away, but the label wraps
        // inside the cap instead of ellipsizing (long labels
        // like 「充电时（含已充满）」/ English lost their tail).
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 132, minHeight: 44),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            mainAxisAlignment: MainAxisAlignment.end,
            children: <Widget>[
              Flexible(
                child: Text(
                  context.tr(effectiveLabel),
                  textAlign: TextAlign.right,
                  style: AppText.of(context).bodySmall(
                    onChanged == null
                        ? context.palette.textMuted
                        : context.palette.textPrimary,
                  ),
                ),
              ),
              const SizedBox(width: AppSpacing.xxs),
              Icon(
                Icons.unfold_more,
                size: 18,
                color: context.palette.textMuted,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Editable value row with an explicit unsaved state: editing
/// shows a 未保存 chip next to the title and highlights the save
/// button; leaving the field (focus loss) or pressing Enter
/// auto-saves via [onApply], so a typed value is never silently
/// lost by closing the drawer. [savedValue] is the persisted
/// value the field is compared against.
class _UnsavedFieldRow extends StatefulWidget {
  const _UnsavedFieldRow({
    required this.icon,
    required this.color,
    required this.title,
    required this.controller,
    required this.savedValue,
    required this.onApply,
    this.subtitle,
    this.obscure = false,
    this.enabled = true,
    this.numeric = false,
    this.fieldWidth = 96,
  });

  final IconData icon;
  final Color color;
  final String title;
  final String? subtitle;
  final TextEditingController controller;
  final String savedValue;
  final VoidCallback onApply;
  final bool obscure;
  final bool enabled;
  final bool numeric;
  final double fieldWidth;

  @override
  State<_UnsavedFieldRow> createState() => _UnsavedFieldRowState();
}

class _UnsavedFieldRowState extends State<_UnsavedFieldRow> {
  final FocusNode _focusNode = FocusNode();

  bool get _dirty => widget.controller.text.trim() != widget.savedValue.trim();

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_onTextChanged);
    _focusNode.addListener(_onFocusChanged);
  }

  @override
  void didUpdateWidget(_UnsavedFieldRow oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.removeListener(_onTextChanged);
      widget.controller.addListener(_onTextChanged);
    }
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onTextChanged);
    _focusNode.removeListener(_onFocusChanged);
    _focusNode.dispose();
    super.dispose();
  }

  void _onTextChanged() {
    if (mounted) setState(() {});
  }

  void _onFocusChanged() {
    // Auto-save on blur: the value the user typed is what
    // applies, instead of vanishing when the drawer closes.
    // A rejected value keeps its 未保存 chip (savedValue does
    // not move), so the failure stays visible.
    if (!_focusNode.hasFocus && widget.enabled && _dirty) {
      widget.onApply();
    }
  }

  @override
  Widget build(BuildContext context) {
    final bool dirty = widget.enabled && _dirty;
    return SkyRow(
      icon: widget.icon,
      color: widget.color,
      title: widget.title,
      subtitle: dirty
          ? '${widget.subtitle ?? ''}'
              '${widget.subtitle == null ? '' : ' · '}'
              '${context.tr('未保存')}'
          : widget.subtitle,
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          // Flexible (not a fixed SizedBox): SkyRow caps the
          // trailing slot, and field + save button at natural
          // width overflowed it by 26px in the DNS drawer.
          Flexible(
            child: ConstrainedBox(
              constraints: BoxConstraints(maxWidth: widget.fieldWidth),
              child: TextField(
                controller: widget.controller,
                focusNode: _focusNode,
                enabled: widget.enabled,
                obscureText: widget.obscure,
                keyboardType:
                    widget.numeric ? TextInputType.number : TextInputType.text,
                textAlign: TextAlign.right,
                style: widget.numeric
                    ? AppText.of(context).mono(size: 14)
                    : AppText.of(context).body(),
                decoration: skyOutlineInputDecoration(
                  context,
                  fill: context.palette.background,
                  radius: 12,
                  dense: true,
                ),
                onSubmitted: (_) => widget.onApply(),
              ),
            ),
          ),
          IconButton(
            tooltip: context.tr('保存'),
            constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
            onPressed: widget.enabled ? widget.onApply : null,
            icon: Icon(
              dirty ? Icons.save_outlined : Icons.check_circle_outline,
              size: 20,
              color: dirty
                  ? context.palette.warning
                  : context.palette.primarySolid,
            ),
          ),
        ],
      ),
    );
  }
}

/// Bottom drawer shell: drag handle, title, scrollable content,
/// tap-outside-to-dismiss (modal barrier), keyboard-aware padding.
Future<void> showSkyDrawer(
  BuildContext context, {
  required String title,
  String? subtitle,
  required Widget child,
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    backgroundColor: context.palette.background,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(
        top: Radius.circular(AppRadius.sheet),
      ),
    ),
    builder: (BuildContext sheetContext) {
      final double maxHeight = MediaQuery.of(sheetContext).size.height * 0.72;
      return ConstrainedBox(
        constraints: BoxConstraints(maxHeight: maxHeight),
        child: Padding(
          padding: EdgeInsets.only(
            bottom: MediaQuery.of(sheetContext).viewInsets.bottom,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              const SizedBox(height: AppSpacing.sm),
              Center(
                child: Container(
                  width: 40,
                  height: 4,
                  decoration: BoxDecoration(
                    color: sheetContext.palette.borderStrong,
                    borderRadius: BorderRadius.circular(AppRadius.pill),
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(
                  AppSpacing.cardPadding,
                  AppSpacing.md,
                  AppSpacing.cardPadding,
                  0,
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(
                      sheetContext.tr(title),
                      style: AppText.of(sheetContext).pageTitle().copyWith(
                            fontSize: AppType.metricLarge,
                          ),
                    ),
                    if (subtitle != null) ...<Widget>[
                      const SizedBox(height: AppSpacing.xxs),
                      Text(
                        sheetContext.tr(subtitle),
                        style: AppText.of(sheetContext)
                            .bodySmall()
                            .copyWith(fontSize: AppType.bodyCompact),
                      ),
                    ],
                  ],
                ),
              ),
              Flexible(
                child: ListView(
                  padding: const EdgeInsets.fromLTRB(
                    AppSpacing.cardPadding,
                    AppSpacing.sm,
                    AppSpacing.cardPadding,
                    AppSpacing.xl,
                  ),
                  children: <Widget>[child],
                ),
              ),
            ],
          ),
        ),
      );
    },
  );
}

/// Opens settings as a full page (the tools tab entry point).
/// Settings used to be a 72%-height drawer, so every nested
/// surface inside it （日志中心 / 分应用选择 / DNS…) stacked a
/// second drawer on the first; a pushed page gives settings the
/// full screen and nested sheets a single level. The name is
/// kept for existing callers.
Future<void> showSettingsDrawer(
  BuildContext context, {
  required EngineController engine,
  required AppController controller,
}) {
  return Navigator.of(context).push(
    MaterialPageRoute<void>(
      builder: (BuildContext routeContext) => Scaffold(
        backgroundColor: routeContext.palette.background,
        appBar: AppBar(
          backgroundColor: routeContext.palette.background,
          foregroundColor: routeContext.palette.textPrimary,
          elevation: 0,
          title: Text(routeContext.tr('设置')),
        ),
        body: SettingsPage(
          engine: engine,
          controller: controller,
          showTitle: false,
        ),
      ),
    ),
  );
}

/// Full-page settings; same content wherever it is hosted.
/// [showTitle] is false when an AppBar already carries the
/// 设置 title, so the page does not repeat it.
class SettingsPage extends StatelessWidget {
  const SettingsPage({
    super.key,
    required this.engine,
    required this.controller,
    this.showTitle = true,
  });

  final EngineController engine;
  final AppController controller;
  final bool showTitle;

  @override
  Widget build(BuildContext context) {
    return ListView(
      padding: EdgeInsets.fromLTRB(
        AppSpacing.page,
        AppSpacing.page,
        AppSpacing.page,
        // Same formula as the other tab pages: pageBottom
        // clears the floating nav, viewPadding clears the
        // system gesture / navigation bar under it.
        AppSpacing.pageBottom + MediaQuery.viewPaddingOf(context).bottom,
      ),
      children: <Widget>[
        if (showTitle)
          const PageHeader(
            number: '05',
            title: '设置',
            subtitle: '省电、防泄漏与内核参数 · 连接中修改即时生效',
          )
        else
          Text(
            context.tr('省电、防泄漏与内核参数 · 连接中修改即时生效'),
            style: AppText.of(context).bodySmall(),
          ),
        const SizedBox(height: AppSpacing.md),
        _SettingsContent(engine: engine, controller: controller),
      ],
    );
  }
}

/// 全局测速网址编辑器（测速规则 · 通用）：候选预设收进输入框
/// 下拉，也可自定义输入；保存前经当前出口真实请求测通，测不通明示
/// 原因且不保存。「恢复默认」写回 [kDefaultProbeUrl]，不走测通门
/// （断开时也能恢复），但明示未测通，不静默。
class _ProbeUrlInput extends StatefulWidget {
  const _ProbeUrlInput({
    super.key,
    required this.initialUrl,
    required this.onSave,
    required this.onRestoreDefault,
    required this.tester,
  });

  final String initialUrl;
  final ValueChanged<String> onSave;
  final VoidCallback onRestoreDefault;

  /// Real-request reachability check (engine-provided).
  final Future<({bool ok, String? error})> Function(String url) tester;

  @override
  State<_ProbeUrlInput> createState() => _ProbeUrlInputState();
}

class _ProbeUrlInputState extends State<_ProbeUrlInput> {
  late final TextEditingController _controller;
  String? _error;
  String? _status;
  bool _testing = false;
  String _lastInitialUrl = '';

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: widget.initialUrl);
    _lastInitialUrl = widget.initialUrl;
  }

  @override
  void didUpdateWidget(_ProbeUrlInput oldWidget) {
    super.didUpdateWidget(oldWidget);
    // 恢复推荐 / 恢复默认在展开状态下改了当前值时跟随刷新；
    // 用户自己保存触发的同值更新不重填。
    if (widget.initialUrl != _lastInitialUrl) {
      _controller.text = widget.initialUrl;
      _lastInitialUrl = widget.initialUrl;
      _error = null;
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final String url = _controller.text.trim();
    final Uri? uri = Uri.tryParse(url);
    final bool valid = uri != null &&
        (uri.scheme == 'http' || uri.scheme == 'https') &&
        uri.host.isNotEmpty;
    if (!valid) {
      setState(() {
        _error = context.pick(
            '请输入 http(s) 开头的完整网址，未保存', 'Enter a full http(s) URL; not saved');
        _status = null;
      });
      return;
    }
    setState(() {
      _testing = true;
      _error = null;
      _status = context.pick('正在经出口测通…', 'Testing via exit…');
    });
    final ({bool ok, String? error}) result = await widget.tester(url);
    if (!mounted) return;
    if (!result.ok) {
      setState(() {
        _testing = false;
        _status = null;
        _error = context.pick(
          '测不通（${result.error ?? '无法连接'}），未保存',
          'Unreachable (${result.error ?? 'cannot connect'}); not saved',
        );
      });
      return;
    }
    setState(() {
      _testing = false;
      _error = null;
      _status = context.pick('已测通并保存（经出口）', 'Reachable via exit; saved');
    });
    _lastInitialUrl = url;
    widget.onSave(url);
  }

  @override
  Widget build(BuildContext context) {
    final bool isDefault = widget.initialUrl == kDefaultProbeUrl;
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.md,
        AppSpacing.sm,
        AppSpacing.md,
        AppSpacing.md,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          ProbeUrlField(
            fieldKey: const ValueKey<String>('probe-url-field'),
            presetsKey: const ValueKey<String>('probe-url-presets'),
            controller: _controller,
            hint: kDefaultProbeUrl,
            errorText: _error,
            onChanged: (_) => setState(() {
              _error = null;
              _status = null;
            }),
            onSubmitted: (_) => _save(),
          ),
          if (_status != null) ...<Widget>[
            const SizedBox(height: AppSpacing.xs),
            Text(
              _status!,
              style: AppText.of(context).bodySmall().copyWith(
                    color: context.palette.textMuted,
                  ),
            ),
          ],
          const SizedBox(height: AppSpacing.sm),
          Row(
            children: <Widget>[
              FilledButton(
                key: const ValueKey<String>('probe-url-save'),
                style: FilledButton.styleFrom(
                  minimumSize: const Size(0, 44),
                ),
                onPressed: _testing ? null : _save,
                child: Text(_testing
                    ? context.pick('测通中…', 'Testing…')
                    : context.pick('测通并保存', 'Test & save')),
              ),
              const SizedBox(width: AppSpacing.sm),
              TextButton(
                key: const ValueKey<String>('probe-url-restore-default'),
                style: TextButton.styleFrom(
                  minimumSize: const Size(0, 44),
                ),
                onPressed: isDefault || _testing
                    ? null
                    : () {
                        _controller.text = kDefaultProbeUrl;
                        _lastInitialUrl = kDefaultProbeUrl;
                        setState(() {
                          _error = null;
                          // Restore-default deliberately skips the
                          // reachability gate manual saves use (it
                          // must work while disconnected); say so
                          // instead of implying it was tested.
                          _status = context.pick(
                            '已恢复默认网址（未测通：恢复默认不走测通，连接后测速时验证）',
                            'Default URL restored (not tested: restore '
                                'skips the reachability check)',
                          );
                        });
                        widget.onRestoreDefault();
                      },
                child: Text(context.pick('恢复默认', 'Restore default')),
              ),
              if (isDefault)
                Expanded(
                  child: Text(
                    context.pick('当前为默认网址', 'Using the default URL'),
                    style: AppText.of(context).bodySmall().copyWith(
                          color: context.palette.textMuted,
                        ),
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }
}

/// 自定义数值输入（测速规则展开行内，次级入口点开才出现）：
/// 一行数字输入框 + 保存，下方单位 chips（单单位如容差 ms
/// 只用输入框后缀，不再占一行）。数值以 [initialBase] 的基准
/// 单位存储（秒 / 分钟 / ms），单位只是输入换算，保存时乘回
/// 基准单位并校验范围；不整除的换算不发生（单位因子都是整数倍）。
class _CustomValueInput extends StatefulWidget {
  const _CustomValueInput({
    super.key,
    required this.initialBase,
    required this.units,
    required this.minBase,
    required this.maxBase,
    required this.rangeHint,
    required this.onSave,
  });

  /// 当前值（基准单位）；特殊状态（关闭 / 手动 / 停止）时传
  /// 一个建议值，输入框预填它，保存才真正切换到定时。
  final int initialBase;

  /// (单位名， 换算到基准单位的因子)，如 [('秒', 1), ('分钟', 60)]。
  final List<(String, int)> units;
  final int minBase;
  final int maxBase;

  /// 人话范围，如「10 秒 – 24 小时」，校验失败时原样提示。
  final String rangeHint;
  final ValueChanged<int> onSave;

  @override
  State<_CustomValueInput> createState() => _CustomValueInputState();
}

class _CustomValueInputState extends State<_CustomValueInput> {
  late int _unitIndex;
  late final TextEditingController _controller;
  String? _error;
  int _lastInitialBase = 0;

  int _bestUnitIndex(int base) {
    int best = 0;
    for (int i = 0; i < widget.units.length; i++) {
      final int factor = widget.units[i].$2;
      if (base > 0 && base % factor == 0) best = i;
    }
    return best;
  }

  void _seed(int base) {
    _unitIndex = _bestUnitIndex(base);
    final int factor = widget.units[_unitIndex].$2;
    _controller.text = base % factor == 0 ? '${base ~/ factor}' : '$base';
    if (base % factor != 0) _unitIndex = 0;
    _lastInitialBase = base;
    _error = null;
  }

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController();
    _seed(widget.initialBase);
  }

  @override
  void didUpdateWidget(_CustomValueInput oldWidget) {
    super.didUpdateWidget(oldWidget);
    // 预设 / 选项在展开状态下改了当前值时，输入框跟随刷新；
    // 用户自己保存触发的同值更新不重填，避免打断输入。
    if (widget.initialBase != _lastInitialBase) {
      _seed(widget.initialBase);
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _save() {
    final int? value = int.tryParse(_controller.text.trim());
    final int factor = widget.units[_unitIndex].$2;
    final int? base = value == null ? null : value * factor;
    if (base == null || base < widget.minBase || base > widget.maxBase) {
      setState(() => _error = context.pick('请输入 ${widget.rangeHint} 范围内的整数',
          'Enter a whole number within ${widget.rangeHint}'));
      return;
    }
    setState(() => _error = null);
    _lastInitialBase = base;
    widget.onSave(base);
  }

  @override
  Widget build(BuildContext context) {
    final bool singleUnit = widget.units.length == 1;
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.md,
        AppSpacing.sm,
        AppSpacing.md,
        AppSpacing.md,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Expanded(
                child: TextField(
                  controller: _controller,
                  keyboardType: TextInputType.number,
                  inputFormatters: <TextInputFormatter>[
                    FilteringTextInputFormatter.digitsOnly,
                  ],
                  decoration: InputDecoration(
                    isDense: true,
                    hintText: widget.rangeHint,
                    errorText: _error,
                    // 单单位（容差 ms）只用后缀，不再单占一行选单位。
                    suffixText: singleUnit ? widget.units.single.$1 : null,
                    border: const OutlineInputBorder(),
                  ),
                  onSubmitted: (_) => _save(),
                ),
              ),
              const SizedBox(width: AppSpacing.sm),
              FilledButton(
                style: FilledButton.styleFrom(
                  minimumSize: const Size(0, 48),
                ),
                onPressed: _save,
                child: Text(context.pick('保存', 'Save')),
              ),
            ],
          ),
          if (!singleUnit) ...<Widget>[
            const SizedBox(height: AppSpacing.sm),
            Wrap(
              spacing: AppSpacing.sm,
              runSpacing: AppSpacing.sm,
              children: <Widget>[
                for (int i = 0; i < widget.units.length; i++) _unitChip(i),
              ],
            ),
          ],
        ],
      ),
    );
  }

  /// 单位 chip：整颗可点（≥44 高），选中实心主色，不再用勾
  /// （展开区里勾只表示当前生效的那一项）。
  Widget _unitChip(int i) {
    final bool selected = i == _unitIndex;
    return Material(
      key: ValueKey<String>('probe-unit-${widget.units[i].$1}'),
      color: selected ? context.palette.primarySolid : context.palette.surface,
      shape: StadiumBorder(
        side: BorderSide(
          color: selected
              ? context.palette.primarySolid
              : context.palette.borderStrong,
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () => setState(() {
          _unitIndex = i;
          _error = null;
        }),
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 44, minWidth: 64),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: AppSpacing.lg),
            child: Center(
              widthFactor: 1,
              child: Text(
                context.tr(widget.units[i].$1),
                style: AppText.of(context).body().copyWith(
                      fontWeight: selected ? FontWeight.w700 : FontWeight.w400,
                      color: selected
                          ? context.palette.onPrimary
                          : context.palette.textPrimary,
                    ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _SettingsContent extends StatefulWidget {
  const _SettingsContent({required this.engine, required this.controller});

  final EngineController engine;
  final AppController controller;

  @override
  State<_SettingsContent> createState() => _SettingsContentState();
}

class _SettingsContentState extends State<_SettingsContent>
    with WidgetsBindingObserver {
  EngineController get _engine => widget.engine;
  AppController get _controller => widget.controller;
  AppSettings get _settings => _controller.settings;
  RoutingProfile get _profile => _engine.profile;

  late final TextEditingController _mtuController =
      TextEditingController(text: '${_settings.tunMtu}');
  late final TextEditingController _mixedPortController =
      TextEditingController(text: '${_profile.mixedPort}');
  late final TextEditingController _lanPortController =
      TextEditingController(text: '${_settings.lanPort}');
  late final TextEditingController _lanUserController =
      TextEditingController(text: _settings.lanUsername);
  late final TextEditingController _lanPasswordController =
      TextEditingController(text: _settings.lanPassword);
  late final TextEditingController _brutalUpController =
      TextEditingController(text: '${_settings.brutalUpMbps}');
  late final TextEditingController _brutalDownController =
      TextEditingController(text: '${_settings.brutalDownMbps}');
  late final TextEditingController _connectTimeoutController =
      TextEditingController(text: '${_settings.connectTimeoutSeconds}');
  late final TextEditingController _sniffTimeoutController =
      TextEditingController(text: '${_settings.sniffTimeoutMs}');
  late final TextEditingController _clashPortController =
      TextEditingController(text: '${_settings.clashApiPort}');
  late final TextEditingController _clashSecretController =
      TextEditingController(text: _settings.clashApiSecret);
  late final TextEditingController _socksPortController =
      TextEditingController(text: '${_settings.socksInboundPort}');
  late final TextEditingController _httpPortController =
      TextEditingController(text: '${_settings.httpInboundPort}');

  final TextEditingController _searchController = TextEditingController();
  String _searchQuery = '';

  /// Search-locate anchors: row keys by title, group keys by
  /// group title (fallback when a conditional row is hidden),
  /// and the currently highlighted row title.
  final Map<String, GlobalKey> _rowKeys = <String, GlobalKey>{};
  final Map<String, GlobalKey> _groupKeys = <String, GlobalKey>{};
  String? _highlightTitle;
  Timer? _highlightTimer;

  /// 测速规则 / 显示与省电手风琴：同时只展开一行（标题），
  /// 默认全折叠只占一行；点新行自动收旧行，搜索定位时展开
  /// 目标行。
  String? _expandedProbeRow;

  /// 已手动点开「自定义…」编辑器的行。当前值本身是自定义时
  /// 编辑器自动展开，不依赖此字段。
  String? _customEditorRow;

  /// Expand [entry]'s group, scroll to its exact row and
  /// highlight it briefly. Conditional rows that are currently
  /// hidden (e.g. LAN port while LAN sharing is off) fall back
  /// to scrolling to the group header.
  void _locateRow(_SettingsIndexEntry entry) {
    setState(() {
      _collapsedGroups.remove(entry.group);
      _highlightTitle = entry.zh;
      if (entry.group == '测速规则' || entry.group == '显示与省电') {
        _expandedProbeRow = entry.zh;
        _customEditorRow = null;
      }
    });
    _highlightTimer?.cancel();
    _highlightTimer = Timer(const Duration(seconds: 3), () {
      if (mounted) setState(() => _highlightTitle = null);
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      // One more frame so an expanding tile has laid out.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        final BuildContext? rowContext = _rowKeys[entry.zh]?.currentContext;
        final BuildContext? target =
            rowContext ?? _groupKeys[entry.group]?.currentContext;
        if (target == null) return;
        Scrollable.ensureVisible(
          target,
          alignment: 0.15,
          duration: AppMotion.effective(context, AppMotion.medium),
          curve: AppMotion.easeOut,
        );
      });
    });
  }

  /// Collapsed setting groups by title. Every group starts
  /// folded (headers + 恢复推荐 stay visible, tap to expand);
  /// searching force-expands matches.
  final Set<String> _collapsedGroups = <String>{
    '测速规则',
    '显示与省电',
    '连接',
    '分应用与 Wi-Fi',
    'TUN',
    '防泄漏',
    '出口风险检测',
    '内核',
    '内核高级',
    '日志与级别',
    'TLS',
    '更新',
    '订阅与关于',
  };

  bool _checkingUpdate = false;
  String? _latestReleaseUrl;
  UpdateInfo? _availableUpdate;
  bool _downloadingUpdate = false;
  double? _downloadFraction;
  String? _lanAddress;
  DeviceState? _deviceState;
  ({bool alwaysOn, bool lockdown})? _alwaysOn;

  @override
  void initState() {
    super.initState();
    _engine.addListener(_onEngineChanged);
    _controller.addListener(_onChanged);
    WidgetsBinding.instance.addObserver(this);
    _loadLanAddress();
    _loadDeviceState();
    _loadAlwaysOn();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Returning from system VPN settings: refresh Always-on state.
    if (state == AppLifecycleState.resumed) _loadAlwaysOn();
  }

  Future<void> _loadAlwaysOn() async {
    final ({bool alwaysOn, bool lockdown})? state =
        await KernelChannel.alwaysOnVpnState();
    if (mounted && state != null) setState(() => _alwaysOn = state);
  }

  Future<void> _loadLanAddress() async {
    try {
      final List<NetworkInterface> interfaces = await NetworkInterface.list(
        type: InternetAddressType.IPv4,
        includeLoopback: false,
      );
      for (final NetworkInterface iface in interfaces) {
        for (final InternetAddress addr in iface.addresses) {
          if (!addr.isLoopback) {
            if (mounted) setState(() => _lanAddress = addr.address);
            return;
          }
        }
      }
    } catch (_) {
      // No LAN address to show; subtitle falls back to generic text.
    }
  }

  Future<void> _loadDeviceState() async {
    final DeviceState state = await DeviceStateChannel.fetch();
    if (mounted) setState(() => _deviceState = state);
  }

  void _onChanged() {
    if (mounted) setState(() {});
  }

  /// Engine notifications arrive at traffic cadence while
  /// connected; settings only care about profile/kernel/update
  /// state, so rebuild only when one of those moved.
  int? _engineSignature;

  void _onEngineChanged() {
    final int signature = Object.hash(
      identityHashCode(_engine.profile),
      _engine.kernelState,
      _engine.connected,
      _engine.kernelVersion,
      _engine.rulesetUpdating,
      _engine.rulesetStatus,
      _engine.logs.length,
      _engine.importantErrorCount,
    );
    if (signature == _engineSignature) return;
    _engineSignature = signature;
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _engine.removeListener(_onEngineChanged);
    _controller.removeListener(_onChanged);
    _mtuController.dispose();
    _mixedPortController.dispose();
    _lanPortController.dispose();
    _lanUserController.dispose();
    _lanPasswordController.dispose();
    _brutalUpController.dispose();
    _brutalDownController.dispose();
    _connectTimeoutController.dispose();
    _sniffTimeoutController.dispose();
    _clashPortController.dispose();
    _clashSecretController.dispose();
    _socksPortController.dispose();
    _httpPortController.dispose();
    _searchController.dispose();
    _highlightTimer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  /// Mutate persisted settings, then flush + notify.
  void _save(void Function(AppSettings settings) mutate) {
    _controller.updateSettings(mutate);
    if (mounted) setState(() {});
  }

  /// Apply a profile edit through the engine: persists the profile
  /// and hot-reloads the kernel when it is running.
  void _applyProfile(RoutingProfile profile) {
    _engine.setProfile(profile);
    if (mounted) setState(() {});
  }

  /// Save LAN sharing from the fields. Returns false (and says
  /// why, without claiming 已保存） when the port field is not a
  /// 1–65535 integer or collides with the mixed / Clash API /
  /// SOCKS / HTTP port — the old silent fallback to the stored
  /// port (and clamp) reported success for a value never saved.
  /// Explicitly turning sharing OFF is never blocked by the
  /// port field: the stored port is kept as-is.
  bool _saveLan({
    bool? enabled,
  }) {
    if (enabled == false) {
      _controller.setLanShare(
        enabled: false,
        port: _settings.lanPort,
        authEnabled: true,
        username: _lanUserController.text.trim().isEmpty
            ? _settings.lanUsername
            : _lanUserController.text.trim(),
        password: _lanPasswordController.text.isEmpty
            ? _settings.lanPassword
            : _lanPasswordController.text,
      );
      if (mounted) setState(() {});
      return true;
    }
    final int? port = int.tryParse(_lanPortController.text.trim());
    if (port == null || port < 1 || port > 65535) {
      showSkySnackBar(
        context,
        enabled == true
            ? '局域网端口需为 1–65535 的整数，未开启局域网连接'
            : '局域网端口需为 1–65535 的整数，未保存',
      );
      if (mounted) setState(() {});
      return false;
    }
    final String? conflict = _portConflict(port, 'lan');
    if (conflict != null) {
      showSkySnackBar(
        context,
        enabled == true
            ? '局域网端口与$conflict相同，未开启局域网连接，请先改端口'
            : '局域网端口与$conflict相同，未保存',
      );
      if (mounted) setState(() {});
      return false;
    }
    // LAN authentication is mandatory — there is no switch to
    // turn it off. Intercept empty credentials and auto-generate
    // (secure random) so the fields the user sees are the
    // credentials that apply; blank ones would fail closed in
    // the compiler and silently disable sharing.
    if (_lanUserController.text.trim().isEmpty) {
      _lanUserController.text = 'skylane';
    }
    if (_lanPasswordController.text.isEmpty) {
      _lanPasswordController.text = generateRandomPassword();
      showSkySnackBar(context, '已自动生成局域网密码，可在下方修改');
    }
    _controller.setLanShare(
      enabled: enabled ?? _settings.lanShareEnabled,
      port: port,
      authEnabled: true,
      username: _lanUserController.text.trim(),
      password: _lanPasswordController.text,
    );
    if (mounted) setState(() {});
    return true;
  }

  /// Re-seed the text fields from persisted values after a
  /// one-tap recommended apply / undo rewrote them behind the
  /// fields' backs (otherwise a stale field would show 未保存
  /// and blur-auto-save would revert the apply).
  void _syncFieldControllers() {
    if (!mounted) return;
    _mtuController.text = '${_settings.tunMtu}';
    _mixedPortController.text = '${_profile.mixedPort}';
    _lanPortController.text = '${_settings.lanPort}';
    _lanUserController.text = _settings.lanUsername;
    _lanPasswordController.text = _settings.lanPassword;
    _brutalUpController.text = '${_settings.brutalUpMbps}';
    _brutalDownController.text = '${_settings.brutalDownMbps}';
    _connectTimeoutController.text = '${_settings.connectTimeoutSeconds}';
    _sniffTimeoutController.text = '${_settings.sniffTimeoutMs}';
    _clashPortController.text = '${_settings.clashApiPort}';
    _clashSecretController.text = _settings.clashApiSecret;
    _socksPortController.text = '${_settings.socksInboundPort}';
    _httpPortController.text = '${_settings.httpInboundPort}';
  }

  void _showUndone() {
    if (mounted && !_batchUndoing) {
      showSkySnackBar(context, '已撤销，恢复应用前设置');
    }
  }

  /// Batch state for the top 「一键全部推荐」: while applying all
  /// groups, per-group confirmations are collected instead of
  /// shown, so the user gets one snackbar whose undo restores
  /// every group (reverse order, so overlapping fields such as
  /// verbose logs / sniff end back at their original values).
  bool _batchApplying = false;
  bool _batchUndoing = false;
  final List<VoidCallback> _batchUndos = <VoidCallback>[];

  /// Recommended-port plan for the running 一键全部推荐 (see
  /// _batchRecommendedPortPlan), so applying group by group
  /// writes exactly what the preview listed even though
  /// earlier groups change the live listeners later groups
  /// check against (连接 turns LAN sharing off before TUN).
  ({int lan, int mixed, int clash})? _batchRecommendedPorts;

  void _notifyRecommended(String group, VoidCallback undo) {
    if (_batchApplying) {
      _batchUndos.add(undo);
    } else {
      _showRecommendedApplied(context, group, undo);
    }
  }

  // 推荐注册规则（新增设置功能必须遵守）：任何新增的设置项/
  // 设置组，都必须同时接入「一键全部推荐」与本组「恢复推荐」
  // 及差异预览，三处缺一不可：
  //   1. 新组名登记进 [_allRecommendedGroups]（一键全部推荐
  //      与组头恢复推荐都以此为准）；
  //   2. [_recommendedDiff] 为该组/该项写明当前值 → 推荐值，
  //      差异预览与组头「偏离推荐」标记只认这里；
  //   3. [_applyRecommended] 真正写入推荐值，且撤销快照必须
  //      完整覆盖它改动的每一个字段（应用前逐项保存、撤销时
  //      逐项恢复），一键全部推荐的批量撤销靠各组快照拼回。
  // 只加设置行不接推荐，视为未完成：用户点恢复推荐时该项
  // 不会动、差异预览也不会报，等于推荐口径与设置脱节。
  static const List<String> _allRecommendedGroups = <String>[
    '测速规则',
    '显示与省电',
    '连接',
    '分应用与 Wi-Fi',
    'TUN',
    '防泄漏',
    '出口风险检测',
    '内核',
    '内核高级',
    '日志与级别',
    'TLS',
    '更新',
    '订阅与关于',
  ];

  String _onOff(bool v) =>
      v ? context.pick('开', 'On') : context.pick('关', 'Off');

  String _strategyLayoutLabel(StrategyLayout layout) =>
      context.pick(layout.label, layout.labelEn);

  String _toolsLayoutLabel(ToolsLayout layout) =>
      context.pick(layout.label, layout.labelEn);

  /// 洞察主题范围摘要：洞察范围或现在卡单块覆盖任一存在
  /// 即已单独设置；推荐值是跟随全局（卡片样式恢复出厂时
  /// 一并清掉）。
  String _insightsThemeSummary(CardStyleConfig config) {
    final int overrides =
        (config.hasOverride(scope: CardStyleScope.insights) ? 1 : 0) +
            (config.hasOverride(slotId: 'insights.now') ? 1 : 0);
    return overrides == 0
        ? context.pick('跟随全局', 'Follows Global')
        : context.pick('已单独设置（$overrides 处）', 'Individually set ($overrides)');
  }

  /// 工具主题范围摘要：工具范围或任一工具分组单卡覆盖
  /// 任一存在即已单独设置；推荐值是跟随全局（卡片样式
  /// 恢复出厂时一并清掉）。按 ToolsCardGroups 注册表计数，
  /// 后续新分组自动加入本登记，不用改这里。
  String _toolsThemeSummary(CardStyleConfig config) {
    final int overrides = (config.hasOverride(scope: CardStyleScope.tools)
            ? 1
            : 0) +
        ToolsCardGroups.all
            .where((ToolsCardGroup g) => config.hasOverride(slotId: g.slotId))
            .length;
    return overrides == 0
        ? context.pick('跟随全局', 'Follows Global')
        : context.pick('已单独设置（$overrides 处）', 'Individually set ($overrides)');
  }

  /// 策略主题范围摘要：策略范围或场景条/流量走向单块覆盖
  /// 任一存在即已单独设置；推荐值是跟随全局（卡片样式
  /// 恢复出厂时一并清掉）。
  String _strategyThemeSummary(CardStyleConfig config) {
    final int overrides =
        (config.hasOverride(scope: CardStyleScope.strategy) ? 1 : 0) +
            <String>['strategy.scene', 'strategy.flow']
                .where((String slot) => config.hasOverride(slotId: slot))
                .length;
    return overrides == 0
        ? context.pick('跟随全局', 'Follows Global')
        : context.pick('已单独设置（$overrides 处）', 'Individually set ($overrides)');
  }

  /// One home card's fold/expand style as a diff line value:
  /// current choice, or the recommended default when
  /// [recommended] （流量四格小卡 / 其余单行摘要 · 展开标准）.
  String _homeCardStyleSummary(String cardId, {bool recommended = false}) {
    final String collapsed = cardId == HomeCards.trafficSession
        ? homeTrafficCollapsedStyleLabel(
            context,
            recommended
                ? HomeTrafficCollapsedStyle.fiveTiles
                : _controller.homeTrafficCollapsedStyle,
          )
        : homeCardCollapsedStyleLabel(
            context,
            recommended
                ? (cardId == HomeCards.connection
                    ? HomeCardCollapsedStyle.connectionE
                    : HomeCardCollapsedStyle.line)
                : _controller.homeCardCollapsedStyle(cardId),
          );
    final String expanded = homeCardExpandedStyleLabel(
      context,
      recommended
          ? HomeCardExpandedStyle.standard
          : _controller.homeCardExpandedStyle(cardId),
    );
    return context.pick(
      '折叠：$collapsed · 展开：$expanded',
      'Collapsed: $collapsed · Expanded: $expanded',
    );
  }

  /// Current vs recommended for every value [_applyRecommended]
  /// would write in [group], mirroring its logic exactly
  /// (including port-collision keep-current cases). Drives the
  /// diff preview and the group-header deviation marker, so
  /// what the preview lists is what applying changes.
  List<({String label, String current, String recommended})> _recommendedDiff(
    String group, {
    ({int lan, int mixed, int clash})? batchPorts,
  }) {
    final AppSettings s = _settings;
    ({String label, String current, String recommended}) item(
            String label, Object? current, Object? recommended) =>
        (
          label: label,
          current: '$current',
          recommended: '$recommended',
        );
    switch (group) {
      case '测速规则':
        return <({String label, String current, String recommended})>[
          item('连接后自动测速', _onOff(s.connectProbeEnabled), _onOff(true)),
          item('自动测试间隔', _minutesLabel(s.urltestIntervalMinutes),
              _minutesLabel(15)),
          item('自动切换容差（ms）', s.urltestToleranceMs, 50),
          item('智能测试间隔', _secondsLabel(s.smartUrltestIntervalSeconds),
              _secondsLabel(450)),
          item('智能切换容差（ms）', s.smartUrltestToleranceMs, 100),
          item('手动故障切换', _onOff(s.manualFailoverEnabled), _onOff(true)),
          item('故障转移检查间隔', _secondsLabel(s.failoverCheckIntervalSeconds),
              _secondsLabel(120)),
          item('负载均衡检查间隔', _secondsLabel(s.loadBalanceCheckIntervalSeconds),
              _secondsLabel(120)),
          item('负载均衡切换容差（ms）', s.loadBalanceToleranceMs, 50),
          item('全局测速网址', s.probeUrl, kDefaultProbeUrl),
        ];
      case '显示与省电':
        return <({String label, String current, String recommended})>[
          item(
              '流量刷新', _secondsLabel(s.trafficRefreshSeconds), _secondsLabel(2)),
          item(
              '后台流量统计',
              s.backgroundTrafficStatsSeconds == 0
                  ? '停止（关闭）'
                  : _secondsLabel(s.backgroundTrafficStatsSeconds),
              _secondsLabel(60)),
          item('首页动画', s.homeAnimation == 'always' ? '一直播放' : '几秒后停止', '一直播放'),
          item(
            '连接圆环样式',
            _connectionOrbStyleLabel(s.connectionOrbStyle),
            _connectionOrbStyleLabel(ConnectionOrbStyles.rainbowParticles),
          ),
          item(
            '连接圆环颜色',
            _connectionOrbColorLabel(s.connectionOrbColor),
            _connectionOrbColorLabel(0xFF5B4BDB),
          ),
          item(
            '连接圆环速度',
            _connectionOrbSpeedLabel(s.connectionOrbSpeedPercent),
            _connectionOrbSpeedLabel(100),
          ),
          item('连接圆环粒子', _onOff(s.connectionOrbParticles), _onOff(true)),
          item('圆环节点名', _onOff(s.connectionOrbShowNodeName), _onOff(true)),
          item('圆环池名和模式', _onOff(s.connectionOrbShowPoolMode), _onOff(true)),
          item('圆环延迟', _onOff(s.connectionOrbShowLatency), _onOff(true)),
          item('圆环协议和地区', _onOff(s.connectionOrbShowProtocolRegion),
              _onOff(true)),
          item('圆环测速时间', _onOff(s.connectionOrbShowProbeTime), _onOff(true)),
          // 卡片样式推荐 = 出厂默认（奶油渐变、无覆盖）；
          // 流式卡排版固定不是设置，不登记；旧的左右间距/
          // 固定高度/信息四档/徽标形/密度已停用，不登记。
          // 我的样式库是用户资产，恢复推荐不删。
          item('卡片样式', _cardStyleSummary(s.cardStyleConfig),
              _cardStyleSummary(CardStyleConfig.factory)),
          // 滚动卡登记（2027-01-02 定版）：推荐 = 默认全部
          // 卡上下滚动 · 2 行 · 间隔 3 秒 · 屏色跟随主题 ·
          // 开关全展示默认顺序，随卡片样式整包回出厂一并
          // 重置，撤销快照是整份 cardStyleConfig（见
          // _applyRecommended 显示与省电），差异预览认这里。
          item('滚动卡', _scrollCardSummary(s.cardStyleConfig),
              _scrollCardSummary(CardStyleConfig.factory)),
          // 策略页两布局与策略主题范围（场景条/流量走向区块）：
          // 推荐页签 + 策略主题跟随全局。场景条折叠状态
          // 本身不是样式，恢复推荐不动它；规则表仍用规则范围。
          item('策略页布局', _strategyLayoutLabel(_controller.strategyLayout),
              _strategyLayoutLabel(StrategyLayout.tabs)),
          item('策略主题范围', _strategyThemeSummary(s.cardStyleConfig),
              _strategyThemeSummary(CardStyleConfig.factory)),
          // 工具页三布局与洞察主题范围（现在区块卡）：推荐
          // A 分组列表 + 洞察主题跟随全局。洞察卡折叠状态
          // 本身不是样式，恢复推荐不动它。
          item('工具页布局', _toolsLayoutLabel(_controller.toolsLayout),
              _toolsLayoutLabel(ToolsLayout.grouped)),
          item('洞察主题范围', _insightsThemeSummary(s.cardStyleConfig),
              _insightsThemeSummary(CardStyleConfig.factory)),
          // 工具主题范围（工具页分组卡）：推荐跟随全局；
          // 分组折叠状态本身不是样式，恢复推荐不动它。
          // 注册表驱动，后续新分组自动加入（见
          // _toolsThemeSummary）；应用/撤销走整份
          // cardStyleConfig 快照（见 _applyRecommended）。
          item('工具主题范围', _toolsThemeSummary(s.cardStyleConfig),
              _toolsThemeSummary(CardStyleConfig.factory)),
          // 首页每卡折叠/展开样式（右上角样式菜单选择）：推荐 =
          // 流量四格小卡、连接状态主行、其余单行摘要、展开标准密度。折叠状态
          // 本身不是样式，恢复推荐不动它。
          item('首页连接卡样式', _homeCardStyleSummary(HomeCards.connection),
              _homeCardStyleSummary(HomeCards.connection, recommended: true)),
          item(
              '首页流量卡样式',
              _homeCardStyleSummary(HomeCards.trafficSession),
              _homeCardStyleSummary(HomeCards.trafficSession,
                  recommended: true)),
          item('首页默认出口卡样式', _homeCardStyleSummary(HomeCards.exit),
              _homeCardStyleSummary(HomeCards.exit, recommended: true)),
          item('首页其他路线卡样式', _homeCardStyleSummary(HomeCards.otherRoutes),
              _homeCardStyleSummary(HomeCards.otherRoutes, recommended: true)),
          item('首页网络卡样式', _homeCardStyleSummary(HomeCards.network),
              _homeCardStyleSummary(HomeCards.network, recommended: true)),
        ];
      case '连接':
        return <({String label, String current, String recommended})>[
          item('开机自连', _onOff(s.autoConnectOnBoot), _onOff(false)),
          item('严格路由（Kill switch）', _onOff(s.killSwitchEnabled), _onOff(true)),
          item('允许局域网连接', _onOff(s.lanShareEnabled), _onOff(false)),
          item('局域网端口', s.lanPort, batchPorts?.lan ?? _recommendedLanPort()),
          item('局域网连接认证', _onOff(s.lanAuthEnabled), _onOff(true)),
        ];
      case '分应用与 Wi-Fi':
        return <({String label, String current, String recommended})>[
          item('分应用代理', s.perAppMode, 'off'),
        ];
      case 'TUN':
        return <({String label, String current, String recommended})>[
          item('TUN 模式', _onOff(_profile.tunEnabled), _onOff(true)),
          item('TUN MTU', s.tunMtu, 9000),
          item('混合入站端口', _profile.mixedPort,
              batchPorts?.mixed ?? _recommendedMixedPort()),
        ];
      case '防泄漏':
        return <({String label, String current, String recommended})>[
          item('严格路由（Kill switch）', _onOff(s.killSwitchEnabled), _onOff(true)),
          item('DNS 泄漏防护', _onOff(s.dnsLeakProtection), _onOff(true)),
          item('协议嗅探', _onOff(s.sniffEnabled), _onOff(true)),
          item('IPv6 处理', s.ipv6Mode, 'tunnel'),
          item('WebRTC 防泄漏', _onOff(s.webrtcLeakProtection), _onOff(false)),
          item('QUIC 拦截', _onOff(_profile.blockQuic), _onOff(true)),
          item('TUN 模式', _onOff(_profile.tunEnabled), _onOff(true)),
        ];
      case '出口风险检测':
        // 推荐默认三家无 key + 保留 1 小时；ipapi key 本身
        // 是用户密钥，恢复推荐不删（与 LAN/Clash 凭据同一原则）。
        return <({String label, String current, String recommended})>[
          item(
            '出口风险检测数据源',
            sanitizeExitRiskSourceIds(s.exitRiskSources).join(' + '),
            kExitRiskDefaultSourceIds.join(' + '),
          ),
          item(
            '出口检测保留时长',
            ExitProbeRetention.label(s.exitProbeRetentionMinutes),
            ExitProbeRetention.label(60),
          ),
        ];
      case '内核':
        return <({String label, String current, String recommended})>[
          item('协议嗅探', _onOff(s.sniffEnabled), _onOff(true)),
        ];
      case '内核高级':
        return <({String label, String current, String recommended})>[
          item('内核缓存文件', _onOff(s.cacheFileEnabled), _onOff(true)),
          item('Clash API 兼容', _onOff(s.clashApiEnabled), _onOff(false)),
          item('Clash API 端口', s.clashApiPort,
              batchPorts?.clash ?? _recommendedClashPort()),
          item('多路复用 Multiplex', _onOff(s.multiplexEnabled), _onOff(false)),
          item('多路复用协议', s.multiplexProtocol, 'h2mux'),
          item('TCP Fast Open', _onOff(s.tcpFastOpen), _onOff(false)),
          item('UDP 分片', _onOff(s.udpFragment), _onOff(false)),
          item('TLS 握手分片', s.tlsFragment.isEmpty ? '关' : s.tlsFragment, '关'),
          item('网络选择策略', s.networkStrategy.isEmpty ? '默认' : s.networkStrategy,
              '默认'),
          item('Brutal 上行带宽 Mbps', s.brutalUpMbps, 0),
          item('Brutal 下行带宽 Mbps', s.brutalDownMbps, 0),
          item('拨号连接超时（秒）', s.connectTimeoutSeconds, 0),
          item('嗅探超时（毫秒）', s.sniffTimeoutMs, 0),
          item('SOCKS 入站端口', s.socksInboundPort, 0),
          item('HTTP 入站端口', s.httpInboundPort, 0),
        ];
      case '日志与级别':
        return <({String label, String current, String recommended})>[
          item('详细内核日志', _onOff(s.verboseCoreLogs), _onOff(false)),
          item('日志级别', _profile.logLevel, 'info'),
        ];
      case 'TLS':
        return <({String label, String current, String recommended})>[
          item('跳过证书验证', _onOff(s.tlsSkipVerify), _onOff(false)),
          item('TLS 全局指纹', s.tlsFingerprint.isEmpty ? '关闭' : s.tlsFingerprint,
              '关闭'),
        ];
      case '更新':
        return <({String label, String current, String recommended})>[
          item('自动检查更新', _onOff(s.autoCheckUpdate), _onOff(true)),
          item('规则集自动更新', _onOff(s.rulesetAutoUpdate), _onOff(true)),
          item('规则集更新周期（小时）', s.rulesetAutoUpdateIntervalHours, 168),
          item('连接时走代理下载规则集', _onOff(s.rulesetDownloadViaProxy), _onOff(true)),
        ];
      case '订阅与关于':
        return <({String label, String current, String recommended})>[
          item('导入时询问范围', _onOff(s.askImportScope), _onOff(true)),
        ];
      default:
        return const <({String label, String current, String recommended})>[];
    }
  }

  /// Only the values that would actually change. [batchPorts]
  /// carries the 一键全部推荐 port plan (see
  /// [_batchRecommendedPortPlan]) so its preview lists the
  /// ports applying will actually write.
  List<({String label, String current, String recommended})>
      _recommendedChanges(
    String group, {
    ({int lan, int mixed, int clash})? batchPorts,
  }) =>
          _recommendedDiff(group, batchPorts: batchPorts)
              .where((({String label, String current, String recommended}) e) =>
                  e.current != e.recommended)
              .toList();

  /// Recommended ports for 一键全部推荐, simulated in group
  /// order: 连接 runs before TUN and turns LAN sharing off, so
  /// a LAN-held 7890 no longer blocks the mixed port there;
  /// 内核高级 runs last with LAN off and the mixed port already
  /// decided. Preview and apply share this plan, so neither
  /// re-decides against a half-applied state.
  ({int lan, int mixed, int clash}) _batchRecommendedPortPlan() {
    final AppSettings s = _settings;
    final int lan = _recommendedLanPort();
    final bool mixedTaken = (s.clashApiEnabled && s.clashApiPort == 7890) ||
        s.socksInboundPort == 7890 ||
        s.httpInboundPort == 7890;
    final int mixed = mixedTaken ? _profile.mixedPort : 7890;
    final bool clashTaken = mixed == 9090 ||
        s.socksInboundPort == 9090 ||
        s.httpInboundPort == 9090;
    final int clash = clashTaken ? s.clashApiPort : 9090;
    return (lan: lan, mixed: mixed, clash: clash);
  }

  /// Caveat for a recommended apply that resets the global
  /// probe URL: unlike a manual save it does not go through
  /// the reachability test, so the preview must say 未测通
  /// instead of letting the diff line imply it was verified.
  String? _probeUrlRecommendedNote(
    Iterable<({String label, String current, String recommended})> changes,
  ) {
    if (!changes.any((e) => e.label == '全局测速网址')) return null;
    return context.pick(
      '注意：全局测速网址将恢复为默认网址，未测通（恢复推荐不走测通门，'
          '连接后测速时才会验证）；其余设置确认后立即生效。',
      'Note: the global probe URL returns to the default without '
          'a reachability test (not tested; verified by probing '
          'after connecting).',
    );
  }

  /// Diff preview before applying recommended values: lists
  /// every change (current → recommended), nothing applies
  /// until the user confirms. Already-recommended groups say
  /// so instead of silently re-applying.
  Future<void> _confirmRecommended(String group) async {
    final List<({String label, String current, String recommended})> changes =
        _recommendedChanges(group);
    if (changes.isEmpty) {
      showSkySnackBar(
        context,
        context.pick('「$group」已是推荐设置', '$group is already recommended'),
      );
      return;
    }
    final bool? ok = await showRecommendedDiffDialog(
      context,
      title: context.pick(
          '恢复推荐 · $group', 'Restore recommended settings · $group'),
      sections: <(
        String,
        List<({String label, String current, String recommended})>
      )>[
        (group, changes),
      ],
      note: _probeUrlRecommendedNote(changes),
    );
    if (ok == true && mounted) _applyRecommended(group);
  }

  Future<void> _confirmAllRecommended() async {
    // One port plan for preview and apply (see
    // _batchRecommendedPortPlan / _batchRecommendedPorts).
    final ({int lan, int mixed, int clash}) ports = _batchRecommendedPortPlan();
    final List<
            (
              String,
              List<({String label, String current, String recommended})>
            )> sections =
        <(String, List<({String label, String current, String recommended})>)>[
      for (final String group in _allRecommendedGroups)
        if (_recommendedChanges(group, batchPorts: ports).isNotEmpty)
          (group, _recommendedChanges(group, batchPorts: ports)),
    ];
    if (sections.isEmpty) {
      showSkySnackBar(
        context,
        context.pick('全部设置已是推荐值', 'All settings are already recommended'),
      );
      return;
    }
    final bool? ok = await showRecommendedDiffDialog(
      context,
      title: context.pick('一键全部推荐', 'Apply all recommended'),
      sections: sections,
      note: _probeUrlRecommendedNote(
        sections.expand((section) => section.$2),
      ),
    );
    if (ok == true && mounted) _applyAllRecommended(ports);
  }

  void _applyAllRecommended(({int lan, int mixed, int clash}) ports) {
    _batchApplying = true;
    _batchRecommendedPorts = ports;
    _batchUndos.clear();
    for (final String group in _allRecommendedGroups) {
      _applyRecommended(group);
    }
    _batchApplying = false;
    _batchRecommendedPorts = null;
    final List<VoidCallback> undos = List<VoidCallback>.of(_batchUndos);
    _batchUndos.clear();
    _showRecommendedApplied(context, '全部设置', () {
      _batchUndoing = true;
      for (final VoidCallback undo in undos.reversed) {
        undo();
      }
      _batchUndoing = false;
      _showUndone();
    });
  }

  /// 「恢复推荐」 per settings group: apply the group's
  /// recommended defaults — the values the rows already label
  /// 推荐 where labelled (均衡测速预设 / 防泄漏均衡 / MTU 9000 /
  /// h2mux / 分片与网络策略关闭·默认 / 规则集每周), otherwise the
  /// [AppSettings] / profile defaults — through the same
  /// _save / _applyProfile / setLanShare / setRulesetAutoUpdate
  /// paths as manual edits, so persistence and kernel hot-reload
  /// behave identically. Dangerous switches are only ever turned
  /// OFF here (Clash API, 跳过证书验证, 局域网共享, 额外入站);
  /// secrets and user lists (LAN/Clash credentials, 分应用已选
  /// 应用） are preserved, not wiped. Every apply snapshots the
  /// group's prior values and offers undo in the snackbar.
  void _applyRecommended(String group) {
    switch (group) {
      case '测速规则':
        {
          final AppSettings s = _settings;
          final bool connectProbe = s.connectProbeEnabled;
          final int urltestInterval = s.urltestIntervalMinutes;
          final int urltestTolerance = s.urltestToleranceMs;
          final int smartInterval = s.smartUrltestIntervalSeconds;
          final int smartTolerance = s.smartUrltestToleranceMs;
          final bool manualFailover = s.manualFailoverEnabled;
          final int failover = s.failoverCheckIntervalSeconds;
          final int loadBalanceInterval = s.loadBalanceCheckIntervalSeconds;
          final int loadBalanceTolerance = s.loadBalanceToleranceMs;
          final String probeUrl = s.probeUrl;
          _save((AppSettings v) {
            v.connectProbeEnabled = true;
            v.urltestIntervalMinutes = 15;
            v.urltestToleranceMs = 50;
            v.smartUrltestIntervalSeconds = 450;
            v.smartUrltestToleranceMs = 100;
            v.manualFailoverEnabled = true;
            v.failoverCheckIntervalSeconds = 120;
            v.loadBalanceCheckIntervalSeconds = 120;
            v.loadBalanceToleranceMs = 50;
            v.probeUrl = kDefaultProbeUrl;
          });
          _notifyRecommended(group, () {
            _save((AppSettings v) {
              v.connectProbeEnabled = connectProbe;
              v.urltestIntervalMinutes = urltestInterval;
              v.urltestToleranceMs = urltestTolerance;
              v.smartUrltestIntervalSeconds = smartInterval;
              v.smartUrltestToleranceMs = smartTolerance;
              v.manualFailoverEnabled = manualFailover;
              v.failoverCheckIntervalSeconds = failover;
              v.loadBalanceCheckIntervalSeconds = loadBalanceInterval;
              v.loadBalanceToleranceMs = loadBalanceTolerance;
              v.probeUrl = probeUrl;
            });
            _showUndone();
          });
        }
      case '显示与省电':
        {
          final AppSettings s = _settings;
          final int trafficRefresh = s.trafficRefreshSeconds;
          final int backgroundStats = s.backgroundTrafficStatsSeconds;
          final String homeAnimation = s.homeAnimation;
          final String connectionOrbStyle = s.connectionOrbStyle;
          final int connectionOrbColor = s.connectionOrbColor;
          final int connectionOrbSpeed = s.connectionOrbSpeedPercent;
          final bool connectionOrbParticles = s.connectionOrbParticles;
          final bool connectionOrbShowNodeName = s.connectionOrbShowNodeName;
          final bool connectionOrbShowPoolMode = s.connectionOrbShowPoolMode;
          final bool connectionOrbShowLatency = s.connectionOrbShowLatency;
          final bool connectionOrbShowProtocolRegion =
              s.connectionOrbShowProtocolRegion;
          final bool connectionOrbShowProbeTime = s.connectionOrbShowProbeTime;
          // 整份 cardStyleConfig 快照覆盖滚动卡全部设置
          // （方式/行数/间隔/速度/开关/屏色/
          // 信息色/展示开关/顺序都在 CardCustomStyle 里），
          // 回出厂即回推荐默认，撤销逐项恢复靠这份快照。
          final CardStyleConfig cardStyleConfig = s.cardStyleConfig;
          final homeCardStyles = _controller.homeCardStyleSnapshot();
          final StrategyLayout strategyLayout = _controller.strategyLayout;
          final ToolsLayout toolsLayout = _controller.toolsLayout;
          _save((AppSettings v) {
            v.trafficRefreshSeconds = 2;
            v.backgroundTrafficStatsSeconds = 60;
            v.homeAnimation = 'always';
            v.connectionOrbStyle = ConnectionOrbStyles.rainbowParticles;
            v.connectionOrbColor = 0xFF5B4BDB;
            v.connectionOrbSpeedPercent = 100;
            v.connectionOrbParticles = true;
            v.connectionOrbShowNodeName = true;
            v.connectionOrbShowPoolMode = true;
            v.connectionOrbShowLatency = true;
            v.connectionOrbShowProtocolRegion = true;
            v.connectionOrbShowProbeTime = true;
            v.cardStyleConfig = CardStyleConfig.factory;
          });
          if (context.hasCardStyleProvider) {
            context.setCardStyleConfig(CardStyleConfig.factory);
          }
          _controller.resetHomeCardStylesToRecommended();
          _controller.setStrategyLayout(StrategyLayout.tabs);
          _controller.setToolsLayout(ToolsLayout.grouped);
          _notifyRecommended(group, () {
            _save((AppSettings v) {
              v.trafficRefreshSeconds = trafficRefresh;
              v.backgroundTrafficStatsSeconds = backgroundStats;
              v.homeAnimation = homeAnimation;
              v.connectionOrbStyle = connectionOrbStyle;
              v.connectionOrbColor = connectionOrbColor;
              v.connectionOrbSpeedPercent = connectionOrbSpeed;
              v.connectionOrbParticles = connectionOrbParticles;
              v.connectionOrbShowNodeName = connectionOrbShowNodeName;
              v.connectionOrbShowPoolMode = connectionOrbShowPoolMode;
              v.connectionOrbShowLatency = connectionOrbShowLatency;
              v.connectionOrbShowProtocolRegion =
                  connectionOrbShowProtocolRegion;
              v.connectionOrbShowProbeTime = connectionOrbShowProbeTime;
              v.cardStyleConfig = cardStyleConfig;
            });
            if (context.hasCardStyleProvider) {
              context.setCardStyleConfig(cardStyleConfig);
            }
            _controller.restoreHomeCardStyles(homeCardStyles);
            _controller.setStrategyLayout(strategyLayout);
            _controller.setToolsLayout(toolsLayout);
            _showUndone();
          });
        }
      case '连接':
        {
          final AppSettings s = _settings;
          final bool autoConnect = s.autoConnectOnBoot;
          final bool killSwitch = s.killSwitchEnabled;
          final bool lanEnabled = s.lanShareEnabled;
          final int lanPort = s.lanPort;
          final bool lanAuth = s.lanAuthEnabled;
          final String lanUser = s.lanUsername;
          final String lanPassword = s.lanPassword;
          _save((AppSettings v) {
            v.autoConnectOnBoot = false;
            v.killSwitchEnabled = true;
          });
          // LAN sharing off (never opened by a recommendation);
          // credentials are kept for a later manual re-enable.
          // The stored port only resets to 7890 when no live
          // listener holds it (see _recommendedLanPort).
          _controller.setLanShare(
            enabled: false,
            port: _batchRecommendedPorts?.lan ?? _recommendedLanPort(),
            authEnabled: true,
            username: lanUser,
            password: lanPassword,
          );
          _syncFieldControllers();
          _notifyRecommended(group, () {
            _save((AppSettings v) {
              v.autoConnectOnBoot = autoConnect;
              v.killSwitchEnabled = killSwitch;
            });
            _controller.setLanShare(
              enabled: lanEnabled,
              port: lanPort,
              authEnabled: lanAuth,
              username: lanUser,
              password: lanPassword,
            );
            _syncFieldControllers();
            _showUndone();
          });
        }
      case '分应用与 Wi-Fi':
        {
          final String mode = _settings.perAppMode;
          // 全部进隧道；已选应用列表保留，手动切回模式即恢复。
          _save((AppSettings v) => v.perAppMode = 'off');
          _notifyRecommended(group, () {
            _save((AppSettings v) => v.perAppMode = mode);
            _showUndone();
          });
        }
      case 'TUN':
        {
          final bool tunEnabled = _profile.tunEnabled;
          final int mtu = _settings.tunMtu;
          final int mixedPort = _profile.mixedPort;
          // 9000 is the MTU chip labelled 推荐. The mixed port
          // only resets to its 7890 default when nothing else
          // already listens there (LAN / Clash / extra inbounds,
          // see _recommendedMixedPort).
          _save((AppSettings v) => v.tunMtu = 9000);
          _applyProfile(_profile.copyWith(
            tunEnabled: true,
            mixedPort: _batchRecommendedPorts?.mixed ?? _recommendedMixedPort(),
          ));
          _syncFieldControllers();
          _notifyRecommended(group, () {
            _save((AppSettings v) => v.tunMtu = mtu);
            _applyProfile(_profile.copyWith(
              tunEnabled: tunEnabled,
              mixedPort: mixedPort,
            ));
            _syncFieldControllers();
            _showUndone();
          });
        }
      case '防泄漏':
        {
          final AppSettings s = _settings;
          final bool killSwitch = s.killSwitchEnabled;
          final bool dnsLeak = s.dnsLeakProtection;
          final bool sniff = s.sniffEnabled;
          final String ipv6Mode = s.ipv6Mode;
          final bool ipv6Leak = s.ipv6LeakProtection;
          final bool webrtc = s.webrtcLeakProtection;
          final bool blockQuic = _profile.blockQuic;
          final bool tunEnabled = _profile.tunEnabled;
          // 均衡 is the preset chip labelled 推荐. Leak guards
          // only bite with TUN on, so the recommendation turns
          // TUN on too instead of applying inert switches.
          late bool recommendedBlockQuic;
          _save((AppSettings v) =>
              recommendedBlockQuic = v.applyLeakPreset('balanced'));
          _applyProfile(_profile.copyWith(
            blockQuic: recommendedBlockQuic,
            tunEnabled: true,
          ));
          _notifyRecommended(group, () {
            _save((AppSettings v) {
              v.killSwitchEnabled = killSwitch;
              v.dnsLeakProtection = dnsLeak;
              v.sniffEnabled = sniff;
              v.ipv6Mode = ipv6Mode;
              v.ipv6LeakProtection = ipv6Leak;
              v.webrtcLeakProtection = webrtc;
            });
            _applyProfile(_profile.copyWith(
              blockQuic: blockQuic,
              tunEnabled: tunEnabled,
            ));
            _showUndone();
          });
        }
      case '出口风险检测':
        {
          final List<String> sources =
              List<String>.of(_settings.exitRiskSources);
          final int retention = _settings.exitProbeRetentionMinutes;
          // 只回默认勾选与保留时长；ipapi key 保留不删。
          _save((AppSettings v) {
            v.exitRiskSources
              ..clear()
              ..addAll(kExitRiskDefaultSourceIds);
            v.exitProbeRetentionMinutes = 60;
          });
          _notifyRecommended(group, () {
            _save((AppSettings v) {
              v.exitRiskSources
                ..clear()
                ..addAll(sources);
              v.exitProbeRetentionMinutes = retention;
            });
            _showUndone();
          });
        }
      case '内核':
        {
          final bool sniff = _settings.sniffEnabled;
          _save((AppSettings v) => v.sniffEnabled = true);
          _notifyRecommended(group, () {
            _save((AppSettings v) => v.sniffEnabled = sniff);
            _showUndone();
          });
        }
      case '内核高级':
        {
          final AppSettings s = _settings;
          final bool cacheFile = s.cacheFileEnabled;
          final bool clashEnabled = s.clashApiEnabled;
          final int clashPort = s.clashApiPort;
          final bool multiplex = s.multiplexEnabled;
          final String multiplexProtocol = s.multiplexProtocol;
          final bool tcpFastOpen = s.tcpFastOpen;
          final bool udpFragment = s.udpFragment;
          final String tlsFragment = s.tlsFragment;
          final String networkStrategy = s.networkStrategy;
          final int brutalUp = s.brutalUpMbps;
          final int brutalDown = s.brutalDownMbps;
          final int connectTimeout = s.connectTimeoutSeconds;
          final int sniffTimeout = s.sniffTimeoutMs;
          final int socksPort = s.socksInboundPort;
          final int httpPort = s.httpInboundPort;
          // Clash API stays/becomes OFF (its secret is kept);
          // its stored port only resets to 9090 when free of the
          // mixed / LAN / SOCKS / HTTP ports (see
          // _recommendedClashPort).
          final int recommendedClashPort =
              _batchRecommendedPorts?.clash ?? _recommendedClashPort();
          _save((AppSettings v) {
            v.cacheFileEnabled = true;
            v.clashApiEnabled = false;
            v.clashApiPort = recommendedClashPort;
            v.multiplexEnabled = false;
            v.multiplexProtocol = 'h2mux';
            v.tcpFastOpen = false;
            v.udpFragment = false;
            v.tlsFragment = '';
            v.networkStrategy = '';
            v.brutalUpMbps = 0;
            v.brutalDownMbps = 0;
            v.connectTimeoutSeconds = 0;
            v.sniffTimeoutMs = 0;
            v.socksInboundPort = 0;
            v.httpInboundPort = 0;
          });
          _syncFieldControllers();
          _notifyRecommended(group, () {
            _save((AppSettings v) {
              v.cacheFileEnabled = cacheFile;
              v.clashApiEnabled = clashEnabled;
              v.clashApiPort = clashPort;
              v.multiplexEnabled = multiplex;
              v.multiplexProtocol = multiplexProtocol;
              v.tcpFastOpen = tcpFastOpen;
              v.udpFragment = udpFragment;
              v.tlsFragment = tlsFragment;
              v.networkStrategy = networkStrategy;
              v.brutalUpMbps = brutalUp;
              v.brutalDownMbps = brutalDown;
              v.connectTimeoutSeconds = connectTimeout;
              v.sniffTimeoutMs = sniffTimeout;
              v.socksInboundPort = socksPort;
              v.httpInboundPort = httpPort;
            });
            _syncFieldControllers();
            _showUndone();
          });
        }
      case '日志与级别':
        {
          final bool verbose = _settings.verboseCoreLogs;
          final String logLevel = _profile.logLevel;
          _save((AppSettings v) => v.verboseCoreLogs = false);
          _applyProfile(_profile.copyWith(logLevel: 'info'));
          _notifyRecommended(group, () {
            _save((AppSettings v) => v.verboseCoreLogs = verbose);
            _applyProfile(_profile.copyWith(logLevel: logLevel));
            _showUndone();
          });
        }
      case 'TLS':
        {
          final bool skipVerify = _settings.tlsSkipVerify;
          final String fingerprint = _settings.tlsFingerprint;
          // 跳过证书验证 only ever turns OFF here; fingerprint
          // back to 关闭（跟随节点）.
          _save((AppSettings v) {
            v.tlsSkipVerify = false;
            v.tlsFingerprint = '';
          });
          _notifyRecommended(group, () {
            _save((AppSettings v) {
              v.tlsSkipVerify = skipVerify;
              v.tlsFingerprint = fingerprint;
            });
            _showUndone();
          });
        }
      case '更新':
        {
          final bool autoCheck = _settings.autoCheckUpdate;
          final bool rulesetAuto = _settings.rulesetAutoUpdate;
          final int rulesetInterval = _settings.rulesetAutoUpdateIntervalHours;
          final bool viaProxy = _settings.rulesetDownloadViaProxy;
          _save((AppSettings v) {
            v.autoCheckUpdate = true;
            v.rulesetDownloadViaProxy = true;
          });
          // 每周 (168h) is the chip labelled 推荐； goes through
          // the engine setter so the maintenance timer sees it.
          _engine.setRulesetAutoUpdate(enabled: true, intervalHours: 168);
          if (mounted) setState(() {});
          _notifyRecommended(group, () {
            _save((AppSettings v) {
              v.autoCheckUpdate = autoCheck;
              v.rulesetDownloadViaProxy = viaProxy;
            });
            _engine.setRulesetAutoUpdate(
              enabled: rulesetAuto,
              intervalHours: rulesetInterval,
            );
            if (mounted) setState(() {});
            _showUndone();
          });
        }
      case '订阅与关于':
        {
          final bool askImportScope = _settings.askImportScope;
          _controller.setAskImportScope(true);
          _notifyRecommended(group, () {
            _controller.setAskImportScope(askImportScope);
            _showUndone();
          });
        }
    }
  }

  String get _rulesetLabel {
    final DateTime? latest = _engine.rulesetsUpdatedAt;
    final int total = _profile.ruleSets.length;
    final int cached = _profile.ruleSets
        .where((RuleSetRef r) => r.path != null && r.path!.isNotEmpty)
        .length;
    if (latest == null) return '尚未下载到本地 · 缓存 $cached/$total';
    String two(int v) => v.toString().padLeft(2, '0');
    return '${latest.year}-${two(latest.month)}-${two(latest.day)} '
        '${two(latest.hour)}:${two(latest.minute)} 更新 · 缓存 $cached/$total';
  }

  String get _lastCheckLabel {
    if (_settings.lastUpdateCheckAt.isEmpty) return '尚未检查';
    final DateTime? at = DateTime.tryParse(_settings.lastUpdateCheckAt);
    final String when = at == null
        ? _settings.lastUpdateCheckAt
        : '${at.month}月${at.day}日 '
            '${at.hour.toString().padLeft(2, '0')}:'
            '${at.minute.toString().padLeft(2, '0')}';
    final String result = _settings.lastUpdateCheckResult;
    return result.isEmpty ? when : '$when · $result';
  }

  /// Real update check against the project's GitHub Releases
  /// (UpdateService). Failures are reported as-is, never as
  /// "already latest". A newer release with an APK asset offers
  /// in-app download + system installer below.
  Future<void> _checkUpdate() async {
    if (_checkingUpdate) return;
    setState(() => _checkingUpdate = true);
    final UpdateCheckResult result = await UpdateService().checkLatest();
    if (!mounted) return;
    _availableUpdate =
        (result.info != null && result.info!.isNewer) ? result.info : null;
    _latestReleaseUrl = _availableUpdate?.htmlUrl;
    _save((AppSettings s) {
      s.lastUpdateCheckAt = DateTime.now().toIso8601String();
      s.lastUpdateCheckResult = result.summary;
    });
    setState(() => _checkingUpdate = false);
    showSkySnackBar(context, result.summary);
  }

  /// Download the release APK and hand it to the system installer
  /// (FileProvider). Unknown-sources permission is handled by the
  /// platform side, which opens the system settings page.
  Future<void> _downloadAndInstall() async {
    final ApkAsset? apk = _availableUpdate?.apk;
    if (apk == null || _downloadingUpdate) return;
    setState(() {
      _downloadingUpdate = true;
      _downloadFraction = null;
    });
    try {
      final Directory base = await getTemporaryDirectory();
      final File file = await UpdateService().downloadApk(
        apk,
        Directory('${base.path}/updates'),
        onProgress: (double? fraction, int received) {
          if (mounted) setState(() => _downloadFraction = fraction);
        },
      );
      if (!mounted) return;
      final String status = await KernelChannel.installApk(file.path);
      if (!mounted) return;
      showSkySnackBar(
        context,
        status == 'permission'
            ? '请先允许 SkyLane 安装未知应用，授权后再次点「下载并安装」'
            : '已打开系统安装器，按提示完成更新',
      );
    } catch (e) {
      if (mounted) showSkySnackBar(context, '更新下载失败：$e');
    } finally {
      if (mounted) {
        setState(() {
          _downloadingUpdate = false;
          _downloadFraction = null;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    // (title, search keywords, builder). Keywords cover the row
    // names inside each group so search finds e.g. MTU, 端口,
    // 分应用, Clash, 证书 without building every group.
    final List<(String, String, Widget Function())> groups =
        <(String, String, Widget Function())>[
      ('测速规则', '测速 urltest 间隔 容差 自动 智能 手动 故障转移 负载均衡 测速网址', _probeRulesGroup),
      (
        '显示与省电',
        '流量刷新 后台统计 首页动画 连接圆环 彩虹粒子 玻璃云球 颜色 速度 粒子 节点名 池名 模式 延迟 协议 地区 测速时间 动画 省电 卡片样式 外观 模板 流式卡 滚动卡 我的样式',
        _displayPowerGroup
      ),
      ('连接', '开机自连 kill switch 严格路由 局域网 lan 端口 认证 密码', _connectionGroup),
      ('分应用与 Wi-Fi', '分应用 应用排除 绕过 仅所选 wifi ssid 定位', _perAppGroup),
      ('TUN', 'tun mtu stack 混合入站端口 端口', _tunGroup),
      ('防泄漏', '泄漏 dns ipv6 webrtc quic always-on vpn 始终开启', _leakGroup),
      (
        '出口风险检测',
        '出口 风险 纯净度 机房 vpn 代理 tor ipapi proxycheck key 保留 缓存',
        _exitRiskGroup
      ),
      ('内核', '内核 sing-box 嗅探 sniff', _coreGroup),
      (
        '内核高级',
        'dns 高级 缓存 clash api multiplex brutal tls 分片 入站 socks http 端口 超时',
        _kernelAdvancedGroup
      ),
      ('日志与级别', '日志 log 级别 详细 导出 日志中心', _logGroup),
      ('TLS', 'tls 证书 验证 指纹 fingerprint', _tlsGroup),
      ('更新', '更新 检查 规则集 下载 安装 自动', _updateGroup),
      ('订阅与关于', '订阅 导入 范围 关于 版本', _aboutGroup),
    ];
    final String query = _searchQuery.trim().toLowerCase();
    final bool searching = query.isNotEmpty;
    // Bilingual row-level matches (zh + en + keywords, whatever
    // the UI language); tapping one locates the exact row.
    final List<_SettingsIndexEntry> rowMatches = searching
        ? _settingsIndex
            .where((_SettingsIndexEntry e) =>
                e.zh.toLowerCase().contains(query) ||
                e.en.toLowerCase().contains(query) ||
                e.keywords.toLowerCase().contains(query) ||
                e.group.toLowerCase().contains(query))
            .toList()
        : const <_SettingsIndexEntry>[];
    final Set<String> matchedGroups =
        rowMatches.map((_SettingsIndexEntry e) => e.group).toSet();
    final List<(String, String, Widget Function())> visible = searching
        ? groups
            .where(((String, String, Widget Function()) g) =>
                g.$1.toLowerCase().contains(query) ||
                g.$2.toLowerCase().contains(query) ||
                matchedGroups.contains(g.$1))
            .toList()
        : groups;
    final bool allCollapsed = groups.every(
        ((String, String, Widget Function()) g) =>
            _collapsedGroups.contains(g.$1));
    return _SettingsSearchScope(
      rowKeys: _rowKeys,
      highlightTitle: _highlightTitle,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Row(
            children: <Widget>[
              Expanded(
                child: TextField(
                  controller: _searchController,
                  autocorrect: false,
                  style: AppText.of(context).body(),
                  decoration: skyOutlineInputDecoration(
                    context,
                    hint: context.pick('搜索设置（如 MTU、端口、分应用）', 'Search settings'),
                    icon: Icons.search_outlined,
                    fill: context.palette.surface,
                    dense: true,
                  ).copyWith(
                    suffixIcon: _searchQuery.isEmpty
                        ? null
                        : IconButton(
                            tooltip: context.tr('清除搜索'),
                            constraints: const BoxConstraints(
                                minWidth: 44, minHeight: 44),
                            icon: const Icon(Icons.close, size: 18),
                            onPressed: () => setState(() {
                              _searchQuery = '';
                              _searchController.clear();
                            }),
                          ),
                  ),
                  onChanged: (String v) => setState(() => _searchQuery = v),
                ),
              ),
              const SizedBox(width: AppSpacing.sm),
              TextButton(
                style: TextButton.styleFrom(
                  minimumSize: const Size(0, 44),
                  padding:
                      const EdgeInsets.symmetric(horizontal: AppSpacing.sm),
                ),
                onPressed: () => setState(() {
                  if (allCollapsed) {
                    _collapsedGroups.clear();
                  } else {
                    _collapsedGroups.addAll(groups
                        .map(((String, String, Widget Function()) g) => g.$1));
                  }
                }),
                child: Text(context.tr(allCollapsed ? '全部展开' : '全部折叠')),
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.sm),
          _AllRecommendedButton(onPressed: _confirmAllRecommended),
          if (searching && rowMatches.isNotEmpty) ...<Widget>[
            const SizedBox(height: AppSpacing.sm),
            Container(
              decoration: BoxDecoration(
                color: context.palette.surface,
                borderRadius: BorderRadius.circular(AppRadius.card),
                border: Border.all(color: context.palette.border),
              ),
              child: Column(
                children: <Widget>[
                  for (final _SettingsIndexEntry entry
                      in rowMatches.take(12)) ...<Widget>[
                    Material(
                      type: MaterialType.transparency,
                      child: InkWell(
                        key: ValueKey<String>('settings-locate-${entry.zh}'),
                        onTap: () => _locateRow(entry),
                        borderRadius:
                            BorderRadius.circular(AppRadius.innerCard),
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(minHeight: 44),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: AppSpacing.cardPadding,
                              vertical: AppSpacing.sm,
                            ),
                            child: Row(
                              children: <Widget>[
                                Icon(Icons.my_location_outlined,
                                    size: 18,
                                    color: context.palette.primarySolid),
                                const SizedBox(width: AppSpacing.md),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: <Widget>[
                                      Text(
                                        context.pick(entry.zh, entry.en),
                                        style: AppText.of(context)
                                            .body()
                                            .copyWith(
                                                fontWeight: FontWeight.w600),
                                      ),
                                      Text(
                                        '${context.tr(entry.group)} · '
                                        '${context.pick(entry.en, entry.zh)}',
                                        style: AppText.of(context).bodySmall(),
                                      ),
                                    ],
                                  ),
                                ),
                                Icon(Icons.chevron_right,
                                    size: 20, color: context.palette.textMuted),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                    if (entry != rowMatches.take(12).last)
                      Divider(
                          height: 1, indent: 44, color: context.palette.border),
                  ],
                ],
              ),
            ),
          ],
          if (visible.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: AppSpacing.lg),
              child: Text(
                context.pick('没有匹配的设置分组，换个关键词试试', 'No matching settings group'),
                textAlign: TextAlign.center,
                style: AppText.of(context).bodySmall(),
              ),
            ),
          for (final (String title, String _, Widget Function() builder)
              in visible)
            _groupSection(
              title,
              builder,
              forceExpanded: searching,
            ),
        ],
      ),
    );
  }

  /// Header identity per settings group: icon tile colour and a
  /// one-line summary, so the folded list reads as a set of
  /// cards you can scan instead of bare text rows floating on
  /// the page background.
  static const Map<String, (IconData, Color, String, String)> _groupHeaderMeta =
      <String, (IconData, Color, String, String)>{
    '测速规则': (
      Icons.speed_outlined,
      AppColors.catBlue,
      '连接后测速 · 五种模式 · 测速网址',
      'Connect probe · five modes · probe URL',
    ),
    '显示与省电': (
      Icons.battery_saver_outlined,
      AppColors.catBlue,
      '流量刷新 · 后台统计 · 首页动画 · 连接圆环',
      'Refresh · background stats · animation · orb',
    ),
    '连接': (
      Icons.cable_outlined,
      AppColors.catIndigo,
      '开机自连 · 严格路由 · 局域网',
      'Auto-connect · strict route · LAN',
    ),
    '分应用与 Wi-Fi': (
      Icons.apps_outlined,
      AppColors.catTeal,
      '应用分流 · Wi-Fi 规则',
      'Per-app routing · Wi-Fi rules',
    ),
    'TUN': (
      Icons.route_outlined,
      AppColors.catCyan,
      'MTU · Stack · 混合入站',
      'MTU · stack · mixed inbound',
    ),
    '防泄漏': (
      Icons.shield_outlined,
      AppColors.catGreen,
      'DNS · IPv6 · WebRTC · QUIC',
      'DNS · IPv6 · WebRTC · QUIC',
    ),
    '出口风险检测': (
      Icons.verified_user_outlined,
      AppColors.catTeal,
      '默认三家投票 · ipapi 可选 key · 保留时长',
      'Keyless or own keys · exit retention',
    ),
    '内核': (
      Icons.hub_outlined,
      AppColors.catViolet,
      'sing-box 状态 · 协议嗅探',
      'sing-box status · sniffing',
    ),
    '内核高级': (
      Icons.tune_outlined,
      AppColors.catPink,
      '缓存 · Multiplex · 入站与超时',
      'Cache · multiplex · inbounds',
    ),
    '日志与级别': (
      Icons.article_outlined,
      AppColors.catAmber,
      '日志级别 · 日志中心 · 导出',
      'Log level · log center · export',
    ),
    'TLS': (
      Icons.lock_outlined,
      AppColors.catCyan,
      '证书验证 · 指纹',
      'Certificate checks · fingerprint',
    ),
    '更新': (
      Icons.system_update_alt_outlined,
      AppColors.catOrange,
      '应用与规则集更新',
      'App and ruleset updates',
    ),
    '订阅与关于': (
      Icons.subscriptions_outlined,
      AppColors.catSlate,
      '导入范围 · 版本信息',
      'Import scope · version',
    ),
  };

  /// One settings group: a compact header card (icon tile,
  /// title + one-line summary, 恢复推荐 pill, chevron) that
  /// folds/unfolds the group body below it. Collapsed bodies
  /// are not built at all.
  Widget _groupSection(
    String title,
    Widget Function() builder, {
    required bool forceExpanded,
  }) {
    final bool expanded = forceExpanded || !_collapsedGroups.contains(title);
    final (IconData, Color, String, String) meta = _groupHeaderMeta[title] ??
        (
          Icons.settings_outlined,
          AppColors.catSlate,
          '',
          '',
        );
    final BorderRadius radius = BorderRadius.circular(AppRadius.card);
    final int deviation = _recommendedChanges(title).length;
    return Padding(
      key: _groupKeys.putIfAbsent(title, () => GlobalKey()),
      padding: const EdgeInsets.only(top: AppSpacing.s10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Container(
            decoration: BoxDecoration(
              color: context.palette.surface,
              borderRadius: radius,
              border: Border.all(
                color: expanded
                    ? context.palette.primarySolid.withValues(alpha: 0.35)
                    : context.palette.border,
              ),
              boxShadow: <BoxShadow>[
                BoxShadow(
                  color: context.palette.shadowColor,
                  blurRadius: 24,
                  offset: const Offset(0, 8),
                  spreadRadius: -14,
                ),
              ],
            ),
            child: Material(
              type: MaterialType.transparency,
              child: InkWell(
                onTap: () => setState(() {
                  if (_collapsedGroups.contains(title)) {
                    _collapsedGroups.remove(title);
                  } else {
                    _collapsedGroups.add(title);
                  }
                }),
                borderRadius: radius,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(minHeight: 44),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: AppSpacing.md,
                      vertical: AppSpacing.xs,
                    ),
                    child: Row(
                      children: <Widget>[
                        SkyIconTile(icon: meta.$1, color: meta.$2),
                        const SizedBox(width: AppSpacing.md),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            mainAxisSize: MainAxisSize.min,
                            children: <Widget>[
                              Text(
                                context.tr(title),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: AppText.of(context).body().copyWith(
                                      fontWeight: FontWeight.w700,
                                    ),
                              ),
                              if (meta.$3.isNotEmpty) ...<Widget>[
                                const SizedBox(height: AppSpacing.s1),
                                Text(
                                  // Deviation marker first so it
                                  // survives the one-line summary
                                  // ellipsis; the folded header
                                  // stays compact and the full
                                  // detail lives inside the group.
                                  // The already-recommended state
                                  // stays quiet (no marker).
                                  deviation == 0
                                      ? context.pick(meta.$3, meta.$4)
                                      : '${context.pick('偏离推荐 $deviation 项', '$deviation off recommended')} · '
                                          '${context.pick(meta.$3, meta.$4)}',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style:
                                      AppText.of(context).bodySmall().copyWith(
                                            fontSize: AppType.caption,
                                            height: 1.3,
                                          ),
                                ),
                              ],
                            ],
                          ),
                        ),
                        const SizedBox(width: AppSpacing.sm),
                        // Applies without folding/unfolding the
                        // group: the button wins the tap over the
                        // header card.
                        _RecommendedButton(
                          group: title,
                          onPressed: () => _confirmRecommended(title),
                        ),
                        const SizedBox(width: AppSpacing.xs),
                        Container(
                          width: 28,
                          height: 28,
                          decoration: BoxDecoration(
                            color: context.palette.surfaceMuted,
                            shape: BoxShape.circle,
                          ),
                          child: AnimatedRotation(
                            turns: expanded ? 0.5 : 0,
                            duration:
                                AppMotion.effective(context, AppMotion.quick),
                            child: Icon(
                              Icons.expand_more,
                              size: 18,
                              color: context.palette.textMuted,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
          if (expanded) ...<Widget>[
            const SizedBox(height: AppSpacing.sm),
            builder(),
          ],
        ],
      ),
    );
  }

  // -- 测速规则 ------------------------------------------------------------
  // 顶部连接后自动测开关 + 五种模式（自动/智能/手动/故障转移/
  // 负载均衡）各一行展开设定 + 通用区全局测速网址。没有预设、
  // 没有徽标、没有全部池定时：周期只由各模式自己的内核
  // urltest 间隔决定，手动永不定时测。显示/省电项在
  // 「显示与省电」组，内核日志只在「日志与级别」组。

  /// 展开一行后尽量把整行滚进视野（行顶对齐视口上部，
  /// 面板再高也能先看到标题与当前选中项）。
  void _scrollProbeRowIntoView(String title) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final BuildContext? rowContext = _rowKeys[title]?.currentContext;
      if (rowContext == null) return;
      Scrollable.ensureVisible(
        rowContext,
        alignment: 0.08,
        duration: AppMotion.effective(context, AppMotion.medium),
        curve: AppMotion.easeOut,
      );
    });
  }

  /// 测速规则 / 显示与省电列表行：默认只占一行（名称 +
  /// 当前值），点开才展开一行说明 + 设定面板。手风琴：点新行
  /// 收旧行，再点本行折叠；搜索定位时直接展开目标行。
  /// [panel] 为 false 时展开内容自带面板（五种模式行内有
  /// 两个子设定，各自一个面板）。
  Widget _probeRow({
    required String title,
    required String valueLabel,
    required String subtitle,
    required List<Widget> children,
    bool panel = true,
  }) {
    final bool expanded = _expandedProbeRow == title;
    return _anchoredRow(
      context,
      title,
      Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          InkWell(
            key: ValueKey<String>('probe-row-$title'),
            onTap: () {
              final bool opening = !expanded;
              setState(() {
                _expandedProbeRow = opening ? title : null;
                _customEditorRow = null;
              });
              if (opening) _scrollProbeRowIntoView(title);
            },
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 52),
              child: Row(
                children: <Widget>[
                  Expanded(
                    child: Text(
                      context.tr(title),
                      style: AppText.of(context)
                          .body()
                          .copyWith(fontWeight: FontWeight.w600),
                    ),
                  ),
                  const SizedBox(width: AppSpacing.sm),
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 190),
                    child: Text(
                      valueLabel,
                      textAlign: TextAlign.end,
                      style: AppText.of(context).bodySmall().copyWith(
                            fontWeight: FontWeight.w700,
                            color: context.palette.textMuted,
                          ),
                    ),
                  ),
                  AnimatedRotation(
                    turns: expanded ? 0.5 : 0,
                    duration: AppMotion.effective(context, AppMotion.quick),
                    child: Icon(
                      Icons.expand_more,
                      size: 20,
                      color: context.palette.textMuted,
                    ),
                  ),
                ],
              ),
            ),
          ),
          if (expanded)
            Padding(
              padding: const EdgeInsets.only(bottom: AppSpacing.md),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  Text(
                    context.tr(subtitle),
                    style: AppText.of(context).bodySmall().copyWith(
                          fontSize: AppType.bodyCompact,
                          height: 1.35,
                          color: context.palette.textMuted,
                        ),
                  ),
                  const SizedBox(height: AppSpacing.sm),
                  if (panel) _optionsPanel(title, children) else ...children,
                ],
              ),
            ),
        ],
      ),
    );
  }

  Widget _optionsPanel(String title, List<Widget> children) {
    return Container(
      key: ValueKey<String>('probe-panel-$title'),
      decoration: BoxDecoration(
        color: context.palette.surfaceMuted,
        borderRadius: BorderRadius.circular(AppRadius.md),
        border: Border.all(color: context.palette.border),
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(AppRadius.md),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            for (int i = 0; i < children.length; i++) ...<Widget>[
              if (i > 0)
                Divider(
                  height: 1,
                  thickness: 1,
                  color: context.palette.border,
                ),
              children[i],
            ],
          ],
        ),
      ),
    );
  }

  /// 模式行内的一个子设定：小标题 + 选项面板。
  Widget _modeSetting(String label, List<Widget> options) {
    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpacing.sm),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Text(
            context.tr(label),
            style: AppText.of(context).bodySmall().copyWith(
                  fontWeight: FontWeight.w700,
                  color: context.palette.textSecondary,
                ),
          ),
          const SizedBox(height: AppSpacing.xs),
          _optionsPanel(label, options),
        ],
      ),
    );
  }

  /// 组内分区小标题（五种模式 / 通用）。
  Widget _probeSectionLabel(String label) {
    return Padding(
      padding: const EdgeInsets.only(
        top: AppSpacing.sm,
        bottom: AppSpacing.xs,
      ),
      child: Text(
        context.tr(label),
        style: AppText.of(context).caption().copyWith(
              fontWeight: FontWeight.w700,
              color: context.palette.textMuted,
            ),
      ),
    );
  }

  /// 展开面板里的一行选项：值为主标签，整行可点（≥44），
  /// 选中整行淡主色底 + 加粗 + 勾。没有徽标。
  Widget _probeOption({
    required String optionKey,
    required String label,
    required bool selected,
    bool showChevron = false,
    bool chevronExpanded = false,
    required VoidCallback? onTap,
  }) {
    return Material(
      color: selected
          ? context.palette.primarySolid.withValues(alpha: 0.12)
          : AppColors.transparent,
      child: InkWell(
        key: ValueKey<String>(optionKey),
        onTap: onTap,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 44),
          child: Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: AppSpacing.md,
              vertical: AppSpacing.sm,
            ),
            child: Row(
              children: <Widget>[
                Expanded(
                  child: Text(
                    label,
                    style: AppText.of(context).body().copyWith(
                          fontWeight:
                              selected ? FontWeight.w700 : FontWeight.w500,
                          color: onTap == null && !selected
                              ? context.palette.textMuted
                              : context.palette.textPrimary,
                        ),
                  ),
                ),
                const SizedBox(width: AppSpacing.sm),
                SizedBox(
                  width: 24,
                  child: selected
                      ? Icon(
                          Icons.check,
                          size: 20,
                          color: context.palette.primarySolid,
                        )
                      : showChevron
                          ? AnimatedRotation(
                              turns: chevronExpanded ? 0.5 : 0,
                              duration:
                                  AppMotion.effective(context, AppMotion.quick),
                              child: Icon(
                                Icons.expand_more,
                                size: 20,
                                color: context.palette.textMuted,
                              ),
                            )
                          : null,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// 一个子设定的选项列表：常用值各一行，恰一行打勾；
  /// [customEditor] 非空时末尾加次级「自定义…」行，当前值
  /// 不在常用值里时它显示「自定义·<值>」并打勾、自动展开
  /// 编辑器。特殊值（关闭/停止）用 [specials] 排在最前。
  List<Widget> _valueOptions<T>({
    required String title,
    required List<T> values,
    required T current,
    required String Function(T value) format,
    required ValueChanged<T> onPick,
    List<({T value, String label})> specials = const <({
      Never value,
      String label
    })>[],
    Widget Function(ValueChanged<T> saveValue)? customEditor,
  }) {
    final List<({T value, String label})> entries = <({T value, String label})>[
      ...specials,
      for (final T value in values)
        if (!specials.any((e) => e.value == value))
          (value: value, label: format(value)),
    ];
    final bool isCustom =
        customEditor != null && entries.every((e) => e.value != current);
    final bool editorOpen = isCustom || _customEditorRow == title;
    void saveCustom(T value) {
      onPick(value);
      if (entries.any((e) => e.value == value)) {
        setState(() => _customEditorRow = null);
      }
    }

    return <Widget>[
      for (final entry in entries)
        _probeOption(
          optionKey: 'probe-option-$title-${entry.value}',
          label: entry.label,
          selected: current == entry.value,
          onTap: () {
            if (_customEditorRow == title) {
              setState(() => _customEditorRow = null);
            }
            onPick(entry.value);
          },
        ),
      if (customEditor != null)
        _probeOption(
          optionKey: 'probe-custom-row-$title',
          label: isCustom
              ? '${context.tr('自定义')}·${format(current)}'
              : '${context.tr('自定义')}…',
          selected: isCustom,
          showChevron: !isCustom,
          chevronExpanded: editorOpen,
          onTap: isCustom
              ? () {}
              : () {
                  final bool opening = _customEditorRow != title;
                  setState(() => _customEditorRow = opening ? title : null);
                },
        ),
      if (customEditor != null && editorOpen) customEditor(saveCustom),
    ];
  }

  /// 秒数的人话标签：5 分钟 / 1 小时 / 7 分 30 秒。
  String _secondsLabel(int seconds) {
    if (seconds % 3600 == 0) {
      return '${seconds ~/ 3600} ${context.pick('小时', 'h')}';
    }
    if (seconds % 60 == 0) {
      return '${seconds ~/ 60} ${context.pick('分钟', 'min')}';
    }
    if (seconds > 60) {
      return '${seconds ~/ 60} ${context.pick('分', 'm')} '
          '${seconds % 60} ${context.pick('秒', 's')}';
    }
    return '$seconds ${context.pick('秒', 's')}';
  }

  String _minutesLabel(int minutes) => _secondsLabel(minutes * 60);

  Widget _probeRulesGroup() {
    final AppSettings st = _settings;
    final List<Widget> items = <Widget>[
      // 顶部开关：连接后只测自动/智能出口，手动不测，
      // 故障转移/负载均衡按各自检查间隔由内核测。
      _anchoredRow(
        context,
        '连接后自动测速',
        SkySwitchRow(
          icon: Icons.speed_outlined,
          color: AppColors.catBlue,
          title: '连接后自动测速',
          subtitle: context.pick(
            '只管连接那一刻：连接后自动/智能出口池测一次选最快。'
                '之后各池按下面五种模式的间隔到期补测（已测过的结果'
                '直接引用、不重复测，手动点测速才强制重测）；'
                '手动池不自动测。后台被系统冻结错过的，'
                '回到前台后补测',
            'Only the connect moment: the auto / smart exit pool '
                'probes once on connect to pick the fastest. '
                'After that each pool re-probes when its mode '
                'interval below expires (fresh results are reused, '
                'only a manual probe forces a re-test); manual '
                'pools are never auto-probed. Probes missed while '
                'frozen in the background catch up on returning '
                'to the foreground',
          ),
          value: st.connectProbeEnabled,
          onChanged: (bool v) =>
              _save((AppSettings s) => s.connectProbeEnabled = v),
        ),
      ),
      _probeSectionLabel('五种模式'),
      _probeRow(
        title: '自动',
        valueLabel:
            '${_minutesLabel(st.urltestIntervalMinutes)} · ${st.urltestToleranceMs}ms',
        subtitle: '自动池按间隔测速，快过容差才换节点',
        panel: false,
        children: <Widget>[
          _modeSetting(
            '自动测试间隔',
            _valueOptions<int>(
              title: '自动测试间隔',
              values: const <int>[5, 15, 30, 60],
              current: st.urltestIntervalMinutes,
              format: _minutesLabel,
              onPick: (int v) =>
                  _save((AppSettings s) => s.urltestIntervalMinutes = v),
              customEditor: (ValueChanged<int> save) => _CustomValueInput(
                key: const ValueKey<String>('probe-custom-自动测试间隔'),
                initialBase: st.urltestIntervalMinutes,
                units: const <(String, int)>[('分钟', 1), ('小时', 60)],
                minBase: 1,
                maxBase: 60,
                rangeHint: context.pick('1 – 60 分钟', '1 – 60 min'),
                onSave: save,
              ),
            ),
          ),
          _modeSetting(
            '自动切换容差',
            _valueOptions<int>(
              title: '自动切换容差',
              values: const <int>[0, 50, 100, 200],
              current: st.urltestToleranceMs,
              format: (int v) => '${v}ms',
              onPick: (int v) =>
                  _save((AppSettings s) => s.urltestToleranceMs = v),
              customEditor: (ValueChanged<int> save) => _CustomValueInput(
                key: const ValueKey<String>('probe-custom-自动切换容差'),
                initialBase: st.urltestToleranceMs,
                units: const <(String, int)>[('ms', 1)],
                minBase: 0,
                maxBase: 1000,
                rangeHint: '0 – 1000ms',
                onSave: save,
              ),
            ),
          ),
        ],
      ),
      _probeRow(
        title: '智能',
        valueLabel:
            '${_secondsLabel(st.smartUrltestIntervalSeconds)} · ${st.smartUrltestToleranceMs}ms',
        subtitle: '按智能间隔测速选延迟最低，容差内不频繁切换；内核不做评分，评分只用于界面预计',
        panel: false,
        children: <Widget>[
          _modeSetting(
            '智能测试间隔',
            _valueOptions<int>(
              title: '智能测试间隔',
              values: const <int>[60, 180, 450, 900],
              current: st.smartUrltestIntervalSeconds,
              format: _secondsLabel,
              onPick: (int v) =>
                  _save((AppSettings s) => s.smartUrltestIntervalSeconds = v),
              customEditor: (ValueChanged<int> save) => _CustomValueInput(
                key: const ValueKey<String>('probe-custom-智能测试间隔'),
                initialBase: st.smartUrltestIntervalSeconds,
                units: const <(String, int)>[
                  ('秒', 1),
                  ('分钟', 60),
                  ('小时', 3600),
                ],
                minBase: 60,
                maxBase: 3600,
                rangeHint: context.pick('1 分钟 – 1 小时', '1 min – 1 h'),
                onSave: save,
              ),
            ),
          ),
          _modeSetting(
            '智能切换容差',
            _valueOptions<int>(
              title: '智能切换容差',
              values: const <int>[50, 100, 200, 300],
              current: st.smartUrltestToleranceMs,
              format: (int v) => '${v}ms',
              onPick: (int v) =>
                  _save((AppSettings s) => s.smartUrltestToleranceMs = v),
              customEditor: (ValueChanged<int> save) => _CustomValueInput(
                key: const ValueKey<String>('probe-custom-智能切换容差'),
                initialBase: st.smartUrltestToleranceMs,
                units: const <(String, int)>[('ms', 1)],
                minBase: 0,
                maxBase: 1000,
                rangeHint: '0 – 1000ms',
                onSave: save,
              ),
            ),
          ),
        ],
      ),
      _probeRow(
        title: '手动',
        valueLabel: st.manualFailoverEnabled
            ? context.pick('故障自动切换', 'Failover on fault')
            : context.pick('固定不换', 'Pinned'),
        subtitle: '手动池与手动指定规则不定时测速、不因延迟换节点；开启时确认故障才在同池候选中验证切换',
        children: <Widget>[
          // Same global switch as 首页出口卡 / 代理池面板 /
          // 规则编辑： one settings field everywhere.
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: AppSpacing.md),
            child: ManualFailoverSwitchRow(
              value: st.manualFailoverEnabled,
              onChanged: (bool v) =>
                  _save((AppSettings s) => s.manualFailoverEnabled = v),
            ),
          ),
        ],
      ),
      _probeRow(
        title: '故障转移',
        valueLabel: _secondsLabel(st.failoverCheckIntervalSeconds),
        subtitle: '按检查间隔以 urltest 选当前最优（容差 0），失效时快速切换，非按顺序转移',
        panel: false,
        children: <Widget>[
          _modeSetting(
            '故障转移检查间隔',
            _valueOptions<int>(
              title: '故障转移检查间隔',
              values: const <int>[60, 120, 300, 600],
              current: st.failoverCheckIntervalSeconds,
              format: _secondsLabel,
              onPick: (int v) =>
                  _save((AppSettings s) => s.failoverCheckIntervalSeconds = v),
              customEditor: (ValueChanged<int> save) => _CustomValueInput(
                key: const ValueKey<String>('probe-custom-故障转移检查间隔'),
                initialBase: st.failoverCheckIntervalSeconds,
                units: const <(String, int)>[
                  ('秒', 1),
                  ('分钟', 60),
                  ('小时', 3600),
                ],
                minBase: 60,
                maxBase: 3600,
                rangeHint: context.pick('1 分钟 – 1 小时', '1 min – 1 h'),
                onSave: save,
              ),
            ),
          ),
        ],
      ),
      _probeRow(
        title: '负载均衡',
        valueLabel:
            '${_secondsLabel(st.loadBalanceCheckIntervalSeconds)} · ${st.loadBalanceToleranceMs}ms',
        subtitle: '按检查间隔以 urltest 选延迟最低，快过容差才换；内核无真负载均衡，不分摊连接',
        panel: false,
        children: <Widget>[
          _modeSetting(
            '负载均衡检查间隔',
            _valueOptions<int>(
              title: '负载均衡检查间隔',
              values: const <int>[60, 120, 300, 600],
              current: st.loadBalanceCheckIntervalSeconds,
              format: _secondsLabel,
              onPick: (int v) => _save(
                  (AppSettings s) => s.loadBalanceCheckIntervalSeconds = v),
              customEditor: (ValueChanged<int> save) => _CustomValueInput(
                key: const ValueKey<String>('probe-custom-负载均衡检查间隔'),
                initialBase: st.loadBalanceCheckIntervalSeconds,
                units: const <(String, int)>[
                  ('秒', 1),
                  ('分钟', 60),
                  ('小时', 3600),
                ],
                minBase: 60,
                maxBase: 3600,
                rangeHint: context.pick('1 分钟 – 1 小时', '1 min – 1 h'),
                onSave: save,
              ),
            ),
          ),
          _modeSetting(
            '负载均衡切换容差',
            _valueOptions<int>(
              title: '负载均衡切换容差',
              values: const <int>[0, 50, 100, 200],
              current: st.loadBalanceToleranceMs,
              format: (int v) => '${v}ms',
              onPick: (int v) =>
                  _save((AppSettings s) => s.loadBalanceToleranceMs = v),
              customEditor: (ValueChanged<int> save) => _CustomValueInput(
                key: const ValueKey<String>('probe-custom-负载均衡切换容差'),
                initialBase: st.loadBalanceToleranceMs,
                units: const <(String, int)>[('ms', 1)],
                minBase: 0,
                maxBase: 1000,
                rangeHint: '0 – 1000ms',
                onSave: save,
              ),
            ),
          ),
        ],
      ),
      _probeSectionLabel('通用'),
      _probeRow(
        title: '全局测速网址',
        valueLabel: st.probeUrl == kDefaultProbeUrl
            ? context.pick('默认', 'Default')
            : st.probeUrl,
        subtitle: '池自带网址优先，空则跟随这个全局网址；'
            '保存前经当前出口测通，测不通不保存；未连接不能保存自定义网址',
        children: <Widget>[
          _ProbeUrlInput(
            key: const ValueKey<String>('probe-url-input'),
            initialUrl: st.probeUrl,
            tester: _engine.probeUrlReachable,
            onSave: (String url) => _save((AppSettings s) => s.probeUrl = url),
            onRestoreDefault: () =>
                _save((AppSettings s) => s.probeUrl = kDefaultProbeUrl),
          ),
          _probeUrlPoolActions(),
        ],
      ),
    ];
    return SkyGroupCard(
      children: <Widget>[
        for (int i = 0; i < items.length; i++) ...<Widget>[
          if (i > 0) Divider(height: 1, color: context.palette.border),
          items[i],
        ],
      ],
    );
  }

  /// 每池网址批量操作：一键应用全部池 / 清空跟随全局 /
  /// 定时应用间隔与上次应用时间。计数来自引擎实时预览，
  /// 确认弹窗报数后才执行。
  Widget _probeUrlPoolActions() {
    final preview = _engine.probeUrlApplyPreview;
    final int ownCount = _engine.poolProbeUrlCount;
    final DateTime? lastApplied = _engine.probeUrlLastAppliedAt;
    String lastLabel() {
      if (lastApplied == null) {
        return context.pick('上次应用：从未', 'Last applied: never');
      }
      final DateTime t = lastApplied;
      final String mm = t.minute.toString().padLeft(2, '0');
      return context.pick(
        '上次应用：${t.year}-${t.month}-${t.day} ${t.hour}:$mm',
        'Last applied: ${t.year}-${t.month}-${t.day} ${t.hour}:$mm',
      );
    }

    return Padding(
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.md,
        0,
        AppSpacing.md,
        AppSpacing.md,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Text(
            context.pick(
              '每池可自带网址（空=跟随全局）。当前 $ownCount 池自带网址，'
                  '${preview.total - ownCount} 池跟随全局，'
                  '${preview.alreadySame} 池已与全局相同，共 ${preview.total} 池。',
              'Pools may carry their own URL (empty = follow global). '
                  '$ownCount pools have their own, '
                  '${preview.total - ownCount} follow global, '
                  '${preview.alreadySame} already match global, '
                  '${preview.total} total.',
            ),
            style: AppText.of(context).bodySmall().copyWith(
                  fontSize: AppType.bodyCompact,
                  height: 1.35,
                  color: context.palette.textMuted,
                ),
          ),
          const SizedBox(height: AppSpacing.sm),
          Wrap(
            spacing: AppSpacing.sm,
            runSpacing: AppSpacing.sm,
            children: <Widget>[
              FilledButton.tonal(
                key: const ValueKey<String>('probe-url-apply-all'),
                style: FilledButton.styleFrom(
                  minimumSize: const Size(0, 44),
                ),
                onPressed: _confirmApplyProbeUrlToAll,
                child: Text(context.pick('一键应用全部池', 'Apply to all pools')),
              ),
              OutlinedButton(
                key: const ValueKey<String>('probe-url-clear-all'),
                style: OutlinedButton.styleFrom(
                  minimumSize: const Size(0, 44),
                ),
                onPressed: ownCount == 0 ? null : _confirmClearPoolProbeUrls,
                child: Text(context.pick('清空跟随全局', 'Clear, follow global')),
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.md),
          Text(
            context.pick('定时应用', 'Scheduled apply'),
            style: AppText.of(context).bodySmall().copyWith(
                  fontWeight: FontWeight.w700,
                  color: context.palette.textSecondary,
                ),
          ),
          const SizedBox(height: AppSpacing.xs),
          Text(
            context.pick(
              '到期时把全局网址写入全部池：覆盖每池自带网址，'
                  '跟随全局的池会被写死为当时的全局网址，之后改全局不再自动跟随。',
              'When due, writes the global URL into every pool: own '
                  'URLs are overwritten and pools following global are '
                  'pinned to it, so later global changes no longer '
                  'reach them.',
            ),
            style: AppText.of(context).bodySmall().copyWith(
                  fontSize: AppType.bodyCompact,
                  height: 1.35,
                  color: context.palette.textMuted,
                ),
          ),
          const SizedBox(height: AppSpacing.xs),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: <Widget>[
              for (final (int days, String label) in <(int, String)>[
                (0, context.pick('关', 'Off')),
                (1, context.pick('每天', 'Daily')),
                (7, context.pick('每周', 'Weekly')),
                (30, context.pick('每月', 'Monthly')),
              ])
                ChoiceChip(
                  key: ValueKey<String>('probe-url-schedule-$days'),
                  label: Text(label),
                  selected: _engine.probeUrlApplyIntervalDays == days,
                  onSelected: (_) => _onProbeUrlScheduleSelected(days, label),
                ),
            ],
          ),
          const SizedBox(height: AppSpacing.xs),
          Text(
            lastLabel(),
            style: AppText.of(context).bodySmall().copyWith(
                  color: context.palette.textMuted,
                ),
          ),
        ],
      ),
    );
  }

  /// 定时应用 chip: turning it on or changing the period applies
  /// immediately when already due (never applied, or last apply
  /// at least the new period ago) — that first apply overwrites
  /// every pool's own URL and pins pools following the global
  /// URL, so it needs an explicit confirmation spelling both
  /// out instead of happening silently on chip tap. A change
  /// that is not due yet, and turning it off, apply directly.
  Future<void> _onProbeUrlScheduleSelected(int days, String label) async {
    if (days == _engine.probeUrlApplyIntervalDays) return;
    if (!_engine.probeUrlScheduleWouldApplyImmediately(days)) {
      _engine.setProbeUrlApplyIntervalDays(days);
      if (mounted) setState(() {});
      return;
    }
    final preview = _engine.probeUrlApplyPreview;
    final bool neverApplied = _engine.probeUrlLastAppliedAt == null;
    final bool? ok = await showDialog<bool>(
      context: context,
      builder: (BuildContext dialogContext) => AlertDialog(
        title: Text(context.pick(
          '开启定时应用（$label）并立即应用？',
          'Enable scheduled apply ($label) and apply now?',
        )),
        content: Text(context.pick(
          '${neverApplied ? '从未应用过，' : '距上次应用已到期，'}'
              '开启后会立即把全局测速网址写入全部池：'
              '覆盖自带网址 ${preview.overwriteOwn} 池，'
              '写死跟随全局 ${preview.pinFollowing} 池'
              '（写死后改全局不再自动跟随），'
              '已相同 ${preview.alreadySame} 池，共 ${preview.total} 池。'
              '之后每$label到期再应用一次。',
          '${neverApplied ? 'Never applied before; ' : 'Already due; '}'
              'enabling applies immediately, writing the global '
              'probe URL into every pool: '
              '${preview.overwriteOwn} own URLs overwritten, '
              '${preview.pinFollowing} following pools pinned '
              '(later global changes no longer reach them), '
              '${preview.alreadySame} already the same, '
              '${preview.total} total. Then it re-applies when due.',
        )),
        actions: <Widget>[
          TextButton(
            key: const ValueKey<String>('probe-url-schedule-cancel'),
            onPressed: () => Navigator.pop(dialogContext, false),
            child: Text(context.pick('取消', 'Cancel')),
          ),
          FilledButton(
            key: const ValueKey<String>('probe-url-schedule-confirm'),
            onPressed: () => Navigator.pop(dialogContext, true),
            child: Text(context.pick('开启并立即应用', 'Enable & apply now')),
          ),
        ],
      ),
    );
    if (!mounted) return;
    if (ok != true) {
      // Rebuild so the chip falls back to the still-current period.
      setState(() {});
      return;
    }
    _engine.setProbeUrlApplyIntervalDays(days);
    setState(() {});
    showSkySnackBar(
      context,
      context.pick(
        '定时应用已开启并立即应用：覆盖自带网址 ${preview.overwriteOwn} 池，'
            '写死跟随全局 ${preview.pinFollowing} 池，'
            '已相同 ${preview.alreadySame} 池',
        'Scheduled apply on and applied now: '
            '${preview.overwriteOwn} own URLs overwritten, '
            '${preview.pinFollowing} following pools pinned, '
            '${preview.alreadySame} already the same',
      ),
    );
  }

  Future<void> _confirmApplyProbeUrlToAll() async {
    final preview = _engine.probeUrlApplyPreview;
    final bool? ok = await showDialog<bool>(
      context: context,
      builder: (BuildContext dialogContext) => AlertDialog(
        title: Text(context.pick('一键应用全部池？', 'Apply to all pools?')),
        content: Text(context.pick(
          '将把全局测速网址写入全部池：覆盖自带网址 ${preview.overwriteOwn} 池，'
              '写死跟随全局 ${preview.pinFollowing} 池'
              '（写死后改全局不再自动跟随），'
              '已相同 ${preview.alreadySame} 池，共 ${preview.total} 池。',
          'Writes the global probe URL into every pool: '
              '${preview.overwriteOwn} own URLs overwritten, '
              '${preview.pinFollowing} following pools pinned '
              '(later global changes no longer reach them), '
              '${preview.alreadySame} already the same, '
              '${preview.total} total.',
        )),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: Text(context.pick('取消', 'Cancel')),
          ),
          FilledButton(
            key: const ValueKey<String>('probe-url-apply-confirm'),
            onPressed: () => Navigator.pop(dialogContext, true),
            child: Text(context.pick('应用', 'Apply')),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    final result = _engine.applyGlobalProbeUrlToAllPools();
    showSkySnackBar(
      context,
      context.pick(
        '已应用：覆盖自带网址 ${result.overwrittenOwn} 池，'
            '写死跟随全局 ${result.pinnedFollowing} 池，'
            '已相同 ${result.alreadySame} 池',
        'Applied: ${result.overwrittenOwn} own URLs overwritten, '
            '${result.pinnedFollowing} following pools pinned, '
            '${result.alreadySame} already the same',
      ),
    );
  }

  Future<void> _confirmClearPoolProbeUrls() async {
    final int count = _engine.poolProbeUrlCount;
    final bool? ok = await showDialog<bool>(
      context: context,
      builder: (BuildContext dialogContext) => AlertDialog(
        title: Text(context.pick('清空跟随全局？', 'Clear and follow global?')),
        content: Text(context.pick(
          '将清空 $count 池自带的测速网址，全部改为跟随全局网址。',
          'Clears the own probe URL of $count pools; '
              'all will follow the global URL.',
        )),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: Text(context.pick('取消', 'Cancel')),
          ),
          FilledButton(
            key: const ValueKey<String>('probe-url-clear-confirm'),
            onPressed: () => Navigator.pop(dialogContext, true),
            child: Text(context.pick('清空', 'Clear')),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    final int cleared = _engine.clearPoolProbeUrls();
    showSkySnackBar(
      context,
      context.pick(
          '已清空 $cleared 池，全部跟随全局', 'Cleared $cleared pools; all follow global'),
    );
  }

  // -- 显示与省电 ----------------------------------------------------------
  // 流量刷新 / 后台统计 / 首页动画 / 连接圆环：只管显示与采样频率，
  // 不触发测速。内核日志只在「日志与级别」组。

  String _connectionOrbStyleLabel(String style) =>
      switch (ConnectionOrbStyles.normalize(style)) {
        ConnectionOrbStyles.glassCloud => context.pick('玻璃云球', 'Glass cloud'),
        ConnectionOrbStyles.deepSpace =>
          context.pick('深空粒子', 'Deep-space particles'),
        ConnectionOrbStyles.earthRoute => context.pick('地球航线', 'Earth route'),
        ConnectionOrbStyles.minimalBreathing =>
          context.pick('极简呼吸', 'Minimal breathing'),
        _ => context.pick('彩虹粒子', 'Rainbow particles'),
      };

  String _connectionOrbColorLabel(int color) =>
      '#${(color & 0xFFFFFF).toRadixString(16).padLeft(6, '0').toUpperCase()}';

  String _connectionOrbSpeedLabel(int percent) {
    final String value = (percent / 100).toStringAsFixed(2);
    final String trimmed =
        value.replaceFirst(RegExp(r'0+$'), '').replaceFirst(RegExp(r'\.$'), '');
    return '$trimmed×';
  }

  /// Connection-orb editor: live clockwise preview, five built-in
  /// styles, custom seed colour (swatches + hue), custom speed,
  /// the particle switch and the five node-information switches.
  /// The centre preview intentionally shows only 「已连接」,
  /// matching the home orb; the three sample lines below it use
  /// the exact home layout so each switch previews immediately.
  List<Widget> _connectionOrbEditor(AppSettings st) {
    final Color seed = Color(st.connectionOrbColor);
    final HSLColor hsl = HSLColor.fromColor(seed);
    const List<Color> swatches = <Color>[
      Color(0xFF5B4BDB),
      AppColors.catBlue,
      AppColors.catCyan,
      AppColors.catTeal,
      AppColors.catGreenStrong,
      AppColors.catAmber,
      AppColors.catOrange,
      AppColors.catRed,
      AppColors.catPink,
      AppColors.catViolet,
      AppColors.catSlate,
    ];
    void saveColor(Color color) => _save(
          (AppSettings s) => s.connectionOrbColor = color.toARGB32(),
        );
    return <Widget>[
      Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            ConnectionOrbPreview(
              key: const ValueKey<String>('connection-orb-preview'),
              style: st.connectionOrbStyle,
              seedColor: seed,
              speedPercent: st.connectionOrbSpeedPercent,
              particlesEnabled: st.connectionOrbParticles,
              label: context.tr('已连接'),
            ),
            const SizedBox(height: AppSpacing.sm),
            ConnectionOrbNodeInfo(
              showNodeName: st.connectionOrbShowNodeName,
              showPoolMode: st.connectionOrbShowPoolMode,
              showLatency: st.connectionOrbShowLatency,
              showProtocolRegion: st.connectionOrbShowProtocolRegion,
              showProbeTime: st.connectionOrbShowProbeTime,
              nodeName: context.pick('节点名称', 'Node name'),
              latencyLabel: '66ms',
              latencyColor: context.palette.success,
              poolModeLabel: context.pick('兜底池 · 自动', 'Fallback pool · Auto'),
              protocolRegionLabel:
                  context.pick('VLESS · 中国香港', 'VLESS · Hong Kong, China'),
              probeTimeLabel: context.pick(
                '20:56 已测速 · 下次测速 21:11',
                '20:56 tested · next 21:11',
              ),
            ),
          ],
        ),
      ),
      const SizedBox(height: AppSpacing.sm),
      _modeSetting(
        '备选样式',
        <Widget>[
          for (final String style in ConnectionOrbStyles.values)
            _probeOption(
              optionKey: 'connection-orb-style-$style',
              label: style == ConnectionOrbStyles.rainbowParticles
                  ? '${_connectionOrbStyleLabel(style)} · '
                      '${context.pick('推荐', 'Recommended')}'
                  : _connectionOrbStyleLabel(style),
              selected:
                  ConnectionOrbStyles.normalize(st.connectionOrbStyle) == style,
              onTap: () =>
                  _save((AppSettings s) => s.connectionOrbStyle = style),
            ),
        ],
      ),
      _modeSetting(
        '自定义颜色',
        <Widget>[
          Padding(
            padding: const EdgeInsets.all(AppSpacing.md),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Wrap(
                  spacing: AppSpacing.sm,
                  runSpacing: AppSpacing.sm,
                  children: <Widget>[
                    for (final Color color in swatches)
                      Semantics(
                        button: true,
                        selected: seed == color,
                        label: '${context.pick('圆环颜色', 'Orb colour')} '
                            '${_connectionOrbColorLabel(color.toARGB32())}',
                        child: InkWell(
                          key: ValueKey<String>(
                            'connection-orb-color-'
                            '${_connectionOrbColorLabel(color.toARGB32())}',
                          ),
                          customBorder: const CircleBorder(),
                          onTap: () => saveColor(color),
                          child: Container(
                            width: 44,
                            height: 44,
                            decoration: BoxDecoration(
                              color: color,
                              shape: BoxShape.circle,
                              border: Border.all(
                                color: seed == color
                                    ? context.palette.textPrimary
                                    : AppColors.transparent,
                                width: 3,
                              ),
                            ),
                            child: seed == color
                                ? const Icon(
                                    Icons.check,
                                    color: AppColors.white,
                                    size: 20,
                                  )
                                : null,
                          ),
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: AppSpacing.sm),
                Row(
                  children: <Widget>[
                    Text(
                      context.pick('色相', 'Hue'),
                      style: AppText.of(context).bodySmall(),
                    ),
                    Expanded(
                      child: Slider(
                        key: const ValueKey<String>('connection-orb-color-hue'),
                        value: hsl.hue,
                        min: 0,
                        max: 360,
                        activeColor: seed,
                        onChanged: (double hue) => saveColor(
                          HSLColor.fromAHSL(
                            1,
                            hue,
                            hsl.saturation.clamp(0.45, 0.85).toDouble(),
                            hsl.lightness.clamp(0.42, 0.62).toDouble(),
                          ).toColor(),
                        ),
                      ),
                    ),
                    Text(
                      _connectionOrbColorLabel(st.connectionOrbColor),
                      style: AppText.of(context).bodySmall().copyWith(
                            fontWeight: FontWeight.w700,
                          ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
      _modeSetting(
        '自定义速度',
        <Widget>[
          Padding(
            padding: const EdgeInsets.fromLTRB(
              AppSpacing.md,
              AppSpacing.sm,
              AppSpacing.md,
              AppSpacing.md,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Wrap(
                  spacing: AppSpacing.sm,
                  runSpacing: AppSpacing.sm,
                  children: <Widget>[
                    for (final int percent in const <int>[50, 100, 150, 200])
                      ChoiceChip(
                        key: ValueKey<String>('connection-orb-speed-$percent'),
                        label: Text(
                          percent == 100
                              ? '${_connectionOrbSpeedLabel(percent)} · '
                                  '${context.pick('推荐', 'Recommended')}'
                              : _connectionOrbSpeedLabel(percent),
                        ),
                        selected: st.connectionOrbSpeedPercent == percent,
                        onSelected: (_) => _save(
                          (AppSettings s) =>
                              s.connectionOrbSpeedPercent = percent,
                        ),
                      ),
                  ],
                ),
                Row(
                  children: <Widget>[
                    Text(
                      context.pick('速度', 'Speed'),
                      style: AppText.of(context).bodySmall(),
                    ),
                    Expanded(
                      child: Slider(
                        key: const ValueKey<String>(
                            'connection-orb-speed-slider'),
                        value: st.connectionOrbSpeedPercent.toDouble(),
                        min: 50,
                        max: 200,
                        divisions: 30,
                        label: _connectionOrbSpeedLabel(
                            st.connectionOrbSpeedPercent),
                        onChanged: (double value) => _save(
                          (AppSettings s) =>
                              s.connectionOrbSpeedPercent = value.round(),
                        ),
                      ),
                    ),
                    Text(
                      _connectionOrbSpeedLabel(st.connectionOrbSpeedPercent),
                      style: AppText.of(context).bodySmall().copyWith(
                            fontWeight: FontWeight.w700,
                          ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
      SkySwitchRow(
        key: const ValueKey<String>('connection-orb-particles'),
        icon: Icons.auto_awesome_outlined,
        color: AppColors.catViolet,
        title: '连接圆环粒子',
        subtitle: '粒子环、粒子河流与轨道点；关闭后保留样式圆环与渐变',
        value: st.connectionOrbParticles,
        onChanged: (bool v) =>
            _save((AppSettings s) => s.connectionOrbParticles = v),
      ),
      _modeSetting(
        '圆环节点信息',
        <Widget>[
          SkySwitchRow(
            key: const ValueKey<String>('connection-orb-show-node-name'),
            icon: Icons.dns_outlined,
            color: AppColors.catBlue,
            title: '节点名',
            subtitle: '圆环下方第一行，显示当前出口节点名称',
            value: st.connectionOrbShowNodeName,
            onChanged: (bool v) =>
                _save((AppSettings s) => s.connectionOrbShowNodeName = v),
          ),
          SkySwitchRow(
            key: const ValueKey<String>('connection-orb-show-pool-mode'),
            icon: Icons.route_outlined,
            color: AppColors.catCyan,
            title: '池名和模式',
            subtitle: '圆环下方第二行，显示当前出口池与选择模式',
            value: st.connectionOrbShowPoolMode,
            onChanged: (bool v) =>
                _save((AppSettings s) => s.connectionOrbShowPoolMode = v),
          ),
          SkySwitchRow(
            key: const ValueKey<String>('connection-orb-show-latency'),
            icon: Icons.speed_outlined,
            color: AppColors.catGreenStrong,
            title: '延迟',
            subtitle: '圆环下方第一行，显示当前节点最近测速延迟',
            value: st.connectionOrbShowLatency,
            onChanged: (bool v) =>
                _save((AppSettings s) => s.connectionOrbShowLatency = v),
          ),
          SkySwitchRow(
            key: const ValueKey<String>('connection-orb-show-protocol-region'),
            icon: Icons.public_outlined,
            color: AppColors.catViolet,
            title: '协议和地区',
            subtitle: '圆环下方第二行，显示当前节点协议与地区',
            value: st.connectionOrbShowProtocolRegion,
            onChanged: (bool v) =>
                _save((AppSettings s) => s.connectionOrbShowProtocolRegion = v),
          ),
          SkySwitchRow(
            key: const ValueKey<String>('connection-orb-show-probe-time'),
            icon: Icons.schedule_outlined,
            color: AppColors.catAmber,
            title: '测速时间',
            subtitle: '圆环下方第三行，显示上次与下次测速时间',
            value: st.connectionOrbShowProbeTime,
            onChanged: (bool v) =>
                _save((AppSettings s) => s.connectionOrbShowProbeTime = v),
          ),
        ],
      ),
    ];
  }

  /// 卡片样式摘要：全局外观，另有范围/单卡覆盖时一并报数，
  /// 差异预览与行值共用同一口径。流式卡排版固定、旧信息
  /// 四档/固定高度已停用，摘要不再报它们。
  /// 滚动卡摘要：任一层（全局/范围/单卡）的滚动设置偏离
  /// 默认即报出偏离项与处数；推荐值是默认（上下滚动 ·
  /// 2 行 · 间隔 3 秒 · 屏色跟随主题 · 开关全展示），随
  /// 卡片样式回出厂重置。差异预览与偏离标记认这里。
  String _scrollCardSummary(CardStyleConfig config) {
    const ScrollCardSettings defaults = ScrollCardSettings();
    final List<String> deviating = <String>[
      for (final CardStylePatch patch in <CardStylePatch>[
        config.global,
        ...config.scopes.values,
        ...config.slots.values,
      ])
        if (patch.custom != null && patch.custom!.scrollSettings != defaults)
          _scrollSettingsBrief(patch.custom!.scrollSettings),
    ];
    if (deviating.isEmpty) {
      return context.pick(
        '上下滚动 · 2 行 · 屏色跟随主题（默认）',
        'Vertical · 2 lines · screen follows theme (default)',
      );
    }
    final List<String> values = deviating.toSet().toList()..sort();
    return context.pick(
      '${values.join(' / ')}（${deviating.length} 处）',
      '${values.join(' / ')} (${deviating.length} places)',
    );
  }

  /// One layer's scroll settings as a short deviation brief:
  /// only the aspects that differ from the recommended
  /// defaults, so the diff line stays readable.
  String _scrollSettingsBrief(ScrollCardSettings s) {
    const ScrollCardSettings d = ScrollCardSettings();
    final List<String> parts = <String>[
      if (!s.scrollEnabled) context.pick('不滚动', 'scroll off'),
      if (s.mode != d.mode) context.pick(s.mode.label, s.mode.labelEn),
      if (s.showAll)
        context.pick('展示全部', 'show all')
      else if (s.lines != d.lines)
        context.pick('${s.lines} 行', '${s.lines} lines'),
      if (s.intervalSeconds != d.intervalSeconds)
        context.pick('间隔 ${s.intervalSeconds.toStringAsFixed(1)} 秒',
            'every ${s.intervalSeconds.toStringAsFixed(1)}s'),
      if (s.speed != d.speed) '${s.speed.toStringAsFixed(2)}x',
      if (!s.historyEnabled) context.pick('无历史', 'no history'),
      if (s.expandScroll) context.pick('展开也滚动', 'scrolls expanded'),
      if (s.screenColorMode == ScrollScreenColorMode.builtin)
        context.pick(
          '屏色 ${_scrollBuiltinLabel(s.screenBuiltin)}',
          'screen ${_scrollBuiltinLabel(s.screenBuiltin)}',
        )
      else if (s.screenColorMode == ScrollScreenColorMode.custom)
        context.pick('屏色自定义', 'custom screen colour'),
      if (s.infoTitleColor != null ||
          s.infoTitleSize != null ||
          s.infoContentColor != null ||
          s.infoContentSize != null ||
          s.statusColor != null ||
          s.statusSize != null)
        context.pick('信息色/字号已改', 'info colour/size set'),
      if (s.hiddenControls.isNotEmpty)
        context.pick('隐藏 ${s.hiddenControls.length} 个开关',
            '${s.hiddenControls.length} controls hidden'),
      if (s.controlOrder.isNotEmpty)
        context.pick('开关顺序已改', 'control order set'),
    ];
    return parts.isEmpty
        ? context.pick('已单独设置', 'individually set')
        : parts.join(' · ');
  }

  String _scrollBuiltinLabel(String id) {
    for (final ScrollScreenPalette palette in scrollScreenPalettes) {
      if (palette.id == id) return context.pick(palette.label, palette.labelEn);
    }
    return id;
  }

  String _cardStyleSummary(CardStyleConfig config) {
    final ResolvedCardStyle global = config.resolve();
    final int overrides = config.scopes.length + config.slots.length;
    return '${global.appearance.label}'
        '${overrides == 0 ? '' : ' · $overrides 处单独设置'}';
  }

  Widget _displayPowerGroup() {
    final AppSettings st = _settings;
    final List<Widget> items = <Widget>[
      _probeRow(
        title: '流量刷新',
        valueLabel: _secondsLabel(st.trafficRefreshSeconds),
        subtitle: '前台网速与连接列表的刷新间隔',
        children: _valueOptions<int>(
          title: '流量刷新',
          values: const <int>[1, 2, 5, 10],
          current: st.trafficRefreshSeconds,
          format: _secondsLabel,
          onPick: (int v) =>
              _save((AppSettings s) => s.trafficRefreshSeconds = v),
          customEditor: (ValueChanged<int> save) => _CustomValueInput(
            key: const ValueKey<String>('probe-custom-流量刷新'),
            initialBase: st.trafficRefreshSeconds,
            units: const <(String, int)>[('秒', 1), ('分钟', 60)],
            minBase: 1,
            maxBase: 60,
            rangeHint: context.pick('1 – 60 秒', '1 – 60 s'),
            onSave: save,
          ),
        ),
      ),
      _probeRow(
        title: '后台流量统计',
        valueLabel: st.backgroundTrafficStatsSeconds == 0
            ? context.pick('停止（关闭）', 'Stopped (off)')
            : _secondsLabel(st.backgroundTrafficStatsSeconds),
        subtitle: '后台采样间隔，停止后回前台追平',
        children: _valueOptions<int>(
          title: '后台流量统计',
          values: const <int>[60, 300, 900],
          current: st.backgroundTrafficStatsSeconds,
          format: _secondsLabel,
          onPick: (int v) =>
              _save((AppSettings s) => s.backgroundTrafficStatsSeconds = v),
          specials: <({int value, String label})>[
            (
              value: 0,
              label: context.pick('停止（关闭）', 'Stopped (off)'),
            ),
          ],
          customEditor: (ValueChanged<int> save) => _CustomValueInput(
            key: const ValueKey<String>('probe-custom-后台流量统计'),
            initialBase: st.backgroundTrafficStatsSeconds == 0
                ? 60
                : st.backgroundTrafficStatsSeconds,
            units: const <(String, int)>[
              ('秒', 1),
              ('分钟', 60),
              ('小时', 3600),
            ],
            minBase: 60,
            maxBase: 3600,
            rangeHint: context.pick('1 分钟 – 1 小时', '1 min – 1 h'),
            onSave: save,
          ),
        ),
      ),
      _probeRow(
        title: '首页动画',
        valueLabel: st.homeAnimation == 'always'
            ? context.tr('一直播放')
            : context.pick('几秒后停止', 'Stop after a few seconds'),
        subtitle: context.pick(
          '同时管连接圆环、数据包河流与实时进出粒子：一直播放，'
              '或连接后几秒停止更省电（河流与实时进出在流量明显'
              '变化时会再动几秒）',
          'Controls the connection ring, packet river and live '
              'in/out particles together: keep playing, or stop '
              'a few seconds after connecting to save power '
              '(the river and live flow wake briefly when the '
              'traffic rate changes markedly)',
        ),
        children: _valueOptions<String>(
          title: '首页动画',
          values: const <String>['always', 'stopAfter'],
          current: st.homeAnimation,
          format: (String v) => v == 'always'
              ? context.tr('一直播放')
              : context.pick('几秒后停止', 'Stop after a few seconds'),
          onPick: (String v) => _save((AppSettings s) => s.homeAnimation = v),
        ),
      ),
      _probeRow(
        title: '连接圆环样式',
        valueLabel: _connectionOrbStyleLabel(st.connectionOrbStyle),
        subtitle: '首页中间大型圆环；默认彩虹粒子，预览为已连接效果，圆环与粒子顺时针转动，'
            '中间只显示状态，下方三行节点信息可逐项开关。持续播放与否由「首页动画」决定',
        panel: false,
        children: _connectionOrbEditor(st),
      ),
      _probeRow(
        title: '卡片样式',
        valueLabel: _cardStyleSummary(
          context.hasCardStyleProvider
              ? context.cardStyleConfig
              : st.cardStyleConfig,
        ),
        subtitle: '首页五卡、策略区块、洞察、工具分组、规则、代理、订阅卡片的外观与滚动卡：先选全局默认，'
            '再按首页/策略/洞察/工具/规则/代理/订阅分别覆盖（可在各自范围里单独改每一块，'
            '工具新加的分组会自动加入工具范围；规则表仍用规则范围）；'
            '单张卡点卡上的「调色板」单独改，优先级最高。外观是整套模板（底色、描边、圆角、阴影等），'
            '也可自定义主题并保存到我的样式；点保存后生效。'
            '流式卡排版固定：先排右侧开关再排左侧文字（距开关一个中文字符才换行、开关不随文字变动），'
            '剩余开关下方右往左满排续排，按钮只显示文字，属性左到右满排换行，摘要最多四事实，「更多」最右下，卡高随内容；'
            '滚动卡默认全部卡上下滚动 2 行、屏色跟随主题，'
            '在编辑器里可改方式/行数/间隔/速度/屏色/信息色/展示开关与顺序，单张卡可单独停滚；'
            '恢复推荐回到奶油渐变 · 滚动卡默认（我的样式不删）。',
        panel: false,
        children: <Widget>[
          CardStylePicker(
            config: context.hasCardStyleProvider
                ? context.cardStyleConfig
                : st.cardStyleConfig,
            library: context.hasCardStyleProvider
                ? context.cardPresetLibrary
                : st.cardPresetLibrary,
            initiallyExpanded: true,
            title: context.pick('外观与滚动卡', 'Appearance & Scrolling Card'),
            onConfigChanged: (CardStyleConfig next) {
              if (context.hasCardStyleProvider) {
                // Provider restyles lists now and debounce-
                // persists; mirror into settings in place so
                // the recommended diff reads the live value.
                st.cardStyleConfig = next;
                context.setCardStyleConfig(next);
              } else {
                _save((AppSettings v) => v.cardStyleConfig = next);
              }
            },
            onLibraryChanged: (CardPresetLibrary next) {
              if (context.hasCardStyleProvider) {
                st.cardPresetLibrary = next;
                context.setCardPresetLibrary(next);
              } else {
                _save((AppSettings v) => v.cardPresetLibrary = next);
              }
            },
          ),
        ],
      ),
    ];
    return SkyGroupCard(
      children: <Widget>[
        for (int i = 0; i < items.length; i++) ...<Widget>[
          if (i > 0) Divider(height: 1, color: context.palette.border),
          items[i],
        ],
      ],
    );
  }

  Widget _chipRow({
    required String title,
    required String subtitle,
    required List<(String, String)> options,
    required String value,
    required String recommended,
    required ValueChanged<String> onChanged,
    bool enabled = true,
  }) {
    return _anchoredRow(
      context,
      title,
      Padding(
        padding: const EdgeInsets.symmetric(vertical: AppSpacing.md),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Text(context.tr(title),
                style: AppText.of(context)
                    .body()
                    .copyWith(fontWeight: FontWeight.w600)),
            const SizedBox(height: AppSpacing.s1),
            Text(context.tr(subtitle),
                style: AppText.of(context)
                    .bodySmall()
                    .copyWith(fontSize: AppType.bodyCompact, height: 1.35)),
            const SizedBox(height: AppSpacing.sm),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: <Widget>[
                for (final (String v, String label) in options)
                  ChoiceChip(
                    label: Text(v == recommended
                        ? '${context.tr(label)} · ${context.pick('推荐', 'Recommended')}'
                        : context.tr(label)),
                    selected: value == v,
                    onSelected: enabled ? (_) => onChanged(v) : null,
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  // -- 连接 ------------------------------------------------------------

  Widget _connectionGroup() {
    final bool lan = _settings.lanShareEnabled;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        SkyGroupCard(
          children: <Widget>[
            SkySwitchRow(
              icon: Icons.power_settings_new,
              color: AppColors.catGreenStrong,
              title: '开机自连',
              subtitle: '关机前连接中则重启后自动恢复（需保持 VPN 授权）',
              value: _settings.autoConnectOnBoot,
              onChanged: (bool v) =>
                  _save((AppSettings s) => s.autoConnectOnBoot = v),
            ),
            SkySwitchRow(
              icon: Icons.shield_outlined,
              color: AppColors.catOrange,
              title: '严格路由（Kill switch）',
              subtitle: '流量强制进隧道 · 进程被杀的真阻断需在防泄漏组开启系统始终开启 VPN',
              value: _settings.killSwitchEnabled,
              onChanged: (bool v) =>
                  _save((AppSettings s) => s.killSwitchEnabled = v),
            ),
            SkySwitchRow(
              icon: Icons.swap_horiz,
              color: AppColors.catAmber,
              title: '切节点中断已有连接',
              subtitle: '默认关：已有连接留在原出口直到自然结束；开启后手动切节点或 '
                  'urltest 换出口时中断已有连接，立即走新出口 · 热重载',
              value: _settings.interruptExistConnections,
              onChanged: (bool v) =>
                  _save((AppSettings s) => s.interruptExistConnections = v),
            ),
            SkySwitchRow(
              icon: Icons.lan_outlined,
              color: AppColors.catBlue,
              title: '允许局域网连接',
              subtitle: _lanAddress == null
                  ? '同网设备经本机端口上网 · 强制用户名密码认证 · 热重载'
                  : '同网设备连 $_lanAddress:${_settings.lanPort} 上网 · '
                      '强制用户名密码认证',
              value: lan,
              onChanged: (bool v) => _saveLan(enabled: v),
            ),
            // The port row stays visible while sharing is off:
            // enabling is blocked when the stored port collides
            // with the mixed / Clash / SOCKS / HTTP port (the
            // defaults collide), so the user must be able to
            // change it before turning sharing on.
            _numberRow(
              icon: Icons.settings_ethernet,
              color: AppColors.catBlue,
              title: '局域网端口',
              subtitle: lan
                  ? '局域网 mixed 入站端口 · 不能与混合/Clash/SOCKS/HTTP '
                      '端口相同 · 热重载'
                  : '关闭时可先改端口，开启局域网时生效 · '
                      '不能与混合/Clash/SOCKS/HTTP 端口相同',
              controller: _lanPortController,
              savedValue: '${_settings.lanPort}',
              onApply: () {
                if (_saveLan()) {
                  showSkySnackBar(
                    context,
                    lan ? '局域网端口已保存' : '局域网端口已保存，开启局域网时生效',
                  );
                }
              },
            ),
            if (lan) ...<Widget>[
              // No auth switch: LAN authentication is mandatory,
              // the credentials below are always required.
              _textRow(
                icon: Icons.person_outline,
                color: AppColors.catSlate,
                title: '用户名',
                controller: _lanUserController,
                savedValue: _settings.lanUsername,
                onApply: () {
                  if (_saveLan()) {
                    showSkySnackBar(context, '局域网用户名已保存');
                  }
                },
              ),
              _textRow(
                icon: Icons.password_outlined,
                color: AppColors.catSlate,
                title: '密码',
                controller: _lanPasswordController,
                savedValue: _settings.lanPassword,
                obscure: true,
                onApply: () {
                  if (_saveLan()) {
                    showSkySnackBar(context, '局域网密码已保存');
                  }
                },
              ),
            ],
          ],
        ),
      ],
    );
  }

  // -- 分应用代理 ---------------------------------------------------------

  Widget _perAppGroup() {
    final String mode = _settings.perAppMode;
    final int count = _settings.perAppPackages.length;
    final String modeLabel = switch (mode) {
      'include' => count == 0 ? '仅所选应用进隧道（未选将拒绝启动）' : '仅 $count 个应用进隧道',
      'exclude' => count == 0 ? '所选应用绕过隧道（未选=全部进隧道）' : '$count 个应用绕过隧道',
      _ => '全部进隧道 · 热重载',
    };
    final DeviceState? device = _deviceState;
    final String wifiLabel = device == null
        ? '读取中…'
        : device.ssid != null
            ? '当前 Wi-Fi：${device.ssid}（Wi-Fi 条件可匹配）'
            : device.wifiConnected
                ? '已连 Wi-Fi 但读不到名称：需定位权限'
                : '未连接 Wi-Fi';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        SkyGroupCard(
          children: <Widget>[
            SkyDropdownRow(
              icon: Icons.apps_outlined,
              color: AppColors.catViolet,
              title: '分应用代理',
              subtitle: modeLabel,
              options: const <(String, String)>[
                ('off', '不启用'),
                ('include', '仅所选'),
                ('exclude', '绕过所选'),
              ],
              value: mode,
              onChanged: (String v) =>
                  _save((AppSettings s) => s.perAppMode = v),
            ),
            if (mode != 'off')
              SkyRow(
                icon: Icons.checklist_outlined,
                color: AppColors.catBlue,
                title: '选择应用',
                // Single per-app entry: include/exclude is the
                // dropdown above; there is no separate 应用排除
                // row writing the same fields.
                subtitle: mode == 'exclude'
                    ? (count == 0
                        ? '尚未选择 · 选中的应用不经过隧道（银行、支付等）'
                        : '已选 $count 个应用不经过隧道（银行、支付等）')
                    : (count == 0
                        ? '尚未选择 · 未选时拒绝启动，不会变成全部应用进隧道'
                        : '已选 $count 个应用'),
                onTap: () async {
                  final List<String>? picked = await showAppPickerSheet(
                    context,
                    initiallySelected: _settings.perAppPackages.toSet(),
                  );
                  if (picked == null || !mounted) return;
                  _save((AppSettings s) {
                    s.perAppPackages
                      ..clear()
                      ..addAll(picked);
                  });
                  showSkySnackBar(
                    context,
                    '已选 ${picked.length} 个应用，运行中将热重载',
                  );
                },
              ),
            SkyRow(
              icon: Icons.wifi_outlined,
              color: AppColors.catTeal,
              title: 'Wi-Fi 名称（SSID）',
              subtitle: wifiLabel,
              trailing:
                  device != null && device.wifiConnected && device.ssid == null
                      ? TextButton(
                          onPressed: () async {
                            final bool granted = await DeviceStateChannel
                                .requestLocationPermission();
                            await _loadDeviceState();
                            if (mounted) {
                              showSkySnackBar(
                                context,
                                granted
                                    ? '已授权，可读取 Wi-Fi 名称'
                                    : '未授权：Wi-Fi 条件与自动化规则无法匹配 SSID',
                              );
                            }
                          },
                          child: const Text('授权定位'),
                        )
                      : null,
              onTap: _loadDeviceState,
            ),
          ],
        ),
      ],
    );
  }

  // -- TUN -------------------------------------------------------------

  Widget _tunGroup() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        SkyGroupCard(
          children: <Widget>[
            SkySwitchRow(
              icon: Icons.vpn_lock_outlined,
              color: AppColors.catTeal,
              title: 'TUN 模式',
              subtitle: '虚拟网卡接管全部流量 · 热重载',
              value: _profile.tunEnabled,
              onChanged: (bool v) =>
                  _applyProfile(_profile.copyWith(tunEnabled: v)),
            ),
            // sing-box 1.15 removed the tun stack option; show the
            // fixed stack as information, not a fake dropdown.
            SkyRow(
              icon: Icons.layers_outlined,
              color: AppColors.catViolet,
              title: 'Stack',
              subtitle: '内核 1.15 起固定默认栈，不可切换',
              trailing: Text(
                'sing-tun',
                style: AppText.of(context).bodySmall(
                  context.palette.textSecondary,
                ),
              ),
            ),
            _chipRow(
              title: 'TUN MTU',
              subtitle: '虚拟网卡最大传输单元（1280–9000，推荐 9000）；'
                  '一般无需修改，个别网络需调小可降到 1500 或 1420 · 热重载',
              options: const <(String, String)>[
                ('9000', '9000'),
                ('1500', '1500'),
                ('1420', '1420'),
                ('1280', '1280'),
              ],
              value: '${_settings.tunMtu}',
              recommended: '9000',
              onChanged: (String v) {
                _mtuController.text = v;
                _save((AppSettings s) => s.tunMtu = int.parse(v));
              },
            ),
            _numberRow(
              icon: Icons.straighten_outlined,
              color: AppColors.catSlate,
              title: 'MTU（自定义）',
              subtitle: 'TUN MTU · 热重载',
              controller: _mtuController,
              savedValue: '${_settings.tunMtu}',
              onApply: () {
                final int? mtu = int.tryParse(_mtuController.text.trim());
                if (mtu == null || mtu < 576 || mtu > 9000) {
                  showSkySnackBar(context, 'MTU 需为 576–9000 的整数');
                  return;
                }
                _save((AppSettings s) => s.tunMtu = mtu);
                showSkySnackBar(context, 'MTU 已保存，运行中将热重载');
              },
            ),
            _numberRow(
              icon: Icons.settings_input_component_outlined,
              color: AppColors.catBlue,
              title: '混合入站端口',
              subtitle: 'HTTP/SOCKS5 端口 · 需认证（用户名 '
                  'skylane-local，密码每次连接随机生成）· '
                  '不能与局域网/Clash/SOCKS/HTTP 端口相同 · '
                  '0=关闭：本机代理入站关闭，手动配代理的 App 无法经'
                  '本机端口上网，经出口测通测速网址与数据面健康探针'
                  '也不可用（TUN 流量不受影响）',
              controller: _mixedPortController,
              savedValue: '${_profile.mixedPort}',
              onApply: () {
                final int? port =
                    int.tryParse(_mixedPortController.text.trim());
                if (port == null ||
                    !(port == 0 || (port >= 1024 && port <= 65535))) {
                  showSkySnackBar(context, '端口需为 0 或 1024–65535，未保存');
                  return;
                }
                final String? conflict = _portConflict(port, 'mixed');
                if (conflict != null) {
                  showSkySnackBar(context, '混合入站端口与$conflict相同，未保存');
                  return;
                }
                _applyProfile(_profile.copyWith(mixedPort: port));
                showSkySnackBar(
                  context,
                  port == 0 ? '混合入站已关闭：本机代理入站与经出口测通不可用' : '混合入站端口已应用到当前方案',
                );
              },
            ),
          ],
        ),
      ],
    );
  }

  // -- 泄漏防护 ----------------------------------------------------------

  Widget _leakGroup() {
    final AppSettings st = _settings;
    final bool tun = _profile.tunEnabled;
    final String preset = st.leakPresetName(_profile.blockQuic);
    final String presetLabel = switch (preset) {
      'balanced' => '均衡',
      'strict' => '严格',
      'compat' => '兼容',
      _ => '自定义',
    };
    String mark(bool ok) => ok ? '✓' : '✗';
    final ({bool alwaysOn, bool lockdown})? ao = _alwaysOn;
    final String alwaysOnLabel = ao == null
        ? '读取中…'
        : ao.alwaysOn
            ? (ao.lockdown ? '已开启 · 无 VPN 时阻断' : '已开启 · 未阻断')
            : '未开启';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        SkyGroupCard(
          children: <Widget>[
            SkyRow(
              icon: Icons.shield_outlined,
              color: AppColors.catGreenStrong,
              title: '当前等级：$presetLabel',
              subtitle: tun
                  ? 'DNS ${mark(st.dnsLeakProtection)} · '
                      'IPv6 ${st.ipv6Mode == 'direct' ? '✗ 直连' : '✓'} · '
                      'WebRTC ${mark(st.webrtcLeakProtection)} · '
                      'QUIC ${mark(_profile.blockQuic)} · '
                      '严格路由 ${mark(st.killSwitchEnabled)}'
                  : 'TUN 已关闭：以下防泄漏开关不生效，仅手动配置代理的 App 走隧道',
            ),
            _chipRow(
              title: '防泄漏预设',
              subtitle: '均衡（推荐/默认）：DNS+IPv6 进隧道+QUIC 拦截；严格：再加 WebRTC；'
                  '兼容：IPv6 拦截（节点不支持 v6 时）；手动改任一项变自定义',
              options: const <(String, String)>[
                ('balanced', '均衡'),
                ('strict', '严格'),
                ('compat', '兼容'),
              ],
              value: preset,
              recommended: 'balanced',
              enabled: tun,
              onChanged: (String v) {
                late bool blockQuic;
                _save((AppSettings s) => blockQuic = s.applyLeakPreset(v));
                _applyProfile(_profile.copyWith(blockQuic: blockQuic));
              },
            ),
            // Canonical DNS entry for the whole app (tools /
            // kernel-advanced duplicates removed); editing lives
            // in the DNS settings drawer, state in subtitle.
            SkyRow(
              icon: Icons.dns_outlined,
              color: AppColors.catTeal,
              title: 'DNS 设置',
              subtitle: '服务器、策略、FakeIP、回退过滤、泄漏防护与高级 · '
                  '泄漏防护${st.dnsLeakProtection ? '开' : '关'}',
              onTap: () => showDnsSettingsDrawer(
                context,
                engine: _engine,
                controller: _controller,
              ),
            ),
            SkyDropdownRow(
              icon: Icons.language_outlined,
              color: AppColors.catBlue,
              title: 'IPv6 处理',
              subtitle: switch (st.ipv6Mode) {
                'block' => '拦截：IPv6 进隧道后拒绝，不泄漏也不卡在不支持 v6 的节点',
                'direct' => '直连：会泄漏真实 IPv6 地址',
                _ => '进隧道：IPv6 流量经代理，避免暴露真实地址',
              },
              options: const <(String, String)>[
                ('tunnel', '进隧道'),
                ('block', '拦截'),
                ('direct', '直连'),
              ],
              value: st.ipv6Mode,
              onChanged: tun
                  ? (String v) => _save((AppSettings s) {
                        s.ipv6Mode = v;
                        s.ipv6LeakProtection = v != 'direct';
                      })
                  : null,
            ),
            SkySwitchRow(
              icon: Icons.videocam_outlined,
              color: AppColors.catPink,
              title: 'WebRTC 防泄漏',
              subtitle: '拦截 STUN 探测防暴露真实地址，可能影响网页语音和视频通话',
              value: st.webrtcLeakProtection,
              onChanged: tun
                  ? (bool v) =>
                      _save((AppSettings s) => s.webrtcLeakProtection = v)
                  : null,
            ),
            SkySwitchRow(
              icon: Icons.block_outlined,
              color: AppColors.catOrange,
              title: 'QUIC 拦截',
              subtitle: '系统规则拒绝未被广告/私有/国内直连先命中的 QUIC（UDP/443）回退 TCP；随场景保存',
              value: _profile.blockQuic,
              onChanged: tun
                  ? (bool v) => _applyProfile(_profile.copyWith(blockQuic: v))
                  : null,
            ),
            SkyRow(
              icon: Icons.lock_outline,
              color: AppColors.catSlate,
              title: '始终开启 VPN（真 Kill switch）',
              subtitle: '$alwaysOnLabel · 进程被杀时只有系统 Always-on + '
                  '「无 VPN 时阻断连接」能防直连泄漏，点开去系统设置开启',
              trailing: Text(
                ao != null && ao.alwaysOn && ao.lockdown ? '已阻断' : '去开启',
                style: AppText.of(context).bodySmall(
                  ao != null && ao.alwaysOn && ao.lockdown
                      ? context.palette.success
                      : context.palette.primarySolid,
                ),
              ),
              onTap: () async {
                final bool ok = await KernelChannel.openVpnSettings();
                if (!ok && mounted) {
                  showSkySnackBar(context, '打不开系统 VPN 设置，请手动到系统设置开启');
                }
              },
            ),
          ],
        ),
      ],
    );
  }

  // -- 出口风险检测 ------------------------------------------------------
  // 预置数据源勾选 + ipapi 可选 key + 出口检测保留时长，
  // 组件见 widgets/exit_risk_settings.dart；推荐登记见
  // _allRecommendedGroups / _recommendedDiff / _applyRecommended
  // 的「出口风险检测」组（推荐默认三家 + 保留 1 小时，不删 key）。

  Widget _exitRiskGroup() {
    return ExitRiskSettingsGroup(
      enabledSourceIds: _settings.exitRiskSources,
      retentionMinutes: _settings.exitProbeRetentionMinutes,
      onSourcesChanged: (List<String> ids) => _save((AppSettings s) {
        s.exitRiskSources
          ..clear()
          ..addAll(ids);
      }),
      onRetentionChanged: (int minutes) =>
          _save((AppSettings s) => s.exitProbeRetentionMinutes = minutes),
    );
  }

  // -- 内核 --------------------------------------------------------------

  Widget _coreGroup() {
    final String stateLabel = switch (_engine.kernelState) {
      KernelState.running => '运行中',
      KernelState.starting => '启动中',
      KernelState.stopping => '停止中',
      KernelState.error => '异常',
      KernelState.stopped => _engine.kernelAvailable ? '已停止' : '未集成',
    };
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        SkyGroupCard(
          children: <Widget>[
            SkyRow(
              icon: Icons.memory_outlined,
              color: AppColors.catViolet,
              title: 'sing-box 内核',
              subtitle: _engine.kernelVersionLabel == null
                  ? '状态 $stateLabel · 当前构建未集成内核'
                  : '状态 $stateLabel · 版本 ${_engine.kernelVersionLabel}',
              trailing: Text(
                stateLabel,
                style: AppText.of(context).bodySmall(
                  _engine.connected
                      ? context.palette.success
                      : context.palette.textMuted,
                ),
              ),
            ),
            SkySwitchRow(
              icon: Icons.travel_explore_outlined,
              color: AppColors.catOrange,
              title: '协议嗅探',
              subtitle: '识别域名以便匹配规则 · 热重载',
              value: _settings.sniffEnabled,
              onChanged: (bool v) =>
                  _save((AppSettings s) => s.sniffEnabled = v),
            ),
          ],
        ),
      ],
    );
  }

  // -- 内核高级特性 ------------------------------------------------------
  // sing-box 1.15 官方字段逐项对应（docs/kernel-features.md）；
  // 全部经 CompileOptions 编译消费，连接中修改热重载。

  /// Name of the inbound [port] collides with, or null — the one
  /// port-collision check every entry goes through: editing the
  /// mixed / LAN / Clash API / SOCKS / HTTP port, turning LAN
  /// sharing or the Clash API on, and the recommended values.
  /// [self] is the inbound being edited or enabled ('mixed' /
  /// 'lan' / 'clash' / 'socks' / 'http') and never conflicts
  /// with itself. Only live listeners count: a disabled LAN /
  /// Clash API stored port, a mixed port of 0 (off) and SOCKS /
  /// HTTP ports of 0 (off) hold nothing, so equality with them
  /// is allowed here and enabling them later re-checks against
  /// whoever took the port meanwhile (their port rows stay
  /// visible while off, so a blocked enable can be fixed).
  String? _portConflict(int port, String self) {
    if (port <= 0) return null;
    if (self != 'mixed' &&
        _profile.mixedPort > 0 &&
        port == _profile.mixedPort) {
      return '混合入站端口';
    }
    if (self != 'lan' &&
        _settings.lanShareEnabled &&
        port == _settings.lanPort) {
      return '局域网端口';
    }
    if (self != 'clash' &&
        _settings.clashApiEnabled &&
        port == _settings.clashApiPort) {
      return 'Clash API 端口';
    }
    if (self != 'socks' &&
        _settings.socksInboundPort > 0 &&
        port == _settings.socksInboundPort) {
      return 'SOCKS 入站端口';
    }
    if (self != 'http' &&
        _settings.httpInboundPort > 0 &&
        port == _settings.httpInboundPort) {
      return 'HTTP 入站端口';
    }
    return null;
  }

  /// Recommended LAN port: the 7890 default unless a live
  /// listener already holds it, in which case the current port
  /// stays (the diff preview shows no change for it).
  int _recommendedLanPort() =>
      _portConflict(7890, 'lan') == null ? 7890 : _settings.lanPort;

  /// Recommended mixed port: same contract as [_recommendedLanPort].
  int _recommendedMixedPort() =>
      _portConflict(7890, 'mixed') == null ? 7890 : _profile.mixedPort;

  /// Recommended Clash API port: the 9090 default unless held by
  /// the mixed / LAN / SOCKS / HTTP port, else current stays.
  int _recommendedClashPort() =>
      _portConflict(9090, 'clash') == null ? 9090 : _settings.clashApiPort;

  void _saveInboundPort(
    TextEditingController controller,
    String self,
    void Function(AppSettings, int) apply,
  ) {
    final int? port = int.tryParse(controller.text.trim());
    if (port == null || port < 0 || port > 65535) {
      showSkySnackBar(context, '端口需为 0（关闭）或 1–65535');
      return;
    }
    if (port > 0) {
      final String? clash = _portConflict(port, self);
      if (clash != null) {
        showSkySnackBar(context, '端口与$clash相同，未保存');
        return;
      }
    }
    _save((AppSettings s) => apply(s, port));
    showSkySnackBar(context, port == 0 ? '入站已关闭' : '端口已保存');
  }

  Widget _kernelAdvancedGroup() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        SkyGroupCard(
          children: <Widget>[
            SkySwitchRow(
              icon: Icons.save_outlined,
              color: AppColors.catBlue,
              title: '内核缓存文件',
              subtitle: 'cache_file：持久化 FakeIP/选择/规则集 · 热重载',
              value: _settings.cacheFileEnabled,
              onChanged: (bool v) =>
                  _save((AppSettings s) => s.cacheFileEnabled = v),
            ),
            SkySwitchRow(
              icon: Icons.api_outlined,
              color: AppColors.catViolet,
              title: 'Clash API 兼容',
              subtitle: '本机 127.0.0.1 REST 接口供外部面板 · 需内核含 clash_api 标签，'
                  '缺失时内核拒启并回滚 · 必须设密钥 · 热重载',
              value: _settings.clashApiEnabled,
              onChanged: (bool v) async {
                if (!v) {
                  _save((AppSettings s) => s.clashApiEnabled = false);
                  return;
                }
                // Enabling must not collide with a live listener:
                // validate the port field (visible while off, so
                // a blocked enable can be fixed) before the
                // confirm dialog, and never enable on conflict.
                final int? clashPort =
                    int.tryParse(_clashPortController.text.trim());
                if (clashPort == null || clashPort < 1 || clashPort > 65535) {
                  showSkySnackBar(context, 'Clash API 端口需为 1–65535 的整数，未开启');
                  if (mounted) setState(() {});
                  return;
                }
                final String? conflict = _portConflict(clashPort, 'clash');
                if (conflict != null) {
                  showSkySnackBar(
                      context, 'Clash API 端口与$conflict相同，未开启，请先改端口');
                  if (mounted) setState(() {});
                  return;
                }
                final bool? ok = await showDialog<bool>(
                  context: context,
                  builder: (BuildContext dialogContext) => AlertDialog(
                    title: const Text('开启 Clash API？'),
                    content: const Text(
                        '当前内核构建若未含 with_clash_api 标签，开启后内核会拒启并自动回滚到上次可用配置。'
                        '接口仅监听 127.0.0.1 且强制密钥。'),
                    actions: <Widget>[
                      TextButton(
                        onPressed: () => Navigator.pop(dialogContext, false),
                        child: const Text('取消'),
                      ),
                      TextButton(
                        onPressed: () => Navigator.pop(dialogContext, true),
                        child: const Text('开启'),
                      ),
                    ],
                  ),
                );
                if (ok != true || !mounted) return;
                if (_clashSecretController.text.isEmpty) {
                  _clashSecretController.text = generateRandomPassword();
                  showSkySnackBar(context, '已自动生成 Clash API 密钥');
                }
                _save((AppSettings s) {
                  s.clashApiEnabled = true;
                  s.clashApiPort = clashPort;
                  s.clashApiSecret = _clashSecretController.text;
                });
              },
            ),
            SkySwitchRow(
              icon: Icons.hub_outlined,
              color: AppColors.catIndigo,
              title: '多路复用 Multiplex',
              subtitle: 'ss/vmess/vless/trojan 复用连接 · 服务端需支持 · 热重载',
              value: _settings.multiplexEnabled,
              onChanged: (bool v) =>
                  _save((AppSettings s) => s.multiplexEnabled = v),
            ),
            SkySwitchRow(
              icon: Icons.bolt_outlined,
              color: AppColors.catIndigo,
              title: 'TCP Fast Open',
              subtitle: '拨号 tcp_fast_open（AnyTLS 除外）· 热重载',
              value: _settings.tcpFastOpen,
              onChanged: (bool v) =>
                  _save((AppSettings s) => s.tcpFastOpen = v),
            ),
            SkySwitchRow(
              icon: Icons.call_split_outlined,
              color: AppColors.catSlate,
              title: 'UDP 分片',
              subtitle: '拨号 udp_fragment · 热重载',
              value: _settings.udpFragment,
              onChanged: (bool v) =>
                  _save((AppSettings s) => s.udpFragment = v),
            ),
            _chipRow(
              title: '多路复用协议',
              subtitle: 'multiplex.protocol · 官方默认 h2mux',
              options: const <(String, String)>[
                ('h2mux', 'h2mux'),
                ('smux', 'smux'),
                ('yamux', 'yamux'),
              ],
              value: _settings.multiplexProtocol,
              recommended: 'h2mux',
              enabled: _settings.multiplexEnabled,
              onChanged: (String v) =>
                  _save((AppSettings s) => s.multiplexProtocol = v),
            ),
            _chipRow(
              title: 'TLS 握手分片',
              subtitle: 'tls.fragment（1.15 方法）· 防明文 SNI 匹配 · 性能有损耗',
              options: const <(String, String)>[
                ('', '关闭'),
                ('record', 'record'),
                ('segment', 'segment'),
                ('disorder', 'disorder'),
              ],
              value: _settings.tlsFragment,
              recommended: '',
              onChanged: (String v) =>
                  _save((AppSettings s) => s.tlsFragment = v),
            ),
            _chipRow(
              title: '网络选择策略',
              subtitle: 'default_network_strategy · Wi-Fi/蜂窝并发或回退',
              options: const <(String, String)>[
                ('', '默认'),
                ('hybrid', 'hybrid 并发'),
                ('fallback', 'fallback 回退'),
              ],
              value: _settings.networkStrategy,
              recommended: '',
              onChanged: (String v) =>
                  _save((AppSettings s) => s.networkStrategy = v),
            ),
            _numberRow(
              icon: Icons.speed_outlined,
              color: AppColors.catIndigo,
              title: 'Brutal 上行带宽 Mbps',
              subtitle: '多路复用 TCP Brutal 声明带宽 · 0 关闭 · 非硬限速',
              controller: _brutalUpController,
              savedValue: '${_settings.brutalUpMbps}',
              enabled: _settings.multiplexEnabled,
              onApply: () => _save((AppSettings s) => s.brutalUpMbps =
                  int.tryParse(_brutalUpController.text.trim()) ?? 0),
            ),
            _numberRow(
              icon: Icons.speed_outlined,
              color: AppColors.catIndigo,
              title: 'Brutal 下行带宽 Mbps',
              subtitle: '同上 · 热重载',
              controller: _brutalDownController,
              savedValue: '${_settings.brutalDownMbps}',
              enabled: _settings.multiplexEnabled,
              onApply: () => _save((AppSettings s) => s.brutalDownMbps =
                  int.tryParse(_brutalDownController.text.trim()) ?? 0),
            ),
            _numberRow(
              icon: Icons.link_outlined,
              color: AppColors.catSlate,
              title: '拨号连接超时（秒）',
              subtitle: 'connect_timeout · 0 为官方默认 · 热重载',
              controller: _connectTimeoutController,
              savedValue: '${_settings.connectTimeoutSeconds}',
              onApply: () => _save((AppSettings s) => s.connectTimeoutSeconds =
                  int.tryParse(_connectTimeoutController.text.trim()) ?? 0),
            ),
            _numberRow(
              icon: Icons.radar_outlined,
              color: AppColors.catOrange,
              title: '嗅探超时（毫秒）',
              subtitle: 'sniff timeout · 0 为官方默认 300ms · 热重载',
              controller: _sniffTimeoutController,
              savedValue: '${_settings.sniffTimeoutMs}',
              onApply: () => _save((AppSettings s) => s.sniffTimeoutMs =
                  int.tryParse(_sniffTimeoutController.text.trim()) ?? 0),
            ),
            // Port row stays visible while the API is off, for
            // the same reason as the LAN port row: enabling is
            // blocked on collision, so it must be fixable first.
            _numberRow(
              icon: Icons.api_outlined,
              color: AppColors.catViolet,
              title: 'Clash API 端口',
              subtitle: _settings.clashApiEnabled
                  ? '仅监听 127.0.0.1 · 不能与混合/局域网/SOCKS/HTTP 端口相同'
                  : '关闭时可先改端口，开启 Clash API 时生效 · '
                      '不能与混合/局域网/SOCKS/HTTP 端口相同',
              controller: _clashPortController,
              savedValue: '${_settings.clashApiPort}',
              onApply: () {
                final int? port =
                    int.tryParse(_clashPortController.text.trim());
                if (port == null || port < 1 || port > 65535) {
                  showSkySnackBar(context, 'Clash API 端口需为 1–65535 的整数，未保存');
                  return;
                }
                final String? clash = _portConflict(port, 'clash');
                if (clash != null) {
                  showSkySnackBar(context, 'Clash API 端口与$clash相同，未保存');
                  return;
                }
                _save((AppSettings s) => s.clashApiPort = port);
                showSkySnackBar(
                  context,
                  _settings.clashApiEnabled
                      ? 'Clash API 端口已保存'
                      : 'Clash API 端口已保存，开启 Clash API 时生效',
                );
              },
            ),
            if (_settings.clashApiEnabled) ...<Widget>[
              _textRow(
                icon: Icons.key_outlined,
                color: AppColors.catViolet,
                title: 'Clash API 密钥',
                subtitle: '必填 · 备份时不上传',
                controller: _clashSecretController,
                savedValue: _settings.clashApiSecret,
                obscure: true,
                onApply: () {
                  if (_clashSecretController.text.isEmpty) {
                    showSkySnackBar(context, '密钥不能为空，未保存');
                    return;
                  }
                  _save((AppSettings s) =>
                      s.clashApiSecret = _clashSecretController.text);
                  showSkySnackBar(context, 'Clash API 密钥已保存');
                },
              ),
            ],
            _numberRow(
              icon: Icons.input_outlined,
              color: AppColors.catBlue,
              title: 'SOCKS 入站端口',
              subtitle: '额外本机 SOCKS 入站 · 0 关闭 · 需认证（用户名 '
                  'skylane-local，密码每次连接随机生成）· 热重载',
              controller: _socksPortController,
              savedValue: '${_settings.socksInboundPort}',
              onApply: () => _saveInboundPort(
                _socksPortController,
                'socks',
                (AppSettings s, int v) => s.socksInboundPort = v,
              ),
            ),
            _numberRow(
              icon: Icons.input_outlined,
              color: AppColors.catBlue,
              title: 'HTTP 入站端口',
              subtitle: '额外本机 HTTP 入站 · 0 关闭 · 需认证（用户名 '
                  'skylane-local，密码每次连接随机生成）· 热重载',
              controller: _httpPortController,
              savedValue: '${_settings.httpInboundPort}',
              onApply: () => _saveInboundPort(
                _httpPortController,
                'http',
                (AppSettings s, int v) => s.httpInboundPort = v,
              ),
            ),
            if (_settings.socksInboundPort > 0 || _settings.httpInboundPort > 0)
              SkyRow(
                icon: Icons.key_outlined,
                color: AppColors.catBlue,
                title: '复制本机代理凭据',
                subtitle: '用户名 $kLocalProxyUsername · 密码每次连接'
                    '随机生成，断开重连后需重新复制 · 点按复制密码',
                onTap: () async {
                  await Clipboard.setData(
                    ClipboardData(text: localProxyPassword),
                  );
                  if (mounted) showSkySnackBar(context, '本机代理密码已复制');
                },
              ),
          ],
        ),
      ],
    );
  }

  // -- 日志 ----------------------------------------------------------------
  // 日志只此一处：日志中心 + 级别/详细开关都在这里，其他页面
  // 不再各自放日志列表（首页铃铛只留角标，点击进日志中心）。

  Widget _logGroup() {
    final int total = _engine.logs.length;
    final int errors = _engine.importantErrorCount;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        SkyGroupCard(
          children: <Widget>[
            SkyRow(
              icon: Icons.receipt_long_outlined,
              color: AppColors.catSlate,
              title: '日志中心',
              subtitle: total == 0
                  ? '暂无日志 · 内核、引擎与连接事件都在这里'
                  : '共 $total 条 · 错误 $errors 条 · 可搜索、筛选、导出、清除',
              onTap: () => showLogCenter(context, engine: _engine),
            ),
            SkyDropdownRow(
              icon: Icons.terminal_outlined,
              color: AppColors.catSlate,
              title: '日志级别',
              subtitle: '写入方案 · 热重载',
              options: const <(String, String)>[
                ('trace', 'Trace'),
                ('debug', 'Debug'),
                ('info', 'Info'),
                ('warn', 'Warn'),
                ('error', 'Error'),
                ('fatal', 'Fatal'),
                ('panic', 'Panic'),
              ],
              value: _profile.logLevel,
              onChanged: (String v) =>
                  _applyProfile(_profile.copyWith(logLevel: v)),
            ),
            SkySwitchRow(
              icon: Icons.bug_report_outlined,
              color: AppColors.catSlate,
              title: '详细内核日志',
              subtitle: '关：级别上限 Info，Debug/Trace 不进界面（防卡顿）',
              value: _settings.verboseCoreLogs,
              onChanged: (bool v) =>
                  _save((AppSettings s) => s.verboseCoreLogs = v),
            ),
          ],
        ),
      ],
    );
  }

  // -- TLS ---------------------------------------------------------------

  Widget _tlsGroup() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        SkyGroupCard(
          children: <Widget>[
            SkySwitchRow(
              icon: Icons.verified_user_outlined,
              color: AppColors.catOrange,
              title: _settings.tlsSkipVerify ? '⚠ 跳过证书验证（已开启）' : '跳过证书验证',
              subtitle: _settings.tlsSkipVerify
                  ? '所有未显式设置的节点都不验证书，有中间人风险 · 建议仅自签节点临时开启'
                  : '全局默认 · 节点显式设置优先 · 热重载',
              value: _settings.tlsSkipVerify,
              onChanged: (bool v) async {
                if (!v) {
                  _save((AppSettings s) => s.tlsSkipVerify = false);
                  return;
                }
                final bool? ok = await showDialog<bool>(
                  context: context,
                  builder: (BuildContext dialogContext) => AlertDialog(
                    title: const Text('跳过证书验证？'),
                    content: const Text('开启后，所有未显式设置的节点都不验证 TLS 证书，连接可能被中间人冒充。'
                        '仅建议自签证书节点临时开启，用完请关闭。'),
                    actions: <Widget>[
                      TextButton(
                        onPressed: () => Navigator.pop(dialogContext, false),
                        child: const Text('取消'),
                      ),
                      TextButton(
                        onPressed: () => Navigator.pop(dialogContext, true),
                        child: const Text('仍要开启'),
                      ),
                    ],
                  ),
                );
                if (ok == true && mounted) {
                  _save((AppSettings s) => s.tlsSkipVerify = true);
                }
              },
            ),
            SkyDropdownRow(
              icon: Icons.fingerprint,
              color: AppColors.catViolet,
              title: 'TLS 全局指纹',
              subtitle: 'TLS 握手的客户端指纹（uTLS）；节点自带指纹优先，'
                  '此设置只补未指定的 · 热重载',
              options: const <(String, String)>[
                ('', '关闭（跟随节点）'),
                ('chrome', 'Chrome'),
                ('firefox', 'Firefox'),
                ('safari', 'Safari'),
                ('ios', 'iOS'),
                ('android', 'Android'),
                ('edge', 'Edge'),
                ('random', '随机'),
              ],
              value: _settings.tlsFingerprint,
              onChanged: (String v) =>
                  _save((AppSettings s) => s.tlsFingerprint = v),
            ),
          ],
        ),
      ],
    );
  }

  // -- 更新 --------------------------------------------------------------

  Widget _updateGroup() {
    final bool updating = _engine.rulesetUpdating;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        SkyGroupCard(
          children: <Widget>[
            SkyRow(
              icon: Icons.system_update_alt,
              color: AppColors.catBlue,
              title: '检查更新',
              subtitle: '当前 ${AppConfig.versionLabel} · 上次检查：$_lastCheckLabel',
              trailing: _checkingUpdate
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : null,
              onTap: _checkingUpdate ? null : _checkUpdate,
            ),
            if (_latestReleaseUrl != null)
              SkyRow(
                icon: Icons.link_outlined,
                color: AppColors.catTeal,
                title: '复制新版本下载链接',
                subtitle: _latestReleaseUrl,
                onTap: () async {
                  await Clipboard.setData(
                    ClipboardData(text: _latestReleaseUrl!),
                  );
                  if (mounted) showSkySnackBar(context, '下载链接已复制');
                },
              ),
            if (_availableUpdate?.apk != null)
              SkyRow(
                icon: Icons.download_outlined,
                color: AppColors.catGreenStrong,
                title: _downloadingUpdate
                    ? '正在下载 ${_availableUpdate!.tag}…'
                    : '下载并安装 ${_availableUpdate!.tag}',
                subtitle: _downloadingUpdate
                    ? (_downloadFraction == null
                        ? '下载中…'
                        : '已下载 ${(_downloadFraction! * 100).toStringAsFixed(0)}%')
                    : '${_availableUpdate!.apk!.name}'
                        '${_availableUpdate!.apk!.size > 0 ? ' · ${(_availableUpdate!.apk!.size / 1048576).toStringAsFixed(1)} MB' : ''}'
                        '${_availableUpdate!.remoteVersionCode == null ? '' : ' · versionCode ${_availableUpdate!.remoteVersionCode}'}'
                        ' · 下载后校验 SHA-256 再打开系统安装器',
                trailing: _downloadingUpdate
                    ? SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          value: _downloadFraction,
                        ),
                      )
                    : null,
                onTap: _downloadingUpdate ? null : _downloadAndInstall,
              ),
            SkyRow(
              icon: Icons.rule_outlined,
              color: AppColors.catGreenStrong,
              title: '规则集更新',
              subtitle: _engine.rulesetStatus ?? _rulesetLabel,
              trailing: updating
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : null,
              onTap: updating
                  ? null
                  : () async {
                      final String message =
                          await _engine.updateRuleSets(force: true);
                      if (mounted) showSkySnackBar(context, message);
                    },
            ),
            SkySwitchRow(
              icon: Icons.autorenew_outlined,
              color: AppColors.catSlate,
              title: '自动检查更新',
              subtitle: '打开 App 时距上次检查超一天自动检查',
              value: _settings.autoCheckUpdate,
              onChanged: (bool v) =>
                  _save((AppSettings s) => s.autoCheckUpdate = v),
            ),
            _chipRow(
              title: '规则集自动更新',
              subtitle: '分流规则集（AI/流媒体/国内等）的后台更新周期；'
                  '应用内已打包一份，不更新也能用，更新是获取最新域名收录',
              options: const <(String, String)>[
                ('24', '每天'),
                ('168', '每周'),
                ('0', '关闭'),
              ],
              value: _settings.rulesetAutoUpdate
                  ? '${_settings.rulesetAutoUpdateIntervalHours}'
                  : '0',
              recommended: '168',
              onChanged: (String v) {
                final int hours = int.parse(v);
                _engine.setRulesetAutoUpdate(
                  enabled: hours > 0,
                  intervalHours: hours > 0 ? hours : null,
                );
                setState(() {});
              },
            ),
            SkySwitchRow(
              icon: Icons.download_outlined,
              color: AppColors.catTeal,
              title: '连接时走代理下载规则集',
              subtitle: '已连接时经本地混合端口下载，失败自动回退直连镜像',
              value: _settings.rulesetDownloadViaProxy,
              onChanged: (bool v) =>
                  _save((AppSettings s) => s.rulesetDownloadViaProxy = v),
            ),
          ],
        ),
      ],
    );
  }

  // -- 订阅与关于 ----------------------------------------------------------

  Widget _aboutGroup() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        SkyGroupCard(
          children: <Widget>[
            SkySwitchRow(
              icon: Icons.rss_feed_outlined,
              color: AppColors.catViolet,
              title: '导入时询问范围',
              subtitle: '订阅带策略时询问导入范围',
              value: _settings.askImportScope,
              onChanged: (bool v) => _controller.setAskImportScope(v),
            ),
            SkyRow(
              icon: Icons.apps_outlined,
              color: AppColors.catSlate,
              title: AppConfig.appName,
              subtitle:
                  '版本 ${AppConfig.versionLabel} · ${AppConfig.packageName}',
              trailing: Text(
                _engine.kernelVersionLabel ?? '内核未集成',
                style: AppText.of(context).mono(
                  size: 12,
                  color: context.palette.textMuted,
                ),
              ),
            ),
          ],
        ),
      ],
    );
  }

  // -- field rows ---------------------------------------------------------
  // Numeric/text values show a 未保存 state while edited and
  // auto-save on blur/Enter (see _UnsavedFieldRow).

  Widget _numberRow({
    required IconData icon,
    required Color color,
    required String title,
    required String subtitle,
    required TextEditingController controller,
    required String savedValue,
    required VoidCallback onApply,
    bool enabled = true,
  }) {
    return _UnsavedFieldRow(
      icon: icon,
      color: color,
      title: title,
      subtitle: subtitle,
      controller: controller,
      savedValue: savedValue,
      onApply: onApply,
      enabled: enabled,
      numeric: true,
      fieldWidth: 84,
    );
  }

  Widget _textRow({
    required IconData icon,
    required Color color,
    required String title,
    required TextEditingController controller,
    required String savedValue,
    required VoidCallback onApply,
    bool obscure = false,
    bool enabled = true,
    String? subtitle,
  }) {
    return _UnsavedFieldRow(
      icon: icon,
      color: color,
      title: title,
      subtitle: subtitle,
      controller: controller,
      savedValue: savedValue,
      onApply: onApply,
      obscure: obscure,
      enabled: enabled,
      fieldWidth: 128,
    );
  }
}

// ---------------------------------------------------------------------------
// DNS 设置：全应用唯一的 DNS 编辑入口（工具页 / 设置防泄漏 /
// 内核高级都只留跳转行到这里，不再各编一份）。
// 服务器、解析策略、FakeIP、回退过滤、泄漏防护、高级（折叠）
// 全部真消费：方案级字段写 profile.dns，全局开关写 AppSettings，
// 连接中经引擎指纹/方案变更热重载。
// ---------------------------------------------------------------------------

/// Opens the single DNS settings drawer. [focusAdvanced] lands
/// directly on the expanded 高级 section (the 内核高级 entry),
/// scrolled into view, instead of making the user hunt for it.
Future<void> showDnsSettingsDrawer(
  BuildContext context, {
  required EngineController engine,
  required AppController controller,
  bool focusAdvanced = false,
}) {
  return showSkyDrawer(
    context,
    title: 'DNS 设置',
    subtitle: '服务器、策略、FakeIP、泄漏防护与高级 · 连接中修改热重载',
    child: DnsSettingsDrawer(
      engine: engine,
      controller: controller,
      focusAdvanced: focusAdvanced,
    ),
  );
}

class DnsSettingsDrawer extends StatefulWidget {
  const DnsSettingsDrawer({
    super.key,
    required this.engine,
    required this.controller,
    this.focusAdvanced = false,
  });

  final EngineController engine;
  final AppController controller;
  final bool focusAdvanced;

  @override
  State<DnsSettingsDrawer> createState() => _DnsSettingsDrawerState();
}

class _DnsSettingsDrawerState extends State<DnsSettingsDrawer> {
  EngineController get _engine => widget.engine;
  AppController get _controller => widget.controller;
  AppSettings get _settings => _controller.settings;
  DnsSettings get _dns => _engine.profile.dns;

  late String _segment = switch (_settings.dnsSegment) {
    'direct' => 'direct',
    'custom' => 'custom',
    _ => 'remote',
  };
  late final TextEditingController _remoteController =
      TextEditingController(text: normalizeDohServerHost(_dns.remoteServer));
  late final TextEditingController _directController =
      TextEditingController(text: normalizeDohServerHost(_dns.directServer));
  late final TextEditingController _ecsController =
      TextEditingController(text: _settings.dnsEcsSubnet);
  late final TextEditingController _timeoutController =
      TextEditingController(text: '${_settings.dnsQueryTimeoutSeconds}');
  late bool _advancedExpanded = widget.focusAdvanced;

  /// Last values seeded into the text fields. On external changes
  /// (scene switch, recommended apply elsewhere, undo) a field
  /// still holding its seeded value follows the new setting; a
  /// field the user edited (unsaved) is never overwritten.
  late String _seededRemote = _remoteController.text;
  late String _seededDirect = _directController.text;
  late String _seededEcs = _ecsController.text;
  late String _seededTimeout = _timeoutController.text;

  void _syncFieldsFromExternal() {
    void sync(TextEditingController c, String seeded, String fresh,
        void Function(String) setSeeded) {
      if (c.text == seeded && c.text != fresh) {
        c.text = fresh;
      }
      if (c.text == fresh) setSeeded(fresh);
    }

    sync(
        _remoteController,
        _seededRemote,
        normalizeDohServerHost(_dns.remoteServer),
        (String v) => _seededRemote = v);
    sync(
        _directController,
        _seededDirect,
        normalizeDohServerHost(_dns.directServer),
        (String v) => _seededDirect = v);
    sync(_ecsController, _seededEcs, _settings.dnsEcsSubnet,
        (String v) => _seededEcs = v);
    sync(
        _timeoutController,
        _seededTimeout,
        '${_settings.dnsQueryTimeoutSeconds}',
        (String v) => _seededTimeout = v);
    final String segment = switch (_settings.dnsSegment) {
      'direct' => 'direct',
      'custom' => 'custom',
      _ => 'remote',
    };
    if (segment != _segment) _segment = segment;
  }

  final GlobalKey _advancedKey = GlobalKey();
  String? _error;
  String? _info;

  @override
  void initState() {
    super.initState();
    _engine.addListener(_onEngineChanged);
    _controller.addListener(_onChanged);
    if (widget.focusAdvanced) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        final BuildContext? advancedContext = _advancedKey.currentContext;
        if (advancedContext != null) {
          Scrollable.ensureVisible(
            advancedContext,
            duration: AppMotion.effective(context, AppMotion.standard),
            alignment: 0.05,
          );
        }
      });
    }
  }

  void _onChanged() {
    if (!mounted) return;
    _syncFieldsFromExternal();
    setState(() {});
  }

  /// Traffic-cadence engine events do not change DNS settings;
  /// rebuild only when profile/connection state moved.
  int? _engineSignature;

  void _onEngineChanged() {
    final int signature = Object.hash(
      identityHashCode(_engine.profile),
      _engine.connected,
      _engine.kernelState,
    );
    if (signature == _engineSignature) return;
    _engineSignature = signature;
    if (!mounted) return;
    _syncFieldsFromExternal();
    setState(() {});
  }

  @override
  void dispose() {
    _engine.removeListener(_onEngineChanged);
    _controller.removeListener(_onChanged);
    _remoteController.dispose();
    _directController.dispose();
    _ecsController.dispose();
    _timeoutController.dispose();
    super.dispose();
  }

  void _save(void Function(AppSettings settings) mutate) {
    _controller.updateSettings(mutate);
    if (mounted) setState(() {});
  }

  void _applyDns(DnsSettings dns) {
    _engine.setProfile(_engine.profile.copyWith(dns: dns));
    if (mounted) setState(() {});
  }

  /// Re-seed the DNS text fields after a one-tap recommended
  /// apply / undo (see _SettingsContentState._syncFieldControllers).
  void _syncDnsControllers() {
    if (!mounted) return;
    _remoteController.text = normalizeDohServerHost(_dns.remoteServer);
    _directController.text = normalizeDohServerHost(_dns.directServer);
    _ecsController.text = _settings.dnsEcsSubnet;
    _timeoutController.text = '${_settings.dnsQueryTimeoutSeconds}';
    _seededRemote = _remoteController.text;
    _seededDirect = _directController.text;
    _seededEcs = _ecsController.text;
    _seededTimeout = _timeoutController.text;
  }

  void _showUndone() {
    if (mounted && !_batchUndoing) {
      showSkySnackBar(context, '已撤销，恢复应用前设置');
    }
  }

  /// Batch state for the drawer's top 「一键全部推荐」 (same
  /// contract as the main settings page): one confirmation,
  /// one undo restoring every DNS sub-group in reverse order.
  bool _batchApplying = false;
  bool _batchUndoing = false;
  final List<VoidCallback> _batchUndos = <VoidCallback>[];

  void _notifyRecommended(String group, VoidCallback undo) {
    if (_batchApplying) {
      _batchUndos.add(undo);
    } else {
      _showRecommendedApplied(context, group, undo);
    }
  }

  String _dnsOnOff(bool v) =>
      v ? context.pick('开', 'On') : context.pick('关', 'Off');

  /// Current vs recommended mirroring [_applyDnsRecommended],
  /// for the diff preview + deviation markers.
  List<RecommendedChange> _dnsRecommendedDiff(String group) {
    final AppSettings s = _settings;
    RecommendedChange item(String label, Object? c, Object? r) =>
        (label: label, current: '$c', recommended: '$r');
    switch (group) {
      case 'DNS 服务器':
        return <RecommendedChange>[
          item('境外 DNS', _dns.remoteServer, kDefaultRemoteDnsServer),
          item('境外 DNS 路径', _dns.remotePath, '/dns-query'),
          item('国内 DNS', _dns.directServer, kDefaultDirectDnsServer),
          item('国内 DNS 路径', _dns.directPath, '/dns-query'),
        ];
      case '解析策略':
        return <RecommendedChange>[
          item('解析策略', _dns.strategy, 'prefer_ipv4'),
          item('FakeIP', _dnsOnOff(_dns.fakeIpEnabled), _dnsOnOff(true)),
          item('遵循路由规则', _dnsOnOff(s.dnsRespectRules), _dnsOnOff(true)),
          item('回退过滤', s.dnsFallbackFilter?.toString() ?? '自动', '自动'),
        ];
      case 'DNS 泄漏防护':
        return <RecommendedChange>[
          item('DNS 泄漏防护', _dnsOnOff(s.dnsLeakProtection), _dnsOnOff(true)),
        ];
      case 'DNS 高级':
        return <RecommendedChange>[
          item('DNS 反向映射', _dnsOnOff(s.dnsReverseMapping), _dnsOnOff(false)),
          item('DNS 乐观缓存', _dnsOnOff(s.dnsOptimisticCache), _dnsOnOff(false)),
          item('禁用 DNS 缓存', _dnsOnOff(s.dnsDisableCache), _dnsOnOff(false)),
          item('DNS 缓存不过期', _dnsOnOff(s.dnsDisableExpire), _dnsOnOff(false)),
          item('缓存 DNS 答案', _dnsOnOff(s.cacheStoreDns), _dnsOnOff(false)),
          item('DNS 缓存容量', s.dnsCacheCapacity, 0),
          item('ECS 子网', s.dnsEcsSubnet.isEmpty ? '空' : s.dnsEcsSubnet, '空'),
          item('DNS 查询超时（秒）', s.dnsQueryTimeoutSeconds, 0),
          item('节点域名用国内 DoH 解析', _dnsOnOff(s.nodeDomainResolverDirectDoh),
              _dnsOnOff(false)),
        ];
      default:
        return const <RecommendedChange>[];
    }
  }

  List<RecommendedChange> _dnsRecommendedChanges(String group) =>
      _dnsRecommendedDiff(group)
          .where((RecommendedChange e) => e.current != e.recommended)
          .toList();

  Future<void> _confirmDnsRecommended(String group) async {
    final List<RecommendedChange> changes = _dnsRecommendedChanges(group);
    if (changes.isEmpty) {
      showSkySnackBar(context,
          context.pick('「$group」已是推荐设置', '$group is already recommended'));
      return;
    }
    final bool? ok = await showRecommendedDiffDialog(
      context,
      title: context.pick(
          '恢复推荐 · $group', 'Restore recommended settings · $group'),
      sections: <(String, List<RecommendedChange>)>[(group, changes)],
    );
    if (ok == true && mounted) _applyDnsRecommended(group);
  }

  Future<void> _confirmAllDnsRecommended() async {
    final List<(String, List<RecommendedChange>)> sections =
        <(String, List<RecommendedChange>)>[
      for (final String group in const <String>[
        'DNS 服务器',
        '解析策略',
        'DNS 泄漏防护',
        'DNS 高级',
      ])
        if (_dnsRecommendedChanges(group).isNotEmpty)
          (group, _dnsRecommendedChanges(group)),
    ];
    if (sections.isEmpty) {
      showSkySnackBar(
          context,
          context.pick(
              '全部 DNS 设置已是推荐值', 'All DNS settings are already recommended'));
      return;
    }
    final bool? ok = await showRecommendedDiffDialog(
      context,
      title: context.pick('一键全部推荐（DNS）', 'Apply all DNS recommended'),
      sections: sections,
    );
    if (ok == true && mounted) _applyAllDnsRecommended();
  }

  void _applyAllDnsRecommended() {
    _batchApplying = true;
    _batchUndos.clear();
    for (final String group in const <String>[
      'DNS 服务器',
      '解析策略',
      'DNS 泄漏防护',
      'DNS 高级',
    ]) {
      _applyDnsRecommended(group);
    }
    _batchApplying = false;
    final List<VoidCallback> undos = List<VoidCallback>.of(_batchUndos);
    _batchUndos.clear();
    _showRecommendedApplied(context, '全部 DNS 设置', () {
      _batchUndoing = true;
      for (final VoidCallback undo in undos.reversed) {
        undo();
      }
      _batchUndoing = false;
      _showUndone();
    });
  }

  /// 「恢复推荐」 per DNS sub-group, same contract as the main
  /// settings groups: defaults through the manual-edit save
  /// paths (profile DNS via _applyDns, globals via _save, both
  /// hot-reload a running kernel), prior values snapshotted for
  /// the snackbar undo. FakeIP ranges are not edited in this
  /// drawer, so they are left untouched.
  void _applyDnsRecommended(String group) {
    switch (group) {
      case 'DNS 服务器':
        {
          final DnsSettings dns = _dns;
          final String segment = _segment;
          final String dnsSegment = _settings.dnsSegment;
          _save((AppSettings v) => v.dnsSegment = 'remote');
          if (mounted) {
            setState(() {
              _segment = 'remote';
              _error = null;
              _info = null;
            });
          }
          _applyDns(dns.copyWith(
            remoteServer: kDefaultRemoteDnsServer,
            remotePath: '/dns-query',
            directServer: kDefaultDirectDnsServer,
            directPath: '/dns-query',
          ));
          _syncDnsControllers();
          _notifyRecommended(group, () {
            _save((AppSettings v) => v.dnsSegment = dnsSegment);
            if (mounted) {
              setState(() {
                _segment = segment;
                _error = null;
                _info = null;
              });
            }
            _applyDns(_dns.copyWith(
              remoteServer: dns.remoteServer,
              remotePath: dns.remotePath,
              directServer: dns.directServer,
              directPath: dns.directPath,
            ));
            _syncDnsControllers();
            _showUndone();
          });
        }
      case '解析策略':
        {
          final String strategy = _dns.strategy;
          final bool fakeIp = _dns.fakeIpEnabled;
          final bool respectRules = _settings.dnsRespectRules;
          final bool? fallbackFilter = _settings.dnsFallbackFilter;
          _applyDns(_dns.copyWith(
            strategy: 'prefer_ipv4',
            fakeIpEnabled: true,
          ));
          // 回退过滤 back to 自动 (scene default), per its note.
          _save((AppSettings v) {
            v.dnsRespectRules = true;
            v.dnsFallbackFilter = null;
          });
          _notifyRecommended(group, () {
            _applyDns(_dns.copyWith(
              strategy: strategy,
              fakeIpEnabled: fakeIp,
            ));
            _save((AppSettings v) {
              v.dnsRespectRules = respectRules;
              v.dnsFallbackFilter = fallbackFilter;
            });
            _showUndone();
          });
        }
      case 'DNS 泄漏防护':
        {
          final bool dnsLeak = _settings.dnsLeakProtection;
          _save((AppSettings v) => v.dnsLeakProtection = true);
          _notifyRecommended(group, () {
            _save((AppSettings v) => v.dnsLeakProtection = dnsLeak);
            _showUndone();
          });
        }
      case 'DNS 高级':
        {
          final AppSettings s = _settings;
          final bool reverseMapping = s.dnsReverseMapping;
          final bool optimisticCache = s.dnsOptimisticCache;
          final bool disableCache = s.dnsDisableCache;
          final bool disableExpire = s.dnsDisableExpire;
          final bool storeDns = s.cacheStoreDns;
          final int cacheCapacity = s.dnsCacheCapacity;
          final String ecsSubnet = s.dnsEcsSubnet;
          final int queryTimeout = s.dnsQueryTimeoutSeconds;
          final bool nodeDomainDirectDoh = s.nodeDomainResolverDirectDoh;
          _save((AppSettings v) {
            v.dnsReverseMapping = false;
            v.dnsOptimisticCache = false;
            v.dnsDisableCache = false;
            v.dnsDisableExpire = false;
            v.cacheStoreDns = false;
            v.dnsCacheCapacity = 0;
            v.dnsEcsSubnet = '';
            v.dnsQueryTimeoutSeconds = 0;
            v.nodeDomainResolverDirectDoh = false;
          });
          _syncDnsControllers();
          _notifyRecommended(group, () {
            _save((AppSettings v) {
              v.dnsReverseMapping = reverseMapping;
              v.dnsOptimisticCache = optimisticCache;
              v.dnsDisableCache = disableCache;
              v.dnsDisableExpire = disableExpire;
              v.cacheStoreDns = storeDns;
              v.dnsCacheCapacity = cacheCapacity;
              v.dnsEcsSubnet = ecsSubnet;
              v.dnsQueryTimeoutSeconds = queryTimeout;
              v.nodeDomainResolverDirectDoh = nodeDomainDirectDoh;
            });
            _syncDnsControllers();
            _showUndone();
          });
        }
    }
  }

  String get _segmentLabel => switch (_segment) {
        'direct' => '国内',
        'custom' => '自定义',
        _ => '境外',
      };

  /// Parses `host`, `host/path` or a full DoH URL into (host, path).
  (String, String?)? _parseServer(String raw) {
    final String value = raw.trim();
    if (value.isEmpty || value.contains(' ')) return null;
    if (value.contains('://')) {
      final Uri? uri = Uri.tryParse(value);
      if (uri == null || uri.host.isEmpty) return null;
      return (uri.host, uri.path.isEmpty ? null : uri.path);
    }
    final int slash = value.indexOf('/');
    final String host = slash < 0 ? value : value.substring(0, slash);
    final String? path = slash < 0 ? null : value.substring(slash);
    if (host.isEmpty) return null;
    return (host, path);
  }

  void _applyServers() {
    final (String, String?)? remote = _parseServer(_remoteController.text);
    final (String, String?)? direct = _parseServer(_directController.text);
    if (remote == null || direct == null) {
      setState(() {
        _error = 'DNS 地址不合法：填写 DoH 域名或完整 DoH 地址';
        _info = null;
      });
      return;
    }
    // Plain public-DNS IPs do not serve DoH; swap in the same
    // provider's real DoH host and say so instead of silently
    // emitting a broken https server.
    final String remoteHost = normalizeDohServerHost(remote.$1);
    final String directHost = normalizeDohServerHost(direct.$1);
    final List<String> swapped = <String>[
      if (remoteHost != remote.$1) '${remote.$1} → $remoteHost',
      if (directHost != direct.$1) '${direct.$1} → $directHost',
    ];
    _remoteController.text = remoteHost;
    _directController.text = directHost;
    _applyDns(_dns.copyWith(
      remoteServer: remoteHost,
      remotePath: remote.$2 ?? _dns.remotePath,
      directServer: directHost,
      directPath: direct.$2 ?? _dns.directPath,
    ));
    setState(() {
      _error = null;
      _info = swapped.isEmpty
          ? null
          : '普通 DNS IP 不提供 DoH，已换成同服务商 DoH：${swapped.join('、')}';
    });
    showSkySnackBar(
      context,
      _engine.connected ? 'DNS 服务器已应用，内核正在热重载' : 'DNS 服务器已应用到当前方案',
    );
  }

  Widget _serverField({
    required String label,
    required TextEditingController controller,
    required String hint,
  }) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: AppSpacing.md),
      child: TextField(
        controller: controller,
        keyboardType: TextInputType.url,
        autocorrect: false,
        style: AppText.of(context).mono(size: 13.5),
        decoration: skyInputDecoration(
          context,
          label: label,
          hint: hint,
          icon: Icons.dns_outlined,
        ),
        onChanged: (_) => setState(() => _error = null),
      ),
    );
  }

  Widget _note(String text) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: AppSpacing.md),
      child: Text(
        text,
        style: AppText.of(context)
            .bodySmall()
            .copyWith(fontSize: AppType.bodyCompact, height: 1.45),
      ),
    );
  }

  Widget _textRow({
    required IconData icon,
    required Color color,
    required String title,
    required String subtitle,
    required TextEditingController controller,
    required String savedValue,
    required VoidCallback onApply,
  }) {
    return _UnsavedFieldRow(
      icon: icon,
      color: color,
      title: title,
      subtitle: subtitle,
      controller: controller,
      savedValue: savedValue,
      onApply: onApply,
      fieldWidth: 128,
    );
  }

  Widget _serversGroup() {
    final bool isRemote = _segment == 'remote';
    final bool isCustom = _segment == 'custom';
    final List<(String, String)> presets =
        isRemote ? kRemoteDohPresets : kDirectDohPresets;
    final TextEditingController activeController =
        isRemote ? _remoteController : _directController;
    final String activeValue = activeController.text.trim();
    final List<(String, String)> presetOptions = <(String, String)>[
      if (!presets.any(((String, String) p) => p.$1 == activeValue))
        (activeValue, '当前：$activeValue'),
      ...presets,
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        SkyGroupTitle(
          'DNS 服务器',
          onRecommended: () => _confirmDnsRecommended('DNS 服务器'),
          deviation: _dnsRecommendedChanges('DNS 服务器').length,
        ),
        SegmentedCapsule(
          options: const <String>['境外', '国内', '自定义'],
          selected: _segmentLabel,
          onSelected: (String v) {
            setState(() {
              _segment = switch (v) {
                '国内' => 'direct',
                '自定义' => 'custom',
                _ => 'remote',
              };
              _error = null;
            });
            _save((AppSettings s) => s.dnsSegment = _segment);
          },
        ),
        const SizedBox(height: AppSpacing.sm),
        Text(
          switch (_segment) {
            'direct' => '国内域名直连解析用的 DoH 服务器',
            'custom' => '分别填写境外与国内 DoH 服务器',
            _ => '境外域名经代理出口解析用的 DoH 服务器',
          },
          style: AppText.of(context)
              .bodySmall()
              .copyWith(fontSize: AppType.bodyCompact),
        ),
        const SizedBox(height: AppSpacing.md),
        SkyGroupCard(
          children: <Widget>[
            if (!isCustom)
              SkyDropdownRow(
                icon: Icons.cloud_outlined,
                color: AppColors.catBlue,
                title: 'DoH 服务',
                subtitle: '预设均为真 DoH · 选择会填入下方主 DNS',
                options: presetOptions,
                value: activeValue,
                onChanged: (String v) {
                  setState(() {
                    activeController.text = v;
                    _error = null;
                  });
                },
              ),
            if (isCustom) ...<Widget>[
              _serverField(
                label: '境外主 DNS',
                controller: _remoteController,
                hint: kDefaultRemoteDnsServer,
              ),
              _serverField(
                label: '国内主 DNS',
                controller: _directController,
                hint: kDefaultDirectDnsServer,
              ),
            ] else
              _serverField(
                label: isRemote ? '境外主 DNS' : '国内主 DNS',
                controller: activeController,
                hint: isRemote
                    ? kDefaultRemoteDnsServer
                    : kDefaultDirectDnsServer,
              ),
          ],
        ),
        const SizedBox(height: AppSpacing.sm),
        Text(
          '当前已应用：境外 ${normalizeDohServerHost(_dns.remoteServer)} · '
          '国内 ${normalizeDohServerHost(_dns.directServer)}'
          '${_engine.profile.finalDirect ? '\n当前是直连场景：境外域名也直连解析（不经代理）' : ''}'
          '${!_engine.profile.finalDirect && dnsEffectiveState(_engine.profile, _engine.nodes, respectRules: _settings.dnsRespectRules, fallbackFilter: false, ipv6Mode: _settings.ipv6Mode).remoteRejected ? '\n默认出口没有可用节点：境外 DNS 将被拒绝（防泄漏，不会直连解析）' : ''}',
          style: AppText.of(context)
              .bodySmall()
              .copyWith(fontSize: AppType.bodyCompact),
        ),
        if (_remoteController.text.trim() !=
                normalizeDohServerHost(_dns.remoteServer) ||
            _directController.text.trim() !=
                normalizeDohServerHost(_dns.directServer)) ...<Widget>[
          const SizedBox(height: AppSpacing.xs),
          Text(
            context.pick('有未保存修改，点下方「应用 DNS 服务器」后生效',
                'Unsaved changes — tap Apply below to take effect'),
            style:
                AppText.of(context).bodySmall(context.palette.warning).copyWith(
                      fontSize: AppType.bodyCompact,
                      fontWeight: FontWeight.w600,
                    ),
          ),
        ],
        if (_error != null) ...<Widget>[
          const SizedBox(height: AppSpacing.sm),
          Text(_error!,
              style: AppText.of(context).bodySmall(context.palette.danger)),
        ],
        if (_info != null) ...<Widget>[
          const SizedBox(height: AppSpacing.sm),
          Text(_info!, style: AppText.of(context).bodySmall()),
        ],
        const SizedBox(height: AppSpacing.md),
        SkyPrimaryButton(
            label: '应用 DNS 服务器', height: 44, onPressed: _applyServers),
      ],
    );
  }

  Widget _strategyGroup() {
    final bool fallbackWanted =
        _settings.resolveDnsFallbackFilter(_engine.profile.id);
    // Label what the compiled config really does in this scene:
    // switches can be on yet inert (no geosite-cn / geoip-cn,
    // direct scene, empty final pool, IPv6 block forcing v4).
    final effective = dnsEffectiveState(
      _engine.profile,
      _engine.nodes,
      respectRules: _settings.dnsRespectRules,
      fallbackFilter: fallbackWanted,
      ipv6Mode: _settings.ipv6Mode,
    );
    final String fallbackValue = switch (_settings.dnsFallbackFilter) {
      true => 'on',
      false => 'off',
      null => 'auto',
    };
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        SkyGroupTitle(
          '解析策略',
          onRecommended: () => _confirmDnsRecommended('解析策略'),
          deviation: _dnsRecommendedChanges('解析策略').length,
        ),
        SkyGroupCard(
          children: <Widget>[
            SkyDropdownRow(
              icon: Icons.swap_horiz_outlined,
              color: AppColors.catViolet,
              title: '解析策略',
              subtitle: effective.effectiveStrategy != _dns.strategy
                  ? '当前下发：仅 IPv4（IPv6 拦截强制，改回 IPv6 进隧道后按所选）'
                  : '写入当前方案的 DNS strategy · 热重载',
              options: const <(String, String)>[
                ('prefer_ipv4', '优先 IPv4'),
                ('prefer_ipv6', '优先 IPv6'),
                ('ipv4_only', '仅 IPv4'),
                ('ipv6_only', '仅 IPv6'),
              ],
              value: _dns.strategy,
              onChanged: (String v) => _applyDns(_dns.copyWith(strategy: v)),
            ),
            SkySwitchRow(
              icon: Icons.badge_outlined,
              color: AppColors.catTeal,
              title: 'FakeIP',
              subtitle: '虚拟 IP 占位解析结果 · 网段 '
                  '${_dns.fakeIpInet4Range} / ${_dns.fakeIpInet6Range}'
                  '${_settings.ipv6Mode == 'tunnel' ? '' : ' · IPv6 ${_settings.ipv6Mode == 'block' ? '拦截' : '直连'}时 AAAA 不发 FakeIP'}',
              value: _dns.fakeIpEnabled,
              onChanged: (bool v) => _applyDns(_dns.copyWith(fakeIpEnabled: v)),
            ),
            SkySwitchRow(
              icon: Icons.alt_route_outlined,
              color: AppColors.catOrange,
              title: '遵循路由规则',
              subtitle:
                  _settings.dnsRespectRules && !effective.respectRulesEffective
                      ? '当前不生效：未启用 geosite-cn / geosite-private 规则集'
                      : '国内域名直连解析 · 关闭则全部经代理解析',
              value: _settings.dnsRespectRules,
              onChanged: (bool v) =>
                  _save((AppSettings s) => s.dnsRespectRules = v),
            ),
            SkyDropdownRow(
              icon: Icons.filter_alt_outlined,
              color: AppColors.catIndigo,
              title: '回退过滤',
              subtitle: '当前生效：${effective.fallbackEffective ? '开' : '关'}'
                  '${_settings.dnsFallbackFilter == null ? '（自动）' : ''}'
                  '${effective.fallbackBlockedReason == null ? '' : ' · 不生效：${effective.fallbackBlockedReason}'}'
                  ' · 热重载',
              options: const <(String, String)>[
                ('auto', '自动'),
                ('on', '开启'),
                ('off', '关闭'),
              ],
              value: fallbackValue,
              onChanged: (String v) =>
                  _save((AppSettings s) => s.dnsFallbackFilter = switch (v) {
                        'on' => true,
                        'off' => false,
                        _ => null,
                      }),
            ),
            _note(
              '回退过滤取舍：开时，未被规则分类的域名会先用国内 DNS 探一次，'
              '答出国内 IP 就直连，避免国内流量误走代理；代价是这些域名会暴露给国内 DNS。'
              '关时不探，未分类的国内域名可能跟境外域名一样走代理。'
              '自动 = 隐私场景关、其他场景（含日常）开；手动开/关后跨场景保持，选回自动恢复场景默认。'
              '「遵循路由规则」关闭、未启用 geoip-cn、直连场景或默认出口无可用节点时回退过滤不生效，行内会标注。'
              '探测最多等 2 秒，超时按境外域名走代理，不会卡住解析。'
              '保存口径：服务器 / 解析策略 / FakeIP 存在当前方案里，切换内置场景时保留不覆盖，应用「规则模板」/导入模板时按其保存值；遵循路由规则、回退过滤、泄漏防护与高级是全局开关，不随场景切换。'
              '.local / .lan / .home.arpa 与私网反向区（PTR）始终走本地解析，不进 FakeIP 与代理 DNS；'
              '公网 PTR 反查在代理模式下直接拒绝，不经代理 DoH 也不暴露给本地/国内 DNS，直连场景则正常解析。',
            ),
          ],
        ),
      ],
    );
  }

  Widget _leakGroup() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        SkyGroupTitle(
          '泄漏防护',
          recommendedGroup: 'DNS 泄漏防护',
          onRecommended: () => _confirmDnsRecommended('DNS 泄漏防护'),
          deviation: _dnsRecommendedChanges('DNS 泄漏防护').length,
        ),
        SkyGroupCard(
          children: <Widget>[
            SkySwitchRow(
              icon: Icons.dns_outlined,
              color: AppColors.catTeal,
              title: 'DNS 泄漏防护',
              subtitle: '劫持 DNS 经隧道解析 · 关闭则不劫持',
              value: _settings.dnsLeakProtection,
              onChanged: (bool v) =>
                  _save((AppSettings s) => s.dnsLeakProtection = v),
            ),
          ],
        ),
      ],
    );
  }

  Widget _advancedGroup() {
    return Column(
      key: _advancedKey,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        SkyGroupTitle(
          '高级',
          recommendedGroup: 'DNS 高级',
          onRecommended: () => _confirmDnsRecommended('DNS 高级'),
          deviation: _dnsRecommendedChanges('DNS 高级').length,
        ),
        SkyGroupCard(
          children: <Widget>[
            SkyRow(
              icon: Icons.tune_outlined,
              color: AppColors.catSlate,
              title: 'DNS 高级选项',
              subtitle: '反向映射、缓存、ECS、查询超时、节点域名解析 · 热重载',
              trailing: Icon(
                _advancedExpanded ? Icons.expand_less : Icons.expand_more,
                size: 20,
                color: context.palette.textMuted,
              ),
              onTap: () =>
                  setState(() => _advancedExpanded = !_advancedExpanded),
            ),
            if (_advancedExpanded) ...<Widget>[
              SkySwitchRow(
                icon: Icons.dns_outlined,
                color: AppColors.catTeal,
                title: 'DNS 反向映射',
                subtitle: 'IP 反查域名参与路由（reverse_mapping）· 热重载',
                value: _settings.dnsReverseMapping,
                onChanged: (bool v) =>
                    _save((AppSettings s) => s.dnsReverseMapping = v),
              ),
              SkySwitchRow(
                icon: Icons.cached_outlined,
                color: AppColors.catTeal,
                title: 'DNS 乐观缓存',
                subtitle: '过期先返回旧答案后台刷新（optimistic）· 热重载',
                value: _settings.dnsOptimisticCache,
                onChanged: (bool v) => _save((AppSettings s) {
                  s.dnsOptimisticCache = v;
                  if (v) {
                    s.dnsDisableCache = false;
                    s.dnsDisableExpire = false;
                  }
                }),
              ),
              SkySwitchRow(
                icon: Icons.block_outlined,
                color: AppColors.catOrange,
                title: '禁用 DNS 缓存',
                subtitle: '每次查询都走上游（disable_cache）· 热重载',
                value: _settings.dnsDisableCache,
                onChanged: (bool v) => _save((AppSettings s) {
                  s.dnsDisableCache = v;
                  if (v) s.dnsOptimisticCache = false;
                }),
              ),
              SkySwitchRow(
                icon: Icons.hourglass_disabled_outlined,
                color: AppColors.catOrange,
                title: 'DNS 缓存不过期',
                subtitle: 'disable_expire · 热重载',
                value: _settings.dnsDisableExpire,
                onChanged: (bool v) => _save((AppSettings s) {
                  s.dnsDisableExpire = v;
                  if (v) s.dnsOptimisticCache = false;
                }),
              ),
              SkySwitchRow(
                icon: Icons.storage_outlined,
                color: AppColors.catBlue,
                title: '缓存 DNS 答案',
                subtitle: _settings.cacheFileEnabled
                    ? 'store_dns 跨重启保留 DNS 缓存 · 热重载'
                    : '需先在内核高级开启内核缓存文件',
                value: _settings.cacheStoreDns,
                onChanged: _settings.cacheFileEnabled
                    ? (bool v) => _save((AppSettings s) => s.cacheStoreDns = v)
                    : null,
              ),
              SkyDropdownRow(
                icon: Icons.dataset_outlined,
                color: AppColors.catBlue,
                title: 'DNS 缓存容量',
                subtitle: 'cache_capacity · 小于 1024 内核忽略',
                options: const <(String, String)>[
                  ('0', '默认'),
                  ('1024', '1024'),
                  ('4096', '4096'),
                  ('16384', '16384'),
                ],
                value: '${_settings.dnsCacheCapacity}',
                onChanged: (String v) =>
                    _save((AppSettings s) => s.dnsCacheCapacity = int.parse(v)),
              ),
              _textRow(
                icon: Icons.travel_explore_outlined,
                color: AppColors.catTeal,
                title: 'ECS 子网（client_subnet）',
                subtitle:
                    'IP 或网段，如 1.2.3.0/24 · 留空关闭 · 警告：会把该网段发给 DNS 服务器，可能暴露大致位置/网络，勿填真实精确网段',
                controller: _ecsController,
                savedValue: _settings.dnsEcsSubnet,
                onApply: () {
                  final String v = _ecsController.text.trim();
                  if (v.isNotEmpty && !isValidCidr(v, allowBareIp: true)) {
                    showSkySnackBar(context, 'ECS 需为有效 IP 或网段，未保存');
                    return;
                  }
                  _save((AppSettings s) => s.dnsEcsSubnet = v);
                  showSkySnackBar(
                      context, v.isEmpty ? 'ECS 已关闭' : 'ECS 已保存：将发送给 DNS 服务器');
                },
              ),
              _textRow(
                icon: Icons.timer_outlined,
                color: AppColors.catTeal,
                title: 'DNS 查询超时（秒）',
                subtitle: 'dns.timeout · 0 为官方默认 10 秒 · 热重载',
                controller: _timeoutController,
                savedValue: '${_settings.dnsQueryTimeoutSeconds}',
                onApply: () => _save((AppSettings s) =>
                    s.dnsQueryTimeoutSeconds =
                        int.tryParse(_timeoutController.text.trim()) ?? 0),
              ),
              SkySwitchRow(
                icon: Icons.travel_explore_outlined,
                color: AppColors.catOrange,
                title: '节点域名用国内 DoH 解析',
                subtitle: '默认关：节点域名走本地解析（启动最稳）。开启后经国内 DoH 加密解析，'
                    '本地网络看不到节点域名明文；但 DoH 不可达或答案被污染时节点可能连不上 · 热重载',
                value: _settings.nodeDomainResolverDirectDoh,
                onChanged: (bool v) =>
                    _save((AppSettings s) => s.nodeDomainResolverDirectDoh = v),
              ),
            ],
          ],
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        _AllRecommendedButton(
          onPressed: _confirmAllDnsRecommended,
          label: context.pick('一键全部推荐（DNS）', 'Apply all DNS recommended'),
        ),
        _serversGroup(),
        _strategyGroup(),
        _leakGroup(),
        _advancedGroup(),
      ],
    );
  }
}
