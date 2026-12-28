# 数据层（A 路）

## 持久化

- `lib/data/app_store.dart`：全部用户数据存一个 JSON 文档
  `skylane_state.json`，位于 path_provider 的 app documents 目录
  （Android 上即应用私有 files 目录），原子写（tmp + rename），
  损坏文件改名 `.bak` 后回退空状态。
- 内容：订阅（含节点）、手动节点、订阅元数据（启用/流量/到期/
  格式/是否带策略/最近错误）、每订阅记住的导入范围、策略组选择、
  激活的路由方案、设置（主题、导入询问开关、上次范围、选中节点、
  局域网共享）。
- 依赖变化：新增 `path_provider: ^2.1.5`（官方插件）。HTTP 拉取用
  dart:io `HttpClient`，不引入 http 包。

## 订阅真流程

- `lib/data/subscription_service.dart`：拉取（UA
  `clash.meta/1.18.0 SkyLane/0.1.0`、20s 超时、状态码/TLS/网络
  错误中文提示、`subscription-userinfo` 流量与到期解析、
  `profile-title` 名称解析）、节点全部保留不去重（仅同名后缀/  id 唯一化）、按地区分组、
  手动 socks/http 与 WireGuard/Tailscale 节点构建。
- `lib/data/app_controller.dart`：状态中枢。URL 导入先
  `previewUrl` 拉取+解析，用真实 `hasRoutingInfo` 决定是否弹
  二选一；仅节点保留当前方案，节点+策略/模板走
  `applyImportMode` 映射并保存方案，warnings 弹窗展示。
  更新按记住范围（询问开关开且带策略时再问）、清除该订阅旧
  节点并以新节点整表替换（自建/手动节点不动；仍存在的节点按
  完整配置对账复用旧 id，失效的出口池等引用清理并在提示中
  报数）、失败保留旧节点并记录 lastError。删除/停用/重命名/改地址/
  自动更新间隔均落盘。
- 代理页节点/订阅/分组列表已改为真实数据渲染（分组优先激活
  方案的出口池，否则按地区归组）；健康指标（延迟/评分）在内核
  测速接入前为 0，UI 已隐藏非正延迟。

## 扫码评估

- 推荐 `mobile_scanner`（ML Kit，arm64 可用，minSdk 24 满足），
  需在 AndroidManifest 声明 CAMERA 权限。
- 本轮未接入：android/ 脚手架仍由 CI `flutter create` 生成，
  manifest 改动会被覆盖；等内核路提交完整 android/ 后再加插件。
- 已预留 `lib/data/qr_scanner.dart` 接口，扫到的文本走与粘贴
  相同的导入路径；当前 UI 扫码入口回退手动粘贴，不再模拟。
