import FactoryCheckCore
import Foundation
import Testing

@Suite("FactoryCheckCore")
struct FactoryCheckCoreTests {
  @Test("WCAG contrast ratio matches known pairs")
  func contrastMath() {
    let black = SRGBColor(r: 0, g: 0, b: 0)
    let white = SRGBColor(r: 255, g: 255, b: 255)
    #expect(abs(black.contrastRatio(against: white) - 21.0) < 0.01)
    #expect(abs(black.contrastRatio(against: black) - 1.0) < 0.001)

    // #767676 on #FFFFFF is the standard WCAG 2.1 4.54:1 boundary pair.
    let midGray = SRGBColor(r: 0x76, g: 0x76, b: 0x76)
    #expect(midGray.contrastRatio(against: white) >= 4.5)

    // #888888 on #FFFFFF is ~3.54:1 and must fall below 4.5:1.
    let lighterGray = SRGBColor(r: 0x88, g: 0x88, b: 0x88)
    #expect(lighterGray.contrastRatio(against: white) < 4.5)
  }

  @Test("Shared JSON step plan decodes object and array forms")
  func stepPlanDecoding() throws {
    let json = """
    {
      "name": "smoke",
      "initialTheme": "dark",
      "initialTextSize": "largest",
      "steps": [
        { "action": "type", "identifier": "demo.note", "text": "Hello" },
        { "action": "choose", "identifier": "demo.priority", "value": "High" },
        { "action": "press", "identifier": "demo.submit" },
        { "action": "expect", "text": "Recorded: High — Hello" },
        { "action": "switchTheme", "theme": "light" },
        { "action": "setTextSize", "size": "normal" },
        { "action": "check" }
      ],
      "end": "Recorded: High — Hello"
    }
    """
    let plan = try JSONDecoder().decode(CheckPlan.self, from: Data(json.utf8))
    #expect(plan.name == "smoke")
    #expect(ThemeMode.parse(plan.initialTheme ?? "") == .dark)
    #expect(TextSizePreset.parse(plan.initialTextSize ?? "") == .largest)
    #expect(plan.steps.count == 7)
    #expect(plan.steps[0].resolvedAction == .type)
    #expect(plan.steps[1].resolvedAction == .choose)
    #expect(plan.steps[2].resolvedAction == .press)
    #expect(plan.steps[3].resolvedAction == .expect)
    #expect(plan.steps[6].resolvedAction == .check)

    let bareJSON = #"[{"action":"tap","identifier":"demo.submit"}]"#
    let barePlan = try JSONDecoder().decode(CheckPlan.self, from: Data(bareJSON.utf8))
    #expect(barePlan.steps.count == 1)
    #expect(barePlan.steps[0].resolvedAction == .press)
  }

  @Test("ReportWriter writes report.json and short report.md with findings")
  func reportWriterOutput() throws {
    let dir = FileManager.default.temporaryDirectory
      .appendingPathComponent("factory-check-core-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: dir) }

    let finding = Finding(
      kind: .lowContrast,
      context: "compact-normal-light",
      element: "demo.fault.lowContrast",
      message: "Contrast below 4.5:1",
      measured: "1.40:1",
      expected: ">= 4.50:1",
      screenshot: "matrix-compact-normal-light.png"
    )
    let report = CheckReport(
      platform: .mac,
      findings: [finding],
      shots: [
        MatrixShot(
          name: "compact-normal-light",
          theme: .light,
          textSize: .normal,
          width: 640,
          height: 520,
          screenshot: "matrix-compact-normal-light.png",
          findingCount: 1
        ),
      ],
      steps: [],
      tabOrder: ["demo.note", "demo.submit"]
    )
    #expect(!report.passed)

    try ReportWriter.write(report, to: dir)

    let jsonData = try Data(contentsOf: dir.appendingPathComponent("report.json"))
    let decoded = try JSONDecoder().decode(CheckReport.self, from: jsonData)
    #expect(decoded == report)

    let md = try String(contentsOf: dir.appendingPathComponent("report.md"), encoding: .utf8)
    #expect(md.contains("FAIL"))
    #expect(md.contains("low-contrast"))
    #expect(md.contains("demo.note -> demo.submit"))
  }
}
