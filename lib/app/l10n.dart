import 'package:flutter/material.dart';

/// Lightweight in-house i18n: Simplified Chinese (default) / English.
///
/// The persisted value lives in `AppSettings.language`
/// (`zh-Hans` / `en`). [SkyL10n] is installed above the whole app in
/// `main.dart`; widgets read it via `context.l10n`, `context.tr(zh)`
/// (dictionary lookup for shared labels) or `context.pick(zh, en)`
/// (inline pair for one-off copy). Untranslated strings fall back to
/// the Chinese source text instead of a key, so nothing ever renders
/// as a raw identifier.
abstract final class SkyLanguage {
  static const String zhHans = 'zh-Hans';
  static const String english = 'en';

  static String normalize(String? value) => value == english ? english : zhHans;

  static Locale localeOf(String? value) => normalize(value) == english
      ? const Locale('en')
      : const Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hans');

  static const List<Locale> supportedLocales = <Locale>[
    Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hans'),
    Locale('en'),
  ];
}

class SkyL10n extends InheritedWidget {
  const SkyL10n({super.key, required this.language, required super.child});

  final String language;

  bool get isEnglish => SkyLanguage.normalize(language) == SkyLanguage.english;

  /// Inline pair: returns [en] in English mode, [zh] otherwise.
  String pick(String zh, String en) => isEnglish ? en : zh;

  /// Dictionary lookup for shared UI labels; falls back to [zh].
  String tr(String zh) => isEnglish ? (skyEnglishLabels[zh] ?? zh) : zh;

  static SkyL10n of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<SkyL10n>() ??
      const SkyL10n(language: SkyLanguage.zhHans, child: SizedBox.shrink());

  @override
  bool updateShouldNotify(SkyL10n oldWidget) => language != oldWidget.language;
}

extension SkyL10nContext on BuildContext {
  SkyL10n get l10n => SkyL10n.of(this);
  String tr(String zh) => l10n.tr(zh);
  String pick(String zh, String en) => l10n.pick(zh, en);
}

/// Main-surface labels: navigation, page headers, shared rows/buttons,
/// connection states and the tools/settings groups. Long explanatory
/// copy stays Chinese until translated inline with [SkyL10n.pick].
const Map<String, String> skyEnglishLabels = <String, String>{
  // Navigation / page titles
  '首页': 'Home',
  '代理': 'Proxy',
  '策略': 'Strategy',
  '洞察': 'Insights',
  '工具': 'Tools',
  '设置': 'Settings',
  '语言': 'Language',
  '外观': 'Appearance',
  '浅色': 'Light',
  '深色': 'Dark',
  '跟随系统': 'System',
  '奶油米': 'Cream',
  '深空黑': 'Deep Space',
  '靛蓝夜': 'Indigo Night',
  '森绿': 'Forest',
  '自定义主色': 'Custom Colour',
  '简体中文': 'Simplified Chinese',
  '切换立即生效': 'Applies immediately',
  '偏好': 'Preferences',
  '解析与系统': 'DNS & System',
  '自动化': 'Automation',
  '账号与云': 'Account & Cloud',
  '账号与云备份': 'Account & Cloud Backup',
  '系统状态': 'System Status',
  '日志中心': 'Log Center',
  '日志': 'Logs',
  '连接、TUN、防泄漏、TLS 与更新': 'Connection, TUN, leak guard, TLS & updates',
  '连接、内核与日志中心': 'Connection, core & log center',
  // Connection
  '连接': 'Connect',
  '断开连接': 'Disconnect',
  '已连接': 'Connected',
  '未连接': 'Disconnected',
  '连接中': 'Connecting',
  '启动中': 'Starting',
  '停止中': 'Stopping',
  '已停止': 'Stopped',
  '运行中': 'Running',
  '直连': 'Direct',
  '规则': 'Rules',
  '全局': 'Global',
  '当前出口': 'Current Exit',
  '选择出口': 'Select Exit',
  '恢复自动选择': 'Restore Auto',
  '全部路线': 'All Routes',
  '收起路线': 'Hide Routes',
  '测速': 'Test',
  '搜索节点 / 地区 / 协议': 'Search node / region / protocol',
  '实时流量': 'Live Traffic',
  '本次会话': 'This Session',
  '今日流量': 'Today',
  '场景切换': 'Scene',
  '延迟': 'Latency',
  '连接数': 'Connections',
  '快捷操作': 'Quick Actions',
  '节点测速': 'Speed Test',
  '分享节点': 'Share Node',
  '还没有节点': 'No nodes yet',
  '尚未导入节点': 'No nodes imported yet',
  '手动添加': 'Manual',
  '下载': 'Download',
  '上传': 'Upload',
  '总流量': 'Total',
  // Proxy / subscriptions
  '订阅': 'Subscriptions',
  '分组': 'Groups',
  '全部节点': 'All Nodes',
  '添加': 'Add',
  '导入': 'Import',
  '导入中…': 'Importing…',
  '更新订阅': 'Update Subscription',
  '全部更新': 'Update All',
  '清空全部': 'Clear All',
  '新建出口池': 'New Exit Pool',
  '新建代理链': 'New Proxy Chain',
  '出口池': 'Exit Pools',
  '代理链': 'Proxy Chains',
  '未分组': 'Ungrouped',
  '搜索': 'Search',
  '名称': 'Name',
  '端口': 'Port',
  '用户名': 'Username',
  '密码': 'Password',
  '本地文件': 'Local File',
  '扫码': 'Scan QR',
  '链接': 'Link',
  '协议地址': 'Share Links',
  '网页代理': 'Web Proxy',
  '端点': 'Endpoint',
  '局域网': 'LAN',
  '收藏': 'Favorites',
  '全部': 'All',
  '手动': 'Manual',
  '自动': 'Auto',
  '智能': 'Smart',
  '故障转移': 'Failover',
  '负载均衡': 'Load Balance',
  '未测速': 'Not tested',
  '超时': 'Timed out',
  '未连通': 'Unreachable',
  // Strategy
  '流分类': 'Flow Classes',
  '流行为': 'Flow Actions',
  '流策略': 'Flow Policies',
  '规则集': 'Rule Sets',
  '自定义规则': 'Custom Rules',
  '路由链': 'Routing Chain',
  '命中分析': 'Hit Analysis',
  '匹配模拟': 'Match Simulator',
  '策略模板': 'Templates',
  '场景模板': 'Scenes',
  '我的场景': 'My Scenes',
  '切换场景': 'Switch Scene',
  '当前方案': 'Current Profile',
  '流量走向': 'Traffic Flow',
  '策略顺序': 'Policy Order',
  '新建': 'New',
  '新建流策略': 'New Flow Policy',
  '暂无流策略': 'No flow policies',
  '拦截': 'Reject',
  '代理出口': 'Proxy Exit',
  '兜底': 'Fallback',
  '私有': 'Private',
  '广告拦截': 'Ad Blocking',
  '国内直连': 'China Direct',
  '局域网直连': 'LAN Direct',
  '极简': 'Minimal',
  '日常': 'Daily',
  '隐私': 'Privacy',
  '流媒体': 'Streaming',
  '工作': 'Work',
  '游戏': 'Gaming',
  '一键启用推荐': 'Enable Recommended',
  '规则集来源': 'Rule-set Source',
  '自定义添加': 'Custom',
  '全部更新规则集': 'Update All Rule Sets',
  // Insights
  '今日': 'Today',
  '近 7 天': '7 Days',
  '近 30 天': '30 Days',
  '决策分布': 'Decision Mix',
  '按策略流量': 'Traffic by Policy',
  '出口分布': 'Exit Mix',
  '热门目的地': 'Top Destinations',
  '最近连接': 'Recent Connections',
  '命中规则': 'Rule Hits',
  '目的地': 'Destinations',
  '连接详情': 'Connection Details',
  // Tools / diagnostics
  '链路追踪': 'Trace',
  '泄漏检测': 'Leak Check',
  '网络诊断': 'Diagnostics',
  '解锁检测': 'Unlock Check',
  '追踪': 'Trace',
  '检测中…': 'Checking…',
  '正常': 'OK',
  '注意': 'Warning',
  '异常': 'Error',
  '入站': 'Inbound',
  '出口': 'Exit',
  '路径': 'Path',
  '内核': 'Core',
  '引擎': 'Engine',
  '错误': 'Errors',
  '警告': 'Warnings',
  '调试': 'Debug',
  '信息': 'Info',
  '全部级别': 'All Levels',
  '全部时间': 'All Time',
  '连接事件': 'Connection Events',
  // Common actions
  '取消': 'Cancel',
  '保存': 'Save',
  '删除': 'Delete',
  '关闭': 'Close',
  '完成': 'Done',
  '返回': 'Back',
  '应用': 'Apply',
  '预览': 'Preview',
  '确认': 'Confirm',
  '开': 'On',
  '关': 'Off',
  '使用中': 'In use',
  '其他': 'Other',
  '未知出口': 'Unknown exit',
  '公网': 'Public',
  '任一命中': 'Any match',
  '全部命中': 'All match',
  '每天': 'Daily',
  '每周': 'Weekly',
  '现在': 'Now',
  '1 分钟': '1 min',
  '5 分钟': '5 min',
  '30 秒': '30 sec',
  '选择应用': 'Select Apps',
  'IP 检测': 'IP Check',
  '卡片库': 'Card Library',
  '模板': 'Templates',
  '诊断': 'Diagnostics',
  '探测域名': 'Probe Domain',
  '诊断结果': 'Results',
  '当前连接': 'Current Connection',
  '本机网卡': 'Network Interfaces',
  '参数设置 · 省电': 'Parameters · Power',
  '分应用与 Wi-Fi': 'Per-App & Wi-Fi',
  '防泄漏': 'Leak Guard',
  '更新': 'Updates',
  '订阅与关于': 'Subscriptions & About',
  '当前状态': 'Current Status',
  '我的规则': 'My Rules',
  '执行历史': 'History',
  '检测、解析、系统状态与偏好设置': 'Checks, DNS, system status & preferences',
  '省电、防泄漏与内核参数 · 连接中修改即时生效':
      'Power, leak guard & core parameters · applies live',
  '一键全面诊断：连接、DNS、出口、延迟、规则与泄漏':
      'One-tap check: connection, DNS, exit, latency, rules & leaks',
  '按 Wi-Fi、时间或充电状态自动连接 / 断开 / 切换方案':
      'Auto connect / disconnect / switch by Wi-Fi, time or charging',
  '流量、去向与连接记录': 'Traffic, routing & connection records',
  'Wi-Fi / 时间 / 充电自动切换': 'Auto-switch by Wi-Fi / time / charging',
  'SkyLane 本地优先，不需要注册账号': 'Local-first, no account needed',
};
