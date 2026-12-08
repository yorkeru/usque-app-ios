import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../core/usque_theme.dart';
import '../../state/app_controller.dart';
import '../common.dart';
import '../listenable_selector.dart';
import '../usque_dialog.dart';

/// States what the bundle contains and excludes before writing it, then
/// reports where it was saved. Nothing is uploaded.
Future<void> exportDiagnosticsWithConsent(
  BuildContext context,
  AppController controller, {
  Map<String, Object?>? supportContext,
}) async {
  final strings = controller.strings;
  final iosSanitizedReport = defaultTargetPlatform == TargetPlatform.iOS;
  final simplifiedChinese = strings.languageCode == 'zh';
  final includedBody = iosSanitizedReport
      ? simplifiedChinese
            ? '仅包含报告格式版本、生成时间、应用与 iOS 版本；如有上下文，还包含经过限制的 onboarding 阶段、步骤和固定失败类别。'
            : 'Report format version, generation time, app/iOS versions, and—when available—allowlisted onboarding stage, step, and fixed failure category.'
      : strings.get('diag_export_included_body');
  final excludedBody = iosSanitizedReport
      ? simplifiedChinese
            ? '不包含账号名称或 ID、WARP 凭据、许可证密钥、Zero Trust 链接、配置项、网络地址、原始错误文本或日志。'
            : 'Account names or IDs, WARP credentials, license keys, Zero Trust links, profile settings, network addresses, raw error text, and logs.'
      : strings.get('diag_export_excluded_body');
  final localOnlyBody = iosSanitizedReport
      ? simplifiedChinese
            ? '这份精简 JSON 报告只保存到你选择的位置；不会自动上传。'
            : 'This small JSON report is saved only where you choose; it is never uploaded automatically.'
      : strings.get('diag_export_local_only');
  final confirmed = await showDialog<bool>(
    context: context,
    builder: (context) => UsqueDialog(
      icon: LucideIcons.fileArchive,
      title: strings.get('export_diagnostics'),
      width: 500,
      content: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Text(strings.get('diag_export_included')),
          const SizedBox(height: 8),
          _PrivacyRow(icon: LucideIcons.circleCheck, text: includedBody),
          const SizedBox(height: 6),
          Text(strings.get('diag_export_excluded')),
          const SizedBox(height: 8),
          _PrivacyRow(icon: LucideIcons.shieldCheck, text: excludedBody),
          const SizedBox(height: 12),
          Text(localOnlyBody, style: Theme.of(context).textTheme.bodySmall),
        ],
      ),
      actions: <Widget>[
        TextButton(
          onPressed: () => Navigator.of(context).pop(false),
          child: Text(strings.get('cancel')),
        ),
        FilledButton.icon(
          onPressed: () => Navigator.of(context).pop(true),
          icon: const Icon(LucideIcons.save),
          label: Text(strings.get('save')),
        ),
      ],
    ),
  );
  if (confirmed != true) return;
  final destination = await controller.diagnostics.export(
    supportContext: supportContext,
  );
  if (context.mounted && destination != null) {
    final savedMessage = iosSanitizedReport
        ? simplifiedChinese
              ? '诊断资料已保存到'
              : 'Diagnostic report saved to'
        : strings.get('diagnostics_saved');
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text('$savedMessage $destination')));
  } else if (context.mounted && controller.diagnostics.lastError != null) {
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(controller.diagnostics.lastError!)));
  }
}

class DiagnosticExportPanel extends StatelessWidget {
  const DiagnosticExportPanel({required this.controller, super.key});
  final AppController controller;

  @override
  Widget build(BuildContext context) => ListenableSelector(
    listenables: <Listenable>[controller, controller.diagnostics],
    selector: () => (
      catalog: controller.strings.catalogId,
      path: controller.diagnostics.lastExportPath,
      exporting: controller.diagnostics.exporting,
    ),
    builder: (context, view) {
      final strings = controller.strings;
      return ContentSection(
        icon: LucideIcons.logs,
        title: strings.get('logs'),
        subtitle: strings.get('diag_logs_subtitle'),
        children: <Widget>[
          if (view.path case final path?) ...<Widget>[
            SelectableText(
              path,
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                fontFamily: UsqueFonts.mono,
                fontFamilyFallback: UsqueFonts.monoFallback,
              ),
            ),
            const SizedBox(height: 12),
          ],
          Align(
            alignment: AlignmentDirectional.centerEnd,
            child: FilledButton.tonalIcon(
              onPressed: view.exporting
                  ? null
                  : () => exportDiagnosticsWithConsent(context, controller),
              icon: view.exporting
                  ? const SizedBox.square(
                      dimension: 17,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(LucideIcons.fileArchive),
              label: Text(strings.get('export_diagnostics')),
            ),
          ),
        ],
      );
    },
  );
}

class _PrivacyRow extends StatelessWidget {
  const _PrivacyRow({required this.icon, required this.text});

  final IconData icon;
  final String text;

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Icon(icon, size: 18, color: UsqueTokens.of(context).success),
        const SizedBox(width: 10),
        Expanded(child: Text(text)),
      ],
    );
  }
}
