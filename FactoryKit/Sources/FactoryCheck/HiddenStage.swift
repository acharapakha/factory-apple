#if os(macOS)
  import AppKit
  import SwiftUI

  public struct TextLayoutBox: Sendable, Equatable {
    public let rect: CGRect; public let lines: [CGRect]; public let isTruncated: Bool
    /// All of it, also what was cut. Nil when the system didn't say.
    public let text: String?
  }

  public struct StageNode: @unchecked Sendable {
    public let id, name, placeholder, value, help, role: String
    public let frame, scrollBounds: CGRect?
    public let scrolls, enabled: Bool
    /// It has no name of its own, so its placeholder is read as one.
    let isNamedByPlaceholder: Bool
    public let depth: Int
    let element: NSObject
    static let interactiveRoles: Set<String> = [
      "AXButton", "AXTextField", "AXTextArea", "AXCheckBox", "AXRadioButton",
      "AXPopUpButton", "AXMenuButton", "AXSlider", "AXSwitch", "AXLink",
    ]
    public var isInteractive: Bool {
      Self.interactiveRoles.contains(role) && !NSStringFromClass(Swift.type(of: element)).hasPrefix("NSScroller")
    }
    var isText: Bool { role == "AXStaticText" || role == "AXHeading" }
    var isBlank: Bool { (name + value).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    /// Whether `text` is what it shows or says, or its identifier. With a `*` at its end, `text` is only how that begins.
    public func says(_ text: String) -> Bool {
      !text.isEmpty && [id, name, value].contains { text.hasSuffix("*") ? $0.hasPrefix(text.dropLast()) : $0 == text }
    }
    public var tag: String {
      !id.isEmpty ? id : (!isBlank ? "\(role)(\(name.isEmpty ? value : name))" : (role.isEmpty ? "unknown" : role))
    }
  }

  public enum StageError: Error, LocalizedError {
    case failed(String)
    public var errorDescription: String? {
      switch self {
      case .failed(let m): return m
      }
    }
  }

  @MainActor final class LayoutStore { var boxes: [TextLayoutBox] = [] }
  @MainActor @Observable final class StageState {
    var theme: CheckTheme; var textSize: CheckTextSize
    init(theme: CheckTheme, textSize: CheckTextSize) { self.theme = theme; self.textSize = textSize }
  }
  private final class HiddenWindow: NSWindow {
    /// The same picture on every machine. A display with one pixel for a point blends thin strokes with their ground, and
    /// black text then measures as grey.
    override var backingScaleFactor: CGFloat { 2 }
    override var canBecomeKey: Bool { true }; override var isKeyWindow: Bool { true }; override var isMainWindow: Bool { true }
  }

  private struct StageRoot<Content: View>: View {
    let state: StageState; let layouts: LayoutStore; let build: (CheckTheme, CheckTextSize) -> Content
    var body: some View {
      build(state.theme, state.textSize)
        .environment(\.colorScheme, state.theme == .dark ? .dark : .light)
        .environment(\.dynamicTypeSize, state.textSize == .largest ? .accessibility5 : .large)
        .overlayPreferenceValue(Text.LayoutKey.self) { entries in
          GeometryReader { proxy in
            let boxes: [TextLayoutBox] = entries.map { e in
              let o = proxy[e.origin]
              let lines = e.layout.map { line in
                line.reduce(line.typographicBounds.rect) { $0.union($1.typographicBounds.rect) }.offsetBy(dx: o.x, dy: o.y)
              }
              let isTruncated = e.layout.isTruncated
              return TextLayoutBox(
                rect: lines.reduce(.null) { $0.union($1) }, lines: lines, isTruncated: isTruncated,
                text: isTruncated ? wholeText(of: e.layout) : nil)
            }
            Color.clear.onAppear { layouts.boxes = boxes }.onChange(of: boxes) { _, next in layouts.boxes = next }
          }
        }
    }
  }

  /// A layout has no words, only the system's own line in it does. It holds what was cut, too.
  private func wholeText(of layout: Text.Layout) -> String? {
    func line(in value: Any, _ depth: Int) -> NSTextLineFragment? {
      (value as? NSTextLineFragment)
        ?? (depth == 0 ? nil : Mirror(reflecting: value).children.lazy.compactMap { line(in: $0.value, depth - 1) }.first)
    }
    return layout.first.flatMap { line(in: $0, 4) }?.attributedString.string
  }

  /// Offscreen macOS stage hosting one persistent SwiftUI controller inside an unshown window.
  @MainActor
  public final class HiddenStage {
    let host: NSWindow
    let state: StageState
    private let layoutStore = LayoutStore()
    private var closed = false
    public var textLayouts: [TextLayoutBox] { layoutStore.boxes }
    private static var open = 0
    private static var prior: (policy: NSApplication.ActivationPolicy, enhanced: Bool)?
    private static let enhancedKey = "AXEnhancedUserInterface" as NSString

    public init<Content: View>(
      size: CGSize = CGSize(width: 720, height: 560), theme: CheckTheme = .light, textSize: CheckTextSize = .normal,
      @ViewBuilder content: @escaping @MainActor (CheckTheme, CheckTextSize) -> Content
    ) {
      Self.enter()
      let state = StageState(theme: theme, textSize: textSize); self.state = state
      self.host = HiddenWindow(
        contentRect: CGRect(origin: .zero, size: size), styleMask: [.titled, .closable, .resizable], backing: .buffered,
        defer: false)
      host.isReleasedWhenClosed = false
      host.appearance = NSAppearance(named: theme == .dark ? .darkAqua : .aqua)
      let vc = NSHostingController(rootView: StageRoot(state: state, layouts: layoutStore, build: content))
      vc.sizingOptions = []
      // No toolbar: this window is never on a screen, so the content isn't moved down for it, and one version of macOS
      // paints the toolbar's ground over the top of the page.
      vc.sceneBridgingOptions = []
      host.contentViewController = vc; host.setContentSize(size); settle(0.12)
    }

    /// Every stage must be closed: the last one gives the test host its own settings back.
    public func close() {
      guard !closed else { return }
      closed = true; host.close(); Self.leave()
    }

    private static func enter() {
      let app = NSApplication.shared
      if open == 0 {
        prior = (app.activationPolicy(), enhancedUserInterface)
        app.setActivationPolicy(.prohibited)
        app.finishLaunching()
        setEnhancedUserInterface(true)
      }
      open += 1
    }
    private static func leave() {
      open -= 1
      guard open == 0, let was = prior else { return }
      setEnhancedUserInterface(was.enhanced)
      NSApplication.shared.setActivationPolicy(was.policy)
    }
    private static var enhancedUserInterface: Bool {
      (NSApplication.shared.perform(NSSelectorFromString("accessibilityAttributeValue:"), with: enhancedKey)?
        .takeUnretainedValue() as? NSNumber)?.boolValue ?? false
    }
    private static func setEnhancedUserInterface(_ on: Bool) {
      _ = NSApplication.shared.perform(
        NSSelectorFromString("accessibilitySetValue:forAttribute:"), with: on as NSNumber, with: enhancedKey)
    }
    public func setTheme(_ theme: CheckTheme) {
      state.theme = theme; host.appearance = NSAppearance(named: theme == .dark ? .darkAqua : .aqua); settle(0.10)
    }
    public func setTextSize(_ textSize: CheckTextSize) { state.textSize = textSize; settle(0.10) }
    public func settle(_ seconds: Double = 0.08) {
      RunLoop.main.run(until: Date().addingTimeInterval(seconds)); host.contentView?.layoutSubtreeIfNeeded()
    }
    public func renderBitmap(hidingCaret: Bool = false) throws -> NSBitmapImageRep {
      let editor = hidingCaret ? host.firstResponder as? NSTextView : nil, caret = editor?.insertionPointColor
      editor?.insertionPointColor = .clear
      defer { if let caret { editor?.insertionPointColor = caret } }
      host.appearance = NSAppearance(named: state.theme == .dark ? .darkAqua : .aqua); settle(0.06)
      guard let view = host.contentView, let raw = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
        throw StageError.failed("Could not create bitmap")
      }
      view.cacheDisplay(in: view.bounds, to: raw)
      guard let srgb = raw.converting(to: .sRGB, renderingIntent: .relativeColorimetric) else {
        throw StageError.failed("Could not convert to sRGB")
      }
      return srgb
    }
    public func pngData() throws -> Data {
      guard let data = try renderBitmap().representation(using: .png, properties: [:]) else {
        throw StageError.failed("Could not encode PNG")
      }
      return data
    }
    public func nodes() -> [StageNode] { _ = readNodes(); settle(0.04); return readNodes() }

    private func readNodes() -> [StageNode] {
      guard let root = host.contentView else { return [] }
      var out: [StageNode] = []; var seen = Set<ObjectIdentifier>()

      func ask(_ e: NSObject, _ sel: String) -> AnyObject? {
        let s = NSSelectorFromString(sel); return e.responds(to: s) ? e.perform(s)?.takeUnretainedValue() : nil
      }
      func str(_ e: NSObject, _ sel: String) -> String {
        let r = ask(e, sel); return (r as? String) ?? (r as? NSAttributedString)?.string ?? ""
      }
      func bool(_ e: NSObject, _ sel: String) -> Bool? {
        let s = NSSelectorFromString(sel);
        guard e.responds(to: s), let m = class_getInstanceMethod(object_getClass(e), s) else { return nil }
        typealias Call = @convention(c) (NSObject, Selector) -> Bool
        return unsafeBitCast(method_getImplementation(m), to: Call.self)(e, s)
      }
      func rect(_ e: NSObject) -> CGRect? {
        let s = NSSelectorFromString("accessibilityFrame");
        guard e.responds(to: s), let m = class_getInstanceMethod(object_getClass(e), s) else { return nil }
        typealias Call = @convention(c) (NSObject, Selector) -> CGRect
        let r = unsafeBitCast(method_getImplementation(m), to: Call.self)(e, s)
        guard !r.isNull, !r.isInfinite, r.origin.x.isFinite, r.origin.y.isFinite, r.size.width.isFinite, r.size.height.isFinite
        else { return nil }
        return root.convert(host.convertFromScreen(r), from: nil)
      }

      func visit(_ obj: AnyObject, _ depth: Int, _ scrolls: Bool, _ scrollBounds: CGRect?) {
        // A sidebar that is folded away keeps its views.
        guard let e = obj as? NSObject, (e as? NSView)?.isHidden != true, seen.insert(ObjectIdentifier(e)).inserted, depth < 80
        else { return }
        let cv = (e as? NSCell)?.controlView
        func inh(_ sel: String) -> String { let own = str(e, sel); return own.isEmpty ? (cv.map { str($0, sel) } ?? "") : own }
        let role = str(e, "accessibilityRole"), ph = str(e, "accessibilityPlaceholderValue")
        let titleUI =
          (ask(e, "accessibilityTitleUIElement") as? NSObject).map {
            let v = str($0, "accessibilityValue"); return v.isEmpty ? str($0, "accessibilityLabel") : v
          } ?? ""
        let own = [inh("accessibilityLabel"), inh("accessibilityTitle"), titleUI].first { !$0.isEmpty }
        let name = own ?? (role == "AXTextField" || role == "AXTextArea" ? ph : "")
        let frame = rect(e)
        var kids = ask(e, "accessibilityChildren") as? [AnyObject] ?? []
        // A list tells of its rows only by way of the views in them.
        if kids.isEmpty || e is NSTableView, let v = e as? NSView { kids = v.subviews }
        let skip = (e as? NSControl)?.cell.map { cell in kids.contains { ($0 as? NSCell) === cell } } ?? false
        if !skip {
          out.append(
            StageNode(
              id: inh("accessibilityIdentifier"), name: name, placeholder: ph, value: str(e, "accessibilityValue"),
              help: inh("accessibilityHelp"), role: role, frame: frame, scrollBounds: scrollBounds,
              scrolls: scrolls, enabled: bool(e, "isAccessibilityEnabled") ?? true,
              isNamedByPlaceholder: own == nil && !ph.isEmpty, depth: depth, element: e
            ))
        }
        // The parts of a scroll bar are the system's, without names, and gone when nobody scrolls.
        if role == "AXScrollBar" { return }
        for kid in kids {
          visit(kid, depth + 1, scrolls || role == "AXScrollArea", (role == "AXScrollArea" ? frame : nil) ?? scrollBounds)
        }
      }
      visit(root, 0, false, nil)
      return out
    }

    /// What the pointer would show there. It is asked for, because accessibility doesn't tell of a help that only it has.
    func toolTip(at point: CGPoint) -> String {
      guard let root = host.contentView else { return "" }
      let ask = NSSelectorFromString("dynamicToolTipStringAtPoint:trackingRect:"),
        manager = NSSelectorFromString("_dynamicToolTipManager")
      func find(_ view: NSView) -> String {
        guard !view.isHidden else { return "" }
        for sub in view.subviews.reversed() { let found = find(sub); if !found.isEmpty { return found } }
        let own = view.convert(point, from: root)
        guard view.bounds.contains(own), view.responds(to: manager),
          let tips = view.perform(manager)?.takeUnretainedValue() as? NSObject,
          let m = class_getInstanceMethod(object_getClass(tips), ask)
        else { return "" }
        typealias Call = @convention(c) (NSObject, Selector, CGPoint, UnsafeMutablePointer<CGRect>) -> Unmanaged<AnyObject>?
        var area = CGRect.zero
        let tip = unsafeBitCast(method_getImplementation(m), to: Call.self)(tips, ask, own, &area)?.takeUnretainedValue()
        return (tip as? String) ?? (tip as? NSAttributedString)?.string ?? ""
      }
      return find(root)
    }

    /// By its identifier or its name.
    public func press(id: String) throws {
      guard let node = nodes().first(where: { $0.says(id) && $0.isInteractive }) else {
        throw StageError.failed("Control not found: \(id)")
      }
      try press(node, id)
    }
    private func press(_ node: StageNode, _ id: String) throws {
      guard node.enabled else { throw StageError.failed("Control disabled: \(id)") }
      let s = NSSelectorFromString("accessibilityPerformPress")
      guard node.element.responds(to: s), let m = class_getInstanceMethod(object_getClass(node.element), s) else {
        throw StageError.failed("Cannot press: \(id)")
      }
      typealias Call = @convention(c) (NSObject, Selector) -> Bool
      guard unsafeBitCast(method_getImplementation(m), to: Call.self)(node.element, s) else {
        throw StageError.failed("Press rejected: \(id)")
      }
      settle(0.08)
    }

    public func type(_ text: String, into id: String) throws {
      guard let node = nodes().first(where: { $0.says(id) && $0.isInteractive }) else {
        throw StageError.failed("Field not found: \(id)")
      }
      guard let field = (node.element as? NSTextField) ?? ((node.element as? NSCell)?.controlView as? NSTextField) else {
        throw StageError.failed("Not a field: \(id)")
      }
      host.makeFirstResponder(field); settle(0.05)
      guard let editor = host.firstResponder as? NSTextView else { throw StageError.failed("Field did not focus: \(id)") }
      editor.insertText(text, replacementRange: editor.selectedRange()); settle(0.08)
    }

    public func choose(container id: String, option: String) throws {
      let all = nodes()
      guard let start = all.firstIndex(where: { $0.id == id }) else {
        throw StageError.failed("Choice container not found: \(id)")
      }
      var cursor = start + 1
      while cursor < all.count && all[cursor].depth > all[start].depth {
        if all[cursor].isInteractive && (all[cursor].name == option || all[cursor].value == option) {
          return try press(all[cursor], option)
        }
        cursor += 1
      }
      throw StageError.failed("Option '\(option)' not found inside '\(id)'")
    }

    public func expectText(_ text: String, on id: String, timeout: Double = 1.5) throws {
      let deadline = Date().addingTimeInterval(min(5.0, max(0.05, timeout)))
      while true {
        if nodes().contains(where: { $0.id == id && ($0.value == text || $0.name == text) }) { return }
        if Date() >= deadline { throw StageError.failed("Expected text not found on \(id): \(text)") }
        settle(0.06)
      }
    }

    public func run(_ steps: [CheckStep]) throws {
      for step in steps {
        switch step {
        case .type(let id, let text): try type(text, into: id)
        case .choose(let container, let option): try choose(container: container, option: option)
        case .press(let id): try press(id: id)
        case .expectText(let id, let text): try expectText(text, on: id)
        }
      }
    }
  }
#endif
