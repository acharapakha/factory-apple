import FactoryCheckDemo
import XCTest

private enum PhoneFaultKind: String { case unnamed, smallTarget, lowContrast, outsideWindow, shortenedText, auditIssue, nothingChecked }
private struct PhoneFinding: Equatable, CustomStringConvertible {
  let kind: PhoneFaultKind; let element, detail: String
  var description: String { "[\(kind.rawValue)] \(element): \(detail)" }
}

@MainActor
final class DemoPhoneUITests: XCTestCase {
  override func setUpWithError() throws { continueAfterFailure = false }

  private func launch(theme: DemoTheme = .light, textSize: DemoTextSize = .normal, faults: String = "") -> XCUIApplication {
    let app = XCUIApplication()
    var args = ["-DEMO_THEME", theme.rawValue, "-DEMO_TEXT_SIZE", textSize.rawValue]
    if textSize == .largest { args += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityExtraExtraExtraLarge"] }
    if !faults.isEmpty { args += ["-DEMO_FAULTS", faults] }
    app.launchArguments = args; app.launch()
    XCTAssertTrue(app.wait(for: .runningForeground, timeout: 10), "App failed to launch")
    return app
  }

  private func attach(_ app: XCUIApplication, name: String) {
    let att = XCTAttachment(screenshot: app.screenshot()); att.name = name; att.lifetime = .deleteOnSuccess; add(att)
  }

  private func audit(_ app: XCUIApplication, textSize: DemoTextSize) throws -> (checked: Int, findings: [PhoneFinding]) {
    var findings: [PhoneFinding] = []
    let types: XCUIAccessibilityAuditType = textSize == .normal
      ? .all : [.contrast, .elementDetection, .hitRegion, .sufficientElementDescription, .textClipped, .trait]
    for pass in [types.intersection(.contrast), types.subtracting(.contrast)] where !pass.isEmpty {
      try app.performAccessibilityAudit(for: pass) { issue in
        let el = issue.element.map { !$0.identifier.isEmpty ? $0.identifier : (!$0.label.isEmpty ? $0.label : "unknown") } ?? "unknown"
        let kind: PhoneFaultKind = switch issue.auditType {
        case .contrast: .lowContrast
        case .hitRegion: .smallTarget
        case .sufficientElementDescription: .unnamed
        case .textClipped: .shortenedText
        default: .auditIssue
        }
        findings.append(PhoneFinding(kind: kind, element: el, detail: issue.compactDescription))
        return true
      }
    }
    let root = try app.snapshot()
    let checked = checkSnapshot(root: root, window: root.frame, findings: &findings)
    if checked == 0 { findings.append(PhoneFinding(kind: .nothingChecked, element: "window", detail: "Zero elements inspected")) }
    return (checked, findings)
  }

  private func checkSnapshot(root: XCUIElementSnapshot, window: CGRect, findings: inout [PhoneFinding]) -> Int {
    let interactive: Set<XCUIElement.ElementType> = [
      .button, .textField, .secureTextField, .textView, .switch, .checkBox,
      .radioButton, .slider, .segmentedControl, .link, .stepper, .popUpButton,
    ]
    var checked = 0
    func walk(_ node: XCUIElementSnapshot, scrollFrame: CGRect?) {
      let isCtrl = interactive.contains(node.elementType)
      let isText = node.elementType == .staticText && !node.label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      if isCtrl || isText {
        checked += 1
        let tag = !node.identifier.isEmpty ? node.identifier : (!node.label.isEmpty ? node.label : "type-\(node.elementType.rawValue)")
        if isCtrl && node.label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && (node.placeholderValue?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true) {
          findings.append(PhoneFinding(kind: .unnamed, element: tag, detail: "Control has no accessible name"))
        }
        let f = node.frame
        if f.width <= 0.5 || f.height <= 0.5 {
          findings.append(PhoneFinding(kind: .outsideWindow, element: tag, detail: "Collapsed frame"))
        } else {
          if isCtrl && (f.width + 0.5 < 44 || f.height + 0.5 < 44) {
            findings.append(PhoneFinding(kind: .smallTarget, element: tag, detail: String(format: "%.1fx%.1f pt < 44 pt", f.width, f.height)))
          }
          if let sf = scrollFrame {
            if f.minX < sf.minX - 1 || f.maxX > sf.maxX + 1 { findings.append(PhoneFinding(kind: .outsideWindow, element: tag, detail: "Overflows scroll horizontally")) }
          } else if !window.insetBy(dx: -1, dy: -1).contains(f) {
            findings.append(PhoneFinding(kind: .outsideWindow, element: tag, detail: "Outside window bounds"))
          }
        }
      }
      let nextScroll = node.elementType == .scrollView ? node.frame : scrollFrame
      for child in node.children { walk(child, scrollFrame: nextScroll) }
    }
    walk(root, scrollFrame: nil)
    return checked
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
    for theme in DemoTheme.allCases {
      for textSize in DemoTextSize.allCases {
        let app = launch(theme: theme, textSize: textSize); defer { app.terminate() }
        attach(app, name: "phone-clean-\(theme.rawValue)-\(textSize.rawValue).png")
        let (checked, findings) = try audit(app, textSize: textSize)
        XCTAssertGreaterThan(checked, 0); XCTAssertEqual(findings, [], "Unexpected findings for \(theme) \(textSize)")
      }
    }
    let app = launch(); defer { app.terminate() }
    for step in DemoStep.walk {
      switch step {
      case .type(let id, let text):
        let f = app.textFields[id].firstMatch; XCTAssertTrue(f.waitForExistence(timeout: 5), "Missing \(id)"); f.tap(); f.typeText(text)
      case .choose(let container, let option):
        let btn = app.otherElements[container].firstMatch.buttons[option].firstMatch
        XCTAssertTrue(btn.waitForExistence(timeout: 5), "Missing \(option) in \(container)"); btn.tap()
      case .press(let id):
        let btn = app.buttons[id].firstMatch; XCTAssertTrue(btn.waitForExistence(timeout: 5), "Missing \(id)"); btn.tap()
      case .expectText(let text):
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch.waitForExistence(timeout: 5), "Missing text")
      }
    }
    attach(app, name: "phone-walk-end.png")
  }

  func testEachPlantedFaultAlone() throws {
    for fault in DemoFault.allCases {
      let app = launch(faults: fault.rawValue); defer { app.terminate() }
      let (checked, findings) = try audit(app, textSize: .normal)
      let kind = expectedKind(fault)
      XCTAssertGreaterThan(checked, 0)
      XCTAssertTrue(findings.contains { $0.kind == kind && $0.element == fault.elementID }, "Expected \(kind) on \(fault.elementID), got \(findings)")
      XCTAssertEqual(Set(findings.map(\.kind)), [kind], "Unexpected extra kinds for \(fault.rawValue): \(findings)")
    }
  }

  func testAllFiveFaultsTogether() throws {
    let app = launch(faults: "all"); defer { app.terminate() }
    let (checked, findings) = try audit(app, textSize: .normal)
    XCTAssertGreaterThan(checked, 0)
    for fault in DemoFault.allCases {
      let kind = expectedKind(fault)
      XCTAssertTrue(findings.contains { $0.kind == kind && $0.element == fault.elementID }, "Missing \(kind) on \(fault.elementID) in \(findings)")
    }
  }
}
