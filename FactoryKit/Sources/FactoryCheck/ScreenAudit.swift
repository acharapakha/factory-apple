#if os(macOS)
import AppKit
import FactoryCheckCore
import Foundation

@MainActor
public enum ScreenAudit {
  /// Runs all Mac screen checks on the stage's current state using its accessibility tree
  /// and rendered sRGB bitmap.
  public static func audit(
    stage: HiddenStage,
    context: String,
    screenshot: String? = nil,
    bitmap preRenderedBitmap: NSBitmapImageRep? = nil
  ) throws -> [Finding] {
    guard let contentView = stage.host.contentView else {
      return [
        Finding(
          kind: .clipped,
          context: context,
          element: "window",
          message: "Hidden window has no contentView",
          screenshot: screenshot
        ),
      ]
    }

    let bitmap = try preRenderedBitmap ?? stage.renderBitmap()
    let nodes = stage.tree()
    var findings: [Finding] = []

    findings += checkUnnamedControls(nodes: nodes, context: context, screenshot: screenshot)
    findings += checkTargetSizes(
      nodes: nodes,
      minimumPoints: stage.environment.platform.minimumTargetPoints,
      context: context,
      screenshot: screenshot
    )
    findings += checkBounds(
      nodes: nodes,
      contentBounds: contentView.bounds,
      toolbar: stage.host.toolbar,
      context: context,
      screenshot: screenshot
    )
    findings += checkTextContrast(
      nodes: nodes,
      bitmap: bitmap,
      contentView: contentView,
      context: context,
      screenshot: screenshot
    )
    findings += checkShortenedText(
      nodes: nodes,
      bitmap: bitmap,
      contentView: contentView,
      context: context,
      screenshot: screenshot
    )

    return findings
  }

  // MARK: - 1. Control names

  private static func checkUnnamedControls(
    nodes: [AXNode],
    context: String,
    screenshot: String?
  ) -> [Finding] {
    var findings: [Finding] = []
    for node in nodes where node.isInteractiveControl {
      if node.accessibleName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
        findings.append(
          Finding(
            kind: .unnamedControl,
            context: context,
            element: node.reportTag,
            message: "Interactive control (\(node.role)) has no accessible name",
            measured: "empty",
            expected: "non-empty accessible name",
            screenshot: screenshot
          )
        )
      }
    }
    return findings
  }

  // MARK: - 2. Minimum target size (24 pt Mac / 44 pt Phone)

  private static func checkTargetSizes(
    nodes: [AXNode],
    minimumPoints: Double,
    context: String,
    screenshot: String?
  ) -> [Finding] {
    var findings: [Finding] = []
    let tolerance = 0.25
    for node in nodes where node.isInteractiveControl {
      let frame = node.frame
      guard !frame.isNull, frame.width > 0.5, frame.height > 0.5 else { continue }
      if frame.width + tolerance < minimumPoints || frame.height + tolerance < minimumPoints {
        findings.append(
          Finding(
            kind: .smallTarget,
            context: context,
            element: node.reportTag,
            message: "Interactive control is smaller than minimum target size",
            measured: String(format: "%.1fx%.1f pt", frame.width, frame.height),
            expected: String(format: ">= %.0fx%.0f pt", minimumPoints, minimumPoints),
            screenshot: screenshot
          )
        )
      }
    }
    return findings
  }

  // MARK: - 3. Nothing cut off or outside the window

  private static func checkBounds(
    nodes: [AXNode],
    contentBounds: CGRect,
    toolbar: NSToolbar?,
    context: String,
    screenshot: String?
  ) -> [Finding] {
    var findings: [Finding] = []
    let allowed = contentBounds.insetBy(dx: -0.5, dy: -0.5)

    for node in nodes {
      let isCheckableText = node.role == "AXStaticText"
        && !node.displayText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      guard node.isInteractiveControl || isCheckableText else { continue }

      let frame = node.frame
      if frame.isNull || frame.width <= 0.5 || frame.height <= 0.5 {
        findings.append(
          Finding(
            kind: .clipped,
            context: context,
            element: node.reportTag,
            message: "Visible element has empty or collapsed frame",
            measured: "\(frame.integral)",
            expected: "non-empty frame inside \(contentBounds.integral)",
            screenshot: screenshot
          )
        )
        continue
      }

      if !node.scrolls {
        if !allowed.intersects(frame) {
          findings.append(
            Finding(
              kind: .outsideWindow,
              context: context,
              element: node.reportTag,
              message: "Element lies outside the window",
              measured: "\(frame.integral)",
              expected: "inside \(contentBounds.integral)",
              screenshot: screenshot
            )
          )
        } else if !allowed.contains(frame) {
          findings.append(
            Finding(
              kind: .clipped,
              context: context,
              element: node.reportTag,
              message: "Element is cut off at the window edge",
              measured: "\(frame.integral)",
              expected: "inside \(contentBounds.integral)",
              screenshot: screenshot
            )
          )
        }
      } else if let scrollFrame = node.scrollContainerFrame {
        let horizontalAllowed = scrollFrame.insetBy(dx: -0.5, dy: -10_000)
        if !horizontalAllowed.contains(frame) {
          findings.append(
            Finding(
              kind: .clipped,
              context: context,
              element: node.reportTag,
              message: "Element overflows its scroll container horizontally",
              measured: "\(frame.integral)",
              expected: "within x=\(Int(scrollFrame.minX))...\(Int(scrollFrame.maxX))",
              screenshot: screenshot
            )
          )
        }
      }
    }

    if let toolbar {
      let visible = toolbar.visibleItems ?? []
      for item in toolbar.items {
        let isSeparator = item.itemIdentifier.rawValue.contains("Separator")
          || item.itemIdentifier.rawValue.contains("Space")
        if !isSeparator && !visible.contains(where: { $0 === item }) {
          findings.append(
            Finding(
              kind: .clipped,
              context: context,
              element: item.itemIdentifier.rawValue,
              message: "Toolbar item is hidden in overflow",
              screenshot: screenshot
            )
          )
        }
      }
    }

    return findings
  }

  // MARK: - 4. Text contrast >= 4.5:1 measured from the picture

  private static func checkTextContrast(
    nodes: [AXNode],
    bitmap: NSBitmapImageRep,
    contentView: NSView,
    context: String,
    screenshot: String?
  ) -> [Finding] {
    var findings: [Finding] = []
    let bounds = contentView.bounds
    guard bounds.width > 0, bounds.height > 0 else { return findings }

    for node in nodes {
      // Disabled controls are exempt from contrast minimums under WCAG 2.1 SC 1.4.3.
      guard node.enabled else { continue }

      let isText = node.role == "AXStaticText"
        && !node.displayText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      let isEmptyFieldWithPlaceholder = (node.role == "AXTextField" || node.role == "AXTextArea")
        && node.value.isEmpty
        && !node.placeholder.isEmpty
      let isNamedButton = node.role == "AXButton"
        && !node.accessibleName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty

      guard isText || isEmptyFieldWithPlaceholder || isNamedButton else { continue }
      guard !node.frame.isNull else { continue }

      var sampleFrame = node.frame.intersection(bounds)
      guard sampleFrame.width >= 4, sampleFrame.height >= 4 else { continue }

      if isEmptyFieldWithPlaceholder {
        // Inset past the text field border so border strokes are not mistaken for placeholder ink.
        sampleFrame = sampleFrame.insetBy(dx: min(6, sampleFrame.width * 0.15), dy: min(5, sampleFrame.height * 0.2))
      } else if isNamedButton {
        // Inset past button bezel/border so we measure the label ink against the button fill.
        sampleFrame = sampleFrame.insetBy(dx: min(4, sampleFrame.width * 0.12), dy: min(4, sampleFrame.height * 0.15))
      }
      guard sampleFrame.width >= 3, sampleFrame.height >= 3 else { continue }

      guard let measurement = measureContrast(
        in: sampleFrame,
        bitmap: bitmap,
        contentView: contentView
      ) else { continue }

      if measurement.ratio < ContrastThresholds.minimumTextContrast {
        findings.append(
          Finding(
            kind: .lowContrast,
            context: context,
            element: node.reportTag,
            message: "Measured text contrast is below 4.5:1 (\(measurement.foreground.hexString) on \(measurement.background.hexString))",
            measured: String(format: "%.2f:1", measurement.ratio),
            expected: ">= 4.50:1",
            screenshot: screenshot
          )
        )
      }
    }

    return findings
  }

  private struct ContrastMeasurement {
    let background: SRGBColor
    let foreground: SRGBColor
    let ratio: Double
  }

  private static func pixelRect(
    for frame: CGRect,
    bitmap: NSBitmapImageRep,
    contentView: NSView
  ) -> (x0: Int, x1: Int, y0: Int, y1: Int, scale: Double)? {
    let bounds = contentView.bounds
    guard bounds.width > 0, bounds.height > 0 else { return nil }
    let scaleX = Double(bitmap.pixelsWide) / Double(bounds.width)
    let scaleY = Double(bitmap.pixelsHigh) / Double(bounds.height)

    let x0 = max(0, Int((Double(frame.minX) * scaleX).rounded(.down)))
    let x1 = min(bitmap.pixelsWide, Int((Double(frame.maxX) * scaleX).rounded(.up)))

    let rawY0: Double
    let rawY1: Double
    if contentView.isFlipped {
      rawY0 = Double(frame.minY) * scaleY
      rawY1 = Double(frame.maxY) * scaleY
    } else {
      rawY0 = Double(bounds.height - frame.maxY) * scaleY
      rawY1 = Double(bounds.height - frame.minY) * scaleY
    }

    let y0 = max(0, Int(rawY0.rounded(.down)))
    let y1 = min(bitmap.pixelsHigh, Int(rawY1.rounded(.up)))
    guard x1 > x0, y1 > y0 else { return nil }
    return (x0, x1, y0, y1, scaleX)
  }

  private static func readRGB(bitmap: NSBitmapImageRep, x: Int, y: Int) -> SRGBColor? {
    guard let color = bitmap.colorAt(x: x, y: y) else { return nil }
    let r = UInt8(max(0, min(255, (color.redComponent * 255.0).rounded())))
    let g = UInt8(max(0, min(255, (color.greenComponent * 255.0).rounded())))
    let b = UInt8(max(0, min(255, (color.blueComponent * 255.0).rounded())))
    return SRGBColor(r: r, g: g, b: b)
  }

  private static func measureContrast(
    in frame: CGRect,
    bitmap: NSBitmapImageRep,
    contentView: NSView
  ) -> ContrastMeasurement? {
    guard let rect = pixelRect(for: frame, bitmap: bitmap, contentView: contentView) else {
      return nil
    }

    var histogram: [SRGBColor: Int] = [:]
    var perimeter: [SRGBColor: Int] = [:]

    for y in rect.y0..<rect.y1 {
      let onVerticalEdge = (y == rect.y0 || y == rect.y1 - 1)
      for x in rect.x0..<rect.x1 {
        guard let rgb = readRGB(bitmap: bitmap, x: x, y: y) else { continue }
        histogram[rgb, default: 0] += 1
        if onVerticalEdge || x == rect.x0 || x == rect.x1 - 1 {
          perimeter[rgb, default: 0] += 1
        }
      }
    }

    guard let background = perimeter.max(by: { $0.value < $1.value })?.key
      ?? histogram.max(by: { $0.value < $1.value })?.key else {
      return nil
    }

    // Require enough pixels of a candidate glyph color to ignore isolated anti-aliased fringe pixels.
    let minInkPixels = max(3, Int((rect.scale * rect.scale).rounded()))
    var bestColor = background
    var bestRatio = 1.0

    for (color, count) in histogram where count >= minInkPixels {
      let ratio = color.contrastRatio(against: background)
      if ratio > bestRatio {
        bestRatio = ratio
        bestColor = color
      }
    }

    return ContrastMeasurement(background: background, foreground: bestColor, ratio: bestRatio)
  }

  // MARK: - 5. No text shortened without a full form

  private static func checkShortenedText(
    nodes: [AXNode],
    bitmap: NSBitmapImageRep,
    contentView: NSView,
    context: String,
    screenshot: String?
  ) -> [Finding] {
    var findings: [Finding] = []
    let bounds = contentView.bounds

    for node in nodes where node.role == "AXStaticText" {
      let text = (!node.value.isEmpty ? node.value : node.accessibleName)
        .trimmingCharacters(in: .whitespacesAndNewlines)
      guard !text.isEmpty, !node.frame.isNull else { continue }
      guard bounds.intersects(node.frame) else { continue }

      if hasFullForm(node: node, displayedText: text) {
        continue
      }

      // 1. Explicit ellipsis in the text string itself.
      if containsEllipsis(text) {
        findings.append(
          Finding(
            kind: .shortenedText,
            context: context,
            element: node.reportTag,
            message: "Text is shortened with an ellipsis and provides no full form (help/tooltip)",
            measured: text,
            expected: "full text or non-truncated accessibilityHelp",
            screenshot: screenshot
          )
        )
        continue
      }

      // 2. AppKit NSTextField / NSTextFieldCell exact font measurement.
      if let textField = (node.element as? NSTextField)
        ?? ((node.element as? NSCell)?.controlView as? NSTextField),
         !textField.isEditable {
        if isAppKitTextTruncated(textField: textField, frame: node.frame) {
          findings.append(
            Finding(
              kind: .shortenedText,
              context: context,
              element: node.reportTag,
              message: "AppKit static text does not fit its frame and provides no full form",
              measured: "frame \(Int(node.frame.width))x\(Int(node.frame.height)) pt for \(text.count) chars",
              expected: "untruncated text or accessibilityHelp full form",
              screenshot: screenshot
            )
          )
        }
        continue
      }

      // 3. SwiftUI AXStaticText: estimate glyph size from rendered ink bands and measure wrapped height.
      if isSwiftUITextTruncated(
        text: text,
        frame: node.frame,
        bitmap: bitmap,
        contentView: contentView
      ) {
        findings.append(
          Finding(
            kind: .shortenedText,
            context: context,
            element: node.reportTag,
            message: "Rendered text overflows its frame (shortened) and provides no full form",
            measured: "frame \(Int(node.frame.width))x\(Int(node.frame.height)) pt for \(text.count) chars",
            expected: "untruncated text or accessibilityHelp full form",
            screenshot: screenshot
          )
        )
      }
    }

    return findings
  }

  private static func containsEllipsis(_ text: String) -> Bool {
    text.contains("\u{2026}") || text.hasSuffix("...")
  }

  private static func hasFullForm(node: AXNode, displayedText: String) -> Bool {
    let help = node.help.trimmingCharacters(in: .whitespacesAndNewlines)
    if !help.isEmpty && !containsEllipsis(help) {
      if containsEllipsis(displayedText) {
        return help.count > displayedText.count
      }
      return help.count >= displayedText.count
    }
    let label = node.label.trimmingCharacters(in: .whitespacesAndNewlines)
    if containsEllipsis(node.value), !label.isEmpty, !containsEllipsis(label), label.count > node.value.count {
      return true
    }
    return false
  }

  private static func isAppKitTextTruncated(textField: NSTextField, frame: CGRect) -> Bool {
    let attr = textField.attributedStringValue
    guard attr.length > 0 else { return false }
    let singleLine = textField.maximumNumberOfLines == 1 || textField.usesSingleLineMode
    if singleLine {
      let needed = attr.size()
      return needed.width > frame.width + 3.0
    }
    let rect = attr.boundingRect(
      with: CGSize(width: frame.width + 2.0, height: .greatestFiniteMagnitude),
      options: [.usesLineFragmentOrigin, .usesFontLeading]
    )
    return rect.height > frame.height + 4.0
  }

  private static func isSwiftUITextTruncated(
    text: String,
    frame: CGRect,
    bitmap: NSBitmapImageRep,
    contentView: NSView
  ) -> Bool {
    let clipped = frame.intersection(contentView.bounds)
    guard clipped.width >= 8, clipped.height >= 8,
          let rect = pixelRect(for: clipped, bitmap: bitmap, contentView: contentView) else {
      return false
    }

    // Background color from the frame perimeter.
    var perimeter: [SRGBColor: Int] = [:]
    for y in rect.y0..<rect.y1 {
      let onEdge = (y == rect.y0 || y == rect.y1 - 1)
      for x in rect.x0..<rect.x1 where onEdge || x == rect.x0 || x == rect.x1 - 1 {
        if let rgb = readRGB(bitmap: bitmap, x: x, y: y) {
          perimeter[rgb, default: 0] += 1
        }
      }
    }
    guard let background = perimeter.max(by: { $0.value < $1.value })?.key else {
      return false
    }

    // Segment ink rows into horizontal line bands to get actual glyph height (independent of padding).
    var rowHasInk: [Bool] = Array(repeating: false, count: rect.y1 - rect.y0)
    for y in rect.y0..<rect.y1 {
      var inkPixels = 0
      for x in rect.x0..<rect.x1 {
        if let rgb = readRGB(bitmap: bitmap, x: x, y: y),
           rgb.contrastRatio(against: background) > 1.25 {
          inkPixels += 1
          if inkPixels >= 2 { break }
        }
      }
      rowHasInk[y - rect.y0] = inkPixels >= 2
    }

    let maxGap = max(2, Int((2.5 * rect.scale).rounded()))
    var bands: [(start: Int, end: Int)] = []
    var currentStart: Int?
    var lastInkRow = 0
    for (idx, hasInk) in rowHasInk.enumerated() {
      if hasInk {
        if currentStart == nil { currentStart = idx }
        lastInkRow = idx
      } else if let start = currentStart, idx - lastInkRow >= maxGap {
        bands.append((start, lastInkRow))
        currentStart = nil
      }
    }
    if let start = currentStart {
      bands.append((start, lastInkRow))
    }

    guard !bands.isEmpty else { return false }

    let visibleLines = bands.count
    let maxBandHeightPx = bands.map { $0.end - $0.start + 1 }.max() ?? 0
    let inkHeightPt = Double(maxBandHeightPx) / max(1.0, rect.scale)
    let lineHeightPt = Double(frame.height) / Double(visibleLines)

    // Conservative point-size estimate from glyph ink span, bounded by line height.
    let estimatedFontSize = max(9.0, min(lineHeightPt * 0.72, inkHeightPt * 0.90))
    let font = NSFont.systemFont(ofSize: estimatedFontSize)

    let singleLineHeight = ("Ag" as NSString).size(withAttributes: [.font: font]).height
    let measured = (text as NSString).boundingRect(
      with: CGSize(width: frame.width + 4.0, height: .greatestFiniteMagnitude),
      options: [.usesLineFragmentOrigin, .usesFontLeading],
      attributes: [.font: font]
    )

    let requiredLines = Int((measured.height / max(1.0, singleLineHeight)).rounded())
    return requiredLines > visibleLines && measured.height > Double(frame.height) * 1.30
  }
}
#endif
