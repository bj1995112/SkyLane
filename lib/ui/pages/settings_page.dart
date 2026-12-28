import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

import '../../app/app_config.dart';
import '../../app/app_theme.dart';
import '../../app/engine_controller.dart';
import '../../app/l10n.dart';
import '../../core/models.dart';
import '../../data/app_controller.dart';
import '../../data/app_store.dart';
import '../../data/update_service.dart';
import '../../platform/device_state.dart';
import '../../platform/kernel_channel.dart';
import '../widgets/app_picker_sheet.dart';
import '../widgets/common_widgets.dart';
import '../widgets/log_center.dart';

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

/// Small group heading above a [SkyGroupCard].
class SkyGroupTitle extends StatelessWidget {
  const SkyGroupTitle(this.title, {super.key});

  final String title;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.xs,
        AppSpacing.cardGap,
        AppSpacing.xs,
        AppSpacing.sm,
      ),
      child: Text(
        context.tr(title),
        style: AppText.of(context).caption().copyWith(
              fontSize: AppType.bodyCompact,
              fontWeight: FontWeight.w700,
              letterSpacing: 0.4,
            ),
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
    final Widget row = Padding(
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
                  Text(
                    context.tr(subtitle!),
                    style: AppText.of(context)
                        .bodySmall()
                        .copyWith(fontSize: AppType.bodyCompact, height: 1.35),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                ],
              ],
            ),
          ),
          if (trailing != null) ...<Widget>[
            const SizedBox(width: AppSpacing.sm),
            trailing!,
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
    );
    if (onTap == null) return row;
    return Material(
      type: MaterialType.transparency,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(AppRadius.innerCard),
        child: row,
      ),
    );
  }
}

/// iOS-style switch: white thumb on both states, indigo track when
/// on, muted track with a hairline outline when off. (The theme's
/// default off-thumb is brown-grey, which reads as a dirty knob.)
Widget skyIosSwitch(
  BuildContext context, {
  required bool value,
  required ValueChanged<bool>? onChanged,
}) {
  return Switch(
    value: value,
    onChanged: onChanged,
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
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    return SkyRow(
      icon: icon,
      color: color,
      title: title,
      subtitle: subtitle,
      trailing: skyIosSwitch(context, value: value, onChanged: onChanged),
    );
  }
}

/// Row with a trailing dropdown. [options] are (value, label) pairs;
/// a [value] outside the list falls back to the first option so the
/// dropdown never asserts on stale persisted data.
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
  final ValueChanged<String> onChanged;

  @override
  Widget build(BuildContext context) {
    final String effective = options.any(((String, String) o) => o.$1 == value)
        ? value
        : options.first.$1;
    return SkyRow(
      icon: icon,
      color: color,
      title: title,
      subtitle: subtitle,
      trailing: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 118),
        child: DropdownButtonHideUnderline(
          child: DropdownButton<String>(
            value: effective,
            alignment: Alignment.centerRight,
            isDense: true,
            isExpanded: true,
            borderRadius: BorderRadius.circular(AppRadius.md),
            dropdownColor: context.palette.surface,
            style: AppText.of(context).bodySmall(
              context.palette.textPrimary,
            ),
            icon: Icon(
              Icons.unfold_more,
              size: 18,
              color: context.palette.textMuted,
            ),
            items: options
                .map(
                  ((String, String) o) => DropdownMenuItem<String>(
                    value: o.$1,
                    alignment: Alignment.centerRight,
                    child:
                        Text(context.tr(o.$2), overflow: TextOverflow.ellipsis),
                  ),
                )
                .toList(),
            onChanged: (String? v) {
              if (v != null) onChanged(v);
            },
          ),
        ),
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

/// Opens the settings drawer (the tools tab entry point).
Future<void> showSettingsDrawer(
  BuildContext context, {
  required EngineController engine,
  required AppController controller,
}) {
  return showSkyDrawer(
    context,
    title: '设置',
    subtitle: '省电、防泄漏与内核参数 · 连接中修改即时生效',
    child: _SettingsContent(engine: engine, controller: controller),
  );
}

/// Full-page variant kept for any non-drawer entry; same content.
class SettingsPage extends StatelessWidget {
  const SettingsPage({
    super.key,
    required this.engine,
    required this.controller,
  });

  final EngineController engine;
  final AppController controller;

  @override
  Widget build(BuildContext context) {
    return ListView(
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.page,
        AppSpacing.page,
        AppSpacing.page,
        AppSpacing.pageBottom,
      ),
      children: <Widget>[
        const PageHeader(
          number: '05',
          title: '设置',
          subtitle: '省电、防泄漏与内核参数 · 连接中修改即时生效',
        ),
        _SettingsContent(engine: engine, controller: controller),
      ],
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

class _SettingsContentState extends State<_SettingsContent> {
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
  late final TextEditingController _ecsController =
      TextEditingController(text: _settings.dnsEcsSubnet);
  late final TextEditingController _dnsTimeoutController =
      TextEditingController(text: '${_settings.dnsQueryTimeoutSeconds}');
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

  bool _checkingUpdate = false;
  String? _latestReleaseUrl;
  UpdateInfo? _availableUpdate;
  bool _downloadingUpdate = false;
  double? _downloadFraction;
  String? _lanAddress;
  DeviceState? _deviceState;

  @override
  void initState() {
    super.initState();
    _engine.addListener(_onChanged);
    _controller.addListener(_onChanged);
    _loadLanAddress();
    _loadDeviceState();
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

  @override
  void dispose() {
    _engine.removeListener(_onChanged);
    _controller.removeListener(_onChanged);
    _mtuController.dispose();
    _mixedPortController.dispose();
    _lanPortController.dispose();
    _lanUserController.dispose();
    _lanPasswordController.dispose();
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

  void _saveLan({
    bool? enabled,
    bool? authEnabled,
  }) {
    final int port =
        int.tryParse(_lanPortController.text.trim()) ?? _settings.lanPort;
    _controller.setLanShare(
      enabled: enabled ?? _settings.lanShareEnabled,
      port: port.clamp(1, 65535).toInt(),
      authEnabled: authEnabled ?? _settings.lanAuthEnabled,
      username: _lanUserController.text.trim(),
      password: _lanPasswordController.text,
    );
    if (mounted) setState(() {});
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
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        _powerGroup(),
        _connectionGroup(),
        _perAppGroup(),
        _tunGroup(),
        _leakGroup(),
        _coreGroup(),
        _kernelAdvancedGroup(),
        _logGroup(),
        _tlsGroup(),
        _updateGroup(),
        _aboutGroup(),
      ],
    );
  }

  // -- 参数设置：省电 ------------------------------------------------------
  // 分段选项形态借鉴参考图，文案与实现自写；每项都真消费
  // （引擎定时测速 / 流量节流 / 首页动画 / 内核日志级别），
  // 推荐值在选项上标注「推荐」。

  Widget _chipRow({
    required String title,
    required String subtitle,
    required List<(String, String)> options,
    required String value,
    required String recommended,
    required ValueChanged<String> onChanged,
  }) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: AppSpacing.md),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Text(title,
              style: AppText.of(context)
                  .body()
                  .copyWith(fontWeight: FontWeight.w600)),
          const SizedBox(height: AppSpacing.s1),
          Text(subtitle,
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
                  label: Text(v == recommended ? '$label · 推荐' : label),
                  selected: value == v,
                  onSelected: (_) => onChanged(v),
                ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _powerGroup() {
    final AppSettings st = _settings;
    final bool verboseLog = st.verboseCoreLogs;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        const SkyGroupTitle('参数设置 · 省电'),
        SkyGroupCard(
          children: <Widget>[
            _chipRow(
              title: '当前出口测速',
              subtitle: '「打开时」只在连接后、切换出口和回到 App 时测；'
                  '定时测能更快看到延迟变化，但会反复唤醒网络',
              options: const <(String, String)>[
                ('onOpen', '打开时'),
                ('30', '30 秒'),
                ('60', '1 分钟'),
                ('300', '5 分钟'),
              ],
              value: st.exitProbeTiming,
              recommended: 'onOpen',
              onChanged: (String v) =>
                  _save((AppSettings s) => s.exitProbeTiming = v),
            ),
            _chipRow(
              title: '全部节点测速',
              subtitle: '「手动」只在你点测速时测全部节点；节点越多，'
                  '定时测越费电',
              options: const <(String, String)>[
                ('0', '手动'),
                ('15', '15 分钟'),
                ('30', '30 分钟'),
                ('60', '1 小时'),
              ],
              value: '${st.allNodesProbeIntervalMinutes}',
              recommended: '0',
              onChanged: (String v) => _save((AppSettings s) =>
                  s.allNodesProbeIntervalMinutes = int.parse(v)),
            ),
            _chipRow(
              title: '故障切换检查',
              subtitle: '故障转移和负载均衡组多久检查一次节点（写入内核配置，'
                  '连接中热重载）；间隔越短切换越快、越费电',
              options: const <(String, String)>[
                ('30', '30 秒'),
                ('60', '1 分钟'),
                ('120', '2 分钟'),
                ('300', '5 分钟'),
              ],
              value: '${st.failoverCheckIntervalSeconds}',
              recommended: '120',
              onChanged: (String v) => _save((AppSettings s) =>
                  s.failoverCheckIntervalSeconds = int.parse(v)),
            ),
            _chipRow(
              title: '流量刷新',
              subtitle: 'App 打开时，网速和连接列表多久刷新一次（总量始终累计）',
              options: const <(String, String)>[
                ('1', '1 秒'),
                ('2', '2 秒'),
                ('5', '5 秒'),
                ('10', '10 秒'),
              ],
              value: '${st.trafficRefreshSeconds}',
              recommended: '2',
              onChanged: (String v) => _save(
                  (AppSettings s) => s.trafficRefreshSeconds = int.parse(v)),
            ),
            _chipRow(
              title: '后台流量统计',
              subtitle: 'App 在后台多久采样统计一次；间隔越长越省电，'
                  '「停止」回前台后按内核计数追平总量',
              options: const <(String, String)>[
                ('0', '停止'),
                ('60', '1 分钟'),
                ('300', '5 分钟'),
              ],
              value: '${st.backgroundTrafficStatsSeconds}',
              recommended: '60',
              onChanged: (String v) => _save((AppSettings s) =>
                  s.backgroundTrafficStatsSeconds = int.parse(v)),
            ),
            _chipRow(
              title: '首页动画',
              subtitle: '连接后的光环动画，默认一直播放；几秒后停止更省电',
              options: const <(String, String)>[
                ('always', '一直播放'),
                ('stopAfter', '几秒后停止'),
              ],
              value: st.homeAnimation,
              recommended: 'always',
              onChanged: (String v) =>
                  _save((AppSettings s) => s.homeAnimation = v),
            ),
            _chipRow(
              title: '内核日志',
              subtitle: '「详细」会记录每条连接，只建议排查问题时打开（热重载）',
              options: const <(String, String)>[
                ('warn', '仅警告'),
                ('verbose', '详细'),
              ],
              value: verboseLog ? 'verbose' : 'warn',
              recommended: 'warn',
              onChanged: (String v) {
                _save((AppSettings s) => s.verboseCoreLogs = v == 'verbose');
                _applyProfile(_profile.copyWith(
                    logLevel: v == 'verbose' ? 'debug' : 'warn'));
              },
            ),
          ],
        ),
      ],
    );
  }

  // -- 连接 ------------------------------------------------------------

  Widget _connectionGroup() {
    final bool lan = _settings.lanShareEnabled;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        const SkyGroupTitle('连接'),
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
              title: 'Kill switch',
              subtitle: '严格路由防泄漏 · 进程被杀时靠系统始终开启 VPN 阻断',
              value: _settings.killSwitchEnabled,
              onChanged: (bool v) =>
                  _save((AppSettings s) => s.killSwitchEnabled = v),
            ),
            SkySwitchRow(
              icon: Icons.lan_outlined,
              color: AppColors.catBlue,
              title: '允许局域网连接',
              subtitle: _lanAddress == null
                  ? '同网设备经本机端口上网 · 热重载'
                  : '同网设备连 $_lanAddress:${_settings.lanPort} 上网',
              value: lan,
              onChanged: (bool v) => _saveLan(enabled: v),
            ),
            if (lan) ...<Widget>[
              _numberRow(
                icon: Icons.settings_ethernet,
                color: AppColors.catBlue,
                title: '局域网端口',
                subtitle: '局域网 mixed 入站端口 · 热重载',
                controller: _lanPortController,
                onApply: () {
                  _saveLan();
                  showSkySnackBar(context, '局域网端口已保存');
                },
              ),
              SkySwitchRow(
                icon: Icons.lock_outline,
                color: AppColors.catSlate,
                title: '连接认证',
                subtitle: '要求局域网设备提供用户名与密码',
                value: _settings.lanAuthEnabled,
                onChanged: (bool v) => _saveLan(authEnabled: v),
              ),
              if (_settings.lanAuthEnabled) ...<Widget>[
                _textRow(
                  icon: Icons.person_outline,
                  color: AppColors.catSlate,
                  title: '用户名',
                  controller: _lanUserController,
                  onApply: () {
                    _saveLan();
                    showSkySnackBar(context, '局域网用户名已保存');
                  },
                ),
                _textRow(
                  icon: Icons.password_outlined,
                  color: AppColors.catSlate,
                  title: '密码',
                  controller: _lanPasswordController,
                  obscure: true,
                  onApply: () {
                    _saveLan();
                    showSkySnackBar(context, '局域网密码已保存');
                  },
                ),
              ],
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
      'include' => count == 0 ? '仅所选应用进隧道（未选=全部）' : '仅 $count 个应用进隧道',
      'exclude' => count == 0 ? '所选应用绕过隧道（未选=全部进）' : '$count 个应用绕过隧道',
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
        const SkyGroupTitle('分应用与 Wi-Fi'),
        SkyGroupCard(
          children: <Widget>[
            SkyDropdownRow(
              icon: Icons.apps_outlined,
              color: AppColors.catViolet,
              title: '分应用代理',
              subtitle: modeLabel,
              options: const <(String, String)>[
                ('off', '关闭'),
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
                subtitle: count == 0 ? '尚未选择' : '已选 $count 个应用',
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
              icon: Icons.block_outlined,
              color: AppColors.catOrange,
              title: '应用排除',
              subtitle: mode == 'exclude' && count > 0
                  ? '$count 个应用不经过隧道（银行、支付等排斥 VPN 的应用）'
                  : '选中的应用不经过隧道，适合银行、支付等排斥 VPN 的应用',
              trailing: Text(
                mode == 'exclude' && count > 0 ? '$count 个' : '未设置',
                style: AppText.of(context).bodySmall(
                  context.palette.textSecondary,
                ),
              ),
              onTap: () async {
                final List<String>? picked = await showAppPickerSheet(
                  context,
                  initiallySelected: mode == 'exclude'
                      ? _settings.perAppPackages.toSet()
                      : <String>{},
                );
                if (picked == null || !mounted) return;
                _save((AppSettings s) {
                  s.perAppMode = picked.isEmpty ? 'off' : 'exclude';
                  s.perAppPackages
                    ..clear()
                    ..addAll(picked);
                });
                showSkySnackBar(
                  context,
                  picked.isEmpty
                      ? '应用排除已清空'
                      : '已排除 ${picked.length} 个应用，运行中将热重载',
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
        const SkyGroupTitle('TUN'),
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
              subtitle: 'HTTP/SOCKS5 端口',
              controller: _mixedPortController,
              onApply: () {
                final int? port =
                    int.tryParse(_mixedPortController.text.trim());
                if (port == null ||
                    !(port == 0 || (port >= 1024 && port <= 65535))) {
                  showSkySnackBar(context, '端口需为 0 或 1024–65535');
                  return;
                }
                _applyProfile(_profile.copyWith(mixedPort: port));
                showSkySnackBar(context, '混合入站端口已应用到当前方案');
              },
            ),
          ],
        ),
      ],
    );
  }

  // -- 泄漏防护 ----------------------------------------------------------

  Widget _leakGroup() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        const SkyGroupTitle('防泄漏'),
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
            SkySwitchRow(
              icon: Icons.language_outlined,
              color: AppColors.catBlue,
              title: '接管 IPv6',
              subtitle: '让 IPv6 流量也经过隧道，避免暴露真实地址；'
                  '有些节点不支持 IPv6，打开后若网页打不开或变慢，请换节点或关闭',
              value: _settings.ipv6LeakProtection,
              onChanged: (bool v) =>
                  _save((AppSettings s) => s.ipv6LeakProtection = v),
            ),
            SkySwitchRow(
              icon: Icons.videocam_outlined,
              color: AppColors.catPink,
              title: '严格防泄漏',
              subtitle: '拦截常用的 WebRTC 探测端口，可能影响网页语音和视频通话',
              value: _settings.webrtcLeakProtection,
              onChanged: (bool v) =>
                  _save((AppSettings s) => s.webrtcLeakProtection = v),
            ),
          ],
        ),
      ],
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
        const SkyGroupTitle('内核'),
        SkyGroupCard(
          children: <Widget>[
            SkyRow(
              icon: Icons.memory_outlined,
              color: AppColors.catViolet,
              title: 'sing-box 内核',
              subtitle: _engine.kernelVersion == null
                  ? '状态 $stateLabel · 当前构建未集成内核'
                  : '状态 $stateLabel · 版本 ${_engine.kernelVersion}',
              trailing: Text(
                stateLabel,
                style: AppText.of(context).bodySmall(
                  _engine.connected
                      ? AppColors.success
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
            SkySwitchRow(
              icon: Icons.timer_outlined,
              color: AppColors.catTeal,
              title: 'Unified delay',
              subtitle: '测速跑两轮经代理 urltest，取第二轮统一口径',
              value: _settings.unifiedDelayEnabled,
              onChanged: (bool v) =>
                  _save((AppSettings s) => s.unifiedDelayEnabled = v),
            ),
            SkyRow(
              icon: Icons.speed_outlined,
              color: AppColors.catBlue,
              title: 'urltest 测试间隔',
              subtitle: '自动选优（流媒体/兜底）重新测速排名的周期 · '
                  '推荐 15 分钟 · 热重载',
              trailing: Row(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  IconButton(
                    tooltip: '减少',
                    onPressed: _settings.urltestIntervalMinutes <= 1
                        ? null
                        : () => _save((AppSettings s) =>
                            s.urltestIntervalMinutes =
                                (s.urltestIntervalMinutes - 1).clamp(1, 60)),
                    icon: const Icon(Icons.remove_circle_outline, size: 20),
                  ),
                  Text('${_settings.urltestIntervalMinutes} 分钟',
                      style: AppText.of(context).mono(size: 14)),
                  IconButton(
                    tooltip: '增加',
                    onPressed: _settings.urltestIntervalMinutes >= 60
                        ? null
                        : () => _save((AppSettings s) =>
                            s.urltestIntervalMinutes =
                                (s.urltestIntervalMinutes + 1).clamp(1, 60)),
                    icon: const Icon(Icons.add_circle_outline, size: 20),
                  ),
                ],
              ),
            ),
            _chipRow(
              title: 'urltest 切换容差',
              subtitle: '候选出口比当前出口快过容差才切换；容差越大出口越稳定'
                  '（不频繁跳节点），越小越追求最低延迟',
              options: const <(String, String)>[
                ('0', '敏感'),
                ('50', '50ms'),
                ('100', '100ms'),
                ('200', '200ms'),
              ],
              value: '${_settings.urltestToleranceMs}',
              recommended: '50',
              onChanged: (String v) =>
                  _save((AppSettings s) => s.urltestToleranceMs = int.parse(v)),
            ),
          ],
        ),
      ],
    );
  }

  // -- 内核高级特性 ------------------------------------------------------
  // sing-box 1.15 官方字段逐项对应（docs/kernel-features.md）；
  // 全部经 CompileOptions 编译消费，连接中修改热重载。

  Widget _kernelAdvancedGroup() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        const SkyGroupTitle('内核高级'),
        SkyGroupCard(
          children: <Widget>[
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
              onChanged: (bool v) =>
                  _save((AppSettings s) => s.dnsOptimisticCache = v),
            ),
            SkySwitchRow(
              icon: Icons.block_outlined,
              color: AppColors.catOrange,
              title: '禁用 DNS 缓存',
              subtitle: '每次查询都走上游（disable_cache）· 热重载',
              value: _settings.dnsDisableCache,
              onChanged: (bool v) =>
                  _save((AppSettings s) => s.dnsDisableCache = v),
            ),
            SkySwitchRow(
              icon: Icons.hourglass_disabled_outlined,
              color: AppColors.catOrange,
              title: 'DNS 缓存不过期',
              subtitle: 'disable_expire · 热重载',
              value: _settings.dnsDisableExpire,
              onChanged: (bool v) =>
                  _save((AppSettings s) => s.dnsDisableExpire = v),
            ),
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
              icon: Icons.storage_outlined,
              color: AppColors.catBlue,
              title: '缓存 DNS 答案',
              subtitle: 'store_dns 跨重启保留 DNS 缓存 · 热重载',
              value: _settings.cacheStoreDns,
              onChanged: (bool v) =>
                  _save((AppSettings s) => s.cacheStoreDns = v),
            ),
            SkySwitchRow(
              icon: Icons.api_outlined,
              color: AppColors.catViolet,
              title: 'Clash API 兼容',
              subtitle: '本机 127.0.0.1 REST 接口供外部面板 · 需内核含 clash_api · 热重载',
              value: _settings.clashApiEnabled,
              onChanged: (bool v) =>
                  _save((AppSettings s) => s.clashApiEnabled = v),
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
            _chipRow(
              title: 'DNS 缓存容量',
              subtitle: 'cache_capacity · 小于 1024 内核忽略',
              options: const <(String, String)>[
                ('0', '默认'),
                ('1024', '1024'),
                ('4096', '4096'),
                ('16384', '16384'),
              ],
              value: '${_settings.dnsCacheCapacity}',
              recommended: '0',
              onChanged: (String v) =>
                  _save((AppSettings s) => s.dnsCacheCapacity = int.parse(v)),
            ),
            _textRow(
              icon: Icons.travel_explore_outlined,
              color: AppColors.catTeal,
              title: 'ECS 子网（client_subnet）',
              controller: _ecsController,
              onApply: () => _save((AppSettings s) =>
                  s.dnsEcsSubnet = _ecsController.text.trim()),
            ),
            _numberRow(
              icon: Icons.timer_outlined,
              color: AppColors.catTeal,
              title: 'DNS 查询超时（秒）',
              subtitle: 'dns.timeout · 0 为官方默认 10 秒 · 热重载',
              controller: _dnsTimeoutController,
              onApply: () => _save((AppSettings s) => s.dnsQueryTimeoutSeconds =
                  int.tryParse(_dnsTimeoutController.text.trim()) ?? 0),
            ),
            _numberRow(
              icon: Icons.speed_outlined,
              color: AppColors.catIndigo,
              title: 'Brutal 上行带宽 Mbps',
              subtitle: '多路复用 TCP Brutal 声明带宽 · 0 关闭 · 非硬限速',
              controller: _brutalUpController,
              onApply: () => _save((AppSettings s) => s.brutalUpMbps =
                  int.tryParse(_brutalUpController.text.trim()) ?? 0),
            ),
            _numberRow(
              icon: Icons.speed_outlined,
              color: AppColors.catIndigo,
              title: 'Brutal 下行带宽 Mbps',
              subtitle: '同上 · 热重载',
              controller: _brutalDownController,
              onApply: () => _save((AppSettings s) => s.brutalDownMbps =
                  int.tryParse(_brutalDownController.text.trim()) ?? 0),
            ),
            _numberRow(
              icon: Icons.link_outlined,
              color: AppColors.catSlate,
              title: '拨号连接超时（秒）',
              subtitle: 'connect_timeout · 0 为官方默认 · 热重载',
              controller: _connectTimeoutController,
              onApply: () => _save((AppSettings s) => s.connectTimeoutSeconds =
                  int.tryParse(_connectTimeoutController.text.trim()) ?? 0),
            ),
            _numberRow(
              icon: Icons.radar_outlined,
              color: AppColors.catOrange,
              title: '嗅探超时（毫秒）',
              subtitle: 'sniff timeout · 0 为官方默认 300ms · 热重载',
              controller: _sniffTimeoutController,
              onApply: () => _save((AppSettings s) => s.sniffTimeoutMs =
                  int.tryParse(_sniffTimeoutController.text.trim()) ?? 0),
            ),
            _numberRow(
              icon: Icons.api_outlined,
              color: AppColors.catViolet,
              title: 'Clash API 端口',
              subtitle: '仅监听 127.0.0.1 · 热重载',
              controller: _clashPortController,
              onApply: () => _save((AppSettings s) => s.clashApiPort =
                  (int.tryParse(_clashPortController.text.trim()) ?? 9090)
                      .clamp(1, 65535)),
            ),
            _textRow(
              icon: Icons.key_outlined,
              color: AppColors.catViolet,
              title: 'Clash API 密钥',
              controller: _clashSecretController,
              obscure: true,
              onApply: () => _save((AppSettings s) =>
                  s.clashApiSecret = _clashSecretController.text),
            ),
            _numberRow(
              icon: Icons.input_outlined,
              color: AppColors.catBlue,
              title: 'SOCKS 入站端口',
              subtitle: '额外本机 SOCKS 入站 · 0 关闭 · 热重载',
              controller: _socksPortController,
              onApply: () => _save((AppSettings s) => s.socksInboundPort =
                  int.tryParse(_socksPortController.text.trim()) ?? 0),
            ),
            _numberRow(
              icon: Icons.input_outlined,
              color: AppColors.catBlue,
              title: 'HTTP 入站端口',
              subtitle: '额外本机 HTTP 入站 · 0 关闭 · 热重载',
              controller: _httpPortController,
              onApply: () => _save((AppSettings s) => s.httpInboundPort =
                  int.tryParse(_httpPortController.text.trim()) ?? 0),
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
        const SkyGroupTitle('日志'),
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
        const SkyGroupTitle('TLS'),
        SkyGroupCard(
          children: <Widget>[
            SkySwitchRow(
              icon: Icons.verified_user_outlined,
              color: AppColors.catOrange,
              title: '跳过证书验证',
              subtitle: '全局默认 · 节点显式设置优先 · 热重载',
              value: _settings.tlsSkipVerify,
              onChanged: (bool v) =>
                  _save((AppSettings s) => s.tlsSkipVerify = v),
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
        const SkyGroupTitle('更新'),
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
                        ' · 下载后打开系统安装器',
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
        const SkyGroupTitle('订阅与关于'),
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
                _engine.kernelVersion ?? '内核未集成',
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

  Widget _numberRow({
    required IconData icon,
    required Color color,
    required String title,
    required String subtitle,
    required TextEditingController controller,
    required VoidCallback onApply,
  }) {
    return SkyRow(
      icon: icon,
      color: color,
      title: title,
      subtitle: subtitle,
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          SizedBox(
            width: 84,
            child: TextField(
              controller: controller,
              keyboardType: TextInputType.number,
              textAlign: TextAlign.right,
              style: AppText.of(context).mono(size: 14),
              decoration: skyOutlineInputDecoration(
                context,
                fill: context.palette.background,
                radius: 12,
                dense: true,
              ),
              onSubmitted: (_) => onApply(),
            ),
          ),
          IconButton(
            tooltip: '保存',
            onPressed: onApply,
            icon: Icon(Icons.check_circle_outline,
                size: 20, color: context.palette.primarySolid),
          ),
        ],
      ),
    );
  }

  Widget _textRow({
    required IconData icon,
    required Color color,
    required String title,
    required TextEditingController controller,
    required VoidCallback onApply,
    bool obscure = false,
  }) {
    return SkyRow(
      icon: icon,
      color: color,
      title: title,
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          SizedBox(
            width: 128,
            child: TextField(
              controller: controller,
              obscureText: obscure,
              textAlign: TextAlign.right,
              style: AppText.of(context).body(),
              decoration: skyOutlineInputDecoration(
                context,
                fill: context.palette.background,
                radius: 12,
                dense: true,
              ),
              onSubmitted: (_) => onApply(),
            ),
          ),
          IconButton(
            tooltip: '保存',
            onPressed: onApply,
            icon: Icon(Icons.check_circle_outline,
                size: 20, color: context.palette.primarySolid),
          ),
        ],
      ),
    );
  }
}
