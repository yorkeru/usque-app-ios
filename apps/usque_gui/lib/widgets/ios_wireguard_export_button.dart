import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../services/ios_wireguard_export.dart';
import 'usque_dialog.dart';

/// Offers a WireGuard configuration export for the official WireGuard app.
/// The built-in tunnel needs the Network Extension entitlement, which free
/// Apple IDs cannot get; this path does not.
class IosWireguardExportButton extends StatefulWidget {
  const IosWireguardExportButton({
    required this.chinese,
    this.exporter = const IosWireguardExport(),
    super.key,
  });

  final bool chinese;
  final IosWireguardExport exporter;

  @override
  State<IosWireguardExportButton> createState() =>
      _IosWireguardExportButtonState();
}

class _IosWireguardExportButtonState extends State<IosWireguardExportButton> {
  bool _busy = false;

  String _t(String zh, String en) => widget.chinese ? zh : en;

  Future<void> _run() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => UsqueDialog(
        icon: LucideIcons.fileArchive,
        title: _t('导出 WireGuard 配置', 'Export WireGuard configuration'),
        content: Text(
          _t(
            '会向 Cloudflare 注册一个新的免费 WARP 设备，生成 .conf 文件，再通过分享菜单交给 WireGuard App 导入。文件里有私钥，请不要发给别人。仅支持 WARP 的 WireGuard，不包含 MASQUE。',
            'Registers a new free WARP device with Cloudflare, creates a .conf file, and opens the share sheet so you can import it into the WireGuard app. The file contains a private key; keep it private. WARP over WireGuard only, not MASQUE.',
          ),
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: Text(_t('取消', 'Cancel')),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: Text(_t('生成并分享', 'Generate and share')),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() => _busy = true);
    String? message;
    try {
      await widget.exporter.export();
    } on PlatformException {
      message = _t(
        '生成失败，请检查网络后重试。',
        'Could not generate the configuration. Check the network and try again.',
      );
    } on MissingPluginException {
      message = _t('此版本不支持导出。', 'Export is not available in this build.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
    if (message != null && mounted) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(message)));
    }
  }

  @override
  Widget build(BuildContext context) => OutlinedButton.icon(
    key: const ValueKey('ios-export-wireguard'),
    onPressed: _busy ? null : () => unawaited(_run()),
    icon: _busy
        ? const SizedBox.square(
            dimension: 17,
            child: CircularProgressIndicator(strokeWidth: 2),
          )
        : const Icon(LucideIcons.fileArchive),
    label: Text(_t('导出 WireGuard 配置', 'Export WireGuard config')),
  );
}
