# Usque iOS 移植与云端构建

## 当前状态

工程现在包含 Flutter iOS Runner、Packet Tunnel Network Extension、Rust runtime 的 iOS C ABI、Flutter `engine` / `engine_events` 原生通道、有限的 Consumer WARP identity onboarding，以及云端 macOS 构建/签名配置。Runner 负责 profile 目录与 UI 状态桥接；profile 配置仅保存到共享 App Group，身份材料使用 Runner 与扩展共享的 Keychain group。Packet Tunnel 使用一次性 Start envelope 和 profile/session 标识，并通过 broker 对 Rust 请求的 identity 持久化执行 Keychain compare-and-swap。

这是一份可继续构建和审查的源码工程，**不是已验证可用的 iOS VPN**。为避免未经验证的连接被 UI 当作可用功能，主 Engine 的 `connect` / `retry` 与底层 `ios_vpn.start` 通道都 fail-closed，返回未验证错误；能力表将 VPN 标为不可用，Provider 快照和 Rust `production_capable` 也固定为 `false`。当前 onboarding 只支持 Consumer WARP；Zero Trust、链路配置、自动 endpoint 和其他平台能力不会被伪装成 iOS 已支持。

## 已实现的 iOS 接线

- Runner 注册 Flutter `engine`、`engine_events` 和 `ios_vpn` 通道，提供状态快照、有限 profile 管理及安全的身份 onboarding。
- 新注册的 Consumer WARP identity 先经 Rust C ABI 校验，再写入只允许本机使用的共享 Keychain；profile 中递归移除密码、token、secret、identity 等敏感字段。Rust 运行期请求更新身份时，Packet Tunnel 会校验 callback、session、profile 和旧身份值后才更新 Keychain 并返回 ACK。
- Runner 与 Packet Tunnel 均配置 App Group 和共享 Keychain entitlement。启动请求限于当前实现的数值 Custom endpoint、双栈 tunnel settings、VPN frontend 和不带 chain 的配置。
- Runner 使用 iOS 14.0+ `includeAllNetworks` 全隧道配置；Packet Tunnel 安装双栈默认路由但不添加 endpoint IP 排除路由。Apple 文档说明全隧道会自动排除直接与 VPN server 通信的外层流量；Rust socket 及网络切换仍需真机验证。
- Packet Tunnel 将 IPv4/IPv6 默认路由与 DNS 设置、packetFlow 桥接、阻塞开关和 Rust runtime 生命周期相连；停止时先提交 Rust Stop，再等待 packetFlow 屏障，最后销毁 runtime。
- Stop 使用单一 teardown 所有者门闩；重复系统停止请求排队等待同一清理屏障，超时后保留仍可能正在回调的 native runtime，避免重复轮询或释放悬空句柄。
- `setTunnelNetworkSettings` 调用通过有界串行队列执行。超时的非清理设置请求不会在之后启动；清理请求仍排在在途回调之后，避免迟到回调把已停止隧道的路由重新装回。VPN Stop 轮询耗尽时返回明确的 `IOS_VPN_STOP_INCOMPLETE`，不再把仍活动状态当作成功。

## 尚未通过的安全与兼容性验收

Apple 的 [VPN 路由文档](https://developer.apple.com/documentation/networkextension/routing-your-vpn-network-traffic) 与 [`NEVPNProtocol.includeAllNetworks`](https://developer.apple.com/documentation/networkextension/nevpnprotocol/includeallnetworks) 说明 `includeAllNetworks`（iOS 14.0+）会把网络流量导向隧道，并自动排除直接与 VPN server 通信的流量；因此当前实现不再创建 `/32` 或 `/128` endpoint 排除路由，避免同一目标 IP 的其他应用流量被一起送往物理接口。Apple 也说明该模式下 `enforceRoutes` 会被忽略。此行为尚未在本项目的签名 iPhone 与 Rust socket 上实测，不能仅凭文档或静态检查视为已验收。`protect_socket` 仍只接受经校验的数值 WARP endpoint、协议族和端口，并在 socket `connect` 前触发；没有 fd peer 核验。路由/DNS 泄漏、VPN server 外层连接识别、网络切换、睡眠唤醒、异常停止、实际 IPv4/IPv6 包收发都必须在设备上审查和测试；通过前不应启用 VPN readiness，也不应把 IPA 当作功能性 VPN 分发。

## 本轮源码验证

Linux 环境中可验证的检查包括：

```bash
cargo test -p usque-macos-runtime --locked
python3 tool/check_ios_source_contract.py
python3 -m unittest -v tool/test_check_ios_source_contract.py
(cd tool && python3 -m unittest -v test_verify_ios_signing_profiles.py)
cd apps/usque_gui
flutter analyze --no-pub
mkdir -p /tmp/usque-xdg && chmod 700 /tmp/usque-xdg
XDG_RUNTIME_DIR=/tmp/usque-xdg flutter test --no-pub --exclude-tags golden
```

本轮 Linux 全量非 Golden Flutter 测试通过：1,701 项通过、10 项跳过；使用短 `XDG_RUNTIME_DIR` 避免运行环境路径限制。Dart analysis 无问题，Rust crate 测试 23 项、iOS 控制客户端专项测试 6 项、iOS 源码合约及 target 归属测试 3 项、签名 profile 测试 12 项均通过。静态检查不能替代 Apple 编译器或设备测试。

最终源码改动后再次运行 `python3 tool/check_ios_source_contract.py`，并通过 `python3 -m unittest discover -s tool -p 'test_*.py'`（413 项通过、114 项跳过）。当前终端找不到 `flutter` / `dart` 命令，因此没有在最后一处 Swift 配置改动后重跑 Flutter；上面的 Flutter 与 Rust 结果是此前已完成的测试记录。

当前执行环境是 Linux，不含 `xcodebuild`、Swift 编译器或 iOS SDK；本轮没有运行 Xcode/macOS 构建、签名、IPA 导出或真机流量/泄漏测试，也没有 Apple 签名材料或已连接的 GitHub 仓库。

## 在 macOS 上的本地构建检查

在仓库根目录执行：

```bash
rustup toolchain install 1.97.1 --profile minimal
bash tool/build_ios_rust.sh
cd apps/usque_gui
flutter pub get --enforce-lockfile
flutter analyze --no-pub
flutter test --no-pub --exclude-tags golden
flutter build ios --simulator --release --no-pub
flutter build ios --release --no-codesign --no-pub
```

Flutter 和 Rust 版本应保持仓库固定值：Flutter 3.44.7（revision `84fc5cbb223bc12f83d65b647ff8a56caf779ffd`）与 Rust 1.97.1。无签名构建只检查工程、Rust 静态库链接和扩展嵌入，不会生成可安装 IPA，也不证明 VPN 数据面工作。

## 云端签名构建

`.github/workflows/ios.yml` 使用 `macos-15` runner，推送和相关 Pull Request 会运行无签名检查；手动运行时 `build_ipa` 默认关闭。只有打开该选项并通过签名环境审批后，工作流才会使用 Apple Developer 提供的证书与 profiles 导出 IPA。它不会自动上传 App Store Connect，也不会代替真机流量测试。

签名所需配置：

- App ID：`io.github.georgexie2333.usque`；扩展 App ID：`io.github.georgexie2333.usque.PacketTunnel`。
- 两个 App ID 均需启用 Network Extension 的 Packet Tunnel Provider、关联 App Group `group.io.github.georgexie2333.usque`，并允许共享 Keychain group `$(AppIdentifierPrefix)io.github.georgexie2333.usque.shared`。
- 分别为 App 和扩展创建与导出方式匹配的 distribution provisioning profile。签名校验会检查 Team ID、显式 Bundle ID、iOS 分发类型、Network Extension、App Group 和共享 Keychain group；Keychain 权限可由精确 group 或同 Team 前缀通配 group 授予。
- GitHub `ios-signing` Environment 需要 Apple Distribution `.p12`、密码、Team ID 和两份 provisioning profile 的 Base64 secrets。证书/profile 不应提交到源码仓库。

详细操作见 [iOS 云端构建与 IPA 导出](IOS_CLOUD_BUILD_ZH.md)。

## 真机验收清单

在考虑开启 VPN 能力或交付功能性 IPA 前，至少需要：在 macOS/Xcode 编译 Runner 和 Packet Tunnel、验证签名及 extension 安装、在设备上验证共享 Keychain 更新与拒绝错误路径；检查 endpoint socket 的实际连接目标及排除路由隔离；验证 IPv4、IPv6、DNS、网络切换、睡眠/唤醒和异常 Stop；并通过设备抓包或等价手段完成系统流量与泄漏测试。任何一项未通过，`production_capable` 都应继续为 `false`。
