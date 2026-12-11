import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../core/usque_theme.dart';
import '../models/app_models.dart';
import '../services/ios_client_export.dart';
import 'common.dart';
import 'usque_dialog.dart';

/// Short bilingual texts for the iOS export screens. Like the r6 WireGuard
/// export, these are Simplified Chinese for every Chinese locale and English
/// for every other locale.
class IosExportText {
  const IosExportText({required this.chinese});

  final bool chinese;

  String t(String zh, String en) => chinese ? zh : en;

  String get title => t('导出配置', 'Export configurations');
  String get subtitle => t(
    '把 WARP 配置导出到 Stash、Shadowrocket、Hiddify 或 WireGuard 使用。',
    'Use WARP in Stash, Shadowrocket, Hiddify or WireGuard.',
  );
  String get vpnUnavailableTitle =>
      t('此版本不能直接开启 VPN', 'VPN is not available in this build');
  String get vpnUnavailableBody => t(
    '当前签名（例如 SideStore 免费 Apple ID）没有网络扩展权限，Usque-ios 无法自己建立 VPN。连接开关已停用。请用下方的导出功能，把配置导入 Stash、Shadowrocket、Hiddify 或 WireGuard。',
    'This signature (for example SideStore with a free Apple ID) has no Network Extension permission, so Usque-ios cannot start a VPN itself. The connect switch is turned off. Use the exports below to import a configuration into Stash, Shadowrocket, Hiddify or WireGuard.',
  );
  String get followsSettings => t(
    'MASQUE 导出会使用当前设置：端点、端口、SNI、MTU、DNS、HTTP/3 或 HTTP/2、IP 策略。',
    'MASQUE exports use your current settings: endpoint, port, SNI, MTU, DNS, HTTP/3 or HTTP/2, IP policy.',
  );
  String get secretWarning => t(
    '导出内容包含私钥，请勿发给他人或公开。复制到剪贴板的内容仅限本机，5 分钟后自动清除。',
    'Exports contain a private key. Do not share or post them. Copied text stays on this device and expires after 5 minutes.',
  );
  String get identityMissing => t(
    '还没有 WARP 身份。MASQUE 导出需要先注册（免费，使用 WARP 条款）。',
    'No WARP identity yet. MASQUE exports need one (free, under the WARP terms).',
  );
  String get register => t('注册 WARP 身份', 'Register WARP identity');
  String get registerFailed => t(
    '注册失败，请检查网络后重试。',
    'Registration failed. Check the network and try again.',
  );
  String get share => t('分享', 'Share');
  String get copy => t('复制', 'Copy');
  String get copied => t('已复制，5 分钟后自动清除。', 'Copied. It expires in 5 minutes.');
  String get stashTitle => t('Stash（YAML）', 'Stash (YAML)');
  String get stashBody => t(
    '需要 Stash iOS 3.6+。分享 .yaml 文件导入；已有配置时，只需复制 proxies 下的节点。',
    'Requires Stash iOS 3.6+. Share the .yaml file to import, or copy the node under proxies into an existing profile.',
  );
  String get shadowrocketTitle =>
      t('Shadowrocket（masque:// 链接）', 'Shadowrocket (masque:// link)');
  String get shadowrocketBody => t(
    '需要 Shadowrocket 2.2.90+。复制链接后在 Shadowrocket 中从剪贴板添加。此链接只带 IPv4 隧道地址。',
    'Requires Shadowrocket 2.2.90+. Copy the link, then add it from the clipboard in Shadowrocket. This link carries the IPv4 tunnel address only.',
  );
  String get hiddifyTitle =>
      t('Hiddify（masque:// 链接）', 'Hiddify (masque:// link)');
  String get hiddifyBody => t(
    '需要 Hiddify v5。链接格式与 Shadowrocket 不同（MahsaNG 格式），不能混用。DNS 在 Hiddify 的设置里调整。',
    'Requires Hiddify v5. The link format differs from Shadowrocket (MahsaNG format); do not mix them. Set DNS in Hiddify’s settings.',
  );
  String get wireguardTitle => t('WireGuard（.conf）', 'WireGuard (.conf)');
  String get wireguardBody => t(
    '每次导出都会向 Cloudflare 注册一个独立的 WARP WireGuard 设备，与上面的 MASQUE 身份无关。已套用：MTU、DNS、仅 IPv4、端口（仅当端口为 500/1701/2408/4500 时，否则用 2408）。',
    'Each export registers a separate WARP WireGuard device with Cloudflare, unrelated to the MASQUE identity above. Applied: MTU, DNS, IPv4 only, and the port when it is 500/1701/2408/4500 (otherwise 2408).',
  );
  String get wireguardIgnored => t(
    'WireGuard 不支持、不会套用：SNI、HTTP/3 或 HTTP/2、MASQUE 端点 IP（WireGuard 使用 WARP 自己的 WireGuard 端点）、连接 URI 及其他 MASQUE 选项。',
    'Not supported by WireGuard and not applied: SNI, HTTP/3 or HTTP/2, the MASQUE endpoint IPs (WireGuard uses WARP’s own WireGuard endpoint), connect URI and other MASQUE options.',
  );
  String get wireguardAction => t('生成并分享 .conf', 'Generate and share .conf');

  /// Advanced settings in export-only mode.
  String get advancedNote => t(
    '当前签名不能开启 VPN，应用修改只会保存设置，不会重启连接。只对内置 VPN 生效的选项已隐藏；导出会使用这里的端点、端口、SNI、MTU、WARP DNS、HTTP/3 或 HTTP/2 和 IP 策略。',
    'This signature cannot start the VPN, so Apply changes only saves the settings and restarts nothing. Options that only affect the built-in VPN are hidden; exports use the endpoint, port, SNI, MTU, WARP DNS, HTTP/3 or HTTP/2 and IP policy saved here.',
  );

  /// Settings › Connection in export-only mode, where connect, automatic
  /// connection and the kill switch are not offered.
  String get vpnOnlyControlsNote => t(
    '连接、自动连接和断网保护需要内置 VPN，当前签名无法使用，因此已隐藏。其他设置仍可修改并用于导出。',
    'Connect, automatic connection and the kill switch need the built-in VPN, which this signature cannot run, so they are hidden. Other settings can still be changed and are used by exports.',
  );

  /// iOS replacement for upstream's in-app updater.
  String get releasesTitle => t('测试版下载（GitHub）', 'Test builds on GitHub');
  String get releasesSubtitle => t(
    '在 GitHub Releases 查看 Usque-ios 的新测试版，下载 IPA 后自行签名安装。',
    'See new Usque-ios test builds on GitHub Releases. Download the IPA and sign it yourself.',
  );

  /// Diagnostics on iOS, where connection checks cannot run.
  String get diagnosticsNote => t(
    'iOS 版本不能运行连接检查。可以导出一份本机诊断报告（不含账号、密钥和日志）。',
    'Connection checks cannot run on iOS. You can save a local diagnostic report (no accounts, keys or logs).',
  );
  String get failed => t(
    '导出失败，请检查设置和网络后重试。',
    'Export failed. Check the settings and the network, then try again.',
  );
  String get profileInvalid => t(
    '当前设置无法导出，请检查端点和 SNI。',
    'The current settings cannot be exported. Check the endpoint and SNI.',
  );
  String get unavailable =>
      t('此版本不支持导出。', 'Export is not available in this build.');
}

/// One-line summaries of what an export carries, for display only.
class IosExportSummary {
  const IosExportSummary._();

  static String masque(UsqueProfile profile) {
    final v4Only = profile.ipPolicy == IpPolicy.ipv4Only;
    final preferV6 =
        profile.ipPolicy == IpPolicy.preferIpv6 ||
        profile.ipPolicy == IpPolicy.ipv6Only;
    final v4 = profile.endpointIpv4.trim();
    final v6 = profile.endpointIpv6.trim();
    final server = switch (profile.ipPolicy) {
      IpPolicy.ipv4Only => v4,
      IpPolicy.ipv6Only => v6,
      _ when preferV6 && v6.isNotEmpty => v6,
      _ => v4.isNotEmpty ? v4 : v6,
    };
    final host = server.contains(':') ? '[$server]' : server;
    final transport = switch (profile.transport) {
      TransportPolicy.http2 => 'HTTP/2',
      TransportPolicy.http3 => 'HTTP/3',
      TransportPolicy.automatic => 'auto',
    };
    final dns = [
      if (profile.dnsIpv4.trim().isNotEmpty) profile.dnsIpv4.trim(),
      if (!v4Only && profile.dnsIpv6.trim().isNotEmpty) profile.dnsIpv6.trim(),
    ].join(', ');
    final sni = profile.sni.trim().isEmpty ? '-' : profile.sni.trim();
    return '$host:${profile.endpointPort} · SNI $sni · MTU ${profile.mtu} · '
        'DNS $dns · $transport';
  }

  static String wireguard(UsqueProfile profile) {
    final port = wireguardPortForMasquePort(profile.endpointPort) ?? 2408;
    final mtu = profile.mtu.clamp(1280, 1500);
    final v4Only = profile.ipPolicy == IpPolicy.ipv4Only;
    final dns = [
      if (profile.dnsIpv4.trim().isNotEmpty) profile.dnsIpv4.trim(),
      if (!v4Only && profile.dnsIpv6.trim().isNotEmpty) profile.dnsIpv6.trim(),
    ].join(', ');
    return 'WARP WireGuard :$port · MTU $mtu · DNS $dns · '
        '${v4Only ? 'IPv4' : 'IPv4 + IPv6'}';
  }
}

/// Export actions for third-party clients. Used on Home when the VPN cannot
/// run and from Settings › Export configurations.
class IosExportPanel extends StatefulWidget {
  const IosExportPanel({
    required this.chinese,
    required this.profile,
    this.vpnUnavailable = false,
    this.exporter = const IosClientExport(),
    super.key,
  });

  final bool chinese;
  final UsqueProfile profile;
  final bool vpnUnavailable;
  final IosClientExport exporter;

  @override
  State<IosExportPanel> createState() => _IosExportPanelState();
}

class _IosExportPanelState extends State<IosExportPanel> {
  bool _busy = false;
  bool? _identityReady;

  IosExportText get _text => IosExportText(chinese: widget.chinese);

  @override
  void initState() {
    super.initState();
    unawaited(_refresh());
  }

  Future<void> _refresh() async {
    try {
      final availability = await widget.exporter.availability();
      if (mounted) setState(() => _identityReady = availability.identityReady);
    } on Object {
      if (mounted) setState(() => _identityReady = null);
    }
  }

  void _show(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  String _messageFor(Object error) {
    if (error is MissingPluginException) return _text.unavailable;
    if (error is PlatformException) {
      return switch (error.code) {
        'WARP_IDENTITY_MISSING' => _text.identityMissing,
        'EXPORT_PROFILE_INVALID' => _text.profileInvalid,
        'IOS_UNSUPPORTED' => _text.unavailable,
        _ => _text.failed,
      };
    }
    return _text.failed;
  }

  Future<void> _guard(Future<void> Function() work) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await work();
    } on Object catch (error) {
      // Only a fixed, localized message is shown; never the native text.
      _show(_messageFor(error));
      if (error is PlatformException &&
          error.code == 'WARP_IDENTITY_MISSING' &&
          mounted) {
        setState(() => _identityReady = false);
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _export(IosClientExportKind kind, IosExportAction action) =>
      _guard(() async {
        final result = await widget.exporter.exportClient(kind, action);
        if (result == IosExportResult.copied) _show(_text.copied);
      });

  Future<void> _exportWireguard() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => UsqueDialog(
        icon: LucideIcons.fileArchive,
        title: _text.wireguardTitle,
        content: Text('${_text.wireguardBody}\n\n${_text.wireguardIgnored}'),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: Text(_text.t('取消', 'Cancel')),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: Text(_text.wireguardAction),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    await _guard(() async {
      await widget.exporter.exportWireguard();
    });
  }

  Future<void> _register() => _guard(() async {
    try {
      await widget.exporter.registerIdentity(
        profileId: widget.profile.id,
        locale: WidgetsBinding.instance.platformDispatcher.locale
            .toLanguageTag(),
      );
    } on PlatformException {
      _show(_text.registerFailed);
      return;
    }
    await _refresh();
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final text = _text;
    final masqueEnabled = !_busy && _identityReady != false;
    Widget masqueRow(
      IosClientExportKind kind,
      String title,
      String body, {
      bool share = true,
    }) => Padding(
      padding: const EdgeInsets.only(top: UsqueSpace.m),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Text(title, style: theme.textTheme.titleSmall),
          const SizedBox(height: UsqueSpace.xxs),
          Text(body, style: theme.textTheme.bodySmall),
          const SizedBox(height: UsqueSpace.xs),
          Wrap(
            spacing: UsqueSpace.s,
            runSpacing: UsqueSpace.xs,
            children: <Widget>[
              if (share)
                OutlinedButton.icon(
                  key: ValueKey('ios-export-${kind.wireName}-share'),
                  onPressed: masqueEnabled
                      ? () => unawaited(_export(kind, IosExportAction.share))
                      : null,
                  icon: const Icon(LucideIcons.share),
                  label: Text(text.share),
                ),
              OutlinedButton.icon(
                key: ValueKey('ios-export-${kind.wireName}-copy'),
                onPressed: masqueEnabled
                    ? () => unawaited(_export(kind, IosExportAction.copy))
                    : null,
                icon: const Icon(LucideIcons.copy),
                label: Text(text.copy),
              ),
            ],
          ),
        ],
      ),
    );

    return Column(
      key: const ValueKey('ios-export-panel'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        if (widget.vpnUnavailable) ...<Widget>[
          WarningBanner(
            key: const ValueKey('ios-export-vpn-unavailable'),
            title: text.vpnUnavailableTitle,
            message: text.vpnUnavailableBody,
          ),
          const SizedBox(height: UsqueSpace.m),
        ],
        Panel(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              Row(
                children: <Widget>[
                  const Icon(LucideIcons.fileArchive),
                  const SizedBox(width: UsqueSpace.s),
                  Expanded(
                    child: Text(text.title, style: theme.textTheme.titleMedium),
                  ),
                  if (_busy)
                    const SizedBox.square(
                      dimension: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    ),
                ],
              ),
              const SizedBox(height: UsqueSpace.xs),
              Text(text.followsSettings, style: theme.textTheme.bodySmall),
              const SizedBox(height: UsqueSpace.xxs),
              Text(
                IosExportSummary.masque(widget.profile),
                key: const ValueKey('ios-export-masque-summary'),
                style: theme.textTheme.bodySmall,
              ),
              const SizedBox(height: UsqueSpace.xs),
              HintText(text.secretWarning),
              if (_identityReady == false) ...<Widget>[
                const SizedBox(height: UsqueSpace.m),
                Text(text.identityMissing, style: theme.textTheme.bodyMedium),
                const SizedBox(height: UsqueSpace.xs),
                Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: FilledButton.icon(
                    key: const ValueKey('ios-export-register'),
                    onPressed: _busy ? null : () => unawaited(_register()),
                    icon: const Icon(LucideIcons.userPlus),
                    label: Text(text.register),
                  ),
                ),
              ],
              masqueRow(
                IosClientExportKind.stash,
                text.stashTitle,
                text.stashBody,
              ),
              masqueRow(
                IosClientExportKind.shadowrocket,
                text.shadowrocketTitle,
                text.shadowrocketBody,
              ),
              masqueRow(
                IosClientExportKind.hiddify,
                text.hiddifyTitle,
                text.hiddifyBody,
              ),
              const SizedBox(height: UsqueSpace.m),
              Divider(height: 1, color: UsqueTokens.of(context).hairline),
              const SizedBox(height: UsqueSpace.m),
              Text(text.wireguardTitle, style: theme.textTheme.titleSmall),
              const SizedBox(height: UsqueSpace.xxs),
              Text(text.wireguardBody, style: theme.textTheme.bodySmall),
              const SizedBox(height: UsqueSpace.xxs),
              Text(
                IosExportSummary.wireguard(widget.profile),
                key: const ValueKey('ios-export-wireguard-summary'),
                style: theme.textTheme.bodySmall,
              ),
              const SizedBox(height: UsqueSpace.xs),
              HintText(text.wireguardIgnored),
              const SizedBox(height: UsqueSpace.xs),
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: OutlinedButton.icon(
                  key: const ValueKey('ios-export-wireguard-profile'),
                  onPressed: _busy ? null : () => unawaited(_exportWireguard()),
                  icon: const Icon(LucideIcons.share),
                  label: Text(text.wireguardAction),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}
