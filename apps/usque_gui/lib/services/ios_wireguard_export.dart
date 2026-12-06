import 'package:flutter/services.dart';

/// iOS-only: asks the native side to enroll a fresh WARP WireGuard device and
/// hand its configuration to the share sheet. Works without the Network
/// Extension entitlement, for builds signed with a free Apple ID.
class IosWireguardExport {
  const IosWireguardExport({MethodChannel? channel})
    : _channel = channel ?? _defaultChannel;

  static const MethodChannel _defaultChannel = MethodChannel(
    'io.github.georgexie2333.usque/engine',
  );
  final MethodChannel _channel;

  /// Returns true when the share sheet completed an action.
  Future<bool> export() async {
    final value = await _channel.invokeMethod<String>(
      'exportWarpWireguardConfig',
    );
    return value == 'shared';
  }
}
