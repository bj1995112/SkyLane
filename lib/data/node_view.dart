/// Adapters from core models to the UI view shapes in mock_data.dart.
/// Health metrics (latency/score/...) are unknown until the kernel
/// route measures them, so real nodes render with neutral zeros —
/// the tile already hides non-positive latency.
library;

import '../core/models.dart';
import '../ui/mock_data.dart';
import 'app_store.dart';

const Map<String, String> _regionNames = <String, String>{
  'HK': '中国香港',
  'TW': '中国台湾',
  'JP': '日本',
  'SG': '新加坡',
  'KR': '韩国',
  'US': '美国',
  'GB': '英国',
  'DE': '德国',
  'FR': '法国',
  'NL': '荷兰',
  'AU': '澳大利亚',
  'CA': '加拿大',
  'IN': '印度',
  'TH': '泰国',
  'VN': '越南',
  'MY': '马来西亚',
  'PH': '菲律宾',
  'ID': '印度尼西亚',
  'RU': '俄罗斯',
  'TR': '土耳其',
  'BR': '巴西',
  'AR': '阿根廷',
  'ZA': '南非',
  'AE': '阿联酋',
  'CH': '瑞士',
  'SE': '瑞典',
  'PL': '波兰',
  'IT': '意大利',
  'ES': '西班牙',
  'CN': '中国大陆',
};

String regionNameOf(String? code) =>
    code == null ? '其他' : (_regionNames[code] ?? code);

String protocolLabelOf(ProxyProtocol protocol) {
  return switch (protocol) {
    ProxyProtocol.shadowsocks => 'Shadowsocks',
    ProxyProtocol.vmess => 'VMess',
    ProxyProtocol.vless => 'VLESS',
    ProxyProtocol.trojan => 'Trojan',
    ProxyProtocol.hysteria2 => 'Hysteria2',
    ProxyProtocol.tuic => 'TUIC',
    ProxyProtocol.wireguard => 'WireGuard',
    ProxyProtocol.socks => 'SOCKS',
    ProxyProtocol.http => 'HTTP',
    ProxyProtocol.unknown => '未知',
  };
}

ExitNode exitNodeOf(ProxyNode node, {required String sourceName}) {
  final String code =
      (node.region == null || node.region!.isEmpty) ? '--' : node.region!;
  return ExitNode(
    id: node.id,
    name: node.name,
    regionCode: code,
    regionName: regionNameOf(node.region),
    city: regionNameOf(node.region),
    protocol: protocolLabelOf(node.protocol),
    latencyMs: 0,
    jitterMs: 0,
    lossPercent: 0,
    score: 0,
    loadPercent: 0,
    uptimePercent: 0,
    downloadMbps: 0,
    uploadMbps: 0,
    exitIp: node.server,
    sourceName: sourceName,
    tags: node.tags,
  );
}

String updatedLabelOf(DateTime? at) {
  if (at == null) return '未更新';
  final Duration diff = DateTime.now().difference(at);
  if (diff.inMinutes < 1) return '刚刚';
  if (diff.inMinutes < 60) return '${diff.inMinutes} 分钟前';
  if (diff.inHours < 24) return '${diff.inHours} 小时前';
  if (diff.inDays < 30) return '${diff.inDays} 天前';
  return '${at.year}-${at.month.toString().padLeft(2, '0')}-'
      '${at.day.toString().padLeft(2, '0')}';
}

SubscriptionSource subscriptionSourceOf(
  Subscription subscription,
  SubscriptionMeta meta,
) {
  const double gb = 1024 * 1024 * 1024;
  final DateTime? expires = meta.expiresAt;
  return SubscriptionSource(
    id: subscription.id,
    name: subscription.name,
    host: Uri.tryParse(subscription.url)?.host ?? subscription.url,
    nodeCount: subscription.nodes.length,
    usedGb: meta.usedBytes / gb,
    totalGb: meta.totalBytes / gb,
    updatedLabel: updatedLabelOf(subscription.lastUpdatedAt),
    healthy: meta.lastError == null,
    formatLabel: meta.formatLabel.isEmpty ? '待识别' : meta.formatLabel,
    containsStrategy: meta.containsStrategy,
    enabled: meta.enabled,
    expiresLabel: expires == null
        ? ''
        : '${expires.year}-${expires.month.toString().padLeft(2, '0')}-'
            '${expires.day.toString().padLeft(2, '0')} 到期',
    autoUpdateLabel: subscription.updateIntervalHours <= 0
        ? '不自动更新'
        : '每 ${subscription.updateIntervalHours} 小时',
  );
}
