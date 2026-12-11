// Notes for options the iOS build cannot offer. Upstream's capability hints
// ask the user to update the app, but iOS has no in-app updater and the
// missing capability is a limit of the iOS engine, not an old version.

/// Which iOS note replaces an upstream "update the app" hint.
enum IosUnsupportedNote { option, feature, vpnOption }

/// Upstream capability hints and the iOS note shown instead on iOS.
const Map<String, IosUnsupportedNote> kIosUnsupportedHintKeys =
    <String, IosUnsupportedNote>{
      // Tunnel-only options; hidden in export-only mode.
      'cc_upgrade': IosUnsupportedNote.vpnOption,
      'masque_connections_unsupported': IosUnsupportedNote.vpnOption,
      'tls_fingerprint_unsupported': IosUnsupportedNote.vpnOption,
      'disable_quic_unsupported': IosUnsupportedNote.vpnOption,
      'nq_dns_no_capability': IosUnsupportedNote.vpnOption,
      // Options that exports would also read if iOS supported them.
      'endpoint_unsupported': IosUnsupportedNote.option,
      'endpoint_preset_unsupported': IosUnsupportedNote.option,
      'zero_trust_endpoint_unsupported': IosUnsupportedNote.option,
      'nq_finding_unsupported': IosUnsupportedNote.option,
      // Whole features.
      'l4_unsupported': IosUnsupportedNote.feature,
      'bypass_unsupported': IosUnsupportedNote.feature,
      'nq_capability_missing': IosUnsupportedNote.feature,
    };

/// Chain-exit table keys (read through `AppStrings.chain`) replaced on iOS.
const Map<String, IosUnsupportedNote> kIosUnsupportedChainKeys =
    <String, IosUnsupportedNote>{
      'multi_endpoint_unavailable': IosUnsupportedNote.feature,
      'unsupported': IosUnsupportedNote.feature,
    };

typedef IosNotes = ({String option, String feature, String vpnOption});

const IosNotes kIosNotesEn = (
  option: 'The iOS version does not support this option yet.',
  feature: 'The iOS version does not support this feature yet.',
  vpnOption:
      'The built-in VPN in the iOS version does not support this option yet.',
);

const Map<String, IosNotes> kIosNotesCatalogs = <String, IosNotes>{
  'en': kIosNotesEn,
  'zh_CN': (
    option: 'iOS 版暂不支持此选项。',
    feature: 'iOS 版暂不支持此功能。',
    vpnOption: 'iOS 版内置 VPN 暂不支持此选项。',
  ),
  'zh_HK': (
    option: 'iOS 版暫不支援此選項。',
    feature: 'iOS 版暫不支援此功能。',
    vpnOption: 'iOS 版內置 VPN 暫不支援此選項。',
  ),
  'zh_TW': (
    option: 'iOS 版暫不支援此選項。',
    feature: 'iOS 版暫不支援此功能。',
    vpnOption: 'iOS 版內建 VPN 暫不支援此選項。',
  ),
  'ja': (
    option: 'iOS 版はこのオプションにまだ対応していません。',
    feature: 'iOS 版はこの機能にまだ対応していません。',
    vpnOption: 'iOS 版の内蔵 VPN はこのオプションにまだ対応していません。',
  ),
  'ko': (
    option: 'iOS 버전은 아직 이 옵션을 지원하지 않습니다.',
    feature: 'iOS 버전은 아직 이 기능을 지원하지 않습니다.',
    vpnOption: 'iOS 버전의 내장 VPN은 아직 이 옵션을 지원하지 않습니다.',
  ),
  'es': (
    option: 'La versión para iOS aún no admite esta opción.',
    feature: 'La versión para iOS aún no admite esta función.',
    vpnOption:
        'La VPN integrada de la versión para iOS aún no admite esta opción.',
  ),
  'pt': (
    option: 'A versão para iOS ainda não oferece suporte a esta opção.',
    feature: 'A versão para iOS ainda não oferece suporte a este recurso.',
    vpnOption:
        'A VPN integrada da versão para iOS ainda não oferece suporte a esta opção.',
  ),
  'fr': (
    option: 'La version iOS ne prend pas encore en charge cette option.',
    feature:
        'La version iOS ne prend pas encore en charge cette fonctionnalité.',
    vpnOption:
        'Le VPN intégré de la version iOS ne prend pas encore en charge cette option.',
  ),
  'nl': (
    option: 'De iOS-versie ondersteunt deze optie nog niet.',
    feature: 'De iOS-versie ondersteunt deze functie nog niet.',
    vpnOption:
        'De ingebouwde VPN van de iOS-versie ondersteunt deze optie nog niet.',
  ),
  'tr': (
    option: 'iOS sürümü bu seçeneği henüz desteklemiyor.',
    feature: 'iOS sürümü bu özelliği henüz desteklemiyor.',
    vpnOption: 'iOS sürümündeki yerleşik VPN bu seçeneği henüz desteklemiyor.',
  ),
  'ru': (
    option: 'Версия для iOS пока не поддерживает этот параметр.',
    feature: 'Версия для iOS пока не поддерживает эту функцию.',
    vpnOption:
        'Встроенный VPN в версии для iOS пока не поддерживает этот параметр.',
  ),
  'fa': (
    option: 'نسخهٔ iOS هنوز از این گزینه پشتیبانی نمی‌کند.',
    feature: 'نسخهٔ iOS هنوز از این قابلیت پشتیبانی نمی‌کند.',
    vpnOption: 'VPN داخلی نسخهٔ iOS هنوز از این گزینه پشتیبانی نمی‌کند.',
  ),
  'ar': (
    option: 'لا يدعم إصدار iOS هذا الخيار بعد.',
    feature: 'لا يدعم إصدار iOS هذه الميزة بعد.',
    vpnOption: 'لا تدعم شبكة VPN المدمجة في إصدار iOS هذا الخيار بعد.',
  ),
  'de': (
    option: 'Die iOS-Version unterstützt diese Option noch nicht.',
    feature: 'Die iOS-Version unterstützt diese Funktion noch nicht.',
    vpnOption:
        'Das integrierte VPN der iOS-Version unterstützt diese Option noch nicht.',
  ),
  'id': (
    option: 'Versi iOS belum mendukung opsi ini.',
    feature: 'Versi iOS belum mendukung fitur ini.',
    vpnOption: 'VPN bawaan versi iOS belum mendukung opsi ini.',
  ),
  'it': (
    option: 'La versione iOS non supporta ancora questa opzione.',
    feature: 'La versione iOS non supporta ancora questa funzione.',
    vpnOption:
        'La VPN integrata della versione iOS non supporta ancora questa opzione.',
  ),
  'pl': (
    option: 'Wersja na iOS nie obsługuje jeszcze tej opcji.',
    feature: 'Wersja na iOS nie obsługuje jeszcze tej funkcji.',
    vpnOption: 'Wbudowany VPN w wersji na iOS nie obsługuje jeszcze tej opcji.',
  ),
  'th': (
    option: 'เวอร์ชัน iOS ยังไม่รองรับตัวเลือกนี้',
    feature: 'เวอร์ชัน iOS ยังไม่รองรับฟีเจอร์นี้',
    vpnOption: 'VPN ในตัวของเวอร์ชัน iOS ยังไม่รองรับตัวเลือกนี้',
  ),
  'uk': (
    option: 'Версія для iOS поки не підтримує цей параметр.',
    feature: 'Версія для iOS поки не підтримує цю функцію.',
    vpnOption:
        'Вбудований VPN у версії для iOS поки не підтримує цей параметр.',
  ),
  'vi': (
    option: 'Phiên bản iOS chưa hỗ trợ tùy chọn này.',
    feature: 'Phiên bản iOS chưa hỗ trợ tính năng này.',
    vpnOption: 'VPN tích hợp của phiên bản iOS chưa hỗ trợ tùy chọn này.',
  ),
};

String iosUnsupportedNote(String catalogId, IosUnsupportedNote note) {
  final notes = kIosNotesCatalogs[catalogId] ?? kIosNotesEn;
  return switch (note) {
    IosUnsupportedNote.option => notes.option,
    IosUnsupportedNote.feature => notes.feature,
    IosUnsupportedNote.vpnOption => notes.vpnOption,
  };
}
