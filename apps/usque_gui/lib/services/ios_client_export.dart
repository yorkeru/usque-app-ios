import 'package:flutter/services.dart';

/// Third-party client formats the iOS app can export.
enum IosClientExportKind {
  /// Stash YAML with one `type: masque` proxy.
  stash('stash'),

  /// `masque://host:port?publicKey=…` link for Shadowrocket 2.2.90+.
  shadowrocket('shadowrocket'),

  /// MahsaNG-shaped `masque://<key>@host:port?…` link read by Hiddify v5.
  hiddify('hiddify');

  const IosClientExportKind(this.wireName);
  final String wireName;
}

enum IosExportAction {
  share('share'),
  copy('copy');

  const IosExportAction(this.wireName);
  final String wireName;
}

/// Outcome of an export that did not throw.
enum IosExportResult { shared, copied, dismissed }

/// What the native side reports before an export. Never carries key material.
class IosExportAvailability {
  const IosExportAvailability({
    required this.vpnAvailable,
    required this.identityReady,
    required this.profileId,
  });

  factory IosExportAvailability.fromMap(Map<Object?, Object?>? map) =>
      IosExportAvailability(
        vpnAvailable: map?['vpn_available'] == true,
        identityReady: map?['identity_ready'] == true,
        profileId: map?['profile_id'] is String
            ? map!['profile_id']! as String
            : '',
      );

  final bool vpnAvailable;
  final bool identityReady;
  final String profileId;
}

/// WARP WireGuard ports that are also MASQUE ports. Only these carry over
/// from the app's MASQUE port to the WireGuard export; every other port
/// (443 in particular) keeps the enrolled WireGuard port (normally 2408).
const List<int> kSharedWireguardPorts = <int>[500, 1701, 2408, 4500];

/// The WireGuard port a MASQUE port maps to, or null to keep the enrolled one.
int? wireguardPortForMasquePort(int masquePort) =>
    kSharedWireguardPorts.contains(masquePort) ? masquePort : null;

/// iOS-only bridge for configuration exports. The configurations contain a
/// private key, so they are built, shared and copied natively and never pass
/// through Dart: these calls only return a status word.
class IosClientExport {
  const IosClientExport({MethodChannel? channel})
    : _channel = channel ?? _defaultChannel;

  static const MethodChannel _defaultChannel = MethodChannel(
    'io.github.georgexie2333.usque/engine',
  );
  final MethodChannel _channel;

  Future<IosExportAvailability> availability() async {
    final value = await _channel.invokeMethod<Map<Object?, Object?>>(
      'getExportAvailability',
    );
    return IosExportAvailability.fromMap(value);
  }

  Future<IosExportResult> exportClient(
    IosClientExportKind kind,
    IosExportAction action,
  ) async {
    final value = await _channel.invokeMethod<String>(
      'exportClientConfig',
      <String, Object?>{'kind': kind.wireName, 'action': action.wireName},
    );
    return _result(value);
  }

  /// Enrolls a separate WARP WireGuard device; with [followProfile] the
  /// active profile's MTU, DNS, IPv4-only choice and a compatible port apply.
  Future<IosExportResult> exportWireguard({bool followProfile = true}) async {
    final value = await _channel.invokeMethod<String>(
      'exportWarpWireguardConfig',
      <String, Object?>{'follow_profile': followProfile},
    );
    return _result(value);
  }

  /// Registers a Consumer WARP identity for [profileId] so MASQUE exports
  /// have a device. Requires the WARP terms to have been accepted.
  Future<void> registerIdentity({
    required String profileId,
    required String locale,
  }) => _channel.invokeMethod<void>('provisionIdentity', <String, Object?>{
    'profile_id': profileId,
    'method': 'register',
    'terms_accepted': true,
    'locale': locale,
  });

  static IosExportResult _result(String? value) => switch (value) {
    'shared' => IosExportResult.shared,
    'copied' => IosExportResult.copied,
    _ => IosExportResult.dismissed,
  };
}
