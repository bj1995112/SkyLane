# 内核特性全用清单（sing-box 1.15.0-beta.7）

逐项对照官方文档（sing-box.sagernet.org）核对后实现；设置入口
「设置 → 内核高级」（DNS 相关项在统一的「DNS 设置」抽屉高级折叠里，
工具页/防泄漏/内核高级只留跳转入口），全部经 `CompileOptions`
编译消费、连接中热重载。
默认值与历史配置一致，不开不用。

## 已实现并真消费

| 特性 | 官方字段 | 说明 |
|---|---|---|
| DNS ECS | `dns.client_subnet`（1.9+） | IP/前缀校验，非法值丢弃；UI 警告会把网段发给 DNS 服务器、可能暴露大致位置 |
| DNS 缓存容量 | `dns.cache_capacity`（1.11+） | <1024 官方忽略，UI 只给有效档 |
| 禁用缓存/过期 | `dns.disable_cache` / `disable_expire` | 与 optimistic 冲突时禁用优先 |
| 乐观缓存 | `dns.optimistic`（1.14+） | 过期先返旧答案后台刷新 |
| DNS 超时 | `dns.timeout` + DNS rule `timeout`（1.14+） | 0 = 官方默认 10s；回退过滤 evaluate 探测单独封顶 2s，超时按境外走代理不卡解析 |
| 节点域名解析 | `route.default_domain_resolver` | 默认 `dns-local`；DNS 高级可选国内 DoH（默认关，开启有启动/污染风险，UI 已标注） |
| 私有后缀 | DNS rule `domain_suffix` | `.local/.lan/.home.arpa` 始终走 `dns-local`，不进 FakeIP/代理 DNS；IPv6 直连/拦截时 AAAA 不发 FakeIP（拦截显式拒绝） |
| 反向映射 | `dns.reverse_mapping` | IP 反查域名参与路由 |
| 缓存文件 | `experimental.cache_file.enabled/store_fakeip/store_dns` | store_dns 为 1.14+，替代已弃用 store_rdrc |
| Clash API | `experimental.clash_api.external_controller/secret/default_mode` | 默认关、仅 127.0.0.1；官方注明默认不含，需 `with_clash_api` 构建标签，缺失时内核拒启并走回滚提示 |
| 多路复用 | `multiplex.enabled/protocol/brutal` | ss/vmess/vless/trojan；协议 smux/yamux/h2mux（官方默认 h2mux） |
| TCP Brutal 带宽 | `multiplex.brutal.up_mbps/down_mbps` | 声明带宽的拥塞控制，**不是硬限速**；sing-box 无连接硬限速功能 |
| 拨号字段 | `tcp_fast_open` / `udp_fragment` / `connect_timeout` | AnyTLS 与 TFO 不兼容（官方），自动排除 |
| 网络策略 | `route.default_network_strategy` | default/hybrid/fallback |
| 嗅探超时 | sniff action `timeout` | 0 = 官方默认 300ms；1.15 sniff 无 override_destination |
| TLS 分片 | `tls.fragment` = `segment`/`disorder`/`record`（1.15） | 布尔值与 record_fragment 已弃用不用；REALITY 不分片 |
| 多入站 | 额外 `socks` / `http` loopback 入站 | 与 mixed/LAN 入站并存，端口冲突自动跳过 |
| AnyTLS | outbound `anytls`（password + 必需 TLS） | 分享链接/Clash/sing-box JSON 导入 |
| Hysteria v1 | outbound `hysteria`（auth_str/up_mbps/down_mbps/obfs） | 带宽官方必填，缺省 100 Mbps；`hysteria` 与 `hy2` 不再混同 |
| ShadowTLS | outbound `shadowtls` 作 detour 层 | Clash ss `plugin: shadow-tls` 转内层 ss detour shadowtls；它本身不是独立出口 |

此前已用：TUN/strict_route、规则集（含 http_client）、urltest/selector、
链式 detour、sniff/hijack-dns/reject 动作、FakeIP、uTLS/REALITY、
evaluate+match_response DNS 回退过滤、分应用、局域网共享、WireGuard endpoint。

## 明确不做（官方约束/无此功能）

- **连接硬限速**：sing-box 无此功能，Brutal 只是带宽声明，不假装限速。
- **v2ray_api**：需 `with_v2ray_api` 标签且与 CommandClient 控制面重复。
- **Tailscale/OpenVPN/OpenConnect endpoint、Naive outbound**：需额外构建
  标签/组件（Naive 需 Cronet），当前 libbox 构建未含，强行发配置只会拒启。
  Tailscale 入口已禁用并明示不支持（端点网络 sheet 只剩 WireGuard）；
  旧版本存下的 Tailscale 节点标为不支持、排除出出口池并在编译时警告，
  不会按空密钥 WireGuard 启动；sing-box JSON 导入遇到 tailscale
  endpoint 会在导入错误里点名跳过（不回显 auth key），不静默吞。
- **内核热替换/多内核共存**：见既有决定，整包更新 + 小版本自动跟上游。
- 已弃用字段不发：`independent_cache`、`store_rdrc`、布尔 `fragment`、
  `record_fragment`、TUN `stack`、legacy dns/block outbound。
