# usque-ios

<p align="center">
  <a href="README.md">English</a>
  ·
  简体中文
</p>

**usque-ios** 是 [Usque](https://github.com/GeorgeXie2333/usque-app) 的 iOS
移植版。Usque 是兼容 Cloudflare® WARP® 服务的非官方客户端；usque-ios 保留上游
Usque 的 Flutter 界面与 Rust MASQUE 引擎，并新增 iOS Runner、Packet Tunnel
Network Extension 以及 Rust runtime 的 iOS C ABI。

> [!WARNING]
> **usque-ios 目前还不是可用的 VPN。** 尚未完成 iPhone 真机验收，只有自签的
> 真机验收测试版才能尝试建立隧道。请勿依赖它保护日常流量。

<sub>基于上游 Usque 的独立项目，与 Cloudflare, Inc. 无关联、未获其赞助或认可。
本仓库只包含 iOS 移植；其他平台由上游维护。</sub>

## 当前状态

- **已在 CI 构建并检查：** Flutter 分析与测试，Rust 格式、lint 与测试，无签名
  iOS 模拟器与真机构建，Packet Tunnel 扩展嵌入，主 App 与扩展版本字段一致，
  以及无签名真机验收 IPA。
- **尚未在 iPhone 真机验证：** 实际 IPv4/IPv6 流量、DNS 与隧道泄漏、停止与
  重连、切换网络、睡眠唤醒。
- **iOS 配置目前支持：** Consumer WARP 注册、数值自定义 endpoint、双栈全隧道
  （`includeAllNetworks`）、CONNECT-IP、VPN 前端与普通 WARP DNS。Zero Trust、
  链式代理、自动 endpoint 等上游功能会直接报错，不会被静默降级。

## 下载真机验收 IPA

**最新 iOS 真机验收 IPA r7（不是可用 VPN，尚未完成真机验收）：**[下载无签名 r7 测试 IPA](https://github.com/yorkeru/usque-app-ios/releases/download/ios-self-sign-test-2026-12-09-r7/usque-ios-device-test-2026-12-09-r7.ipa)。SHA-256：`a8fdb859ca1efef40a4ac449b237561a9fb906a6e3c3c10fd6626a484d83b117`。主屏幕名称为 **usque-ios TEST**。r7（标签 `ios-self-sign-test-2026-12-09-r7`，提交 `f2abfe1`）取代 r6 及更早版本；请勿安装更早的测试版。

r7 已解包核验 Runner 与 Packet Tunnel 版本相同（`0.3.5`、build `32`），Bundle ID 未改动（[iOS 构建记录](https://github.com/yorkeru/usque-app-ios/actions/runs/48094144664)）。它未签名。用付费 Apple 开发者团队、保持 Bundle ID 不变并获得 Packet Tunnel entitlement、App Group 与共享 Keychain 组后，可以尝试建立隧道做计划中的真机验收。若用免费 Apple ID 签名（例如通过 SideStore），网络扩展无法运行；此时 r7 只在引导最后一步提供 WireGuard 导出。IPv4/IPv6 流量、DNS/泄漏、停止/重连、切网与睡眠恢复仍未验证，请勿依赖它保护日常流量。

所有测试版见 [GitHub Releases](https://github.com/yorkeru/usque-app-ios/releases)。
签名前请核对 SHA-256。

## 不能开 VPN 时：导出配置（下一个测试版）

> [!NOTE]
> 以下功能将包含在**下一个**测试版中，r7 尚未包含，也未在 iPhone 真机验证。

免费 Apple ID（SideStore 等）拿不到网络扩展 entitlement，还会改写 Bundle ID，
因此 usque-ios 无法自己开启 VPN。针对这种情况：

- **跳过 VPN 设置。** 在引导最后一步接受 WARP 条款后，点 **跳过 VPN 设置，进入主界面**
  即可进入主界面。仍可注册 WARP 身份：若共享 Keychain 组不可用，身份会保存在仅限
  本机、仅本 App 可读的 Keychain 中，只用于导出。能正常开隧道的版本仍然必须使用共享组。
- **主界面限制。** 不能开 VPN 时，首页用简短说明代替连接开关，设置里隐藏自动连接与
  断网保护（kill switch）。
- **导出配置跟随 App 设置。** 在首页或 **设置 › 工具 › 导出配置** 中分享或复制：

  | 导出 | 用于 | 使用的 App 设置 |
  | --- | --- | --- |
  | Stash YAML（`type: masque`） | Stash iOS 3.6+ | 端点（按 IP 策略选 IPv4 或 IPv6）、端口、SNI、MTU（1280-1500）、DNS、HTTP/3 或 HTTP/2；非“仅 IPv4”时含 IPv6 隧道地址 |
  | `masque://` 链接 | Shadowrocket 2.2.90+ | 端点、端口、SNI、DNS、HTTP/2（`h2=1`）或 HTTP/3；只带 IPv4 隧道地址 |
  | `masque://` 链接（MahsaNG 格式） | Hiddify v5 | 端点、端口、SNI、MTU、HTTP/3、HTTP/2 或自动；DNS 在 Hiddify 中设置 |
  | WireGuard `.conf` | WireGuard App | MTU、DNS、仅 IPv4、端口（仅当为 500、1701、2408 或 4500 时） |

  Shadowrocket 与 Hiddify 的链接格式不同，请分别只在对应 App 中使用。MASQUE 导出使用
  App 中注册的身份。
- **WireGuard 不使用的设置。** SNI、HTTP/3 或 HTTP/2、MASQUE 端点 IP（WireGuard 连接
  WARP 自己的 WireGuard 端点）、连接 URI 及其他 MASQUE 选项。每次 WireGuard 导出都会
  注册一个独立的 WARP WireGuard 设备。443、4443、8443、8095 等仅 MASQUE 使用的端口
  不是 WireGuard 端口，此时导出保留 2408。
- **导出内容请勿外传。** 每个导出都包含私钥。复制的内容只留在本机，5 分钟后从剪贴板
  自动清除。

## 自签名

为兼容现有签名，Bundle ID 沿用上游：

| Bundle | 标识 |
| --- | --- |
| App | `io.github.georgexie2333.usque` |
| Packet Tunnel 扩展 | `io.github.georgexie2333.usque.PacketTunnel` |

两个 App ID 都需要 Network Extension 的 **Packet Tunnel Provider** 能力、App
Group `group.io.github.georgexie2333.usque` 与共享 Keychain group
`$(AppIdentifierPrefix)io.github.georgexie2333.usque.shared`，且 provisioning
profile 来自同一 Apple 开发者团队。免费个人团队未必能获得 Network Extension
entitlement。

## 从源码构建

需要 macOS 与 Xcode、Flutter 3.44.7（revision
`84fc5cbb223bc12f83d65b647ff8a56caf779ffd`）和 Rust 1.97.1。

```bash
bash tool/build_ios_rust.sh
cd apps/usque_gui
flutter pub get --enforce-lockfile
flutter test --no-pub --exclude-tags golden
flutter build ios --release --no-codesign --no-pub
```

签名与 GitHub Actions 工作流详见 [iOS 移植与 CI](docs/IOS_PORT.md) 和
[iOS 云端构建与 IPA 导出](docs/IOS_CLOUD_BUILD_ZH.md)。

## 隐私与安全

- WARP 身份由 Rust 校验，只保存在仅限本机的共享 Keychain；profile 不含任何密钥。
  只有无法开隧道的版本才会退回到仅限本机、仅本 App 可读的 Keychain，且只用于导出。
- 普通构建 fail-closed：除非明确标记为真机验收版，Engine 与扩展都拒绝启动隧道。
- 安全问题请按 [SECURITY.md](SECURITY.md) 报告。

## 上游与许可

usque-ios 基于上游 [Usque](https://github.com/GeorgeXie2333/usque-app) 及其贡献者，
以 [MIT 许可证](LICENSE.md) 发布。第三方组件保留各自许可证。Cloudflare 与 WARP
是 Cloudflare, Inc. 的商标。
