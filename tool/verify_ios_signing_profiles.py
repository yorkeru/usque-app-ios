#!/usr/bin/env python3
"""Validate decoded Apple provisioning profiles before an iOS IPA export."""

from __future__ import annotations

import argparse
import plistlib
import re
import sys
from datetime import datetime, timezone
from pathlib import Path
from typing import Any

APP_GROUP = "group.io.github.georgexie2333.usque"
KEYCHAIN_GROUP_SUFFIX = "io.github.georgexie2333.usque.shared"
PROFILES = (
    ("app", "io.github.georgexie2333.usque"),
    ("extension", "io.github.georgexie2333.usque.PacketTunnel"),
)


class ProfileError(ValueError):
    """A profile does not match the requested app and export configuration."""


def validate_profile(
    profile: dict[str, Any],
    *,
    team_id: str,
    bundle_id: str,
    export_method: str,
    label: str,
    now: datetime | None = None,
) -> None:
    if export_method not in {"app-store-connect", "ad-hoc"}:
        raise ProfileError("unsupported export method")

    teams = profile.get("TeamIdentifier")
    if not isinstance(teams, list) or team_id not in teams:
        raise ProfileError(f"{label} profile is not for the configured Team ID")

    entitlements = profile.get("Entitlements")
    if not isinstance(entitlements, dict):
        raise ProfileError(f"{label} profile has no entitlements")

    prefixes = profile.get("ApplicationIdentifierPrefix")
    application_id = entitlements.get("application-identifier")
    if not isinstance(prefixes, list) or not isinstance(application_id, str):
        raise ProfileError(f"{label} profile has no explicit application identifier")
    allowed_ids = {
        f"{prefix.rstrip('.')}.{bundle_id}" for prefix in prefixes if isinstance(prefix, str)
    }
    if "*" in application_id or application_id not in allowed_ids:
        raise ProfileError(f"{label} profile does not match the explicit Bundle ID")

    if entitlements.get("com.apple.developer.team-identifier") != team_id:
        raise ProfileError(f"{label} profile Team ID entitlement does not match")

    network_extensions = entitlements.get("com.apple.developer.networking.networkextension", [])
    if (
        not isinstance(network_extensions, list)
        or "packet-tunnel-provider" not in network_extensions
    ):
        raise ProfileError(f"{label} profile lacks Packet Tunnel Provider capability")

    groups = entitlements.get("com.apple.security.application-groups", [])
    if not isinstance(groups, list) or APP_GROUP not in groups:
        raise ProfileError(f"{label} profile lacks the configured App Group")

    keychain_groups = entitlements.get("keychain-access-groups", [])
    expected_keychain_groups = {
        prefix.rstrip(".") + "." + KEYCHAIN_GROUP_SUFFIX
        for prefix in prefixes
        if isinstance(prefix, str)
    }
    team_wildcard_groups = {
        prefix.rstrip(".") + ".*" for prefix in prefixes if isinstance(prefix, str)
    }
    if not isinstance(keychain_groups, list) or not (
        expected_keychain_groups | team_wildcard_groups
    ).intersection(keychain_groups):
        raise ProfileError(f"{label} profile lacks the shared Keychain access group")

    if entitlements.get("get-task-allow") is not False:
        raise ProfileError(f"{label} profile is not a distribution profile")

    expiration = profile.get("ExpirationDate")
    if not isinstance(expiration, datetime):
        raise ProfileError(f"{label} profile has no expiration date")
    if expiration.tzinfo is None:
        expiration = expiration.replace(tzinfo=timezone.utc)
    current_time = now or datetime.now(timezone.utc)
    if expiration <= current_time:
        raise ProfileError(f"{label} profile has expired")

    platforms = profile.get("Platform")
    if not isinstance(platforms, list) or "iOS" not in platforms:
        raise ProfileError(f"{label} profile is not an iOS profile")

    provisioned_devices = profile.get("ProvisionedDevices")
    all_devices = profile.get("ProvisionsAllDevices") is True
    if export_method == "ad-hoc":
        if not isinstance(provisioned_devices, list) or not provisioned_devices:
            raise ProfileError(f"{label} Ad Hoc profile has no registered test devices")
    elif provisioned_devices or all_devices:
        raise ProfileError(f"{label} profile is not an App Store Connect profile")


def load_profile(path: Path) -> dict[str, Any]:
    try:
        value = plistlib.loads(path.read_bytes())
    except (OSError, plistlib.InvalidFileException) as error:
        raise ProfileError(f"could not read decoded profile {path.name}") from error
    if not isinstance(value, dict):
        raise ProfileError(f"decoded profile {path.name} is not a dictionary")
    return value


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--team-id", required=True)
    parser.add_argument("--export-method", required=True, choices=("app-store-connect", "ad-hoc"))
    parser.add_argument("--app-profile", required=True, type=Path)
    parser.add_argument("--extension-profile", required=True, type=Path)
    args = parser.parse_args(argv)

    if not re.fullmatch(r"[A-Z0-9]{10}", args.team_id):
        parser.error("--team-id must be a 10-character Apple Developer Team ID")

    try:
        for label, bundle_id, path in (
            ("app", PROFILES[0][1], args.app_profile),
            ("extension", PROFILES[1][1], args.extension_profile),
        ):
            validate_profile(
                load_profile(path),
                team_id=args.team_id,
                bundle_id=bundle_id,
                export_method=args.export_method,
                label=label,
            )
    except ProfileError as error:
        print(f"iOS signing profile check failed: {error}", file=sys.stderr)
        return 1

    print(
        "Signing profiles match the Team ID, explicit Bundle IDs, iOS distribution method, Packet Tunnel capability, App Group, and shared Keychain group."
    )
    return 0


if __name__ == "__main__":
    sys.exit(main())
