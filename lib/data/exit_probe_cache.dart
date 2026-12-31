/// 网络出口检测的保留缓存：解决「每次滑到出口卡都重新
/// 检测」。
///
/// 根因：首页是 ListView.builder 懒加载，出口卡滑出视口
/// 就被销毁、滑回来重新挂载，NetworkCard.initState 以前
/// 无条件发起检测。快照只存在卡片 State 里，销毁即丢。
///
/// 修法：快照放进程级缓存（本文件），按测量上下文
/// （连接状态/混合端口/探针可用/所选池）存。卡片挂载时
/// 先查缓存：保留时长内（设置 exitProbeRetentionMinutes：
/// 10 分钟/1 小时/6 小时/24 小时；0 = 手动刷新才测）直接
/// 显示缓存并标注更新时间，不发请求。以下情况才重测：
/// - 手动点刷新 / 重试；
/// - 用户在卡片里切换所选池；
/// - refreshKey 变化（内核选节点/策略绑定等变化，出口
///   IP 可能已变）——手动模式除外，用户明确选了手动就
///   只认手动刷新与切池，界面靠更新时间明示新旧；
/// - 连接状态/端口/探针可用变化（上下文不同，旧快照
///   绝不挂到新上下文名下）；
/// - 超过保留时长。
library;

import 'network_info.dart';

class ExitProbeCacheEntry {
  const ExitProbeCacheEntry({
    required this.context,
    required this.refreshKey,
    required this.snapshot,
    required this.selectedKey,
  });

  /// 测量上下文（NetworkCard._contextOf 同口径）。
  final String context;

  /// 检测时的 refreshKey；变化意味着出口可能已变。
  final String refreshKey;
  final NetworkSnapshot snapshot;

  /// 检测时所选池的 key，滑回来恢复选择。
  final String? selectedKey;
}

/// 保留时长（分钟）由 AppController 从设置同步进来，
/// 避免卡片为了读一个设置去依赖整个 controller。
class ExitProbeRetention {
  ExitProbeRetention._();

  /// 0 = 手动刷新才测；默认 60（推荐）。
  static int minutes = 60;

  static bool get manualOnly => minutes <= 0;

  static String label(int value, {bool english = false}) => switch (value) {
        0 => english ? 'Manual refresh only' : '手动刷新才测',
        10 => english ? '10 minutes' : '10 分钟',
        60 => english ? '1 hour' : '1 小时',
        360 => english ? '6 hours' : '6 小时',
        1440 => english ? '24 hours' : '24 小时',
        _ => english ? '$value minutes' : '$value 分钟',
      };
}

/// 进程级出口快照缓存（只留最近一份：上下文变了旧的
/// 就没意义，留多份反而容易把旧池结果挂错名）。
class ExitProbeSnapshotCache {
  ExitProbeSnapshotCache._();

  static ExitProbeCacheEntry? _entry;

  static void store(ExitProbeCacheEntry entry) => _entry = entry;

  /// 上次检测所选池（滑回卡片时恢复选择；池已不存在时
  /// 卡片自己回退默认出口）。
  static String? get peekSelectedKey => _entry?.selectedKey;

  static void clear() => _entry = null;

  /// 当前上下文可直接显示的缓存；不可用返回 null（调用方
  /// 发起检测）。[now] 可注入便于测试。
  static ExitProbeCacheEntry? usable({
    required String context,
    required String refreshKey,
    DateTime? now,
  }) {
    final ExitProbeCacheEntry? entry = _entry;
    if (entry == null || entry.context != context) return null;
    if (entry.snapshot.exit == null && entry.snapshot.error != null) {
      // 失败快照不保留：滑回来应重试，而不是把失败挂
      // 一整个保留时长。
      return null;
    }
    if (ExitProbeRetention.manualOnly) return entry;
    if (entry.refreshKey != refreshKey) return null;
    final DateTime? at = entry.snapshot.fetchedAt;
    if (at == null) return null;
    final Duration age = (now ?? DateTime.now()).difference(at);
    if (age.isNegative) return entry;
    return age <= Duration(minutes: ExitProbeRetention.minutes) ? entry : null;
  }
}
