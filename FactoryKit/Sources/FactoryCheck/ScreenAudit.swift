#if os(macOS)
  import AppKit
  import Foundation

  public enum AuditFault: String, CaseIterable, Sendable {
    case missing, unnamed, smallTarget = "small-target", lowContrast = "low-contrast"
    case outsideWindow = "outside-window", shortenedText = "shortened-text", saidTwice = "said-twice", nothingChecked =
      "nothing-checked"
  }

  public struct AuditFinding: Equatable, Sendable, CustomStringConvertible {
    public let kind: AuditFault; public let element: String; public let detail: String
    public init(kind: AuditFault, element: String, detail: String) {
      self.kind = kind; self.element = element; self.detail = detail
    }
    public var description: String { "[\(kind.rawValue)] \(element): \(detail)" }
  }

  /// A picture as plain numbers: asking the bitmap for the color of each point takes seconds on a whole window.
  private struct Pixels {
    let width, height: Int
    private let bytes: [UInt8]
    init(_ bitmap: NSBitmapImageRep) throws {
      let (width, height) = (bitmap.pixelsWide, bitmap.pixelsHigh)
      var bytes = [UInt8](repeating: 0, count: width * height * 4)
      let drawn = bytes.withUnsafeMutableBytes { memory in
        guard let image = bitmap.cgImage, let space = CGColorSpace(name: CGColorSpace.sRGB),
          let context = CGContext(
            data: memory.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: space,
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { return false }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return true
      }
      guard drawn else { throw StageError.failed("Could not read the picture") }
      (self.width, self.height, self.bytes) = (width, height, bytes)
    }
    subscript(x: Int, y: Int) -> UInt32 {
      let at = (y * width + x) * 4
      return UInt32(bytes[at]) << 16 | UInt32(bytes[at + 1]) << 8 | UInt32(bytes[at + 2])
    }
  }

  @MainActor
  public enum ScreenAudit {
    public static let macMinPoints = 24.0
    public static let minContrast = 4.5

    /// `required` is what the screen must show and `controls` what somebody must be able to use there, each as in
    /// `StageNode.says`: an audit says nothing about what is not there.
    public static func audit(stage: HiddenStage, required: Set<String> = [], controls: Set<String> = []) throws -> (
      checked: Int, findings: [AuditFinding]
    ) {
      guard let view = stage.host.contentView else {
        return (0, [AuditFinding(kind: .nothingChecked, element: "window", detail: "No content view")])
      }
      let pixels = try Pixels(stage.renderBitmap(hidingCaret: true)), nodes = stage.nodes(), bounds = view.bounds,
        allowed = bounds.insetBy(dx: -0.5, dy: -0.5)
      var findings: [AuditFinding] = []; var checked = 0
      for text in required.sorted() where !nodes.contains(where: { $0.says(text) }) {
        findings.append(AuditFinding(kind: .missing, element: text, detail: "Not on the screen"))
      }
      for text in controls.sorted() where !nodes.contains(where: { $0.isInteractive && $0.says(text) }) {
        findings.append(AuditFinding(kind: .missing, element: text, detail: "No such control"))
      }

      for node in nodes {
        let isText = node.isText && !node.isBlank
        guard node.isInteractive || isText else { continue }
        checked += 1
        if node.isInteractive && node.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
          findings.append(AuditFinding(kind: .unnamed, element: node.tag, detail: "Control has no accessible name"))
        }
        let more = [node.help, node.isNamedByPlaceholder ? "" : node.placeholder]
        if more.contains(where: { more in [node.name, node.value].contains { !$0.isEmpty && more.contains($0) } }) {
          findings.append(
            AuditFinding(kind: .saidTwice, element: node.tag, detail: "VoiceOver reads the same words again after it"))
        }
        guard let frame = node.frame, frame.width > 0.5, frame.height > 0.5 else {
          findings.append(AuditFinding(kind: .outsideWindow, element: node.tag, detail: "Invalid or collapsed frame")); continue
        }
        if node.isInteractive && (frame.width + 0.25 < macMinPoints || frame.height + 0.25 < macMinPoints) {
          findings.append(
            AuditFinding(
              kind: .smallTarget, element: node.tag, detail: String(format: "%.1fx%.1f pt < 24 pt", frame.width, frame.height)))
        }
        if !node.scrolls && !allowed.contains(frame) {
          findings.append(AuditFinding(kind: .outsideWindow, element: node.tag, detail: "Outside window bounds"))
        } else if node.scrolls, let sb = node.scrollBounds,
          frame.minX < max(sb.minX, bounds.minX) - 0.5 || frame.maxX > min(sb.maxX, bounds.maxX) + 0.5
        {
          findings.append(AuditFinding(kind: .outsideWindow, element: node.tag, detail: "Overflows scroll bounds horizontally"))
        }
      }

      for layout in stage.textLayouts where layout.rect.width >= 2 && layout.rect.height >= 2 {
        func inView(_ rect: CGRect) -> CGRect {
          view.isFlipped ? rect : CGRect(x: rect.minX, y: bounds.height - rect.maxY, width: rect.width, height: rect.height)
        }
        let viewRect = inView(layout.rect)
        let owner = matchingNode(for: viewRect, in: nodes)
        let tag = owner?.tag ?? "text@\(Int(layout.rect.minX)),\(Int(layout.rect.minY))"

        let clipped = viewRect.intersection(bounds).intersection(owner?.scrollBounds ?? bounds)
        if layout.isTruncated {
          // VoiceOver must say all of it, and the pointer show it, which can only get to what is in sight.
          let full = layout.text ?? "", said = (owner?.name ?? "") + "\n" + (owner?.value ?? "")
          if full.isEmpty || !said.contains(full)
            || !clipped.isEmpty && !stage.toolTip(at: CGPoint(x: clipped.midX, y: clipped.midY)).contains(full)
          {
            findings.append(
              AuditFinding(
                kind: .shortenedText, element: tag, detail: "\"\(full)\" is cut, and not whole in its help and for VoiceOver"))
          }
        }
        // Only a control can be off. The view around a text that can be selected says that of itself, too.
        if let owner, owner.isInteractive ? !owner.enabled : owner.isBlank { continue }
        // Each line by itself, or a dark one would hide a faint one.
        for line in layout.lines.map(inView) {
          let clipped = line.intersection(bounds).intersection(owner?.scrollBounds ?? bounds)
          // A sliver at the edge of what scrolls has no whole letter to measure, and neither has an empty line.
          guard clipped.width >= 3, clipped.height >= min(16, line.height * 0.6) else { continue }
          checked += 1
          findings += contrastFindings(in: clipped, element: tag, pixels: pixels, view: view)
        }
      }

      for node in nodes where (node.role == "AXTextField" || node.role == "AXTextArea") && node.enabled {
        guard !node.value.isEmpty || !node.placeholder.isEmpty, let frame = node.frame else { continue }
        let text = textRegion(of: node, frame: frame, in: view)
        let visible = text.intersection(bounds).intersection(node.scrollBounds ?? bounds)
        // Text out of view has nothing to measure; a field without any room for its text is a finding.
        if visible.isEmpty && !text.isEmpty { continue }
        checked += 1
        findings += contrastFindings(in: visible, element: node.tag, pixels: pixels, view: view)
      }

      if checked == 0 {
        findings.append(AuditFinding(kind: .nothingChecked, element: "window", detail: "Audit checked zero elements"))
      }
      return (checked, findings)
    }

    private static func matchingNode(for rect: CGRect, in nodes: [StageNode]) -> StageNode? {
      let center = CGPoint(x: rect.midX, y: rect.midY)
      func area(_ r: CGRect?) -> CGFloat { r.map { $0.width * $0.height } ?? .greatestFiniteMagnitude }
      return nodes.filter { $0.isText && $0.frame?.contains(center) == true }.min { area($0.frame) < area($1.frame) }
        ?? nodes.filter { $0.isInteractive && $0.frame?.contains(center) == true }.min { area($0.frame) < area($1.frame) }
        ?? nodes.filter { !$0.id.isEmpty && $0.frame?.intersects(rect) == true }.min { area($0.frame) < area($1.frame) }
    }

    private static func contrastFindings(in rect: CGRect, element: String, pixels: Pixels, view: NSView) -> [AuditFinding] {
      guard let ratio = measureContrast(in: rect, pixels: pixels, view: view) else {
        return [AuditFinding(kind: .lowContrast, element: element, detail: "Text could not be measured")]
      }
      return ratio < minContrast
        ? [AuditFinding(kind: .lowContrast, element: element, detail: String(format: "%.2f:1 < 4.5:1", ratio))] : []
    }

    /// Only the text of a field, so that a border or an icon laid over its empty end cannot count as text.
    private static func textRegion(of node: StageNode, frame: CGRect, in view: NSView) -> CGRect {
      guard let field = (node.element as? NSTextField) ?? ((node.element as? NSCell)?.controlView as? NSTextField),
        let cell = field.cell
      else { return frame }
      var rect = cell.drawingRect(forBounds: field.bounds)
      if [.left, .natural].contains(field.alignment), field.userInterfaceLayoutDirection == .leftToRight {
        rect.size.width = min(rect.width, cell.cellSize(forBounds: field.bounds).width)
      }
      return field.convert(rect, to: view)
    }

    private static func measureContrast(in rect: CGRect, pixels: Pixels, view: NSView) -> Double? {
      let b = view.bounds; guard !rect.isEmpty, b.width > 0, b.height > 0 else { return nil }
      let sx = Double(pixels.width) / Double(b.width), sy = Double(pixels.height) / Double(b.height)
      let x0 = max(0, Int((Double(rect.minX) * sx).rounded(.down))),
        x1 = min(pixels.width, Int((Double(rect.maxX) * sx).rounded(.up)))
      let y0 = max(0, Int(((view.isFlipped ? Double(rect.minY) : Double(b.height - rect.maxY)) * sy).rounded(.down)))
      let y1 = min(pixels.height, Int(((view.isFlipped ? Double(rect.maxY) : Double(b.height - rect.minY)) * sy).rounded(.up)))
      guard x1 > x0, y1 > y0 else { return nil }
      var hist: [UInt32: Int] = [:], edge: [UInt32: Int] = [:]
      for y in y0..<y1 {
        for x in x0..<x1 {
          let k = pixels[x, y]
          hist[k, default: 0] += 1
          if y == y0 || y == y1 - 1 || x == x0 || x == x1 - 1 { edge[k, default: 0] += 1 }
        }
      }
      guard let bg = edge.max(by: { $0.value < $1.value })?.key ?? hist.max(by: { $0.value < $1.value })?.key else { return nil }
      let bgL = luminance(bg), minPx = max(3, Int((sx * sx).rounded()))
      return hist.filter { $0.value >= minPx }.map {
        let l = luminance($0.key); return (max(l, bgL) + 0.05) / (min(l, bgL) + 0.05)
      }.max() ?? 1.0
    }

    private static func luminance(_ rgb: UInt32) -> Double {
      func lin(_ v: UInt32) -> Double {
        let c = Double(v & 0xFF) / 255.0; return c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
      }
      return 0.2126 * lin(rgb >> 16) + 0.7152 * lin(rgb >> 8) + 0.0722 * lin(rgb)
    }
  }
#endif
