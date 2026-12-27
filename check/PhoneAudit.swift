import XCTest

enum PhoneFaultKind: String { case missing, unnamed, smallTarget, lowContrast, outsideWindow, shortenedText, auditIssue, nothingChecked }
struct PhoneFinding: Equatable, CustomStringConvertible {
  let kind: PhoneFaultKind; let element, detail: String
  var description: String { "[\(kind.rawValue)] \(element): \(detail)" }
}

/// The checks of an iPhone screen, for the UI tests of the demo and of the app. Both projects take this one file.
@MainActor enum PhoneAudit {
  /// Contrast between the lightest and the darkest pixel of an element that shows nothing but text.
  static func strongestContrast(in element: XCUIElement) throws -> Double { try contrast(of: element.screenshot().image.cgImage) }
  private static func contrast(of image: CGImage?) throws -> Double {
    let image = try XCTUnwrap(image)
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

  /// `required` is what the screen must show and `controls` what somebody must be able to use there: an identifier, a
  /// label or a value, or with a `*` at its end how one begins. An audit says nothing about what is not there.
  static func audit(
    _ app: XCUIApplication, required: Set<String> = [], controls: Set<String> = [], isLargest: Bool = false
  ) throws -> (checked: Int, findings: [PhoneFinding]) {
    var findings: [PhoneFinding] = []
    // First, because the system's audit scrolls the page.
    let root = try settledSnapshot(of: app)
    let picture = try XCTUnwrap(app.screenshot().image.cgImage), scale = CGFloat(picture.width) / root.frame.width
    // Without .elementDetection: it misses text hidden from accessibility (the required IDs catch that)
    // and on some runs reports the empty text field of a faultless screen.
    var types = XCUIAccessibilityAuditType.all.subtracting([.contrast, .elementDetection])
    if isLargest { types.remove(.dynamicType) }
    let bars = (app.navigationBars.allElementsBoundByIndex + app.tabBars.allElementsBoundByIndex).map(\.frame)
    func isInBar(_ frame: CGRect) -> Bool { bars.contains { $0.contains(frame) } }
    var pale: [(XCUIElement, PhoneFinding)] = []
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
        let finding = PhoneFinding(kind: kind, element: el, detail: issue.compactDescription)
        // The words in a system bar don't grow: a long press shows them large.
        if issue.auditType == .dynamicType, let element = issue.element, isInBar(element.frame) { return true }
        if let element = issue.element, kind == .lowContrast { pale.append((element, finding)) } else { findings.append(finding) }
        return true
      }
    }
    for (element, finding) in pale {
      // The audit also reports a control that is off, text that is partly or wholly under a bar, and the glass of the
      // system's bars. For a text and in a bar the picture decides.
      guard element.exists, element.isEnabled, element.isHittable else { continue }
      if element.elementType == .staticText || isInBar(element.frame), try strongestContrast(in: element) >= 4.5 { continue }
      findings.append(finding)
    }
    var missing = (texts: required, controls: controls)
    let checked = checkSnapshot(root: root, window: root.frame, missing: &missing, findings: &findings)
    for text in missing.texts.sorted() { findings.append(PhoneFinding(kind: .missing, element: text, detail: "Not on the screen")) }
    for text in missing.controls.sorted() { findings.append(PhoneFinding(kind: .missing, element: text, detail: "No such control")) }
    // The system's audit passes over text in the color of its background, so look at the picture, too.
    // What scrolls is also blurred between a bar and the edge of the screen.
    let covered = bars.map { $0.midY < root.frame.midY ? $0.union(CGRect(x: $0.minX, y: 0, width: 1, height: 1)) : $0 }
    let texts = texts(in: root)
    // The app's own bar at the bottom is no element. What stands in it and doesn't scroll shows where it begins:
    // at most its padding of 16 pt higher.
    let dock = (texts.filter { !$0.scrolls && $0.node.frame.midY > root.frame.midY }.map(\.node.frame.minY).min() ?? .infinity) - 16
    for (text, scrolls, isOff) in texts where text.elementType == .staticText && !isOff && root.frame.contains(text.frame) && !covered.contains(where: { $0.intersects(text.frame) }) {
      if scrolls && text.frame.maxY > dock { continue }
      let ratio = try contrast(of: picture.cropping(to: text.frame.applying(CGAffineTransform(scaleX: scale, y: scale))))
      // A square is a mark that is described by a word. To tell a shape apart 3:1 is enough.
      if ratio < (abs(text.frame.width - text.frame.height) < 1 ? 3 : 4.5) {
        findings.append(PhoneFinding(kind: .lowContrast, element: text.label, detail: String(format: "%.2f:1 in the picture", ratio)))
      }
    }
    if checked == 0 { findings.append(PhoneFinding(kind: .nothingChecked, element: "window", detail: "Zero elements inspected")) }
    return (checked, findings)
  }

  /// A page may still slide in. Wait until nothing moves between two looks, but not for ever.
  private static func settledSnapshot(of app: XCUIApplication) throws -> XCUIElementSnapshot {
    func frames(_ node: XCUIElementSnapshot) -> [CGRect] { [node.frame] + node.children.flatMap(frames) }
    var last = try app.snapshot()
    for _ in 0..<10 {
      let next = try app.snapshot()
      if frames(next) == frames(last) { return next }
      last = next
    }
    return last
  }

  private static let scrolling: Set<XCUIElement.ElementType> = [.scrollView, .collectionView, .table]

  /// With the buttons, for they also show where a bar begins.
  private static func texts(
    in node: XCUIElementSnapshot, scrolls: Bool = false, isOff: Bool = false
  ) -> [(node: XCUIElementSnapshot, scrolls: Bool, isOff: Bool)] {
    let isText = [.staticText, .button].contains(node.elementType) && node.frame.width > 1 && !node.label.allSatisfy(\.isWhitespace)
    let scrolls = scrolls || scrolling.contains(node.elementType), isOff = isOff || !node.isEnabled
    return (isText ? [(node, scrolls, isOff)] : []) + node.children.flatMap { texts(in: $0, scrolls: scrolls, isOff: isOff) }
  }

  private static func checkSnapshot(
    root: XCUIElementSnapshot, window: CGRect, missing: inout (texts: Set<String>, controls: Set<String>), findings: inout [PhoneFinding]
  ) -> Int {
    let interactive: Set<XCUIElement.ElementType> = [
      .button, .textField, .secureTextField, .textView, .switch, .checkBox,
      .radioButton, .slider, .segmentedControl, .link, .stepper, .popUpButton,
    ]
    var checked = 0
    func walk(_ node: XCUIElementSnapshot, scrollFrame: CGRect?, isInBar: Bool) {
      let isCtrl = interactive.contains(node.elementType)
      func isShown(_ text: String) -> Bool {
        [node.identifier, node.label, node.value as? String ?? ""].contains {
          text.hasSuffix("*") ? $0.hasPrefix(text.dropLast()) : $0 == text
        }
      }
      missing.texts = missing.texts.filter { !isShown($0) }
      if isCtrl { missing.controls = missing.controls.filter { !isShown($0) } }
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
          // A button in a navigation bar gives the size of its words, but the bar takes touches 4 pt around them, too. That
          // was tried on the app: above, below and beside them. The system's own audit still judges its hit region.
          if isCtrl && !isInBar && (f.width + 0.5 < 44 || f.height + 0.5 < 44) {
            findings.append(PhoneFinding(kind: .smallTarget, element: tag, detail: String(format: "%.1fx%.1f pt < 44 pt", f.width, f.height)))
          }
          if let sf = scrollFrame {
            if f.minX < sf.minX - 1 || f.maxX > sf.maxX + 1 { findings.append(PhoneFinding(kind: .outsideWindow, element: tag, detail: "Overflows scroll horizontally")) }
          } else if !window.insetBy(dx: -1, dy: -1).contains(f) {
            findings.append(PhoneFinding(kind: .outsideWindow, element: tag, detail: "Outside window bounds"))
          }
        }
      }
      let nextScroll = scrolling.contains(node.elementType) ? node.frame : scrollFrame
      let isInBar = isInBar || node.elementType == .navigationBar
      for child in node.children { walk(child, scrollFrame: nextScroll, isInBar: isInBar) }
    }
    walk(root, scrollFrame: nil, isInBar: false)
    return checked
  }
}
