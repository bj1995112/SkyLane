/// 测速与省电预设：把散在参数设置（省电 7 项）与内核组
/// （urltest 间隔 / 容差 / Unified delay 3 项）的十个单项收敛成
/// 三档一键预设（省电 / 均衡 / 灵敏），高级折叠里仍可逐项微调。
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

  /// 灵敏：四套测速调度都加密，Unified delay 开，容差 0 追最低延迟。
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
