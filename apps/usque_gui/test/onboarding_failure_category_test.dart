import 'package:flutter_test/flutter_test.dart';
import 'package:usque/state/app_controller.dart';

void main() {
  test('a missing shared Keychain group has its own diagnostics category', () {
    expect(
      onboardingFailureCategoryForCode('IDENTITY_KEYCHAIN_UNAVAILABLE'),
      'keychain_group_unavailable',
    );
    expect(
      onboardingFailureCategoryForCode('IDENTITY_STORAGE_FAILED'),
      'secure_storage_failed',
    );
    expect(onboardingFailureCategoryForCode('SOMETHING_ELSE'), 'other');
  });
}
