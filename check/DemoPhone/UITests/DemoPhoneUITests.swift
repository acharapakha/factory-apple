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
    // Before the launch: a launch that fails stops the test here, and the app must not stay behind.
    addTeardownBlock { app.terminate() }
    app.launchArguments = args; app.launch()
    XCTAssertTrue(app.wait(for: .runningForeground, timeout: 10), "App failed to launch")
    return app
  }

  private func attach(_ app: XCUIApplication, name: String) {
    let att = XCTAttachment(screenshot: app.screenshot()); att.name = name; att.lifetime = .deleteOnSuccess; add(att)
  }

  /// Contrast between the lightest and the darkest pixel of an element that shows nothing but text.
  private func strongestContrast(in element: XCUIElement) throws -> Double {
    let image = try XCTUnwrap(element.screenshot().image.cgImage)
    let context = try XCTUnwrap(CGContext(
      data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4,
      space: try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB)), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
    context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    let pixels = UnsafeRawBufferPointer(start: try XCTUnwrap(context.data), count: image.width * image.height * 4)
    func linear(_ byte: UInt8) -> Double { let c = Double(byte) / 255; return c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
    let light = stride(from: 0, to: pixels.count, by: 4).map {
      0.2126 * linear(pixels[$0]) + 0.7152 * linear(pixels[$0 + 1]) + 0.0722 * linear(pixels[$0 + 2])
    }
    return (try XCTUnwrap(light.max()) + 0.05) / (try XCTUnwrap(light.min()) + 0.05)
  }

  private func audit(_ app: XCUIApplication, textSize: DemoTextSize) throws -> (checked: Int, findings: [PhoneFinding]) {
    var findings: [PhoneFinding] = []
    // Without .elementDetection: it misses text hidden from accessibility (the required IDs catch that)
    // and on some runs reports the empty text field of a faultless screen.
    var types = XCUIAccessibilityAuditType.all.subtracting([.contrast, .elementDetection])
    if textSize == .largest { types.remove(.dynamicType) }
    for pass in [.contrast, types] {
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
        let app = launch(theme: theme, textSize: textSize)
        attach(app, name: "phone-clean-\(theme.rawValue)-\(textSize.rawValue).png")
        let (checked, findings) = try audit(app, textSize: textSize)
        XCTAssertGreaterThan(checked, 0); XCTAssertEqual(findings, [], "Unexpected findings for \(theme) \(textSize)")
        let shown = Set(app.descendants(matching: .any).allElementsBoundByIndex.map(\.identifier))
        XCTAssertEqual(CheckDemoScreen.requiredIDs.subtracting(shown), [], "Missing for \(theme) \(textSize)")
      }
    }
    let app = launch()
    for step in DemoStep.walk {
      switch step {
      case .type(let id, let text):
        let f = app.textFields[id].firstMatch; XCTAssertTrue(f.waitForExistence(timeout: 5), "Missing \(id)"); f.tap(); f.typeText(text)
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
        XCTAssertGreaterThanOrEqual(try strongestContrast(in: shown), 4.5, "\(id) cannot be read")
      }
    }
    attach(app, name: "phone-walk-end.png")
    XCTAssertEqual(try audit(app, textSize: .normal).findings, [], "Unexpected findings after the walk")
  }

  func testEachPlantedFaultAlone() throws {
    for fault in DemoFault.allCases {
      let app = launch(faults: fault.rawValue)
      let (checked, findings) = try audit(app, textSize: .normal)
      let kind = expectedKind(fault)
      XCTAssertGreaterThan(checked, 0)
      XCTAssertTrue(findings.contains { $0.kind == kind && $0.element == fault.elementID }, "Expected \(kind) on \(fault.elementID), got \(findings)")
      XCTAssertEqual(Set(findings.map(\.kind)), [kind], "Unexpected extra kinds for \(fault.rawValue): \(findings)")
    }
  }

  func testAllFiveFaultsTogether() throws {
    let app = launch(faults: "all")
    let (checked, findings) = try audit(app, textSize: .normal)
    XCTAssertGreaterThan(checked, 0)
    for fault in DemoFault.allCases {
      let kind = expectedKind(fault)
      XCTAssertTrue(findings.contains { $0.kind == kind && $0.element == fault.elementID }, "Missing \(kind) on \(fault.elementID) in \(findings)")
    }
  }
}
