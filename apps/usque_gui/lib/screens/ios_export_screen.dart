import 'package:flutter/material.dart';

import '../state/app_controller.dart';
import '../widgets/common.dart';
import '../widgets/ios_export_panel.dart';

/// Settings › Export configurations (iOS). Exports follow the active
/// profile's current settings.
class IosExportScreen extends StatelessWidget {
  const IosExportScreen({required this.controller, super.key});

  final AppController controller;

  @override
  Widget build(BuildContext context) {
    final strings = controller.strings;
    final text = IosExportText(chinese: strings.languageCode == 'zh');
    return SubPage(
      contentWidth: 880,
      title: text.title,
      subtitle: text.subtitle,
      backLabel: strings.get('back'),
      child: IosExportPanel(
        chinese: strings.languageCode == 'zh',
        profile: controller.activeProfile,
        vpnUnavailable: controller.iosExportOnly,
      ),
    );
  }
}
