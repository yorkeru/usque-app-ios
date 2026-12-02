# iOS 云端构建与 IPA 导出

## 先说明当前状态

不需要自己的 Mac：仓库中的 GitHub Actions 会在 macOS runner 上编译 iOS App 和 Packet Tunnel 扩展。但导出可安装的签名 IPA 仍需要 Apple Developer 团队、分发证书私钥和两个匹配的 provisioning profile。签名文件必须由 App 所属的 Apple 团队提供，不能由本工程或云端替用户生成。

**当前产物仍不是已验证可用的 VPN。** Runner 已接入 Flutter `engine` / `engine_events`、有限 profile 管理和 Consumer WARP identity onboarding；Packet Tunnel 已接入一次性 Start envelope、Rust runtime 生命周期、双栈路由/DNS 和有界 packetFlow 桥。为保持 fail-closed，Engine 的 `connect` / `retry` 与底层 `ios_vpn.start` 都返回未验证错误，VPN 能力及生产 readiness 固定为 false；socket 目标发生在 `connect` 前，无法核验实际 peer。即使成功签名并导出 IPA，也不能把它当作已验收的 Usque VPN 客户端。CI 只能验证构建和源码契约，不能替代 iPhone 真机流量/泄漏测试。

## 1. 将源码放到 GitHub

把本工程源码上传/提交到你有权限的 GitHub 仓库。保留 `.github/workflows/ios.yml`、`tool/verify_ios_signing_profiles.py` 和 `tool/test_verify_ios_signing_profiles.py`。不要把 `.p12`、`.mobileprovision`、密码或 Base64 签名材料放进仓库。

推送到 `main`、`dev` 或 `release/**`，或者打开相关 Pull Request，会自动运行无签名构建和源码验证。该自动任务只上传构建检查文件，不会生成可安装 IPA。

## 2. 准备 Apple Developer 签名资料

在 Apple Developer 中创建或确认以下 App ID：

- 主 App：`io.github.georgexie2333.usque`
- Packet Tunnel 扩展：`io.github.georgexie2333.usque.PacketTunnel`
- App Group：`group.io.github.georgexie2333.usque`

两个 App ID 都要启用 **Network Extensions → Packet Tunnel Provider**，关联上述 App Group，并启用 Keychain Sharing，使 Runner 与扩展均可访问 `$(AppIdentifierPrefix)io.github.georgexie2333.usque.shared`。分别为主 App 和扩展创建与导出方式一致的 distribution provisioning profile：

- **App Store Connect**：用于上传 App Store Connect/TestFlight；不会自动上传，工作流仅导出 IPA。
- **Ad Hoc**：用于注册过的测试设备；两个 profile 都必须包含目标 iPhone/iPad 的 UDID。

导出 Apple Distribution 证书及其私钥为 `.p12`，并记下导出密码。profile、证书、Team ID 和 Bundle ID 必须来自同一个 Apple Developer 团队。

## 3. 配置 GitHub Environment

在仓库 **Settings → Environments** 新建名为 `ios-signing` 的 Environment。可以设置审批人以保护签名任务。向该 Environment 添加：

| 名称 | 类型 | 值 |
| --- | --- | --- |
| `IOS_TEAM_ID` | Variable | Apple Developer Team ID（10 位） |
| `IOS_DISTRIBUTION_P12_BASE64` | Secret | `.p12` 文件的 Base64 文本 |
| `IOS_DISTRIBUTION_P12_PASSWORD` | Secret | 导出 `.p12` 时设置的密码 |
| `IOS_APP_PROFILE_BASE64` | Secret | 主 App `.mobileprovision` 的 Base64 文本 |
| `IOS_EXTENSION_PROFILE_BASE64` | Secret | 扩展 `.mobileprovision` 的 Base64 文本 |

在 macOS/Linux 上可分别用 `base64 -i 文件路径 | tr -d '\n'` 生成单行 Base64；不要把输出写进仓库、公开日志或聊天。GitHub Environment secret 会仅在签名 job 中读取。工作流会在签名前检查 profile 是否未过期、Team ID/显式 Bundle ID 是否匹配、是否有 Packet Tunnel、App Group 与共享 Keychain capability，以及导出类型和设备列表是否匹配。Keychain group 可以是显式共享 group，也可以由同 Team 前缀通配 entitlement 授予。

## 4. 手动运行并取回 IPA

1. 打开仓库 **Actions → iOS build → Run workflow**。
2. 选择包含 iOS 工作流的分支。
3. 将 **Export a signed IPA** 设为 `true`。
4. 选择 `app-store-connect` 或 `ad-hoc`，再运行工作流。
5. 等待 `iOS source, Rust targets, and unsigned Xcode builds` 与 `Signed IPA export` 两个 job 都成功。
6. 打开该次运行，下载 `usque-ios-app-store-connect-ipa` 或 `usque-ios-ad-hoc-ipa` artifact。当前 IPA artifact 保留 14 天。

签名 job 使用独立的 macOS runner，会在归档前自行构建 iOS Rust 静态库；它不依赖前一个 job 的工作目录或临时构建产物。

若 `ios-signing` Environment 要求人工审批，审批通过后签名 job 才会继续。配置校验失败时先按日志指出的 profile/Bundle ID/capability 修正；不要绕过签名或安全检查。

## 当前交付边界

目前可交付的是含 Runner Engine 通道、安全 Consumer identity 存储、Rust runtime/packetFlow 桥接及云端构建配置的 iOS 源码工程。此工作目录没有 GitHub 仓库连接或 Apple 签名资料，因此未触发远端签名构建或生成 IPA。虽然主 App 通道和 identity onboarding 已接入，VPN 连接仍被显式禁用；工程未经 Xcode、Apple 签名和真机流量/泄漏验证，不能视为已验收的 VPN。继续移植与验收清单见 `IOS_PORT.md`。
