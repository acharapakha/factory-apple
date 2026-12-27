import XCTest

enum PhoneFaultKind: String {
  case missing, unnamed, saidTwice, smallTarget, lowContrast, outsideWindow, shortenedText, auditIssue, nothingChecked
}
struct PhoneFinding: Equatable, CustomStringConvertible {
  let kind: PhoneFaultKind; let element, detail: String
  var description: String { "[\(kind.rawValue)] \(element): \(detail)" }
}

/// An audit of the system that didn't come back. The app must start again before the next one.
struct PhoneAuditStalled: Error, CustomStringConvertible {
  let audit: String; let limit: TimeInterval
  var description: String { "The system's \(audit) audit did not end within \(limit) s" }
}

/// The checks of an iPhone screen, for the UI tests of the demo and of the app. Both projects take this one file.
@MainActor enum PhoneAudit {
  nonisolated static let noName = "Control has no accessible name"

  /// The faintest word in the picture of an element: a readable one beside it must not speak for it. 1 when there is none.
  static func faintestContrast(in element: XCUIElement, isOneWord: Bool = false) throws -> Double {
    let picture = element.screenshot().image
    return try faintestContrast(of: picture.cgImage, pointsPerPixel: 1 / picture.scale, isOneWord: isOneWord)
  }
  /// Of what is only one word or one mark, or stands on the system's glass, which has edges of its own, all counts at once.
  private static func faintestContrast(of image: CGImage?, pointsPerPixel: CGFloat, isOneWord: Bool = false) throws -> Double {
    let image = try XCTUnwrap(image), (width, height) = (image.width, image.height)
    let context = try XCTUnwrap(
      CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
        space: try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB)), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
    context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
    let pixels = UnsafeRawBufferPointer(start: try XCTUnwrap(context.data), count: width * height * 4).bindMemory(to: UInt32.self)
    func light(_ pixel: UInt32) -> Double {
      func linear(_ shift: UInt32) -> Double {
        let c = Double(pixel >> shift & 0xFF) / 255; return c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
      }
      return 0.2126 * linear(0) + 0.7152 * linear(8) + 0.0722 * linear(16)
    }
    /// What stands out most from the color that there is most of.
    func contrast(_ part: some Sequence<UInt32>) throws -> (ratio: Double, of: [UInt32: Double]) {
      let counts = part.reduce(into: [UInt32: Int]()) { $0[$1, default: 0] += 1 }
      let ground = light(try XCTUnwrap(counts.max { $0.value < $1.value }).key)
      let of = counts.keys.reduce(into: [UInt32: Double]()) {
        let l = light($1); $0[$1] = (max(l, ground) + 0.05) / (min(l, ground) + 0.05)
      }
      return (of.values.max() ?? 1, of)
    }
    let whole = try contrast(pixels)
    if isOneWord { return whole.ratio }
    // Lines first, then the words in each. A smaller part is a dot, a stroke or the edge of something else.
    let least = max(1, Int(3 / pointsPerPixel))
    let isInk = pixels.map { whole.of[$0, default: 1] > 1.1 }
    func parts(_ count: Int, gap: Int, isBlank: (Int) -> Bool) -> [Range<Int>] {
      var parts: [Range<Int>] = []
      for at in 0..<count where !isBlank(at) {
        if let last = parts.last, at - last.upperBound < gap {
          parts[parts.count - 1] = last.lowerBound..<at + 1
        } else {
          parts.append(at..<at + 1)
        }
      }
      return parts.filter { $0.count >= least }
    }
    let all = try parts(height, gap: 1) { y in !(0..<width).contains { isInk[y * width + $0] } }.flatMap { line in
      try parts(width, gap: least) { x in !line.contains { isInk[$0 * width + x] } }.map { word in
        let rows = line.filter { y in word.contains { isInk[y * width + $0] } }, (top, bottom) = (rows.first ?? 0, rows.last ?? 0)
        // With what is around it: an "l" alone fills its place.
        let place = (
          y: max(0, top - 2)...min(height - 1, bottom + 2), x: max(0, word.lowerBound - 2)..<min(width, word.upperBound + 2)
        )
        return (
          isWhole: top > 0 && bottom < height - 1 && word.lowerBound > 0 && word.upperBound < width,
          isNarrow: word.count <= rows.count + least / 2,
          // Against its own ground, for it can stand on a button inside of the element.
          contrast: try contrast(place.y.lazy.flatMap { y in place.x.lazy.map { pixels[y * width + $0] } }).ratio
        )
      }
    }
    // What goes over the edge is mostly the corner of a chip.
    let words = all.contains(where: \.isWhole) ? all.filter(\.isWhole) : all
    // To tell the shape of a mark beside words apart 3:1 is enough. A single letter there can't be told from one.
    return words.map { words.count > 1 && $0.isNarrow ? $0.contrast * 1.5 : $0.contrast }.min() ?? whole.ratio
  }

  /// Why the limit: the contrast audit once computed on for minutes, and the whole test ran out of time without a word.
  private static func systemAudit(
    _ name: String, of app: XCUIApplication, for types: XCUIAccessibilityAuditType, limit: TimeInterval,
    _ handler: @escaping @MainActor (XCUIAccessibilityAuditIssue) -> Bool
  ) throws {
    let start = ContinuousClock.now, ended = XCTestExpectation(description: "\(name) audit")
    var result: Result<Void, any Error> = .failure(PhoneAuditStalled(audit: name, limit: limit))
    // Inside of this wait: when it runs out, XCTest also ends the wait of the audit in it.
    let audit = Timer(timeInterval: 0, repeats: false) { _ in
      MainActor.assumeIsolated {
        result = Result { try app.performAccessibilityAudit(for: types) { issue in MainActor.assumeIsolated { handler(issue) } } }
        ended.fulfill()
      }
    }
    RunLoop.main.add(audit, forMode: .common)
    _ = XCTWaiter.wait(for: [ended], timeout: limit)
    let time = ContinuousClock.now - start
    print("Audit \(name): \(time)")
    // A wait that XCTest ended comes back as an error of the audit.
    if case .failure = result, time >= .seconds(limit) { throw PhoneAuditStalled(audit: name, limit: limit) }
    try result.get()
  }

  /// `required` is what the screen must show and `controls` what somebody must be able to use there: an identifier, a
  /// label or a value, or with a `*` at its end how one begins. An audit says nothing about what is not there.
  static func audit(
    _ app: XCUIApplication, required: Set<String> = [], controls: Set<String> = [], isLargest: Bool = false,
    limit: TimeInterval = 60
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
    // What scrolls is also blurred between a bar and the edge of the screen.
    let covered = bars.map { $0.midY < root.frame.midY ? $0.union(CGRect(x: $0.minX, y: 0, width: 1, height: 1)) : $0 }
    let texts = texts(in: root), shown = root.frame
    // The app's own bar at the bottom is no element. What stands in it and doesn't scroll shows where it begins:
    // at most its padding of 16 pt higher.
    let dock =
      (texts.filter { !$0.scrolls && $0.node.frame.midY > root.frame.midY }.map(\.node.frame.minY).min() ?? .infinity) - 16
    /// The own words of a bar, which don't scroll, are judged in the picture below.
    func isCovered(_ element: XCUIElement) -> Bool {
      let frame = element.frame, isText = element.elementType == .staticText
      return frame.maxY > dock && (isText || frame.minY < dock)
        || covered.contains { $0.intersects(frame) && (isText || !$0.contains(frame)) }
    }
    var pale: [(XCUIElement, PhoneFinding)] = []
    for (name, pass) in [("contrast", .contrast), ("layout", types)] {
      try systemAudit(name, of: app, for: pass, limit: limit) { issue in
        let el =
          issue.element.map { !$0.identifier.isEmpty ? $0.identifier : (!$0.label.isEmpty ? $0.label : "unknown") } ?? "unknown"
        let kind: PhoneFaultKind =
          switch issue.auditType {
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
      // Before the next pass, which scrolls what was reported out of sight.
      for (element, finding) in pale {
        // The audit also reports a control that is off, text that is partly or wholly under a bar, and the glass of the
        // system's bars. For a text and in a bar the picture decides.
        guard element.exists, element.isEnabled, element.isHittable, !isCovered(element) else { continue }
        let isGlass = isInBar(element.frame)
        if isGlass || element.elementType == .staticText, try faintestContrast(in: element, isOneWord: isGlass) >= 4.5 {
          continue
        }
        findings.append(finding)
      }
      pale = []
    }
    var missing = (texts: required, controls: controls)
    let checked = checkSnapshot(root: root, window: root.frame, missing: &missing, findings: &findings)
    for text in missing.texts.sorted() {
      findings.append(PhoneFinding(kind: .missing, element: text, detail: "Not on the screen"))
    }
    for text in missing.controls.sorted() {
      findings.append(PhoneFinding(kind: .missing, element: text, detail: "No such control"))
    }
    // The system's audit passes over text in the color of its background, so look at the picture, too.
    for (text, scrolls, isOff) in texts where !isOff && shown.contains(text.frame) {
      if scrolls && (text.frame.maxY > dock || covered.contains { $0.intersects(text.frame) }) { continue }
      let isGlass = isInBar(text.frame), isMark = text.identifier == "tone-mark"
      // A button of the system in its own bar is left to the system's audit.
      if isGlass && text.elementType == .button { continue }
      // Without the edge of a button, which is no word.
      let words = text.elementType == .button ? text.frame.insetBy(dx: 4, dy: 4) : text.frame
      let ratio = try faintestContrast(
        of: picture.cropping(to: words.applying(CGAffineTransform(scaleX: scale, y: scale))), pointsPerPixel: 1 / scale,
        isOneWord: isGlass || isMark)
      // To tell the shape of a mark apart 3:1 is enough.
      if ratio < (isMark ? 3 : 4.5) {
        findings.append(
          PhoneFinding(kind: .lowContrast, element: text.label, detail: String(format: "%.2f:1 in the picture", ratio)))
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

  private static func texts(
    in node: XCUIElementSnapshot, scrolls: Bool = false, isOff: Bool = false
  ) -> [(node: XCUIElementSnapshot, scrolls: Bool, isOff: Bool)] {
    let isText =
      [.staticText, .button].contains(node.elementType) && node.frame.width > 1 && !node.label.allSatisfy(\.isWhitespace)
    let scrolls = scrolls || scrolling.contains(node.elementType), isOff = isOff || !node.isEnabled
    return (isText ? [(node, scrolls, isOff)] : []) + node.children.flatMap { texts(in: $0, scrolls: scrolls, isOff: isOff) }
  }

  private static func checkSnapshot(
    root: XCUIElementSnapshot, window: CGRect, missing: inout (texts: Set<String>, controls: Set<String>),
    findings: inout [PhoneFinding]
  ) -> Int {
    let interactive: Set<XCUIElement.ElementType> = [
      .button, .textField, .secureTextField, .textView, .switch, .checkBox,
      .radioButton, .slider, .segmentedControl, .link, .stepper, .popUpButton,
    ]
    var checked = 0
    func walk(_ node: XCUIElementSnapshot, scrollFrame: CGRect?, isInBar: Bool) {
      let isCtrl = interactive.contains(node.elementType)
      func isShown(_ text: String) -> Bool {
        !text.isEmpty
          && [node.identifier, node.label, node.value as? String ?? ""].contains {
            text.hasSuffix("*") ? $0.hasPrefix(text.dropLast()) : $0 == text
          }
      }
      missing.texts = missing.texts.filter { !isShown($0) }
      if isCtrl { missing.controls = missing.controls.filter { !isShown($0) } }
      let isText = node.elementType == .staticText && !node.label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      if isCtrl || isText {
        checked += 1
        let tag =
          !node.identifier.isEmpty ? node.identifier : (!node.label.isEmpty ? node.label : "type-\(node.elementType.rawValue)")
        if isCtrl && node.label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
          && (node.placeholderValue?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        {
          findings.append(PhoneFinding(kind: .unnamed, element: tag, detail: noName))
        }
        if let prompt = node.placeholderValue, !node.label.isEmpty, prompt.contains(node.label) {
          findings.append(PhoneFinding(kind: .saidTwice, element: tag, detail: "VoiceOver reads its name again in \"\(prompt)\""))
        }
        let f = node.frame
        if f.width <= 0.5 || f.height <= 0.5 {
          findings.append(PhoneFinding(kind: .outsideWindow, element: tag, detail: "Collapsed frame"))
        } else {
          // A button in a navigation bar gives the size of its words, but the bar takes touches 4 pt around them, too. That
          // was tried on the app: above, below and beside them. The system's own audit still judges its hit region.
          if isCtrl && !isInBar && (f.width + 0.5 < 44 || f.height + 0.5 < 44) {
            findings.append(
              PhoneFinding(kind: .smallTarget, element: tag, detail: String(format: "%.1fx%.1f pt < 44 pt", f.width, f.height)))
          }
          if let sf = scrollFrame {
            if f.minX < max(sf.minX, window.minX) - 1 || f.maxX > min(sf.maxX, window.maxX) + 1 {
              findings.append(PhoneFinding(kind: .outsideWindow, element: tag, detail: "Overflows scroll horizontally"))
            }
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
