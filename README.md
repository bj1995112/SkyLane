# SkyLane

SkyLane 是一款开源的 Android 客户端，为 [sing-box](https://github.com/SagerNet/sing-box) 内核提供可视化的节点管理与流量分流界面。它把原本需要手写 JSON 配置的工作，拆成订阅、节点、策略组和规则等直观的操作，让普通用户也能看懂自己的流量去了哪里、为什么这样走。

> 本项目目前处于早期开发阶段，功能与界面仍在快速迭代中，不建议作为日常主力工具使用。

## 非官方声明

SkyLane 是一个独立的、从零开始编写（clean-room）的开源项目，与 AirLane 及其开发方 MirrorGroup 没有任何隶属、合作或背书关系。项目在界面布局与交互设计语言上参考了同类分流客户端的通用做法，但代码、文案与视觉素材均为自行编写和制作，未使用任何第三方的专有源码或资源。

SkyLane 本身不提供任何代理节点、订阅或网络服务；它只是一个运行在你设备上的本地客户端，连接什么、如何使用，由使用者自行决定并承担相应责任。请在遵守你所在地区法律法规的前提下使用本软件。

## 功能模块

- **连接总览**：一键启停 VPN、当前模式与节点状态、上下行速率与累计流量一目了然。
- **订阅与节点**：导入订阅链接或手动添加节点，查看延迟测速结果，按分组筛选和搜索。
- **策略组**：手动选择、自动测速选优、故障转移等出站策略的可视化配置。
- **分流规则**：基于域名、IP、应用等条件的规则编辑，配合开源规则集实现国内外流量分流。
- **运行日志**：内核日志实时查看与导出，方便排查连接与规则命中问题。
- **设置**：DNS、入站方式、开机自启、主题外观等常用选项。

## 技术栈

- 界面层：Flutter（Dart）
- 系统层：Kotlin + Android `VpnService`
- 内核：sing-box 官方 libbox（AAR 形式集成，构建时获取，不随仓库分发）
- 应用包名：`com.bj1995112.skylane`
- 目标架构：`arm64-v8a`

## 构建

本地构建需要 Flutter（stable 通道）、JDK 17 与 Android SDK。简要步骤：

```bash
flutter pub get
# 若仓库中存在 tool/fetch_libbox.sh，先运行它获取 libbox AAR
bash tool/fetch_libbox.sh
flutter build apk --release --target-platform android-arm64
```

更完整的说明（包括签名配置与 CI 构建）见 [docs/BUILDING.md](docs/BUILDING.md)。推送到 `main` 分支后，GitHub Actions 会自动构建 arm64 release APK 并作为 artifact 上传，见 `.github/workflows/build-apk.yml`。

未配置发布签名时，构建产物会使用 debug 签名，文件名与 CI 日志中会明确标注；正式发布包应使用项目自有签名，配置方法见构建文档。

## 许可证

SkyLane 以 [GNU General Public License v3.0](LICENSE) 发布。你可以自由使用、修改和再分发本软件，但再分发时必须同样以 GPL-3.0 开放源代码，并保留版权与许可声明。本软件不提供任何担保，详情见 LICENSE 全文。

## 致谢

- [sing-box](https://github.com/SagerNet/sing-box) 及其作者 SagerNet——强大的通用代理平台与 libbox 内核，同样以 GPL-3.0 开源。
- Flutter 与 Dart 团队提供的跨平台 UI 框架。
- 所有为开源规则集、节点协议与分流生态作出贡献的社区成员。
