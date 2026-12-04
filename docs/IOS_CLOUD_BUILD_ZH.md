# iOS 云端构建与 IPA 导出

## 先说明当前状态

不需要自己的 Mac：仓库中的 GitHub Actions 会在 macOS runner 上编译 iOS App 和 Packet Tunnel 扩展。这里有两种不同产物：正式签名导出需要 Apple Developer 团队、分发证书私钥和两个匹配的 provisioning profile；真机验收 IPA 则由 CI 打包为无签名测试包，之后由测试者自行签名。签名材料必须由 App 所属的 Apple 团队提供，不能由本工程或云端替用户生成。

**测试 IPA 不是已验证可用的 VPN。** 普通 Runner 与扩展构建默认 fail-closed。只有真机验收 IPA 的打包步骤会在 app 和 Packet Tunnel 扩展中同时写入明确测试标记，以便用户实际尝试连接与检查设备流量；`production_capable` 与 `data_plane_ready` 仍固定为 false，且 UI 会显示测试警告。`includeAllNetworks` 外层流量处理、实际 peer、路由/DNS 泄漏及切网/睡眠/停止行为仍须真机验收。CI 只能验证构建和源码契约。

## 1. 将源码放到 GitHub

把本工程源码上传/提交到你有权限的 GitHub 仓库。保留 `.github/workflows/ios.yml`、`tool/verify_ios_signing_profiles.py` 和 `tool/test_verify_ios_signing_profiles.py`。不要把 `.p12`、`.mobileprovision`、密码或 Base64 签名材料放进仓库。

推送到 `main`、`dev` 或 `release/**`，或者打开相关 Pull Request，会自动运行无签名构建和源码验证。一般自动任务只上传构建检查文件，不会生成 IPA；例外是 `release/ios-device-test-*` 验收分支，会额外打包一个仅供自签验收的无签名 IPA。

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

## 4. 手动运行并取回正式签名 IPA

1. 打开仓库 **Actions → iOS build → Run workflow**。
2. 选择包含 iOS 工作流的分支。
3. 将 **Export a signed IPA** 设为 `true`。
4. 选择 `app-store-connect` 或 `ad-hoc`，再运行工作流。
5. 等待 `iOS source, Rust targets, and unsigned Xcode builds` 与 `Signed IPA export` 两个 job 都成功。
6. 打开该次运行，下载 `usque-ios-app-store-connect-ipa` 或 `usque-ios-ad-hoc-ipa` artifact。当前 IPA artifact 保留 14 天。

签名 job 使用独立的 macOS runner，会在归档前自行构建 iOS Rust 静态库；它不依赖前一个 job 的工作目录或临时构建产物。

若 `ios-signing` Environment 要求人工审批，审批通过后签名 job 才会继续。配置校验失败时先按日志指出的 profile/Bundle ID/capability 修正；不要绕过签名或安全检查。

## 5. 生成真机验收用的无签名 IPA

1. 在 **Actions → iOS build → Run workflow** 选择包含当前 `ios.yml` 的分支，把 **Package an unsigned iOS device-test IPA** 设为 `true`；专用 `release/ios-device-test-*` 分支会在 push 时自动打包。
2. 等待 `iOS source, Rust targets, and unsigned Xcode builds` job 成功，下载 `usque-ios-device-test-unsigned-ipa` artifact。
3. 该包的主 App 名称为 **Usque TEST**，且 Runner 与 Packet Tunnel 均带有 test-only 标记；普通构建仍默认关闭 VPN 激活。用你自己的 Apple 团队、匹配的 App/扩展 provisioning profiles 和签名工具完成重签。
4. 两份 profile 都必须允许 `packet-tunnel-provider` Network Extension entitlement，并匹配 Bundle ID、App Group 和共享 Keychain group。普通免费个人签名可能不具备此 entitlement；若系统拒绝安装或启动扩展，先确认 Apple Developer 能力/profile，而不要把该结果当作隧道验证。
5. 安装后仅用于有计划的真机验收：检查实际 IPv4/IPv6 流量、DNS、隧道外泄、停止与切网/睡眠恢复。没有完成这些检查前，不要依赖它来保护日常流量，也不要将其称为可用 VPN。

## 本轮 iOS 构建验证（2026-12-04）

[iOS build run 47274751224](https://github.com/yorkeru/usque-app-ios/actions/runs/47274751224) 在提交 `7b0d33c927d8fa98eb32e4f9a8fa8330c69d7da5` 上成功，包含 Flutter 分析/测试、iOS Rust device 与 simulator 构建、无签名真机 Runner/Packet Tunnel 构建、扩展嵌入检查、测试 IPA 打包和 artifact 上传。[CodeQL run 47274751287](https://github.com/yorkeru/usque-app-ios/actions/runs/47274751287) 也通过。下载后的 IPA 已核验：显示名 **Usque TEST**；Runner 与 Packet Tunnel 的 `USQUEDeviceTestBuild` 均为 `YES`；扩展 Bundle ID 与 Packet Tunnel 类型正确；两者可执行文件均为 arm64；Runner.app 与 PacketTunnel.appex 顶层没有代码签名。SHA-256：`445533489d3c34ac57a7df17e83a74ed9f92dfb8fffdf6cd19636f97c2e6a117`。

独立的仓库级 [CI run 47274751320](https://github.com/yorkeru/usque-app-ios/actions/runs/47274751320) 仍有格式、lint、依赖审计及其他平台检查失败；相同失败项在前一提交 `06c26937` 的 CI 运行中已存在。因此这里只能说 iOS build 与 CodeQL 通过，不能称整个仓库 CI 全绿。

### 安装失败修正：r2

上一版 IPA 的 `PacketTunnel.appex/Info.plist` 实际缺少 `CFBundleVersion` 和 `CFBundleShortVersionString`，导致 iOS 安装时报 `bundleVersion must be set in placeholder attributes for an app extension placeholder`。修复将扩展 plist 改为直接引用 Flutter 版本变量；打包时再以 Runner 的已展开版本值写入扩展，并在上传前强制检查两个字段均存在且完全相同。

[iOS build run 47310650547](https://github.com/yorkeru/usque-app-ios/actions/runs/47310650547) 在提交 `3e74e138f56e9fd28afaa733294b95285041a123` 上成功。下载后的 r2 IPA 已独立核验：Runner 与扩展版本均为 `0.3.5`、build `31`；Packet Tunnel Bundle ID、扩展类型和测试标记正确；Runner 与扩展二进制均为 arm64，两个顶层包未签名。IPA SHA-256：`42e4d29c3ddd00f8dae7003186443fcb784bb684fdc86bfe1f96100630bcdf67`。可从 [r2 自签验收预发布](https://github.com/yorkeru/usque-app-ios/releases/tag/ios-self-sign-test-2026-12-04-r2) 获取。旧标签 `ios-self-sign-test-2026-12-04` 已标记为已取代，请勿安装。

## 当前交付边界

源码已包含受双重 test-only 标记保护的 Packet Tunnel 启动路径；修正后的无签名验收 IPA 已发布为 [r2 iOS 自签测试预发布](https://github.com/yorkeru/usque-app-ios/releases/tag/ios-self-sign-test-2026-12-04-r2)，需由测试者使用自己的 Apple 团队签名。构建与 IPA 包结构核验不能替代签名安装后的 iPhone 流量验证。IPv4/IPv6、DNS/隧道泄漏、停止、切网及睡眠恢复仍未完成真机验收，因此当前产物不能视为可用 VPN。继续移植与验收清单见 `IOS_PORT.md`。
