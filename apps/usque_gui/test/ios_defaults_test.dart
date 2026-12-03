import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:usque/models/app_models.dart';

void main() {
  test('iOS default profile only selects the VPN frontend', () {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);

    final profile = UsqueProfile.defaultProfile();
    final frontends = profile.frontends;

    expect(frontends.tunnel, isTrue);
    expect(frontends.socks5, isFalse);
    expect(frontends.http, isFalse);
    expect(profile.endpointSelection, EndpointSelection.custom);
  });
}
