#if os(macOS)
  import AppKit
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
        for textSize in CheckTextSize.allCases {
          for theme in CheckTheme.allCases {
            n += 1
            let stage = HiddenStage(size: size, theme: theme, textSize: textSize) { CheckDemoScreen(theme: $0, textSize: $1) }
            defer { stage.close() }
            try attachPNG(stage, name: "mac-clean-\(n).png")
            let (checked, findings) = try ScreenAudit.audit(stage: stage)
            XCTAssertGreaterThan(checked, 0)
            XCTAssertEqual(findings, [], "Unexpected findings for \(size) \(textSize) \(theme)")
            XCTAssertEqual(
              CheckDemoScreen.requiredIDs.subtracting(stage.nodes().map(\.id)), [], "Missing for \(size) \(textSize) \(theme)")
          }
        }
      }

      let stage = HiddenStage(size: CGSize(width: 760, height: 580)) { CheckDemoScreen(theme: $0, textSize: $1) }
      defer { stage.close() }
      try stage.run(CheckStep.demoWalk)
      stage.setTheme(.dark); stage.setTextSize(.largest)
      try stage.expectText("Recorded: High — Release candidate ready", on: "demo.status")
      try attachPNG(stage, name: "mac-walk-dark-largest.png")
      let (checked, findings) = try ScreenAudit.audit(stage: stage)
      XCTAssertGreaterThan(checked, 0); XCTAssertEqual(findings, [])
    }

    func testEachPlantedFaultAlone() throws {
      for fault in DemoFault.allCases {
        let stage = HiddenStage(size: CGSize(width: 760, height: 600)) {
          CheckDemoScreen(theme: $0, textSize: $1, faults: [fault])
        }
        defer { stage.close() }
        let (checked, findings) = try ScreenAudit.audit(stage: stage)
        let kind = auditKind(fault)
        XCTAssertGreaterThan(checked, 0)
        XCTAssertTrue(
          findings.contains { $0.kind == kind && $0.element == fault.elementID },
          "Expected \(kind) on \(fault.elementID), got \(findings)")
        XCTAssertEqual(Set(findings.map(\.kind)), [kind], "Unexpected extra kinds for \(fault.rawValue): \(findings)")
      }
    }

    func testAllFiveFaultsTogether() throws {
      let stage = HiddenStage(size: CGSize(width: 760, height: 660)) {
        CheckDemoScreen(theme: $0, textSize: $1, faults: Set(DemoFault.allCases))
      }
      defer { stage.close() }
      let (_, findings) = try ScreenAudit.audit(stage: stage)
      for fault in DemoFault.allCases {
        let kind = auditKind(fault)
        XCTAssertTrue(
          findings.contains { $0.kind == kind && $0.element == fault.elementID },
          "Missing \(kind) on \(fault.elementID) in \(findings)")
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
            Button {
            } label: {
              HStack(spacing: 6) {
                Rectangle().fill(.black).frame(width: 14, height: 14); Text("Faint label").foregroundStyle(Color(white: 0.85))
              }
              .padding(8).frame(minHeight: 28).background(.white)
            }.buttonStyle(.plain).accessibilityLabel("Faint label").accessibilityIdentifier("reg.iconButton")
            TextField("Hint", text: $text).textFieldStyle(.plain).foregroundStyle(Color(white: 0.85))
              .padding(6).frame(width: 200, height: 28).background(.white).accessibilityLabel("Faint field")
              .accessibilityIdentifier("reg.faintField")
          }.padding(16).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).background(.white)
        }
      }
      let stage = HiddenStage(size: CGSize(width: 400, height: 220)) { _, _ in ViewWithRegressions() }
      defer { stage.close() }
      let (_, findings) = try ScreenAudit.audit(stage: stage)
      XCTAssertTrue(findings.contains { $0.kind == .lowContrast && $0.element == "reg.iconButton" }, "\(findings)")
      XCTAssertTrue(findings.contains { $0.kind == .lowContrast && $0.element == "reg.faintField" }, "\(findings)")
    }

    /// Why: the darkest color of a whole text stood for all its lines, so a faint line under a dark one was never found.
    func testAFaintLineUnderADarkOneIsFound() throws {
      for (ink, expected) in [(Color(white: 0.85), [AuditFault.lowContrast]), (.black, [])] {
        let stage = HiddenStage(size: CGSize(width: 400, height: 160)) { _, _ in
          Text("A dark line\n\n\(Text("and another").foregroundStyle(ink))").foregroundStyle(.black)
            .accessibilityIdentifier("reg.lines")
            .padding(16).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).background(.white)
        }
        defer { stage.close() }
        let (_, findings) = try ScreenAudit.audit(stage: stage)
        XCTAssertEqual(findings.map(\.kind), expected, "\(findings)")
      }
    }

    func testCaretAndIconInFocusedFieldDoNotCountAsText() throws {
      struct FocusedField: View {
        let ink: Color
        @State var text = ""
        var body: some View {
          TextField("Hint", text: $text).textFieldStyle(.plain).foregroundStyle(ink).tint(.black)
            .frame(width: 200).overlay(alignment: .trailing) { Rectangle().fill(.black).frame(width: 14, height: 14) }
            .accessibilityLabel("Focused field").accessibilityIdentifier("reg.focused")
            .padding(16).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).background(.white)
        }
      }
      for (ink, expected) in [(Color(white: 0.85), [AuditFault.lowContrast]), (.white, [.lowContrast]), (.black, [])] {
        let stage = HiddenStage(size: CGSize(width: 400, height: 120)) { _, _ in FocusedField(ink: ink).font(.system(size: 26)) }
        defer { stage.close() }
        try stage.type("Typed", into: "reg.focused")
        let (_, findings) = try ScreenAudit.audit(stage: stage)
        XCTAssertEqual(findings.map(\.kind), expected, "\(findings)")
      }
    }

    func testTruncationPrecisionAndFullFormMatching() throws {
      let full = "Long verification message that overflows a narrow frame"
      let stage = HiddenStage(size: CGSize(width: 360, height: 200)) { _, _ in
        VStack(alignment: .leading, spacing: 10) {
          Text("Loading…").foregroundStyle(.black).accessibilityIdentifier("reg.ellipsis")
          Text(full).foregroundStyle(.black).lineLimit(1).frame(width: 100, alignment: .leading).help(full).accessibilityHint("")
            .accessibilityIdentifier("reg.withFull")
          Text(full).foregroundStyle(.black).help(full).accessibilityIdentifier("reg.saidTwice")
          Text(full).foregroundStyle(.black).lineLimit(1).frame(width: 100, alignment: .leading).help(
            "Unrelated long tooltip text"
          ).accessibilityIdentifier("reg.unrelatedHelp")
          // What a container says in place of its parts covers only what it says.
          VStack {
            Text("Title"); Text(full).lineLimit(1).frame(width: 100)
          }.foregroundStyle(.black)
            .accessibilityElement(children: .ignore).accessibilityLabel("Title").help("Title, more").accessibilityHint("")
            .accessibilityIdentifier("reg.container")
        }.padding(16).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).background(.white)
      }
      defer { stage.close() }
      let (_, findings) = try ScreenAudit.audit(stage: stage)
      XCTAssertFalse(findings.contains { $0.element == "reg.ellipsis" || $0.element == "reg.withFull" }, "\(findings)")
      XCTAssertTrue(findings.contains { $0.kind == .shortenedText && $0.element == "reg.unrelatedHelp" }, "\(findings)")
      XCTAssertTrue(findings.contains { $0.kind == .shortenedText && $0.element == "reg.container" }, "\(findings)")
      XCTAssertEqual(findings.filter { $0.kind == .saidTwice }.map(\.element), ["reg.saidTwice"], "\(findings)")
    }

    func testWhatIsHiddenOrOnlyTextIsNoControlOnTheScreen() throws {
      struct Folded: NSViewRepresentable {
        func makeNSView(context: Context) -> NSView {
          let view = NSView(), button = NSButton(title: "Folded", target: nil, action: nil)
          button.frame = CGRect(x: 0, y: 0, width: 100, height: 30)
          view.addSubview(button)
          return view
        }
        func updateNSView(_ view: NSView, context: Context) { Task { view.isHidden = true } }
      }
      let stage = HiddenStage(size: CGSize(width: 400, height: 200)) { _, _ in
        VStack {
          Text("Only text").foregroundStyle(.black); Folded().frame(width: 200, height: 60)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity).background(.white)
      }
      defer { stage.close() }
      let (_, findings) = try ScreenAudit.audit(
        stage: stage, required: ["Only text", "Folded"], controls: ["Only text", "Folded"])
      XCTAssertEqual(findings.map(\.kind), [.missing, .missing, .missing], "\(findings)")
      XCTAssertEqual(findings.map(\.element), ["Folded", "Folded", "Only text"], "\(findings)")
    }

    func testWhatScrollsBesideTheWindowIsOutside() throws {
      let stage = HiddenStage(size: CGSize(width: 400, height: 200)) { _, _ in
        ScrollView { Text("Far away").foregroundStyle(.black) }.frame(width: 200).offset(x: 350)
          .frame(maxWidth: .infinity, maxHeight: .infinity).background(.white)
      }
      defer { stage.close() }
      let (_, findings) = try ScreenAudit.audit(stage: stage)
      XCTAssertTrue(findings.contains { $0.kind == .outsideWindow && $0.element.contains("Far away") }, "\(findings)")
    }

    func testAnOptionWithoutIdentifierIsTheOneChosen() throws {
      var chosen: [String] = []
      let stage = HiddenStage(size: CGSize(width: 400, height: 200)) { _, _ in
        VStack {
          Button("Other") { chosen.append("Other") }
          VStack {
            Button("Low") { chosen.append("Low") }; Button("High") { chosen.append("High") }
          }
          .accessibilityElement(children: .contain).accessibilityIdentifier("reg.group")
        }
      }
      defer { stage.close() }
      try stage.choose(container: "reg.group", option: "High")
      XCTAssertEqual(chosen, ["High"])
    }

    func testLastClosedStageRestoresTheTestHost() {
      let app = NSApplication.shared, own = app.activationPolicy()
      defer { app.setActivationPolicy(own) }
      func enhanced() -> Bool {
        (app.perform(NSSelectorFromString("accessibilityAttributeValue:"), with: "AXEnhancedUserInterface")?.takeUnretainedValue()
          as? NSNumber)?.boolValue ?? false
      }
      app.setActivationPolicy(.accessory)
      XCTAssertEqual(app.activationPolicy(), .accessory); XCTAssertFalse(enhanced())
      let stages = [0, 1].map { _ in HiddenStage(size: CGSize(width: 100, height: 100)) { _, _ in Color.clear } }
      stages[0].close(); stages[0].close()
      XCTAssertEqual(app.activationPolicy(), .prohibited); XCTAssertTrue(enhanced())
      stages[1].close()
      XCTAssertEqual(app.activationPolicy(), .accessory); XCTAssertFalse(enhanced())
    }

    func testUnknownFaultNameIsRejected() { XCTAssertThrowsError(try DemoFault.parseStrict("not-a-fault")) }
  }
#endif
