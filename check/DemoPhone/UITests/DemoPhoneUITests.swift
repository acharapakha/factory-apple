import FactoryCheck
import FactoryCheckDemo
import XCTest

@MainActor
final class DemoPhoneUITests: XCTestCase {
  override func setUpWithError() throws { continueAfterFailure = false }

  private func launch(theme: CheckTheme = .light, textSize: CheckTextSize = .normal, faults: String = "") -> XCUIApplication {
    let app = XCUIApplication()
    var args = ["-DEMO_THEME", theme.rawValue, "-DEMO_TEXT_SIZE", textSize.rawValue]
    if textSize == .largest {
      args += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityExtraExtraExtraLarge"]
    }
    if !faults.isEmpty { args += ["-DEMO_FAULTS", faults] }
    // Before the launch: a launch that fails stops the test here, and the app must not stay behind.
    addTeardownBlock { app.terminate() }
    app.launchArguments = args; app.launch()
    XCTAssertTrue(app.wait(for: .runningForeground, timeout: 10), "App failed to launch")
    return app
  }

  private func attach(_ app: XCUIApplication, name: String) {
    let att = XCTAttachment(screenshot: app.screenshot()); att.name = name; att.lifetime = .deleteOnSuccess; add(att)
  }

  private func expectedKind(_ fault: DemoFault) -> PhoneFaultKind {
    switch fault {
    case .unnamed: .unnamed
    case .smallTarget: .smallTarget
    case .lowContrast: .lowContrast
    case .outsideWindow: .outsideWindow
    case .shortenedText: .shortenedText
    }
  }

  func testCleanScreenAcrossThemesTextSizesAndWalk() throws {
    for theme in CheckTheme.allCases {
      for textSize in CheckTextSize.allCases {
        let app = launch(theme: theme, textSize: textSize)
        attach(app, name: "phone-clean-\(theme.rawValue)-\(textSize.rawValue).png")
        let (checked, findings) = try PhoneAudit.audit(
          app, required: CheckDemoScreen.requiredIDs, isLargest: textSize == .largest)
        XCTAssertGreaterThan(checked, 0); XCTAssertEqual(findings, [], "Unexpected findings for \(theme) \(textSize)")
      }
    }
    let app = launch()
    for step in CheckStep.demoWalk {
      switch step {
      case .type(let id, let text):
        let f = app.textFields[id].firstMatch; XCTAssertTrue(f.waitForExistence(timeout: 5), "Missing \(id)"); f.tap();
        f.typeText(text)
      case .choose(let container, let option):
        let btn = app.otherElements[container].firstMatch.buttons[option].firstMatch
        XCTAssertTrue(btn.waitForExistence(timeout: 5), "Missing \(option) in \(container)"); btn.tap()
      case .press(let id):
        let btn = app.buttons[id].firstMatch; XCTAssertTrue(btn.waitForExistence(timeout: 5), "Missing \(id)"); btn.tap()
      case .expectText(let id, let text):
        let shown = app.staticTexts.matching(NSPredicate(format: "identifier == %@ AND label == %@", id, text)).firstMatch
        XCTAssertTrue(shown.waitForExistence(timeout: 5), "Missing \(text) on \(id)")
        // The system keyboard is not ours to audit, and can cover the text: a swipe puts it away.
        app.swipeDown()
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5), "The keyboard stays open")
        for _ in 0..<5 where !shown.isHittable { app.swipeUp() }
        XCTAssertTrue(shown.isHittable, "\(id) cannot be brought into view")
        // The system audit passes over text in the colour of its background, so look at the picture too.
        XCTAssertGreaterThanOrEqual(try PhoneAudit.faintestContrast(in: shown), 4.5, "\(id) cannot be read")
      }
    }
    attach(app, name: "phone-walk-end.png")
    XCTAssertEqual(try PhoneAudit.audit(app).findings, [], "Unexpected findings after the walk")
  }

  func testEachPlantedFaultAlone() throws {
    for fault in DemoFault.allCases {
      let app = launch(faults: fault.rawValue)
      let (checked, findings) = try PhoneAudit.audit(app)
      let kind = expectedKind(fault)
      XCTAssertGreaterThan(checked, 0)
      XCTAssertTrue(
        findings.contains { $0.kind == kind && $0.element == fault.elementID },
        "Expected \(kind) on \(fault.elementID), got \(findings)")
      XCTAssertEqual(Set(findings.map(\.kind)), [kind], "Unexpected extra kinds for \(fault.rawValue): \(findings)")
    }
  }

  func testAllFiveFaultsTogether() throws {
    let app = launch(faults: "all")
    // Also what is not there, and a text where somebody has to be able to do something.
    let (checked, findings) = try PhoneAudit.audit(
      app, required: ["demo.heading", "demo.gone"], controls: ["demo.submit", "demo.heading"])
    XCTAssertEqual(findings.filter { $0.kind == .missing }.map(\.element), ["demo.gone", "demo.heading"], "\(findings)")
    XCTAssertGreaterThan(checked, 0)
    for fault in DemoFault.allCases {
      let kind = expectedKind(fault)
      XCTAssertTrue(
        findings.contains { $0.kind == kind && $0.element == fault.elementID },
        "Missing \(kind) on \(fault.elementID) in \(findings)")
    }
  }

  func testAuditThatDoesNotEndIsNamed() throws {
    let app = launch()
    XCTAssertThrowsError(try PhoneAudit.audit(app, limit: 0.01)) { XCTAssertTrue($0 is PhoneAuditStalled, "\($0)") }
    app.launch()
    XCTAssertEqual(try PhoneAudit.audit(app).findings, [], "Unexpected findings after the restart")
  }
}
