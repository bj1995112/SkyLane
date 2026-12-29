/// 测速与省电预设：十个单项全部保留，三档一键预设
/// （省电 / 均衡 / 灵敏），高级折叠里仍可逐项微调。
///
/// 十项的逻辑关系（不再互相叠加，见 engine_controller 的
/// 测速账本 `_lastPoolProbeAt`）：
///  - 内核周期是主时钟：urltest 间隔管自动池（智能取一半），
///    故障切换检查管故障转移 / 负载均衡池，容差决定换不换；
///  - 当前出口定时只管兜底池、全部节点定时只补到期池，
///    两者都是到期检查：池刚被任一调度（含内核周期报告、
///    手动测速）测过，在各自间隔内就跳过；
///  - 手动测速点哪测哪、立即测，并重置各自动调度的计时；
///  - Unified delay 只加在手动 / 全部节点定时的扫测上；
///  - 流量刷新 / 后台统计 / 首页动画 / 内核日志是省电显示项，
///    不触发测速。
///
/// 预设不新增持久化字段：当前档位由十个单项的实际取值派生
/// （与某档完全一致 = 该档，否则 = 自定义），所以旧版本状态文件
/// 直接兼容——默认值恰好就是「均衡」档，老用户升级后显示均衡，
/// 以前手动调过任一项的显示自定义，单项取值本身一个不动。
library;

import 'app_store.dart';

/// 测速与省电档位。[custom] 不是可套用的预设，只是派生结果：
/// 单项取值与三档都不完全一致（高级里微调过）。
enum ProbePreset {
  /// 省电：测速尽量少跑、刷新放慢、动画停、后台停采样。
  powerSaver,

  /// 均衡（推荐）：与历史默认值一致的日常档。
  balanced,

  /// 灵敏：各间隔加密（到期检查互相让路，不叠加），容差 0。
  sensitive,

  /// 自定义：高级单项微调后的派生状态，不可直接套用。
  custom,
}

/// 一档预设覆盖的十个单项取值（省电 7 + urltest 3）。
class ProbePresetValues {
  const ProbePresetValues({
    required this.exitProbeTiming,
    required this.allNodesProbeIntervalMinutes,
    required this.failoverCheckIntervalSeconds,
    required this.trafficRefreshSeconds,
    required this.backgroundTrafficStatsSeconds,
    required this.homeAnimation,
    required this.verboseCoreLogs,
    required this.unifiedDelayEnabled,
    required this.urltestIntervalMinutes,
    required this.urltestToleranceMs,
  });

  /// 当前出口测速：`onOpen` 或定时间隔秒数字符串。
  final String exitProbeTiming;

  /// 全部节点测速间隔（分钟），0 = 手动。
  final int allNodesProbeIntervalMinutes;

  /// 故障转移 / 负载均衡组检查间隔（秒，编译进内核）。
  final int failoverCheckIntervalSeconds;

  /// 前台流量刷新节流（秒）。
  final int trafficRefreshSeconds;

  /// 后台流量采样间隔（秒），0 = 停止采样。
  final int backgroundTrafficStatsSeconds;

  /// 首页动画：`always` / `stopAfter`。
  final String homeAnimation;

  /// 内核详细日志；三档都关（排查问题时在高级里单开，随即变自定义）。
  final bool verboseCoreLogs;

  /// Unified delay：测速跑两轮取第二轮统一口径。
  final bool unifiedDelayEnabled;

  /// 自动 / 智能 urltest 重测间隔（分钟，智能实际取一半，见 compiler）。
  final int urltestIntervalMinutes;

  /// 自动 urltest 切换容差（ms，智能实际至少 100，见 compiler）。
  final int urltestToleranceMs;

  /// [s] 的十个单项是否与本档完全一致。
  bool matches(AppSettings s) =>
      s.exitProbeTiming == exitProbeTiming &&
      s.allNodesProbeIntervalMinutes == allNodesProbeIntervalMinutes &&
      s.failoverCheckIntervalSeconds == failoverCheckIntervalSeconds &&
      s.trafficRefreshSeconds == trafficRefreshSeconds &&
      s.backgroundTrafficStatsSeconds == backgroundTrafficStatsSeconds &&
      s.homeAnimation == homeAnimation &&
      s.verboseCoreLogs == verboseCoreLogs &&
      s.unifiedDelayEnabled == unifiedDelayEnabled &&
      s.urltestIntervalMinutes == urltestIntervalMinutes &&
      s.urltestToleranceMs == urltestToleranceMs;

  /// 把本档十个单项写进 [s]（不落盘，调用方走 updateSettings）。
  void applyTo(AppSettings s) {
    s.exitProbeTiming = exitProbeTiming;
    s.allNodesProbeIntervalMinutes = allNodesProbeIntervalMinutes;
    s.failoverCheckIntervalSeconds = failoverCheckIntervalSeconds;
    s.trafficRefreshSeconds = trafficRefreshSeconds;
    s.backgroundTrafficStatsSeconds = backgroundTrafficStatsSeconds;
    s.homeAnimation = homeAnimation;
    s.verboseCoreLogs = verboseCoreLogs;
    s.unifiedDelayEnabled = unifiedDelayEnabled;
    s.urltestIntervalMinutes = urltestIntervalMinutes;
    s.urltestToleranceMs = urltestToleranceMs;
  }
}

/// 三档预设的取值表。均衡 = [AppSettings] 历史默认值，改这里
/// 必须同步想清楚老用户派生档位的变化。
const Map<ProbePreset, ProbePresetValues> probePresetValues =
    <ProbePreset, ProbePresetValues>{
  ProbePreset.powerSaver: ProbePresetValues(
    exitProbeTiming: 'onOpen',
    allNodesProbeIntervalMinutes: 0,
    failoverCheckIntervalSeconds: 300,
    trafficRefreshSeconds: 10,
    backgroundTrafficStatsSeconds: 0,
    homeAnimation: 'stopAfter',
    verboseCoreLogs: false,
    unifiedDelayEnabled: false,
    urltestIntervalMinutes: 30,
    urltestToleranceMs: 100,
  ),
  ProbePreset.balanced: ProbePresetValues(
    exitProbeTiming: 'onOpen',
    allNodesProbeIntervalMinutes: 0,
    failoverCheckIntervalSeconds: 120,
    trafficRefreshSeconds: 2,
    backgroundTrafficStatsSeconds: 60,
    homeAnimation: 'always',
    verboseCoreLogs: false,
    unifiedDelayEnabled: false,
    urltestIntervalMinutes: 15,
    urltestToleranceMs: 50,
  ),
  ProbePreset.sensitive: ProbePresetValues(
    exitProbeTiming: '30',
    allNodesProbeIntervalMinutes: 15,
    failoverCheckIntervalSeconds: 30,
    trafficRefreshSeconds: 1,
    backgroundTrafficStatsSeconds: 60,
    homeAnimation: 'always',
    verboseCoreLogs: false,
    unifiedDelayEnabled: true,
    urltestIntervalMinutes: 5,
    urltestToleranceMs: 0,
  ),
};

extension ProbePresetSettings on AppSettings {
  /// 当前派生档位：与某档十项全等 = 该档，否则 [ProbePreset.custom]。
  /// 高级里改动任一单项后自动变自定义，改回全等自动恢复该档。
  ProbePreset get probePreset {
    for (final MapEntry<ProbePreset, ProbePresetValues> entry
        in probePresetValues.entries) {
      if (entry.value.matches(this)) return entry.key;
    }
    return ProbePreset.custom;
  }

  /// 一键套用一档预设（十个单项一起写）。
  /// [ProbePreset.custom] 不是预设，套用它是 no-op。
  void applyProbePreset(ProbePreset preset) {
    probePresetValues[preset]?.applyTo(this);
  }
}
