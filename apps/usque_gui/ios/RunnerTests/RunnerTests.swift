import Flutter
import UIKit
import XCTest
@testable import Runner

final class RunnerTests: XCTestCase {
  func testOnboardingDiagnosticsProjectsOnlyAllowlistedFields() throws {
    let report = IOSOnboardingDiagnosticsReport.make(supportContext: [
      "onboarding_complete": false,
      "onboarding_step": 3,
      "onboarding_phase": "failed",
      "failure_category": "registration_failed",
      "profile_id": "private-profile-id",
      "callback_uri": "com.example.app://auth?token=private-token",
      "raw_error": "Authorization: Bearer private-secret",
      "nested": ["license_key": "private-license"],
    ])

    let onboarding = try XCTUnwrap(report["onboarding"] as? [String: Any])
    XCTAssertEqual(onboarding["complete"] as? Bool, false)
    XCTAssertEqual(onboarding["step"] as? Int, 3)
    XCTAssertEqual(onboarding["phase"] as? String, "failed")
    XCTAssertEqual(onboarding["failure_category"] as? String, "registration_failed")

    let privacy = try XCTUnwrap(report["privacy"] as? [String: Any])
    XCTAssertEqual(privacy["automatic_upload"] as? Bool, false)
    let json = try JSONSerialization.data(withJSONObject: report, options: [.sortedKeys])
    let text = try XCTUnwrap(String(data: json, encoding: .utf8))
    for sensitiveValue in [
      "private-profile-id", "private-token", "private-secret", "private-license",
      "callback_uri",
    ] {
      XCTAssertFalse(text.contains(sensitiveValue), "Unexpected field/value: \(sensitiveValue)")
    }
  }

  func testOnboardingDiagnosticsRedactsUnrecognizedStateValues() throws {
    let report = IOSOnboardingDiagnosticsReport.make(supportContext: [
      "onboarding_complete": false,
      "onboarding_step": 99,
      "onboarding_phase": "email@example.com",
      "failure_category": "Bearer private-secret",
    ])

    let onboarding = try XCTUnwrap(report["onboarding"] as? [String: Any])
    XCTAssertTrue(onboarding["step"] is NSNull)
    XCTAssertEqual(onboarding["phase"] as? String, "unknown")
    XCTAssertEqual(onboarding["failure_category"] as? String, "unknown")
    let json = try JSONSerialization.data(withJSONObject: report, options: [.sortedKeys])
    let text = try XCTUnwrap(String(data: json, encoding: .utf8))
    XCTAssertFalse(text.contains("email@example.com"))
    XCTAssertFalse(text.contains("private-secret"))
  }

  func testVPNDiagnosticsSlugKeepsOnlyFixedIdentifiers() {
    XCTAssertEqual(IOSVPNDiagnostics.slug("transport_failed"), "transport_failed")
    XCTAssertNil(IOSVPNDiagnostics.slug("162.159.198.2"))
    XCTAssertNil(IOSVPNDiagnostics.slug("Bearer private-secret"))
    XCTAssertNil(IOSVPNDiagnostics.slug(String(repeating: "a", count: 65)))
  }

  func testDiagnosticsReportCarriesVPNSection() throws {
    let report = IOSOnboardingDiagnosticsReport.make(
      supportContext: [:],
      vpn: ["status": "disconnected", "active_profile_check": "ok"]
    )
    XCTAssertEqual(report["schema_version"] as? Int, 2)
    let vpn = try XCTUnwrap(report["vpn"] as? [String: Any])
    XCTAssertEqual(vpn["status"] as? String, "disconnected")
    XCTAssertEqual(vpn["active_profile_check"] as? String, "ok")
  }
}
