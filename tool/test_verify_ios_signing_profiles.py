#!/usr/bin/env python3
"""Unit tests for iOS provisioning-profile validation."""

from __future__ import annotations

import unittest
from copy import deepcopy
from datetime import datetime, timedelta, timezone

from verify_ios_signing_profiles import (
    APP_GROUP,
    KEYCHAIN_GROUP_SUFFIX,
    ProfileError,
    validate_profile,
)

TEAM_ID = "A1B2C3D4E5"
APP_BUNDLE = "io.github.georgexie2333.usque"


def profile(bundle_id: str = APP_BUNDLE, *, ad_hoc: bool = False) -> dict:
    result = {
        "TeamIdentifier": [TEAM_ID],
        "ApplicationIdentifierPrefix": [TEAM_ID],
        "ExpirationDate": datetime(2030, 1, 1, tzinfo=timezone.utc),
        "Platform": ["iOS"],
        "Entitlements": {
            "application-identifier": f"{TEAM_ID}.{bundle_id}",
            "com.apple.developer.team-identifier": TEAM_ID,
            "com.apple.developer.networking.networkextension": ["packet-tunnel-provider"],
            "com.apple.security.application-groups": [APP_GROUP],
            "keychain-access-groups": [f"{TEAM_ID}.{KEYCHAIN_GROUP_SUFFIX}"],
            "get-task-allow": False,
        },
    }
    if ad_hoc:
        result["ProvisionedDevices"] = ["00000000-0000000000000000"]
    return result


class SigningProfileTests(unittest.TestCase):
    def validate(self, value: dict, *, method: str = "app-store-connect", bundle: str = APP_BUNDLE) -> None:
        validate_profile(
            value,
            team_id=TEAM_ID,
            bundle_id=bundle,
            export_method=method,
            label="test",
            now=datetime(2029, 1, 1, tzinfo=timezone.utc),
        )

    def test_accepts_app_store_distribution_profile(self) -> None:
        self.validate(profile())

    def test_accepts_team_wildcard_shared_keychain_group(self) -> None:
        value = profile()
        value["Entitlements"]["keychain-access-groups"] = [f"{TEAM_ID}.*"]
        self.validate(value)

    def test_accepts_ad_hoc_profile_with_devices(self) -> None:
        self.validate(profile(ad_hoc=True), method="ad-hoc")

    def test_rejects_wildcard_or_wrong_bundle_identifier(self) -> None:
        value = profile()
        value["Entitlements"]["application-identifier"] = f"{TEAM_ID}.*"
        with self.assertRaisesRegex(ProfileError, "explicit Bundle ID"):
            self.validate(value)

    def test_rejects_missing_packet_tunnel_entitlement(self) -> None:
        value = profile()
        value["Entitlements"]["com.apple.developer.networking.networkextension"] = []
        with self.assertRaisesRegex(ProfileError, "Packet Tunnel"):
            self.validate(value)

    def test_rejects_missing_app_group(self) -> None:
        value = profile()
        value["Entitlements"]["com.apple.security.application-groups"] = []
        with self.assertRaisesRegex(ProfileError, "App Group"):
            self.validate(value)

    def test_rejects_missing_shared_keychain_group(self) -> None:
        value = profile()
        value["Entitlements"]["keychain-access-groups"] = []
        with self.assertRaisesRegex(ProfileError, "shared Keychain"):
            self.validate(value)

    def test_rejects_expired_profile(self) -> None:
        value = profile()
        value["ExpirationDate"] = datetime(2028, 12, 31, tzinfo=timezone.utc)
        with self.assertRaisesRegex(ProfileError, "expired"):
            self.validate(value)

    def test_rejects_ad_hoc_profile_without_devices(self) -> None:
        with self.assertRaisesRegex(ProfileError, "no registered test devices"):
            self.validate(profile(), method="ad-hoc")

    def test_rejects_app_store_profile_with_device_list(self) -> None:
        with self.assertRaisesRegex(ProfileError, "not an App Store Connect profile"):
            self.validate(profile(ad_hoc=True))

    def test_requires_correct_app_or_extension_bundle(self) -> None:
        extension = profile("io.github.georgexie2333.usque.PacketTunnel")
        self.validate(extension, bundle="io.github.georgexie2333.usque.PacketTunnel")

    def test_rejects_development_profile(self) -> None:
        value = profile()
        value["Entitlements"]["get-task-allow"] = True
        with self.assertRaisesRegex(ProfileError, "distribution profile"):
            self.validate(value)


if __name__ == "__main__":
    unittest.main(verbosity=2)
