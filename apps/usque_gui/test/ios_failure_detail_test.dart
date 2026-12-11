import 'package:flutter_test/flutter_test.dart';
import 'package:usque/core/user_facing_errors.dart';

void main() {
  test('iOS control failures show the code and allowlisted detail', () {
    expect(
      iosFailureDetail(
        'IOS_VPN_CONTROL_FAILED',
        'iOS could not update the VPN configuration. '
            '[ios-detail: save NEVPNErrorDomain 5]',
      ),
      'IOS_VPN_CONTROL_FAILED · save NEVPNErrorDomain 5',
    );
    expect(
      iosFailureDetail(
        'IOS_PROFILE_UNSUPPORTED',
        'Not supported. [ios-detail: profile dns_mode_or_kill_switch]',
      ),
      'IOS_PROFILE_UNSUPPORTED · profile dns_mode_or_kill_switch',
    );
  });

  test('free text and unknown codes are never shown', () {
    expect(
      iosFailureDetail('IOS_VPN_CONTROL_FAILED', 'failed: Bearer secret@host'),
      'IOS_VPN_CONTROL_FAILED',
    );
    expect(
      iosFailureDetail('SOMETHING_ELSE', '[ios-detail: save x 1]'),
      isNull,
    );
    expect(iosFailureDetail(null, null), isNull);
  });
}
