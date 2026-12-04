# Usque iOS 移植与云端构建

## 当前状态

工程现在包含 Flutter iOS Runner、Packet Tunnel Network Extension、Rust runtime 的 iOS C ABI、Flutter `engine` / `engine_events` 原生通道、有限的 Consumer WARP identity onboarding，以及云端 macOS 构建/签名配置。Runner 负责 profile 目录与 UI 状态桥接；iOS `connect` / `retry` 已接到 Network Extension 的 `prepare`、`start`、`stop`、`status` 生命周期，连接请求只传 profile ID。Runner 从共享 Keychain 读取并用 Rust 校验 Consumer identity，再经 Rust adapter 把 Flutter profile 转成严格的嵌套 `SessionConfiguration`，构造一次性 Start envelope。profile 配置仅保存到共享 App Group，身份材料使用 Runner 与扩展共享的 Keychain group。Packet Tunnel 会独立再校验 envelope 中的 identity，并通过 broker 对 Rust 请求的 identity 持久化执行 Keychain compare-and-swap。

这**不是已验证可用的 iOS VPN**。普通构建的 Runner 与 Packet Tunnel `Info.plist` 都将 `USQUEDeviceTestBuild` 设为 `NO`，Engine 和扩展会 fail-closed，不能启动 tunnel。只有专用真机验收 IPA 的 Actions 打包步骤会把两个 bundle 都明确标记为 `YES`；该测试包可实际尝试连接，方便检查设备流量，但必须由测试者自行签名。测试态下应用只有在 Rust runtime 已连接、路由设置已安装、保护已启用且转发未阻断时才显示活跃；快照仍固定 `ios_vpn_data_plane_ready=false` 与 `production_capable=false`，并显示测试警告。任何情况下都不能把这类 IPA 当作日常可依赖或生产就绪的 VPN。Rust profile adapter 只接受严格限定的数值 custom endpoint、双栈、CONNECT-IP、VPN frontend、无链路及 plain WARP DNS 配置，其他设置会报错而不会静默降级。当前 onboarding 只支持 Consumer WARP；Zero Trust、链路配置、自动 endpoint 和其他平台能力不会被伪装成 iOS 已支持。

常规构建不会打开测试标记。仅在显式 `build_test_ipa` 工作流输入或 `release/ios-device-test-*` 验收分支上，Actions 会在无签名设备包中写入测试标记并打包 IPA；签名后的 bundle 仍需同时具备有效的 Packet Tunnel entitlement、App Group 与共享 Keychain profile。普通免费个人签名未必能获得 Network Extension entitlement。

## 已实现的 iOS 接线

- Runner 注册 Flutter `engine`、`engine_events` 和 `ios_vpn` 通道，提供状态快照、有限 profile 管理及安全的身份 onboarding。
- 新注册的 Consumer WARP identity 先经 Rust C ABI 校验，再写入只允许本机使用的共享 Keychain；profile 中递归移除密码、token、secret、identity 等敏感字段。Rust 运行期请求更新身份时，Packet Tunnel 会校验 callback、session、profile 和旧身份值后才更新 Keychain 并返回 ACK。
- Runner 与 Packet Tunnel 均配置 App Group 和共享 Keychain entitlement。启动请求限于当前实现的数值 Custom endpoint、双栈 tunnel settings、VPN frontend 和不带 chain 的配置。
- Rust iOS profile adapter 会校验字段集合、端点模式、DNS、路由及 frontend 设置，并生成带 `policy_digest` 的嵌套 session configuration；Runner 只向原生 Engine 传 profile ID，不再把扁平 profile 直接当作 Rust runtime 配置。
- Runner 在创建 Start envelope 前从共享 Keychain 读取 identity，并通过 Rust FFI 校验；Packet Tunnel 边界再次调用同一 validator。Provider 会在提交后尝试覆写临时 `Data` 值，但 Swift `Data` 的 copy-on-write 语义意味着这不能保证共享的底层凭据存储已清零；Network Extension 传入的原始 options 缓冲也不受 Provider 所有。Rust 解析后的 identity 使用 `Zeroizing<String>`，但 `JSONSerialization` 创建的 Swift `String` 内存同样无法保证安全擦除；这些都是凭据生命周期限制。尚未在 Apple 编译器或设备上验证 Swift/FFI ABI。
- Runner 使用 iOS 14.0+ `includeAllNetworks` 全隧道配置；Packet Tunnel 安装双栈默认路由但不添加 endpoint IP 排除路由。Apple 文档说明全隧道会自动排除直接与 VPN server 通信的外层流量；Rust socket 及网络切换仍需真机验证。
- Engine 对 `connect`、`retry`、`disconnect` 使用单一生命周期队列，避免异步 status/prepare/start/stop 重叠；停止未确认时不会继续切换 profile。此队列和主线程回调规则已有源码合约断言，但尚不能代替 iOS 运行时测试。
- Packet Tunnel 将 IPv4/IPv6 默认路由与 DNS 设置、packetFlow 桥接、阻塞开关和 Rust runtime 生命周期相连；停止时先提交 Rust Stop，再等待 packetFlow 屏障，最后销毁 runtime。
- packetFlow 快照记录成功进入 Rust 有界队列的包/字节数，以及 `NEPacketTunnelFlow.writePackets` 接受的包/字节数；这些是本地桥接计数，不证明包已通过 Connect-IP 到达外网，也不能替代真机流量与泄漏验收。
- Rust packet FFI 边界会检查 IPv4 IHL/总长度与 IPv6 payload 长度，畸形包在进入有界队列前拒绝；回归测试覆盖有效双栈包、畸形长度、session fence 与队列背压。
- Stop 使用单一 teardown 所有者门闩；系统停止回调一到就同步阻断 packetFlow 转发，再排队等待 Rust Stop 和清理屏障。重复停止请求等待同一屏障，超时后保留仍可能正在回调的 native runtime，避免重复轮询或释放悬空句柄。
- `setTunnelNetworkSettings` 调用通过有界串行队列执行。超时的非清理设置请求不会在之后启动；清理请求仍排在在途回调之后，避免迟到回调把已停止隧道的路由重新装回。VPN Stop 轮询耗尽时返回明确的 `IOS_VPN_STOP_INCOMPLETE`，不再把仍活动状态当作成功。
- Rust 控制入口与 packet-session FFI 共用 `SessionKey` 有效性校验，拒绝零 network generation；回归测试覆盖 Start admission 和 packet FFI session fence。
- Packet Tunnel 的 `tunnelRemoteAddress` 在全隧道路由安装前固定为所选 endpoint，并与 Rust transport 的首选家族一致：Auto、Prefer IPv6、IPv6 only 选择 IPv6，其余选择 IPv4。`protect_socket` 只接纳该固定地址，不会因并发 IPv4/IPv6 探测改变 iOS 外层流量排除目标；其他候选 fail closed，代价是 Auto 在首选 IPv6 不可用时当前不能安全回退到 IPv4。

## 尚未通过的安全与兼容性验收

Apple 的 [VPN 路由文档](https://developer.apple.com/documentation/networkextension/routing-your-vpn-network-traffic) 与 [`NEVPNProtocol.includeAllNetworks`](https://developer.apple.com/documentation/networkextension/nevpnprotocol/includeallnetworks) 说明 `includeAllNetworks`（iOS 14.0+）会把网络流量导向隧道，并自动排除直接与 VPN server 通信的流量；因此当前实现不再创建 `/32` 或 `/128` endpoint 排除路由，避免同一目标 IP 的其他应用流量被一起送往物理接口。Apple 也说明该模式下 `enforceRoutes` 会被忽略。此行为尚未在本项目的签名 iPhone 与 Rust socket 上实测，不能仅凭文档或静态检查视为已验收。`protect_socket` 只接纳安装路由前固定的数值 WARP endpoint、协议族和端口，并在 socket `connect` 前触发；没有 fd peer 核验。不同地址族的 fallback 当前会拒绝；特别是 Auto 首选 IPv6 不可用时可能无法建立 tunnel，需结合物理网络能力实现可验证的安全回退策略。路由/DNS 泄漏、VPN server 外层连接识别、网络切换、睡眠唤醒、异常停止、实际 IPv4/IPv6 包收发都必须在设备上审查和测试；通过前不应启用生产 VPN readiness。专用验收 IPA 可为上述测试临时开启连接，但不能称为可用 VPN 或作为安全保护依赖。

## 本轮源码验证

Linux 环境中可验证的检查包括：

```bash
cargo fmt --check
cargo test -p usque-macos-runtime --locked
python3 tool/check_ios_source_contract.py
python3 -m unittest -v tool/test_check_ios_source_contract.py
(cd tool && python3 -m unittest -v test_verify_ios_signing_profiles.py)
cd apps/usque_gui
flutter analyze --no-pub
mkdir -p /tmp/usque-xdg && chmod 700 /tmp/usque-xdg
XDG_RUNTIME_DIR=/tmp/usque-xdg flutter test --no-pub --exclude-tags golden
```

本轮 Rust 与文档修复后，`cargo test -p usque-macos-runtime --locked` 共 32 项测试通过；`cargo fmt --all -- --check`、iOS 源码合约及其 Python 测试 3 项也通过。此前 Flutter analysis、1,702 项非 Golden Flutter 测试及 Python 工具测试结果仍是较早版本的记录，并非本轮改动后的完整重跑结果。静态检查不能替代 Swift/Xcode 编译、签名或真机测试；任何源代码改动之后都应重新运行清单中的验证命令。

当前执行环境是 Linux，不含 `xcodebuild`、Swift、`clang`、`xcrun` 或 iOS SDK。本轮尝试 `cargo check` iOS device target，但 `ring` 构建因缺少 clang 与 Apple `xcrun`/SDK 而失败；这不能替代 macOS/Xcode 构建。最新已知的 iOS CI 结果来自提交 `4efba93`：未签名 device/simulator 构建、Rust ABI 与 Packet Tunnel extension 嵌入检查通过；本轮新改动尚未经过该 CI。本轮没有运行签名、IPA 导出或真机流量/泄漏测试，当前环境也没有 Apple 签名材料。本轮按要求没有生成或交付测试 IPA；Swift 语法/API 兼容性、更新后 Rust iOS target 链接、签名 entitlement、设备路由与泄漏仍待 macOS/Xcode 和签名真机验收。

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
