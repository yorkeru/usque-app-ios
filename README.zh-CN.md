<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="assets/branding/usque-readme-banner-dark.png">
    <img src="assets/branding/usque-readme-banner.png" alt="Usque — 兼容 Cloudflare WARP 服务的非官方客户端" width="100%">
  </picture>
</p>

<p align="center">
  <a href="README.md">English</a> · 简体中文 · <a href="README.zh-Hant.md">繁體中文</a> · <a href="README.ja.md">日本語</a> · <a href="README.ko.md">한국어</a> · <a href="README.ru.md">Русский</a> · <a href="README.fa.md">فارسی</a>
</p>

<p align="center">
  兼容 Cloudflare® WARP® 服务的独立桌面与移动客户端。<br>
  使用 Flutter 和 Rust MASQUE 引擎构建。
</p>

<p align="center">
  <a href="https://github.com/GeorgeXie2333/usque-app/releases/latest"><img alt="最新正式版" src="https://img.shields.io/github/v/release/GeorgeXie2333/usque-app?style=for-the-badge&label=Latest%20release&color=C2500C"></a>
  <a href="LICENSE.md"><img alt="MIT 许可证" src="https://img.shields.io/badge/license-MIT-C2500C.svg"></a>
</p>

<p align="center"><sub>Usque 与 Cloudflare, Inc. 无隶属、赞助或背书关系。</sub></p>

## Usque 是什么？

Usque 通过 MASQUE 连接个人版 WARP 账号，优先使用 HTTP/3，必要时回退到 HTTP/2。根据平台不同，你可以通过 VPN／虚拟网卡转发设备流量，或使用本地 SOCKS5、HTTP 代理。项目还提供分流与拦截规则、加密 DNS 选项、可选链式代理出口、已保存的连接配置，以及本地网络诊断。

Usque 是独立的非官方项目，不是 Cloudflare One™ Client，也不是 Cloudflare 官方应用。

## 支持的平台

| 平台 | 最低版本 | 安装包／状态 |
| --- | --- | --- |
| Windows | Windows 10 2004（Build 19041）；x64 需支持 x86-64-v2 | x64-v2 或 ARM64 安装程序 |
| macOS | macOS 13 | Apple Silicon 与 Intel 安装包；支持本地代理，正式版未启用系统级 VPN／虚拟网卡 |
| Linux | Ubuntu 22.04+、Debian 12+ 或受支持的 Fedora，使用 systemd | AppImage、deb 或 rpm；见 [Linux 桌面指南](docs/LINUX_DESKTOP.md) |
| Android／Android TV | Android 8.0（API 26） | 按设备架构选择 APK，或使用通用 APK |
| iOS | 暂无正式版 | 仅有实验性源码移植；下方测试 IPA **不是可用 VPN** |

安装包选择、安装、升级、核验及故障排查请见[安装指南](docs/INSTALLATION.md)。正式版请从 [Usque GitHub Releases](https://github.com/GeorgeXie2333/usque-app/releases) 下载，并先阅读对应发布说明、核验安装包。

## iOS 测试包——不是可用 VPN

目前没有正式 iOS 客户端或 App Store 版本。这里提供的未签名 arm64 iPhoneOS 测试 IPA，仅供自行签名和设备验收：

- [下载 r2 测试 IPA](https://github.com/yorkeru/usque-app-ios/releases/download/ios-self-sign-test-2026-12-04-r2/usque-ios-device-test-2026-12-04-r2.ipa)
- 发布说明：[iOS 自签测试 r2](https://github.com/yorkeru/usque-app-ios/releases/tag/ios-self-sign-test-2026-12-04-r2)
- SHA-256：`42e4d29c3ddd00f8dae7003186443fcb784bb684fdc86bfe1f96100630bcdf67`
- IPA 未签名。安装前必须为主 App 和 Packet Tunnel 扩展分别配置匹配的 provisioning profile，且允许 Packet Tunnel entitlement。
- 旧版 `ios-self-sign-test-2026-12-04`（r1）已被取代，**请勿安装**。

r2 尚未在签名 iPhone 上完成 IPv4／IPv6 流量、DNS 与泄漏、停止隧道、网络切换及睡眠／唤醒验收。构建检查或 packetFlow 桥接计数都不能证明 VPN 流量已端到端正常工作。请勿依赖该测试包保护日常流量，也不要将其称为可用 VPN。详见 [iOS 移植状态与验收清单](docs/IOS_PORT.md)及[iOS 云端构建与签名指南](docs/IOS_CLOUD_BUILD_ZH.md)。

## 快速开始

1. 从[正式版下载页](https://github.com/GeorgeXie2333/usque-app/releases)选择适合的平台安装包，并按照[安装指南](docs/INSTALLATION.md#verify-before-installing)核验校验值与签名者。
2. 安装并打开 Usque，完成首次设置，然后注册或选择个人版 WARP 账号。
3. 在 **代理** 页面开启所需的流量出口（VPN／虚拟网卡、SOCKS5 或 HTTP），再从 **首页** 连接。

各平台可用的流量出口和设置步骤不同。启用系统流量转发前，请先阅读对应平台的安装说明。

## 主要功能

- 使用 Rust MASQUE 引擎连接 WARP，支持 HTTP/3 并在需要时回退到 HTTP/2。
- 在受支持的平台上提供 VPN／虚拟网卡及本地 SOCKS5、HTTP 代理出口。
- 支持 DIRECT、REJECT、PROXY 分流规则、可选 Ads 广告拦截及可配置 DNS。
- 可选经受支持的 VPN 或代理协议使用链式出口。
- 提供已保存的连接配置、本地诊断、Windows 托盘控制和 Android 快捷设置入口。
- 不做使用统计；诊断在本地生成并脱敏。漏洞报告方式见[安全策略](SECURITY.md)。

不同平台的功能并不完全相同，部分集成仍属实验性。当前限制请查看[文档索引](docs/README.md)和对应版本的发布说明。

## 文档

| 主题 | 指南 |
| --- | --- |
| 安装、核验、升级或卸载 | [安装指南](docs/INSTALLATION.md) |
| 浏览全部使用指南与技术参考 | [文档索引](docs/README.md) |
| Linux 安装包与桌面配置 | [Linux 桌面指南](docs/LINUX_DESKTOP.md) |
| 分流、DNS 与链式代理 | [文档索引中的使用指南](docs/README.md#use-usque--使用指南) |
| iOS 源码移植、构建与真机验收 | [iOS 移植指南](docs/IOS_PORT.md) |
| 安全构建与参与贡献 | [贡献指南](CONTRIBUTING.md) |
| 私密报告安全漏洞 | [安全策略](SECURITY.md) |

## 源码与许可证

本仓库包含 Usque 应用。协议行为参考[上游 usque 项目](https://github.com/Diniboy1123/usque)，其源码快照保存在 `oracle/go`，用于互操作测试。第一方源码采用 [MIT 许可证](LICENSE.md)；第三方组件保留各自的许可证与声明。

---

<sub>Cloudflare、WARP 和 Cloudflare One 是 Cloudflare, Inc. 的商标和／或注册商标。使用个人版 WARP 服务仍须遵守 Cloudflare 的适用条款与隐私政策。</sub>
