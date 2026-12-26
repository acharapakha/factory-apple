#if os(macOS)
import AppKit
import FactoryCheckCore
import SwiftUI

/// Window that acts as key/main for SwiftUI and AppKit focus without ever ordering onto the screen.
final class HiddenWindow: NSWindow {
  override var canBecomeKey: Bool { true }
  override var isKeyWindow: Bool { true }
  override var isMainWindow: Bool { true }
}

@MainActor
public final class HiddenStage {
  public typealias ChooseHandler = @MainActor (_ identifier: String, _ choice: String) -> Bool

  public private(set) var environment: CheckEnvironment
  let host: HiddenWindow
  private let rebuildView: @MainActor (CheckEnvironment) -> NSViewController
  private let onChoose: ChooseHandler?

  private static var appBootstrapped = false

  private static func bootstrapAppIfNeeded() {
    guard !appBootstrapped else { return }
    appBootstrapped = true
    NSApplication.shared.setActivationPolicy(.prohibited)
    NSApplication.shared.finishLaunching()
    // Enable accessibility tree generation for this process alone (no system permission dialog).
    _ = NSApplication.shared.perform(
      NSSelectorFromString("accessibilitySetValue:forAttribute:"),
      with: true as NSNumber,
      with: "AXEnhancedUserInterface" as NSString
    )
  }

  /// Hosts any SwiftUI view in a window that is never shown.
  public convenience init<Content: View>(
    environment: CheckEnvironment = CheckEnvironment(),
    onChoose: ChooseHandler? = nil,
    @ViewBuilder content: @escaping @MainActor (CheckEnvironment) -> Content
  ) {
    self.init(
      environment: environment,
      onChoose: onChoose,
      controllerBuilder: { env in
        let root = content(env)
          .environment(\.colorScheme, env.theme == .dark ? .dark : .light)
          .environment(\.dynamicTypeSize, env.textSize.swiftUIDynamicTypeSize)
        let controller = NSHostingController(rootView: root)
        controller.sizingOptions = []
        return controller
      }
    )
  }

  /// Hosts any AppKit NSView in a window that is never shown.
  public convenience init(
    environment: CheckEnvironment = CheckEnvironment(),
    onChoose: ChooseHandler? = nil,
    appKitView: @escaping @MainActor (CheckEnvironment) -> NSView
  ) {
    self.init(
      environment: environment,
      onChoose: onChoose,
      controllerBuilder: { env in
        let vc = NSViewController()
        let view = appKitView(env)
        view.frame = CGRect(origin: .zero, size: env.size)
        vc.view = view
        return vc
      }
    )
  }

  private init(
    environment: CheckEnvironment,
    onChoose: ChooseHandler?,
    controllerBuilder: @escaping @MainActor (CheckEnvironment) -> NSViewController
  ) {
    Self.bootstrapAppIfNeeded()
    self.environment = environment
    self.rebuildView = controllerBuilder
    self.onChoose = onChoose
    self.host = HiddenWindow(
      contentRect: CGRect(origin: .zero, size: environment.size),
      styleMask: [.titled, .closable, .resizable],
      backing: .buffered,
      defer: false
    )
    self.host.isReleasedWhenClosed = false
    applyEnvironment(environment)
  }

  deinit {
    MainActor.assumeIsolated {
      host.close()
    }
  }

  public func close() {
    host.close()
  }

  public func update(
    theme: ThemeMode? = nil,
    textSize: TextSizePreset? = nil,
    size: CGSize? = nil
  ) {
    var next = environment
    if let theme { next.theme = theme }
    if let textSize { next.textSize = textSize }
    if let size { next.size = size }
    environment = next
    applyEnvironment(next)
  }

  private func applyEnvironment(_ env: CheckEnvironment) {
    host.appearance = NSAppearance(named: env.theme == .dark ? .darkAqua : .aqua)
    host.contentViewController = rebuildView(env)
    host.setContentSize(env.size)
    host.recalculateKeyViewLoop()
    settle(0.10)
  }

  /// Pumps the main run loop briefly and runs AppKit/SwiftUI layout without showing the window.
  public func settle(_ seconds: Double = 0.12) {
    RunLoop.main.run(until: Date().addingTimeInterval(seconds))
    host.contentView?.layoutSubtreeIfNeeded()
  }

  // MARK: - Rendering

  /// Renders the hidden window's content view into an sRGB bitmap.
  public func renderBitmap() throws -> NSBitmapImageRep {
    host.appearance = NSAppearance(named: environment.theme == .dark ? .darkAqua : .aqua)
    settle(0.08)
    guard let view = host.contentView else {
      throw CheckError.renderFailed("Hidden window has no contentView")
    }
    guard let drawn = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
      throw CheckError.renderFailed("Could not allocate bitmap for bounds \(view.bounds)")
    }
    view.cacheDisplay(in: view.bounds, to: drawn)
    guard let srgb = drawn.converting(to: .sRGB, renderingIntent: .relativeColorimetric) else {
      throw CheckError.renderFailed("Could not convert bitmap to sRGB")
    }
    return srgb
  }

  /// Writes a PNG screenshot of the hidden window to `url`.
  public func writePNG(to url: URL) throws {
    let bitmap = try renderBitmap()
    guard let png = bitmap.representation(using: .png, properties: [:]) else {
      throw CheckError.renderFailed("Could not encode PNG")
    }
    try FileManager.default.createDirectory(
      at: url.deletingLastPathComponent(),
      withIntermediateDirectories: true
    )
    try png.write(to: url, options: .atomic)
  }

  // MARK: - Accessibility Tree

  public func tree() -> [AXNode] {
    // SwiftUI populates its accessibility graph lazily on first query.
    _ = readTree()
    settle(0.04)
    return readTree()
  }

  public func dumpTree() -> String {
    tree().map { node in
      let indent = String(repeating: "  ", count: node.depth)
      let f = node.frame.integral
      let focusMark = node.focused ? " FOCUS" : ""
      let helpMark = node.help.isEmpty ? "" : " help=\"\(node.help)\""
      return "\(indent)\(node.role) id=\(node.id) name=\"\(node.accessibleName)\" value=\"\(node.value)\" (\(Int(f.origin.x)),\(Int(f.origin.y)),\(Int(f.width)),\(Int(f.height))) enabled=\(node.enabled)\(focusMark)\(helpMark)"
    }.joined(separator: "\n")
  }

  private func readTree() -> [AXNode] {
    guard let root = host.contentView else { return [] }
    var nodes: [AXNode] = []
    var seen = Set<ObjectIdentifier>()

    func visit(_ object: AnyObject, _ depth: Int, _ scrolls: Bool, _ scrollFrame: CGRect?) {
      guard let element = object as? NSObject,
            seen.insert(ObjectIdentifier(element)).inserted,
            depth < 80 else {
        return
      }

      let controlView = (element as? NSCell)?.controlView
      func inheritedString(_ selector: String) -> String {
        let own = AXBridge.string(element, selector)
        if !own.isEmpty { return own }
        guard let controlView else { return "" }
        return AXBridge.string(controlView, selector)
      }

      let id = inheritedString("accessibilityIdentifier")
      let label = inheritedString("accessibilityLabel")
      let title = inheritedString("accessibilityTitle")
      let placeholder = AXBridge.string(element, "accessibilityPlaceholderValue")
      let value = AXBridge.string(element, "accessibilityValue")
      let help = inheritedString("accessibilityHelp")
      let role = AXBridge.string(element, "accessibilityRole")
      let subrole = AXBridge.string(element, "accessibilitySubrole")

      let titleUI = AXBridge.object(element, "accessibilityTitleUIElement") as? NSObject
      let titleUIText = titleUI.map {
        let v = AXBridge.string($0, "accessibilityValue")
        if !v.isEmpty { return v }
        let l = AXBridge.string($0, "accessibilityLabel")
        if !l.isEmpty { return l }
        return AXBridge.string($0, "accessibilityTitle")
      } ?? ""

      let screenFrame = AXBridge.rect(element, "accessibilityFrame")
      let frame: CGRect
      if screenFrame.isNull || screenFrame.isInfinite {
        frame = .null
      } else {
        let winRect = host.convertFromScreen(screenFrame)
        frame = root.convert(winRect, from: nil)
      }

      var children = AXBridge.object(element, "accessibilityChildren") as? [AnyObject] ?? []
      if children.isEmpty, let view = element as? NSView {
        children = view.subviews
      }

      // Skip outer NSControl wrapper only when its inner cell is also exposed as a child.
      let isRedundantWrapper: Bool
      if let control = element as? NSControl, let cell = control.cell {
        isRedundantWrapper = children.contains { ($0 as? NSCell) === cell }
      } else {
        isRedundantWrapper = false
      }

      if !isRedundantWrapper {
        nodes.append(
          AXNode(
            id: id,
            label: label,
            title: title,
            placeholder: placeholder,
            titleUIText: titleUIText,
            value: value,
            help: help,
            role: role,
            subrole: subrole,
            frame: frame,
            scrolls: scrolls,
            scrollContainerFrame: scrollFrame,
            enabled: AXBridge.bool(element, "isAccessibilityEnabled") ?? true,
            focused: AXBridge.bool(element, "isAccessibilityFocused") ?? false,
            selected: AXBridge.bool(element, "isAccessibilitySelected") ?? false,
            depth: depth,
            className: NSStringFromClass(Swift.type(of: element)),
            element: element
          )
        )
      }

      let isScroll = role == "AXScrollArea"
      let nextScrolls = scrolls || isScroll
      let nextScrollFrame = isScroll && !frame.isNull ? frame : scrollFrame
      for child in children {
        visit(child, depth + 1, nextScrolls, nextScrollFrame)
      }
    }

    visit(root, 0, false, nil)
    return nodes
  }

  // MARK: - Element Lookup

  public func findNode(identifier: String? = nil, label: String? = nil, index: Int = 0) -> AXNode? {
    let nodes = tree()
    let matches = nodes.filter { node in
      if let identifier, !identifier.isEmpty, node.id != identifier { return false }
      if let label, !label.isEmpty {
        let exact = node.accessibleName == label || node.value == label
        let contains = node.accessibleName.localizedCaseInsensitiveContains(label)
          || node.value.localizedCaseInsensitiveContains(label)
        if !exact && !contains { return false }
      }
      return identifier != nil || label != nil
    }
    guard !matches.isEmpty else { return nil }
    // Prefer interactive controls over passive group containers when sharing an identifier.
    let interactive = matches.filter(\.isInteractiveControl)
    let pool = interactive.isEmpty ? matches : interactive
    return index < pool.count ? pool[index] : pool.first
  }

  // MARK: - Interactions

  public func press(identifier: String? = nil, label: String? = nil, index: Int = 0) throws {
    guard let node = findNode(identifier: identifier, label: label, index: index) else {
      throw CheckError.missingElement(
        "No control found (identifier=\(identifier ?? "nil"), label=\(label ?? "nil"))"
      )
    }
    guard node.enabled else {
      throw CheckError.disabledElement("Control “\(node.reportTag)” is disabled")
    }
    let result = AXBridge.bool(node.element, "accessibilityPerformPress")
    if result != true {
      if let control = (node.element as? NSControl)
        ?? ((node.element as? NSCell)?.controlView as? NSControl) {
        if let action = control.action {
          NSApp.sendAction(action, to: control.target, from: control)
        } else {
          control.performClick(nil)
        }
      } else if result == nil {
        throw CheckError.actionFailed("Control “\(node.reportTag)” does not accept press")
      } else if node.role != "AXRadioButton" {
        // NSSegmentedCell segments trigger their action yet return false from accessibilityPerformPress.
        throw CheckError.actionFailed("Control “\(node.reportTag)” rejected press")
      }
    }
    settle(0.12)
  }

  public func type(
    _ text: String,
    identifier: String? = nil,
    label: String? = nil,
    index: Int = 0,
    clear: Bool = false
  ) throws {
    let node: AXNode
    if identifier != nil || label != nil {
      guard let found = findNode(identifier: identifier, label: label, index: index) else {
        throw CheckError.missingElement(
          "No field found (identifier=\(identifier ?? "nil"), label=\(label ?? "nil"))"
        )
      }
      node = found
      focus(node)
    } else if let focused = tree().last(where: \.focused) {
      node = focused
    } else {
      throw CheckError.invalidStep("type requires an identifier, label, or focused field")
    }

    if let field = (node.element as? NSTextField) ?? ((node.element as? NSCell)?.controlView as? NSTextField) {
      host.makeFirstResponder(field)
      settle(0.06)
      if let editor = host.firstResponder as? NSTextView {
        if clear {
          editor.string = ""
        }
        editor.insertText(text, replacementRange: editor.selectedRange())
      } else {
        field.stringValue = clear ? text : field.stringValue + text
        if let action = field.action {
          NSApp.sendAction(action, to: field.target, from: field)
        }
      }
    } else if let editor = host.firstResponder as? NSTextView {
      if clear {
        editor.string = ""
      }
      editor.insertText(text, replacementRange: editor.selectedRange())
    } else {
      throw CheckError.actionFailed("Field “\(node.reportTag)” did not accept focus for typing")
    }
    settle(0.12)
  }

  public func choose(
    _ choice: String,
    identifier: String? = nil,
    label: String? = nil
  ) throws {
    let nodes = tree()

    // 1. Check an AppKit NSPopUpButton directly (never opens a menu on screen).
    if let target = findNode(identifier: identifier, label: label),
       let popUp = (target.element as? NSPopUpButton)
        ?? ((target.element as? NSCell)?.controlView as? NSPopUpButton) {
      guard popUp.item(withTitle: choice) != nil else {
        throw CheckError.missingElement("Choice “\(choice)” not found in popup “\(target.reportTag)”")
      }
      popUp.selectItem(withTitle: choice)
      if let action = popUp.action {
        NSApp.sendAction(action, to: popUp.target, from: popUp)
      }
      settle(0.12)
      return
    }

    // 2. Check a radio group / segmented control whose child AXRadioButton matches `choice`.
    if let identifier, !identifier.isEmpty,
       let groupIndex = nodes.firstIndex(where: { $0.id == identifier }) {
      let groupDepth = nodes[groupIndex].depth
      var cursor = groupIndex + 1
      while cursor < nodes.count && nodes[cursor].depth > groupDepth {
        let child = nodes[cursor]
        if (child.role == "AXRadioButton" || child.role == "AXButton" || child.role == "AXMenuItem"),
           child.accessibleName == choice || child.value == choice {
          _ = AXBridge.bool(child.element, "accessibilityPerformPress")
          settle(0.12)
          return
        }
        cursor += 1
      }
    }

    // 3. Direct radio button or option matching `choice` anywhere in the tree.
    if let radio = nodes.first(where: {
      ($0.role == "AXRadioButton" || $0.role == "AXCheckBox")
        && ($0.accessibleName == choice || $0.value == choice)
    }) {
      _ = AXBridge.bool(radio.element, "accessibilityPerformPress")
      settle(0.12)
      return
    }

    // 4. Optional app-provided handler for SwiftUI menu pickers whose menu would otherwise appear on screen.
    if let onChoose, onChoose(identifier ?? label ?? "", choice) {
      settle(0.12)
      return
    }

    throw CheckError.missingElement(
      "Could not choose “\(choice)” on control (identifier=\(identifier ?? "nil"), label=\(label ?? "nil"))"
    )
  }

  public func expect(
    text: String? = nil,
    identifier: String? = nil,
    label: String? = nil,
    value: String? = nil,
    absent: Bool = false,
    timeout: Double = 1.5
  ) throws {
    let deadline = Date().addingTimeInterval(max(0.05, timeout))
    while true {
      let nodes = tree()
      let matched = nodes.contains { node in
        if let identifier, !identifier.isEmpty, node.id != identifier { return false }
        if let label, !label.isEmpty,
           !node.accessibleName.contains(label) && !node.value.contains(label) {
          return false
        }
        if let value, !value.isEmpty, !node.value.contains(value) { return false }
        if let text, !text.isEmpty {
          let haystack = [node.accessibleName, node.value, node.help].joined(separator: "\n")
          if !haystack.contains(text) { return false }
        }
        return true
      }

      if absent ? !matched : matched {
        return
      }
      if Date() >= deadline {
        let target = text ?? value ?? label ?? identifier ?? "(criteria)"
        if absent {
          throw CheckError.expectationFailed("Expected “\(target)” to be absent, but it is still present")
        } else {
          throw CheckError.expectationFailed("Expected “\(target)” on screen, but it was not found")
        }
      }
      settle(0.08)
    }
  }

  public func pressKey(_ rawKey: String, modifiers: [String] = []) throws {
    let key = rawKey.lowercased()
    var flags: NSEvent.ModifierFlags = []
    for mod in modifiers {
      switch mod.lowercased() {
      case "command", "cmd": flags.insert(.command)
      case "option", "opt", "alt": flags.insert(.option)
      case "shift": flags.insert(.shift)
      case "control", "ctrl": flags.insert(.control)
      default: break
      }
    }

    if key == "tab" {
      if let editor = host.firstResponder as? NSTextView {
        let sel = flags.contains(.shift)
          ? #selector(NSResponder.insertBacktab(_:))
          : #selector(NSResponder.insertTab(_:))
        editor.doCommand(by: sel)
      } else if flags.contains(.shift) {
        host.selectPreviousKeyView(nil)
      } else {
        host.selectNextKeyView(nil)
      }
      settle(0.06)
      return
    }

    let table: [String: (UInt16, String)] = [
      "return": (36, "\r"),
      "enter": (36, "\r"),
      "escape": (53, "\u{1b}"),
      "esc": (53, "\u{1b}"),
      "space": (49, " "),
      "delete": (51, "\u{7f}"),
      "backspace": (51, "\u{7f}"),
      "down": (125, "\u{F701}"),
      "up": (126, "\u{F700}"),
      "left": (123, "\u{F702}"),
      "right": (124, "\u{F703}"),
    ]
    let (code, chars) = table[key] ?? (0, rawKey)
    for eventType in [NSEvent.EventType.keyDown, .keyUp] {
      guard let event = NSEvent.keyEvent(
        with: eventType,
        location: .zero,
        modifierFlags: flags,
        timestamp: ProcessInfo.processInfo.systemUptime,
        windowNumber: host.windowNumber,
        context: nil,
        characters: chars,
        charactersIgnoringModifiers: chars,
        isARepeat: false,
        keyCode: code
      ) else { continue }
      host.sendEvent(event)
    }
    settle(0.08)
  }

  public func scroll(direction: String, identifier: String? = nil) {
    guard let root = host.contentView else { return }
    let scrollView = findScrollView(in: root, identifier: identifier)
    guard let scrollView, let docView = scrollView.documentView else { return }
    let clip = scrollView.contentView
    var origin = clip.bounds.origin
    let step: CGFloat = 180
    switch direction.lowercased() {
    case "down":
      origin.y = min(docView.bounds.height - clip.bounds.height, origin.y + step)
    case "up":
      origin.y = max(0, origin.y - step)
    case "right":
      origin.x = min(docView.bounds.width - clip.bounds.width, origin.x + step)
    case "left":
      origin.x = max(0, origin.x - step)
    default:
      origin.y = min(docView.bounds.height - clip.bounds.height, origin.y + step)
    }
    clip.scroll(to: CGPoint(x: max(0, origin.x), y: max(0, origin.y)))
    scrollView.reflectScrolledClipView(clip)
    settle(0.08)
  }

  // MARK: - Focus & Tab Order

  private func focus(_ node: AXNode) {
    if let view = node.element as? NSView {
      host.makeFirstResponder(view)
    } else if let control = (node.element as? NSCell)?.controlView {
      host.makeFirstResponder(control)
    } else {
      AXBridge.setBool(node.element, "setAccessibilityFocused:", true)
    }
    settle(0.06)
  }

  public func currentFocusedTag() -> String? {
    let nodes = tree()
    if let focused = nodes.last(where: { $0.focused && !$0.id.isEmpty }) {
      return focused.id
    }
    if let editor = host.firstResponder as? NSTextView {
      if let field = nodes.last(where: {
        let tf = ($0.element as? NSTextField) ?? (($0.element as? NSCell)?.controlView as? NSTextField)
        return tf?.currentEditor() === editor && !$0.id.isEmpty
      }) {
        return field.id
      }
      if let delegateView = editor.delegate as? NSView {
        let id = delegateView.accessibilityIdentifier()
        if !id.isEmpty { return id }
        let label = delegateView.accessibilityLabel() ?? delegateView.accessibilityTitle()
        if let label, !label.isEmpty { return label }
      }
    }
    if let view = host.firstResponder as? NSView, view !== host.contentView {
      let id = view.accessibilityIdentifier()
      if !id.isEmpty { return id }
      if let label = view.accessibilityLabel(), !label.isEmpty { return label }
      if let title = view.accessibilityTitle(), !title.isEmpty { return title }
    }
    if let focused = nodes.last(where: \.focused), focused.isInteractiveControl {
      return focused.reportTag
    }
    return nil
  }

  public func tabTo(identifier: String? = nil, label: String? = nil, limit: Int = 60) throws {
    let target = identifier ?? label ?? ""
    guard !target.isEmpty else {
      throw CheckError.invalidStep("tabTo requires 'identifier' or 'label'")
    }
    for _ in 0..<limit {
      if let current = currentFocusedTag(),
         current == target || current.contains(target) {
        return
      }
      try pressKey("tab")
    }
    throw CheckError.expectationFailed("Tab focus never reached “\(target)”")
  }

  /// Walks the window's Tab key view loop until it cycles back, returning the ordered stops.
  public func tabOrder(limit: Int = 60) throws -> [String] {
    host.makeFirstResponder(nil)
    settle(0.05)

    // Use the AppKit key-view loop via Tab first.
    var stops: [String] = []
    var emptyStreak = 0
    for _ in 0..<limit {
      try pressKey("tab")
      guard let tag = currentFocusedTag() else {
        emptyStreak += 1
        if emptyStreak >= 3 { break }
        continue
      }
      emptyStreak = 0
      if stops.contains(tag) {
        break
      }
      stops.append(tag)
    }

    // When Full Keyboard Access is off on macOS, Tab only visits text inputs and lists;
    // collect any remaining focusable controls in key-view / reading order if the loop stayed empty.
    if stops.isEmpty {
      var visited = Set<ObjectIdentifier>()
      var view = host.initialFirstResponder
        ?? host.contentView?.nextValidKeyView
      var safety = 0
      while let current = view, visited.insert(ObjectIdentifier(current)).inserted, safety < limit {
        safety += 1
        let id = current.accessibilityIdentifier()
        if !id.isEmpty {
          stops.append(id)
        } else if let name = current.accessibilityLabel(), !name.isEmpty {
          stops.append(name)
        }
        view = current.nextValidKeyView
      }
    }

    return stops
  }

  private func findScrollView(in view: NSView, identifier: String?) -> NSScrollView? {
    if let sv = view as? NSScrollView {
      if let identifier, !identifier.isEmpty {
        if sv.accessibilityIdentifier() == identifier { return sv }
      } else {
        return sv
      }
    }
    for sub in view.subviews {
      if let found = findScrollView(in: sub, identifier: identifier) {
        return found
      }
    }
    return nil
  }
}

private extension TextSizePreset {
  var swiftUIDynamicTypeSize: DynamicTypeSize {
    switch self {
    case .normal: return .large
    case .large: return .xxLarge
    case .largest: return .accessibility5
    }
  }
}
#endif
