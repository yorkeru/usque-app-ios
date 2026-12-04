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

**iOS 真机验收 IPA（不是可用 VPN，尚未完成真机验收）：**[下载无签名 r4 测试 IPA](https://github.com/yorkeru/usque-app-ios/releases/download/ios-self-sign-test-2026-12-05-r4/usque-ios-device-test-2026-12-05-r4.ipa)。SHA-256：`6bf851bd04ef186333c202fb71a6766bee7c87b1f5afb1c5dfecb913b8136a26`。主屏幕名称为 **usque-ios TEST**。r4 取代 r3：修复重签后的 r3 在引导时报 `secure_storage_failed` 的问题，改为在运行时根据签名 Team ID 确定共享 Keychain 组；请勿安装更早的测试版。

r4（提交 `55b54b8`）已解包核验 Runner 与 Packet Tunnel 版本相同（`0.3.5`、build `32`，与 r3 build 号相同），Bundle ID 未改动（[iOS 构建记录](https://github.com/yorkeru/usque-app-ios/actions/runs/47399067009)）。它未签名，需在不修改 Bundle ID 的前提下，用同一团队、允许 Packet Tunnel entitlement、App Group 与共享 Keychain 组的 Runner 和 Packet Tunnel profile 重签。它仅用于计划中的真机验收；IPv4/IPv6 流量、DNS/泄漏、停止/重连、切网与睡眠恢复仍未验证，请勿依赖它保护日常流量。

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

**iOS 真机验收 IPA（不是可用 VPN，尚未完成真机验收）：**[下载无签名 r3 测试 IPA](https://github.com/yorkeru/usque-app-ios/releases/download/ios-self-sign-test-2026-12-05-r3/usque-ios-device-test-2026-12-05-r3.ipa)。SHA-256：`2ad0bc670eeacca5932f39f41f90709bc3fc99220dda859d3bad9f6f33083c97`。主屏幕名称为 **usque-ios TEST**。r3 取代 r2：修复了 Packet Tunnel 扩展的版本设置以及窄屏标题/引导页溢出；请勿安装更早的测试版。

r3（提交 `81dd985`）已解包核验 Runner 与 Packet Tunnel 版本相同（`0.3.5`、build `32`），测试标记、扩展 ID/类型、arm64 二进制均正确，且主 App 与扩展顶层未签名（[iOS 构建记录](https://github.com/yorkeru/usque-app-ios/actions/runs/47375486521)）。仍需使用匹配的 Runner 和 Packet Tunnel provisioning profile 自行重签，profile 必须允许 Packet Tunnel entitlement。它仅用于计划中的真机验收；IPv4/IPv6 流量、DNS/泄漏、停止/重连、切网与睡眠恢复仍未验证，请勿依赖它保护日常流量。

所有测试版见 [GitHub Releases](https://github.com/yorkeru/usque-app-ios/releases)。
签名前请核对 SHA-256。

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
- 普通构建 fail-closed：除非明确标记为真机验收版，Engine 与扩展都拒绝启动隧道。
- 安全问题请按 [SECURITY.md](SECURITY.md) 报告。

## 上游与许可

usque-ios 基于上游 [Usque](https://github.com/GeorgeXie2333/usque-app) 及其贡献者，
以 [MIT 许可证](LICENSE.md) 发布。第三方组件保留各自许可证。Cloudflare 与 WARP
是 Cloudflare, Inc. 的商标。
