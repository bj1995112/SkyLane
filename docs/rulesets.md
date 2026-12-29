# 开源规则集选型清单

核实日期：2026-12-28。许可证均逐仓读取官方仓库 `LICENSE` 原文核实
（非凭记忆）；格式/更新方式来自各仓 README 与发布分支。标注「未核实」
的条目是本次未能从官方原文确认、需要后续复查的点。

## 选型结论（默认组合）

**默认集：SagerNet `sing-geosite` + `sing-geoip` 的 `rule-set` 分支
`.srs` 二进制规则集，远程引用、24 小时自动更新，不打包进 APK。**

理由：

1. **原生格式**：`.srs` 是 sing-box 官方二进制规则集格式，加载快、
   内存占用低；其余候选多为 mihomo `.mrs` / V2Ray `.dat` / Clash
   文本，sing-box 无法直接消费，需要自建转换流水线。
2. **许可证一致**：两仓均为 GPL-3.0-or-later，与 sing-box/libbox
   内核同为 GPL 家族。SkyLane 链接 libbox 分发本就需履行 GPL
   copyleft 义务（见拆解报告 8.1），规则集不引入额外许可证冲突。
3. **远程引用而非再分发**：App 只保存 URL、由内核按
   `update_interval` 拉取缓存，不把规则集文件打进安装包，
   再分发合规压力最小；同时规则保持新鲜。
4. **分类齐全**：geosite 按 v2fly/domain-list-community 分类拆分
   （每个分类一个 `.srs`），AI/流媒体/社交/开发/CN/广告都有对应
   分类；geoip 按国家拆分。

预置方案（`lib/core/presets.dart`）实际引用的分类：

| 策略 | 规则集 tag | 来源文件 |
|---|---|---|
| 广告拦截 | `geosite-category-ads-all` | sing-geosite |
| 局域网直连 | `geosite-private` | sing-geosite |
| AI 服务 | `geosite-openai` + 手写域名后缀（Claude/Gemini 等） | sing-geosite |
| 流媒体 | `geosite-youtube` / `geosite-netflix` / `geosite-spotify` + 手写后缀 | sing-geosite |
| 社交 | `geosite-telegram` / `geosite-twitter` / `geosite-facebook` / `geosite-instagram` + 手写后缀 | sing-geosite |
| 开发 | `geosite-github` + 手写后缀 | sing-geosite |
| 国内直连 | `geosite-cn` + `geoip-cn` | sing-geosite + sing-geoip |

注意：只引用已确认上游存在的分类。引用不存在的 `.srs`（404）会让
内核启动失败，新增分类前必须先核对上游 `rule-set` 分支文件列表；
未确认的服务（如 Anthropic）先用手写 `domain_suffix` 覆盖。

URL 模板：

```
https://raw.githubusercontent.com/SagerNet/sing-geosite/rule-set/geosite-<category>.srs
https://raw.githubusercontent.com/SagerNet/sing-geoip/rule-set/geoip-<country>.srs
# jsDelivr 镜像（raw 不可达时）：
https://cdn.jsdelivr.net/gh/SagerNet/sing-geosite@rule-set/geosite-<category>.srs
https://cdn.jsdelivr.net/gh/SagerNet/sing-geoip@rule-set/geoip-<country>.srs
```

`download_detour` 默认 `direct`：避免首次启动时「代理出站要等规则集
下载、规则集下载要走代理」的死锁。国内 raw.githubusercontent
不可达是已知风险，后续可提供镜像切换（jsDelivr / gh-proxy）或在
节点可用后切到代理池下载（见 `RuleSetRef.downloadDetour` 与
`lib/core/ruleset_updater.dart` 的一键更新接口）。

## 逐项核实

### 1. SagerNet/sing-geosite

- 仓库：https://github.com/SagerNet/sing-geosite
- 许可证：**GPL-3.0-or-later**（LICENSE 原文：Copyright (C) 2022 by
  nekohasekai，GNU GPL version 3 or any later version）。已核实。
- 格式：`.srs`（`rule-set` 分支，每分类一文件
  `geosite-<category>.srs`）；另有 geosite.db 发布资产（旧格式，
  不用）。数据源为 v2fly/domain-list-community（MIT，见第 7 项）。
- 更新频率：上游自动化构建、频繁更新（Arch 打包版本为时间戳式
  日更形态）；确切调度未从官方原文核实，标注**未核实**。客户端
  侧以 24h `update_interval` 拉取足够。
- 用途映射：预置方案的广告/私有/AI/流媒体/社交/开发/CN 域名策略。
- 再分发合规：GPL-3.0-or-later 允许再分发，需附许可证与源码获取
  方式。SkyLane 远程引用、不打包，合规压力最低；若将来预置进
  APK，需随包附 GPL 文本与上游链接。

### 2. SagerNet/sing-geoip

- 仓库：https://github.com/SagerNet/sing-geoip
- 许可证：**GPL-3.0-or-later**（LICENSE 原文同 sing-geosite）。
  已核实。注意生成器许可证与底层 IP 数据来源的条款可能不同，
  底层数据来源条款本次**未逐项核实**。
- 格式：`.srs`（`rule-set` 分支，每国家一文件
  `geoip-<country>.srs`，如 `geoip-cn.srs`）。
- 更新频率：自动化构建；确切调度**未核实**，客户端 24h 拉取。
- 用途映射：国内直连的 IP 侧（`geoip-cn`）；也可扩展其他国家
  出口池过滤。
- 再分发合规：同 sing-geosite。远程引用优先。

### 3. MetaCubeX/meta-rules-dat

- 仓库：https://github.com/MetaCubeX/meta-rules-dat
- 许可证：**GPL-3.0**（LICENSE 原文为 GNU GPL Version 3 全文）。
  已核实。
- 格式：面向 mihomo：`geosite.dat` / `geoip.dat` / `country.mmdb` /
  `geoip.metadb`，及 `meta` 分支的 `.mrs` 规则集
  （`geo/geosite/<name>.mrs`、`geo/geoip/<name>.mrs`）。
  **不提供 sing-box `.srs`**（需经 MetaCubeX/meta-rules-converter
  自行转换，该工具亦为 GPL-3.0）。
- 更新频率：自动化日更（第三方教程称每日自动更新；官方 README
  确切调度**未核实**）。
- 用途映射：分类质量高（CN 域名源经 ios_rule_script 增强、含
  cloudflare/netflix/telegram 等 geoip 特殊分类），但格式不对口。
  作为**备选数据源**：若将来发现 SagerNet 分类缺口，可自建转换
  流水线产出 `.srs` 后引用。
- 再分发合规：GPL-3.0，转换产物再分发需履行 copyleft；不直接
  采用时无义务。

### 4. Loyalsoldier/clash-rules

- 仓库：https://github.com/Loyalsoldier/clash-rules
- 许可证：**GPL-3.0**（LICENSE 原文为 GNU GPL Version 3 全文）。
  已核实。
- 格式：Clash Premium RULE-SET 文本（`release` 分支
  `direct.txt` / `proxy.txt` / `reject.txt` / `gfw.txt` 等），
  数据源为 Loyalsoldier/v2ray-rules-dat 与
  v2fly/domain-list-community。**非 `.srs`**，sing-box 不能直接用。
- 更新频率：README 提到 jsDelivr 镜像有 12 小时延迟；确切构建
  调度**未核实**。
- 用途映射：不直接采用。其 reject/direct/proxy 分类思路可作
  预置方案参考；用户导入 Clash 订阅时，`RULE-SET` 引用这类
  文本 provider 会被映射器报告为 warning（见 parsers.dart）。
- 再分发合规：GPL-3.0；不采用则无义务。

### 5. Loyalsoldier/geoip

- 仓库：https://github.com/Loyalsoldier/geoip
- 许可证：**CC-BY-SA-4.0 与 GPL-3.0 双标注**（LICENSE 文件为
  CC-BY-SA-4.0 原文；README License 一节同时标注 CC-BY-SA-4.0
  与 GPL-3.0 并链接 LICENSE-GPL）。已核实。
- 格式：多格式输出，**含 sing-box `.srs`**
  （如 `geoip-cn.srs`）与 mihomo `.mrs`、V2Ray dat、mmdb、文本；
  除国家外还有 telegram/netflix/google/twitter 等服务 IP 分类。
- 更新频率：自动化构建；确切调度**未核实**。
- 用途映射：**geoip 备选/补充源**。当需要服务级 IP 分类
  （如 Telegram IP 段走代理）而 sing-geoip 只有国家分类时，
  可引用其 `.srs`。
- 再分发合规：CC-BY-SA-4.0 要求署名 + 相同方式共享；远程引用
  时在 App 内规则集来源页署名即可，打包再分发需附许可证。
  与 GPL 内核并存无冲突（数据文件非链接代码），但署名义务要
  落实到 UI/文档。

### 6. DustinWin/domain-list-custom 与 DustinWin/ruleset_geodata

- 仓库：https://github.com/DustinWin/domain-list-custom
  （上游数据源）、https://github.com/DustinWin/ruleset_geodata
  （成品规则集）
- 许可证：
  - domain-list-custom：**MIT**（LICENSE 原文，Copyright (c) 2020
    Loyalsoldier）。已核实。
  - ruleset_geodata：**GPL-3.0**（LICENSE 原文为 GNU GPL
    Version 3 全文）。已核实。
- 格式：
  - domain-list-custom 产出 mihomo classical `.list` 文本
    （DOMAIN / DOMAIN-SUFFIX / DOMAIN-KEYWORD），每天凌晨 2 点
    （UTC+8）自动构建（README 原文）。非 `.srs`。
  - ruleset_geodata 面向 mihomo 与 sing-box 产出 ruleset/geodata
    成品（含 sing-box 兼容发布），每天凌晨 3 点（UTC+8）自动
    构建（README 原文）；分类很细（ads 源为 anti-AD、apple-cn /
    microsoft-cn / games-cn 等国内优化分类）。
- 用途映射：**国内优化分类的备选源**。若预置方案要加
  「苹果/微软国内直连、游戏加速」等细分策略，ruleset_geodata
  的 sing-box 成品可直接引用；其 ads 分类（anti-AD 源）也可与
  `category-ads-all` 对比效果。
- 再分发合规：成品仓 GPL-3.0，远程引用无碍，打包需附 GPL；
  数据源仓 MIT 宽松，但成品的聚合方式使成品整体按 GPL 处理。

### 7. v2fly/domain-list-community（上游数据源）

- 仓库：https://github.com/v2fly/domain-list-community
- 许可证：**MIT**（LICENSE 原文，Copyright (c) 2018-2019 V2Ray）。
  已核实。
- 格式：域名分类源文件 + `dlc.dat` 发布；是 sing-geosite、
  clash-rules、domain-list-custom 的共同上游。
- 用途映射：不直接消费；自建规则集时的源头。分类是否存在
  （如 `anthropic`、`category-ai-!cn`）应以此仓 `data/` 目录
  为准，新增预置分类前先查这里再查 sing-geosite 分支。
- 再分发合规：MIT，保留版权声明即可。

### 8. 广告 / AI / 流媒体等分类集来源小结

| 需求 | 首选来源 | 备选 |
|---|---|---|
| 广告拦截 | sing-geosite `category-ads-all`（GPL-3.0-or-later，.srs） | ruleset_geodata `ads`（anti-AD 源，GPL-3.0）；clash-rules `reject.txt`（文本，需转换） |
| AI | sing-geosite `openai` + 手写后缀补 Claude/Gemini 等 | domain-list-community 新增分类经 sing-geosite 同步后引用（引用前核实文件存在） |
| 流媒体 | sing-geosite `youtube`/`netflix`/`spotify` + 手写后缀 | Loyalsoldier/geoip 的 netflix IP 分类（.srs，CC-BY-SA-4.0 署名） |
| 社交 | sing-geosite `telegram`/`twitter`/`facebook`/`instagram` | Loyalsoldier/geoip 的 telegram/twitter IP 分类 |
| CN 直连 | sing-geosite `cn` + sing-geoip `geoip-cn` | meta-rules-dat 的 CN 增强源（需转换）；ruleset_geodata 国内细分分类 |
| 私有/局域网 | sing-geosite `private` + 编译器内置 `ip_is_private` | — |

## 合规结论汇总

| 来源 | 许可证（已核实原文） | 格式 | 采用方式 | 再分发结论 |
|---|---|---|---|---|
| SagerNet/sing-geosite | GPL-3.0-or-later | .srs | **默认，远程引用** | 远程引用合规；打包需附 GPL+上游链接 |
| SagerNet/sing-geoip | GPL-3.0-or-later | .srs | **默认，远程引用** | 同上；底层 IP 数据条款待复查 |
| MetaCubeX/meta-rules-dat | GPL-3.0 | .dat/.mrs/mmdb | 备选数据源（需转换） | 转换产物按 GPL 处理 |
| Loyalsoldier/clash-rules | GPL-3.0 | Clash 文本 | 不直接采用 | 无义务 |
| Loyalsoldier/geoip | CC-BY-SA-4.0 + GPL-3.0 | 含 .srs | 服务级 IP 分类补充 | 需署名 + SA；远程引用并在来源页署名 |
| DustinWin/domain-list-custom | MIT | .list 文本 | 不直接采用 | 保留版权声明即可 |
| DustinWin/ruleset_geodata | GPL-3.0 | 含 sing-box 成品 | 国内细分分类备选 | 远程引用合规；打包需附 GPL |
| v2fly/domain-list-community | MIT | 源文件/dat | 上游数据源 | 保留版权声明即可 |

总体判断：SkyLane 因链接 libbox（GPL-3.0）本就应以 GPL 兼容方式
发布；默认规则集选同为 GPL 家族的 SagerNet 官方 `.srs` 并远程
引用，是格式、许可证、维护成本三者最优的组合。CC-BY-SA 的
Loyalsoldier/geoip 仅在需要服务级 IP 分类时补充引用，并落实署名。

## 未核实 / 风险点

1. SagerNet 两仓与 meta-rules-dat、Loyalsoldier 两仓的确切自动
   构建调度未从官方原文核实（只确认自动化频繁更新）；不影响
   客户端 24h 拉取策略。
2. sing-geoip 底层 IP 数据的原始条款未逐项核实；若将来把
   `.srs` 预置进 APK 分发，需再查数据来源条款。
3. 预置分类文件存在性：`category-ads-all`、`private`、`openai`、
   `youtube`、`netflix`、`spotify`、`telegram`、`twitter`、
   `facebook`、`instagram`、`github`、`cn`、`geoip-cn` 均为
   社区广泛引用的既有分类，但本次未逐个请求 URL 验证 200；
   上线前应以脚本批量校验，404 的分类会阻止内核启动。
4. raw.githubusercontent.com 国内可达性：默认直连下载可能失败，
   需镜像（jsDelivr/gh-proxy）切换与失败重试/缓存兜底设计。
5. `.srs` 格式版本与 libbox 内核版本的兼容性需真机验证
   （规则集由上游最新工具链生成，旧内核可能拒绝新格式版本）。

## 2026-12-28 更新：多来源独立开关

App 内每个来源独立开关、可同时启用；同一逻辑分类多来源启用时
合并引用多个 rule_set（变体 tag 为 `<逻辑tag>@<来源>`），分类级
开关保留。来源定位与许可证在来源卡片标注。

实测修正（HEAD/GET，2026-12-28）：MetaCubeX meta-rules-dat 官方
仓库已有 `sing` 分支提供 .srs（`geo/geosite/<分类>.srs`、
`geo/geoip/<国家>.srs`），此前「不提供 .srs」结论已过时；预置
分类逐个校验均 200。DustinWin `sing-box-ruleset` 分支为扁平
命名（ads/ai/games/cnip/apple-cn/microsoft-cn 等）且仅子集，
不支持的分类保留原地址并在 UI 标注。Loyalsoldier/geoip
`release/srs/<name>.srs` 提供服务级 IP 集（cn/private/netflix/
telegram/twitter/facebook/google），CC-BY-SA-4.0 需署名，来源
卡片已标注。自定义来源支持 `{tag}` / `{category}` URL 模板。

下载镜像兜底：raw 主源失败依次切 cdn.statically.io、
gh-proxy.com（均实测返回相同 .srs 字节）；jsDelivr 对 rule-set
分支返回 403，不采用。内核远程刷新使用 statically 镜像、
download_detour 走代理出口；连接前预下载缺失集，失败不阻塞
启动（本次跳过未缓存远程集）。

内置规则集：CI 构建时运行 `tool/bundle_rulesets.dart`，默认把
默认源（SagerNet）+ 第二来源（DustinWin）共 55 个 tag / 44 个
唯一文件下载到 `assets/rulesets/` 并生成 `manifest.json`
（tag/来源 URL/大小/SHA-256/生成时间），随 APK 打包，体积约
1.42 MiB。仓库不提交 .srs 二进制（gitignore）；字节由
`tool/rulesets.lock.json` 钉死（2026-12-29 生成），CI 下载后逐个
校验 SHA-256、漂移即失败，上游更新须刷新锁文件同批提交。
MetaCubeX / Loyalsoldier 变体不内置（`--all` 为 100 个 tag），
切换来源时按需下载。App 启动/连接前
从 assets 解压到规则集缓存目录（`lib/core/bundled_rulesets.dart`，
校验 SRS magic 与 SHA-256），首次连接不再下载；App 升级时新内置
版覆盖旧内置版，但用户手动更新过的副本（哈希与内置不一致）永不
覆盖。App 内一键更新保留，远程更新覆盖缓存。无内置 assets 的
本地构建自动降级为原下载路径。自定义集仍按需下载，不阻塞连接。
