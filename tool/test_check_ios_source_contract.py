from __future__ import annotations

import sys
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "tool"))
from check_ios_source_contract import xcode_source_assignments  # noqa: E402


class XcodeTargetSourceAssignmentTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls) -> None:
        project = ROOT / "apps/usque_gui/ios/Runner.xcodeproj/project.pbxproj"
        cls.assignments = xcode_source_assignments(project.read_text())

    def test_runner_contains_ios_flutter_control_planes(self) -> None:
        self.assertTrue(
            {"IOSVPNControlPlane.swift", "IOSEngineControlPlane.swift"}.issubset(
                self.assignments.get("Runner", set())
            )
        )

    def test_packet_tunnel_contains_provider_and_packet_bridge(self) -> None:
        self.assertTrue(
            {"PacketTunnelProvider.swift", "RustPacketFlowBridge.swift"}.issubset(
                self.assignments.get("PacketTunnel", set())
            )
        )

    def test_packet_tunnel_sources_are_not_compiled_into_runner(self) -> None:
        self.assertFalse(
            {"PacketTunnelProvider.swift", "RustPacketFlowBridge.swift"}.intersection(
                self.assignments.get("Runner", set())
            )
        )


if __name__ == "__main__":
    unittest.main()
