import FactoryCheckCore
import FactoryCheckDriver
import Foundation
import XCTest

@MainActor
final class DemoPhoneUITests: XCTestCase {
  override func setUpWithError() throws {
    continueAfterFailure = true
  }

  private func envValue(_ key: String) -> String? {
    let env = ProcessInfo.processInfo.environment
    return env[key] ?? env["TEST_RUNNER_\(key)"]
  }

  /// Entry point invoked by `iphone-check.sh`. Runs the JSON step plan (if given),
  /// Apple's accessibility audit in both themes at normal and largest text sizes (if enabled),
  /// writes one `report.json` and one short `report.md`, and fails when any finding is reported.
  func testCheckRun() throws {
    guard let outputPath = envValue(CheckLaunchKeys.outputDirEnvironment), !outputPath.isEmpty else {
      throw XCTSkip("FACTORY_CHECK_OUTPUT_DIR is not set; invoke via iphone-check.sh")
    }

    let stepsPath = envValue(CheckLaunchKeys.stepsFileEnvironment)
    let runAudit = envValue(CheckLaunchKeys.auditModeEnvironment) == "1"
    guard (stepsPath != nil && !(stepsPath?.isEmpty ?? true)) || runAudit else {
      throw XCTSkip("Set FACTORY_CHECK_STEPS_FILE and/or FACTORY_CHECK_AUDIT=1")
    }

    let controlURL = envValue(CheckLaunchKeys.controlFileEnvironment)
      .map { URL(fileURLWithPath: $0) }
    let outputURL = URL(fileURLWithPath: outputPath)
    let faults = envValue(CheckLaunchKeys.faultsEnvironment) ?? ""
    let extraArgs = faults.isEmpty ? [] : [CheckLaunchKeys.faultsArgument, faults]

    let driver = PhoneCheckDriver(
      testCase: self,
      app: XCUIApplication(),
      outputDirectory: outputURL,
      controlFileURL: controlURL
    )

    var reports: [CheckReport] = []
    if let stepsPath, !stepsPath.isEmpty {
      let stepReport = try driver.runSteps(
        planURL: URL(fileURLWithPath: stepsPath),
        extraLaunchArguments: extraArgs,
        writeReport: false
      )
      reports.append(stepReport)
    }

    if runAudit {
      let auditReport = try driver.runAuditMatrix(
        themes: [.light, .dark],
        textSizes: [.normal, .largest],
        extraLaunchArguments: extraArgs,
        writeReport: false
      )
      reports.append(auditReport)
    }

    let merged = CheckReport.merge(reports, platform: .phone)
    try ReportWriter.write(merged, to: outputURL)

    if !merged.passed {
      XCTFail(ReportWriter.renderMarkdown(merged))
    }
  }
}
