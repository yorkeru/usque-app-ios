# Usque-ios

<p align="center">
  English
  ·
  <a href="README.zh-CN.md">简体中文</a>
</p>

**Usque-ios** is an iOS port of [Usque](https://github.com/GeorgeXie2333/usque-app),
an unofficial client compatible with Cloudflare® WARP® services. It keeps
upstream Usque's Flutter interface and Rust MASQUE engine and adds an iOS Runner,
a Packet Tunnel Network Extension and an iOS C ABI for the Rust runtime.

> [!WARNING]
> **Usque-ios is not yet a usable VPN.** It has not passed acceptance on a real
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

**Latest iOS device-test IPA, r11 (not a usable VPN, not yet verified on a real iPhone):** [Download the unsigned r11 test IPA](https://github.com/yorkeru/usque-app-ios/releases/download/ios-self-sign-test-2026-12-11-r11/Usque-ios-device-test-2026-12-11-r11.ipa). SHA-256: `caa10f085ebc9ecba374d6e9e9e781b5600516f9036ec4236e6319bb6252b27f`. r11 (tag `ios-self-sign-test-2026-12-11-r11`, commit `b9daf59` from pull request #2) supersedes r10 and earlier; do not install older test releases. Its Home Screen name is **Usque-ios TEST**. r11 adds diagnostics only: VPN errors show an error code on screen, and the exported diagnostics file (schema 2) includes VPN status, the last disconnect error code, the Packet Tunnel failure step and a profile check, with no addresses or keys.

r11 was unpacked and checked for matching Runner/Packet Tunnel versions (`0.3.5`, build `33`) and unchanged Bundle IDs ([iOS build run](https://github.com/yorkeru/usque-app-ios/actions/runs/48791254499)). It is unsigned. With a paid Apple Developer team that keeps the Bundle IDs and grants the Packet Tunnel entitlement, App Group and shared Keychain group, it can attempt a tunnel for planned device checks. Signed with a free Apple ID (for example through SideStore), the Network Extension cannot run; r11 then offers the configuration exports described below. IPv4/IPv6 traffic, DNS/leaks, stop/reconnect, network changes and sleep/wake remain unverified. Do not rely on it to protect everyday traffic.

All test builds are listed under
[GitHub Releases](https://github.com/yorkeru/usque-app-ios/releases). Compare
the SHA-256 before signing.

## Without the VPN: configuration exports

> [!NOTE]
> The exports first shipped in r8. The *Export-only mode fixes* below are
> included in r10 and r11. None of this has been verified on a real iPhone.

Free Apple IDs (SideStore and similar) cannot get the Network Extension
entitlement and rewrite the Bundle IDs, so Usque-ios cannot start a VPN
itself. For that case:

- **Skip VPN setup.** On the last setup step, after accepting the WARP terms,
  **Skip VPN setup and open the app** enters the main screen. Registering a
  WARP identity still works: if the shared Keychain group is unavailable, the
  identity is kept in app-private, device-only Keychain storage that is used
  only for exports. Builds with a working tunnel keep requiring the shared
  group.
- **Restricted main screen.** When the VPN cannot run, Home shows a short
  explanation instead of the connect switch, and automatic connection and the
  kill switch are hidden in Settings with a short note explaining why.
- **Exports that follow the app's settings.** On Home, or in
  **Settings › Tools › Export configurations**, share or copy:

  | Export | For | Uses from the app |
  | --- | --- | --- |
  | Stash YAML (`type: masque`) | Stash iOS 3.6+ | endpoint (IPv4 or IPv6 by IP policy), port, SNI, MTU (1280-1500), DNS, HTTP/3 or HTTP/2, IPv6 tunnel address unless IPv4 only |
  | `masque://` link | Shadowrocket 2.2.90+ | endpoint, port, SNI, DNS, HTTP/2 (`h2=1`) or HTTP/3; IPv4 tunnel address only |
  | `masque://` link (MahsaNG format) | Hiddify v5 | endpoint, port, SNI, MTU, HTTP/3, HTTP/2 or auto; DNS is set in Hiddify |
  | WireGuard `.conf` | WireGuard app | MTU, DNS, IPv4 only, port when it is 500, 1701, 2408 or 4500 |

  The Shadowrocket and Hiddify links use different formats; use each one only
  in its own app. The MASQUE exports use the identity registered in the app.
- **What WireGuard does not use.** SNI, HTTP/3 or HTTP/2, the MASQUE endpoint
  IPs (WireGuard connects to WARP's own WireGuard endpoint), the connect URI and
  other MASQUE options. Each WireGuard export registers a separate WARP
  WireGuard device. MASQUE-only ports such as 443, 4443, 8443 or 8095 are not
  WireGuard ports, so the export keeps 2408 for them.
- **Keep exports private.** Every export contains a private key. Copied text
  stays on this device and expires from the clipboard after five minutes.

### Export-only mode fixes (r9 and r10)

- No error banners after skipping VPN setup: the app no longer reads the VPN
  status when the Packet Tunnel cannot run.
- **Settings › Connection protection › Advanced › Apply changes** now saves the
  settings without restarting anything, and the exports read the saved values.
  A note on that page lists which settings the exports use.
- The Proxy tab is hidden on iOS: local SOCKS5/HTTP proxies, the system proxy
  and chained exits do not exist on iOS. The tunnel is called VPN, not TUN.
- Desktop and Android items are hidden on iOS: start at sign-in, country
  routing, clear all data, diagnostic connection checks and the in-app updater.
  **Test builds on GitHub** in Settings opens this repository's releases
  instead.
- Advanced settings no longer show upstream "please update Usque" hints.
  Options iOS cannot use are hidden in export-only mode, or locked with an iOS
  note when the VPN can run. Congestion control and TLS fingerprint are passed
  to the tunnel (untested on a device).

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
  shared Keychain; profiles never contain secrets. Only builds that cannot run
  the tunnel fall back to app-private, device-only Keychain storage, used for
  exports alone.
- Ordinary builds fail closed: the Engine and extension refuse to start a
  tunnel unless the build is explicitly marked as a device test.
- Report vulnerabilities as described in [SECURITY.md](SECURITY.md).

## Upstream and license

Usque-ios is based on upstream
[Usque](https://github.com/GeorgeXie2333/usque-app) and its contributors, and is
released under the [MIT License](LICENSE.md). Third-party components keep their
own licenses. Cloudflare and WARP are trademarks of Cloudflare, Inc.
