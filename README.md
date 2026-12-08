# usque-ios

<p align="center">
  English
  ·
  <a href="README.zh-CN.md">简体中文</a>
</p>

**usque-ios** is an iOS port of [Usque](https://github.com/GeorgeXie2333/usque-app),
an unofficial client compatible with Cloudflare® WARP® services. It keeps
upstream Usque's Flutter interface and Rust MASQUE engine and adds an iOS Runner,
a Packet Tunnel Network Extension and an iOS C ABI for the Rust runtime.

> [!WARNING]
> **usque-ios is not yet a usable VPN.** It has not passed acceptance on a real
> iPhone. Only self-signed device-test builds can attempt a tunnel. Do not rely
> on it to protect everyday traffic.

<sub>An independent project based on upstream Usque. Not affiliated with,
sponsored by, or endorsed by Cloudflare, Inc. This repository contains only the
iOS port; other platforms are maintained upstream.</sub>

## Status

- **Built and checked in CI:** Flutter analysis and tests, Rust format, lint and
  tests, unsigned iOS simulator and device builds, the embedded Packet Tunnel
  extension, matching Runner/extension version metadata, and the unsigned
  device-test IPA.
- **Not yet verified on a real iPhone:** actual IPv4/IPv6 traffic, DNS and
  tunnel leaks, stop and reconnect, network changes, and sleep/wake.
- **Supported in the iOS configuration today:** Consumer WARP onboarding, a
  numeric custom endpoint, dual-stack full tunnel (`includeAllNetworks`),
  CONNECT-IP, the VPN frontend and plain WARP DNS. Zero Trust, chain proxies,
  automatic endpoints and other upstream features are rejected rather than
  silently downgraded.

## Download the device-test IPA

**iOS device-test IPA (not a usable VPN, not yet verified on a real iPhone):** [Download the unsigned r4 test IPA](https://github.com/yorkeru/usque-app-ios/releases/download/ios-self-sign-test-2026-12-05-r4/usque-ios-device-test-2026-12-05-r4.ipa). SHA-256: `6bf851bd04ef186333c202fb71a6766bee7c87b1f5afb1c5dfecb913b8136a26`. The Home Screen name is **usque-ios TEST**. r4 supersedes r3: it fixes the onboarding failure (`secure_storage_failed`) that re-signed r3 builds hit, by resolving the shared Keychain group from the signing Team ID at run time; do not install older test releases.

The r4 IPA (commit `55b54b8`) was unpacked and checked for matching Runner/Packet Tunnel versions (`0.3.5`, build `32`, the same build number as r3) and unchanged Bundle IDs ([iOS build run](https://github.com/yorkeru/usque-app-ios/actions/runs/47399067009)). It is unsigned and must be re-signed, without changing the Bundle IDs, with matching Runner and Packet Tunnel provisioning profiles from one team that permit the Packet Tunnel entitlement, the App Group and the shared Keychain group. It is only for planned device checks: actual IPv4/IPv6 traffic, DNS/leaks, stop/reconnect, network changes and sleep/wake remain unverified. Do not rely on it to protect everyday traffic.

All test builds are listed under
[GitHub Releases](https://github.com/yorkeru/usque-app-ios/releases). Compare
the SHA-256 before signing.

## Self-signing

The Bundle IDs are unchanged from upstream for signing compatibility:

| Bundle | Identifier |
| --- | --- |
| App | `io.github.georgexie2333.usque` |
| Packet Tunnel extension | `io.github.georgexie2333.usque.PacketTunnel` |

Both App IDs need the Network Extension **Packet Tunnel Provider** capability,
the App Group `group.io.github.georgexie2333.usque` and the shared Keychain
group `$(AppIdentifierPrefix)io.github.georgexie2333.usque.shared`, with
provisioning profiles from the same Apple Developer team. A free personal team
may not be granted the Network Extension entitlement.

## Build from source

Requirements: macOS with Xcode, Flutter 3.44.7 (revision
`84fc5cbb223bc12f83d65b647ff8a56caf779ffd`) and Rust 1.97.1.

```bash
bash tool/build_ios_rust.sh
cd apps/usque_gui
flutter pub get --enforce-lockfile
flutter test --no-pub --exclude-tags golden
flutter build ios --release --no-codesign --no-pub
```

See [iOS port and CI](docs/IOS_PORT.md) and the
[cloud build and IPA export guide](docs/IOS_CLOUD_BUILD_ZH.md) for signing and
the GitHub Actions workflows.

## Privacy and security

- WARP identities are validated in Rust and stored only in the device-only
  shared Keychain; profiles never contain secrets.
- Ordinary builds fail closed: the Engine and extension refuse to start a
  tunnel unless the build is explicitly marked as a device test.
- Report vulnerabilities as described in [SECURITY.md](SECURITY.md).

## Upstream and license

usque-ios is based on upstream
[Usque](https://github.com/GeorgeXie2333/usque-app) and its contributors, and is
released under the [MIT License](LICENSE.md). Third-party components keep their
own licenses. Cloudflare and WARP are trademarks of Cloudflare, Inc.
