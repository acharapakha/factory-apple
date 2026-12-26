#if os(macOS)
import FactoryCheck
import FactoryCheckDemo
import SwiftUI
import XCTest

@MainActor
final class MacScreenCheckTests: XCTestCase {
  private func attachPNG(_ stage: HiddenStage, name: String) throws {
    let att = XCTAttachment(data: try stage.pngData(), uniformTypeIdentifier: "public.png")
    att.name = name; att.lifetime = .deleteOnSuccess; add(att)
  }

  private func auditKind(_ fault: DemoFault) -> AuditFault {
    switch fault {
    case .unnamed: .unnamed
    case .smallTarget: .smallTarget
    case .lowContrast: .lowContrast
    case .outsideWindow: .outsideWindow
    case .shortenedText: .shortenedText
    }
  }

  func testCleanScreenMatrixAndWalkPreservesState() throws {
    var n = 0
    for size in [CGSize(width: 640, height: 520), CGSize(width: 900, height: 640)] {
      for textSize in DemoTextSize.allCases {
        for theme in DemoTheme.allCases {
          n += 1
          let stage = HiddenStage(size: size, theme: theme, textSize: textSize) { CheckDemoScreen(theme: $0, textSize: $1) }
          defer { stage.close() }
          try attachPNG(stage, name: "mac-clean-\(n).png")
          let (checked, findings) = try ScreenAudit.audit(stage: stage)
          XCTAssertGreaterThan(checked, 0)
          XCTAssertEqual(findings, [], "Unexpected findings for \(size) \(textSize) \(theme)")
        }
      }
    }

    let stage = HiddenStage(size: CGSize(width: 760, height: 580)) { CheckDemoScreen(theme: $0, textSize: $1) }
    defer { stage.close() }
    try stage.run(DemoStep.walk)
    stage.setTheme(.dark); stage.setTextSize(.largest)
    try stage.expectText("Recorded: High — Release candidate ready")
    try attachPNG(stage, name: "mac-walk-dark-largest.png")
    let (checked, findings) = try ScreenAudit.audit(stage: stage)
    XCTAssertGreaterThan(checked, 0); XCTAssertEqual(findings, [])
  }

  func testEachPlantedFaultAlone() throws {
    for fault in DemoFault.allCases {
      let stage = HiddenStage(size: CGSize(width: 760, height: 600)) { CheckDemoScreen(theme: $0, textSize: $1, faults: [fault]) }
      defer { stage.close() }
      let (checked, findings) = try ScreenAudit.audit(stage: stage)
      let kind = auditKind(fault)
      XCTAssertGreaterThan(checked, 0)
      XCTAssertTrue(findings.contains { $0.kind == kind && $0.element == fault.elementID }, "Expected \(kind) on \(fault.elementID), got \(findings)")
      XCTAssertEqual(Set(findings.map(\.kind)), [kind], "Unexpected extra kinds for \(fault.rawValue): \(findings)")
    }
  }

  func testAllFiveFaultsTogether() throws {
    let stage = HiddenStage(size: CGSize(width: 760, height: 660)) { CheckDemoScreen(theme: $0, textSize: $1, faults: Set(DemoFault.allCases)) }
    defer { stage.close() }
    let (_, findings) = try ScreenAudit.audit(stage: stage)
    for fault in DemoFault.allCases {
      let kind = auditKind(fault)
      XCTAssertTrue(findings.contains { $0.kind == kind && $0.element == fault.elementID }, "Missing \(kind) on \(fault.elementID) in \(findings)")
    }
  }

  func testEmptyScreenFailsAudit() throws {
    let stage = HiddenStage(size: CGSize(width: 300, height: 200)) { _, _ in Color.clear }
    defer { stage.close() }
    let (checked, findings) = try ScreenAudit.audit(stage: stage)
    XCTAssertEqual(checked, 0); XCTAssertEqual(findings.map(\.kind), [.nothingChecked])
  }

  func testContrastCatchesFaintTextBesideDarkIconAndPopulatedField() throws {
    struct ViewWithRegressions: View {
      @State var text = "Entered value"
      var body: some View {
        VStack(alignment: .leading, spacing: 12) {
          Button {} label: {
            HStack(spacing: 6) { Rectangle().fill(.black).frame(width: 14, height: 14); Text("Faint label").foregroundStyle(Color(white: 0.85)) }
              .padding(8).frame(minHeight: 28).background(.white)
          }.buttonStyle(.plain).accessibilityLabel("Faint label").accessibilityIdentifier("reg.iconButton")
          TextField("Hint", text: $text).textFieldStyle(.plain).foregroundStyle(Color(white: 0.85))
            .padding(6).frame(width: 200, height: 28).background(.white).accessibilityLabel("Faint field").accessibilityIdentifier("reg.faintField")
        }.padding(16).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).background(.white)
      }
    }
    let stage = HiddenStage(size: CGSize(width: 400, height: 220)) { _, _ in ViewWithRegressions() }
    defer { stage.close() }
    let (_, findings) = try ScreenAudit.audit(stage: stage)
    XCTAssertTrue(findings.contains { $0.kind == .lowContrast && $0.element == "reg.iconButton" }, "\(findings)")
    XCTAssertTrue(findings.contains { $0.kind == .lowContrast && $0.element == "reg.faintField" }, "\(findings)")
  }

  func testTruncationPrecisionAndFullFormMatching() throws {
    let full = "Long verification message that overflows a narrow frame"
    let stage = HiddenStage(size: CGSize(width: 360, height: 200)) { _, _ in
      VStack(alignment: .leading, spacing: 10) {
        Text("Loading…").foregroundStyle(.black).accessibilityIdentifier("reg.ellipsis")
        Text(full).foregroundStyle(.black).lineLimit(1).frame(width: 100, alignment: .leading).help(full).accessibilityIdentifier("reg.withFull")
        Text(full).foregroundStyle(.black).lineLimit(1).frame(width: 100, alignment: .leading).help("Unrelated long tooltip text").accessibilityIdentifier("reg.unrelatedHelp")
      }.padding(16).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).background(.white)
    }
    defer { stage.close() }
    let (_, findings) = try ScreenAudit.audit(stage: stage)
    XCTAssertFalse(findings.contains { $0.element == "reg.ellipsis" || $0.element == "reg.withFull" }, "\(findings)")
    XCTAssertTrue(findings.contains { $0.kind == .shortenedText && $0.element == "reg.unrelatedHelp" }, "\(findings)")
  }

  func testUnknownFaultNameIsRejected() { XCTAssertThrowsError(try DemoFault.parseStrict("not-a-fault")) }
}
#endif
