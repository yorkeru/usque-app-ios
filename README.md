<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="assets/branding/usque-readme-banner-dark.png">
    <img src="assets/branding/usque-readme-banner.png" alt="Usque — unofficial client compatible with Cloudflare WARP services" width="100%">
  </picture>
</p>

<p align="center">
  English · <a href="README.zh-CN.md">简体中文</a> · <a href="README.zh-Hant.md">繁體中文</a> · <a href="README.ja.md">日本語</a> · <a href="README.ko.md">한국어</a> · <a href="README.ru.md">Русский</a> · <a href="README.fa.md">فارسی</a>
</p>

<p align="center">
  An independent desktop and mobile client compatible with Cloudflare® WARP® services.<br>
  Built with Flutter and a Rust MASQUE engine.
</p>

<p align="center">
  <a href="https://github.com/GeorgeXie2333/usque-app/releases/latest"><img alt="Latest stable release" src="https://img.shields.io/github/v/release/GeorgeXie2333/usque-app?style=for-the-badge&label=Latest%20release&color=C2500C"></a>
  <a href="LICENSE.md"><img alt="MIT License" src="https://img.shields.io/badge/license-MIT-C2500C.svg"></a>
</p>

<p align="center"><sub>Usque is not affiliated with, sponsored by, or endorsed by Cloudflare, Inc.</sub></p>

## What is Usque?

Usque connects a Consumer WARP account through MASQUE over HTTP/3, with HTTP/2 fallback. Depending on the platform, you can route device traffic through a VPN/TUN interface or use local SOCKS5 and HTTP proxies. The project also includes configurable routing and blocking rules, encrypted DNS options, optional proxy-chain exits, saved connection profiles, and local network diagnostics.

Usque is an independent, unofficial project. It is not Cloudflare One™ Client and is not an official Cloudflare application.

## Platforms

| Platform | Minimum version | Package / status |
| --- | --- | --- |
| Windows | Windows 10 2004 (build 19041); x64 requires x86-64-v2 | x64-v2 or ARM64 installer |
| macOS | macOS 13 | Apple Silicon and Intel packages; local proxies are supported, system-wide VPN/TUN is disabled in release builds |
| Linux | Ubuntu 22.04+, Debian 12+, or supported Fedora with systemd | AppImage, deb, or rpm; see the [Linux guide](docs/LINUX_DESKTOP.md) |
| Android / Android TV | Android 8.0 (API 26) | Architecture-specific or universal APK |
| iOS | No production release | Experimental source port only; the test IPA below is **not a usable VPN** |

For package selection, installation, upgrades, verification, and troubleshooting, see the [installation guide](docs/INSTALLATION.md). Download stable packages from the [official Usque releases page](https://github.com/GeorgeXie2333/usque-app/releases); check the release notes and verify each package before installing.

## iOS test build — not a usable VPN

There is no production iOS client or App Store release. An unsigned arm64 iPhoneOS test IPA is available for self-signing and device evaluation only:

- [Download the r2 test IPA](https://github.com/yorkeru/usque-app-ios/releases/download/ios-self-sign-test-2026-12-04-r2/usque-ios-device-test-2026-12-04-r2.ipa)
- Release notes: [iOS self-sign test r2](https://github.com/yorkeru/usque-app-ios/releases/tag/ios-self-sign-test-2026-12-04-r2)
- SHA-256: `42e4d29c3ddd00f8dae7003186443fcb784bb684fdc86bfe1f96100630bcdf67`
- The IPA is unsigned. Installing it requires signing the app and Packet Tunnel extension with matching provisioning profiles that permit the Packet Tunnel entitlement.
- The older `ios-self-sign-test-2026-12-04` release (r1) is superseded; **do not install it**.

The r2 package has not passed signed-iPhone validation for IPv4/IPv6 traffic, DNS or leakage, stopping the tunnel, network changes, or sleep/wake. Build checks and packet-bridge counters are not proof of working end-to-end VPN traffic. Do not rely on this test package to protect everyday traffic or describe it as a usable VPN. See the [iOS port status and acceptance checklist](docs/IOS_PORT.md) and [cloud build/signing guide](docs/IOS_CLOUD_BUILD_ZH.md).

## Getting started

1. Choose a supported package from the [releases page](https://github.com/GeorgeXie2333/usque-app/releases) and verify its checksum and signer as described in the [installation guide](docs/INSTALLATION.md#verify-before-installing).
2. Install and open Usque, complete first-run setup, and register or select a Consumer WARP account.
3. In **Proxy**, enable the traffic output you need (VPN/TUN, SOCKS5, or HTTP), then connect from **Home**.

The available outputs and setup vary by platform. Read the platform-specific instructions before enabling system traffic routing.

## Highlights

- One Rust MASQUE engine for the WARP connection, with HTTP/3 and HTTP/2 fallback.
- VPN/TUN and local SOCKS5 or HTTP proxy outputs on supported platforms.
- DIRECT, REJECT, and PROXY routing rules, optional Ads blocking, and configurable DNS.
- Optional chain exits through supported VPN and proxy protocols.
- Saved connection profiles, local diagnostics, Windows tray controls, and Android Quick Settings integration.
- No usage analytics; diagnostics are generated locally and redacted. See [privacy and security details](SECURITY.md).

Features differ by platform and some integrations remain experimental. The [documentation index](docs/README.md) and each release's notes describe current limits.

## Documentation

| Topic | Guide |
| --- | --- |
| Install, verify, upgrade, or remove Usque | [Installation](docs/INSTALLATION.md) |
| Browse all guides and technical references | [Documentation index](docs/README.md) |
| Linux packages and desktop setup | [Linux desktop guide](docs/LINUX_DESKTOP.md) |
| Routing, DNS, and chain proxies | [Guides in the documentation index](docs/README.md#use-usque--使用指南) |
| iOS source port, build, and device acceptance | [iOS port guide](docs/IOS_PORT.md) |
| Build and contribute safely | [Contributing](CONTRIBUTING.md) |
| Report a security vulnerability | [Security policy](SECURITY.md) |

## Source and license

This repository contains the Usque application. Protocol behavior is informed by the [upstream usque project](https://github.com/Diniboy1123/usque); its source snapshot is kept under `oracle/go` for interoperability testing. First-party source is licensed under the [MIT License](LICENSE.md). Third-party components retain their own licenses and notices.

---

<sub>Cloudflare, WARP, and Cloudflare One are trademarks and/or registered trademarks of Cloudflare, Inc. Use of Consumer WARP services remains subject to Cloudflare's applicable terms and privacy policy.</sub>
