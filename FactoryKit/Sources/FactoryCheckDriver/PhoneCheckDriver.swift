#if canImport(XCTest)
import FactoryCheckCore
import Foundation
import XCTest

public enum DriverError: Error, LocalizedError {
  case invalidStep(String)
  case elementNotFound(String)
  case controlTimeout(String)
  case expectationFailed(String)

  public var errorDescription: String? {
    switch self {
    case .invalidStep(let msg): return msg
    case .elementNotFound(let msg): return msg
    case .controlTimeout(let msg): return msg
    case .expectationFailed(let msg): return msg
    }
  }
}

/// Shared XCUITest driver for iPhone (and optional Mac) UI test targets.
/// Reads the same JSON step plans as `MacCheckRunner`, captures a screenshot and
/// accessibility tree per step, runs Apple's accessibility audit in both themes at
/// normal and largest text sizes, and writes report.json + report.md.
@MainActor
public final class PhoneCheckDriver {
  private let testCase: XCTestCase
  private let app: XCUIApplication
  private let outputDirectory: URL
  private let controlFileURL: URL
  private var controlSeq: Int = 0
  private var currentTextSize: TextSizePreset = .normal

  public init(
    testCase: XCTestCase,
    app: XCUIApplication = XCUIApplication(),
    outputDirectory: URL,
    controlFileURL: URL? = nil
  ) {
    self.testCase = testCase
    self.app = app
    self.outputDirectory = outputDirectory
    self.controlFileURL = controlFileURL
      ?? outputDirectory.appendingPathComponent(".control.json")
  }

  /// Runs a JSON step plan, saving a PNG screenshot and `.a11y.txt` tree per step.
  @discardableResult
  public func runSteps(
    planURL: URL,
    extraLaunchArguments: [String] = [],
    writeReport: Bool = true
  ) throws -> CheckReport {
    let plan = try CheckPlan.load(from: planURL)
    try FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)

    let initialTheme = plan.initialTheme.flatMap(ThemeMode.parse) ?? .light
    let initialSize = plan.initialTextSize.flatMap(TextSizePreset.parse) ?? .normal
    currentTextSize = initialSize

    configureLaunch(
      theme: initialTheme,
      textSize: initialSize,
      scenario: plan.scenario,
      enableControlFile: true,
      extraArguments: extraLaunchArguments
    )

    app.launch()
    #if os(macOS)
    app.activate()
    _ = app.windows.firstMatch.waitForExistence(timeout: 10)
    #else
    _ = app.wait(for: .runningForeground, timeout: 10)
    #endif
    Thread.sleep(forTimeInterval: 0.4)

    var findings: [Finding] = []
    var steps: [StepOutcome] = []

    steps.append(try captureStep(index: 0, name: "launch", action: "launch", passed: true, note: nil))

    for (offset, step) in plan.steps.enumerated() {
      let stepIndex = offset + 1
      let stepName = step.defaultStepName
      let context = String(format: "%02d-%@", stepIndex, ReportWriter.sanitizeSlug(stepName))
      do {
        let (note, stepFindings) = try perform(step, context: context)
        if let delay = step.delay, delay > 0 {
          Thread.sleep(forTimeInterval: min(delay, 3.0))
        } else {
          Thread.sleep(forTimeInterval: 0.25)
        }
        if let expectText = step.expect {
          try expect(
            text: expectText,
            identifier: nil,
            label: nil,
            value: nil,
            absent: step.absent ?? false,
            timeout: step.timeout ?? 5.0
          )
        }
        let outcome = try captureStep(
          index: stepIndex,
          name: stepName,
          action: step.action,
          passed: stepFindings.isEmpty,
          note: note
        )
        steps.append(outcome)
        findings += stepFindings
      } catch {
        let outcome = try captureStep(
          index: stepIndex,
          name: stepName,
          action: step.action,
          passed: false,
          note: error.localizedDescription
        )
        steps.append(outcome)
        findings.append(
          Finding(
            kind: .stepFailed,
            context: stepName,
            element: step.identifier ?? step.label ?? step.action,
            message: error.localizedDescription,
            screenshot: outcome.screenshot
          )
        )
        break
      }
    }

    if let endText = plan.end, steps.allSatisfy(\.passed) {
      do {
        try expect(text: endText, identifier: nil, label: nil, value: nil, absent: false, timeout: 5.0)
      } catch {
        let outcome = try captureStep(
          index: plan.steps.count + 1,
          name: "end",
          action: "expect",
          passed: false,
          note: error.localizedDescription
        )
        steps.append(outcome)
        findings.append(
          Finding(
            kind: .stepFailed,
            context: "end",
            element: endText,
            message: error.localizedDescription,
            screenshot: outcome.screenshot
          )
        )
      }
    }

    app.terminate()

    let report = CheckReport(
      platform: currentPlatform,
      findings: findings,
      shots: [],
      steps: steps,
      tabOrder: []
    )
    if writeReport {
      try ReportWriter.write(report, to: outputDirectory)
    }
    return report
  }

  /// Runs Apple's accessibility audit (plus unnamed-control and 44pt target checks)
  /// across both themes at normal and largest text size.
  @discardableResult
  public func runAuditMatrix(
    themes: [ThemeMode] = ThemeMode.allCases,
    textSizes: [TextSizePreset] = [.normal, .largest],
    scenario: String? = nil,
    extraLaunchArguments: [String] = [],
    writeReport: Bool = true
  ) throws -> CheckReport {
    try FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)

    var allFindings: [Finding] = []
    var shots: [MatrixShot] = []

    for theme in themes {
      for size in textSizes {
        let context = "audit-\(theme.rawValue)-\(size.rawValue)"
        configureLaunch(
          theme: theme,
          textSize: size,
          scenario: scenario,
          enableControlFile: false,
          extraArguments: extraLaunchArguments
        )
        app.launch()
        #if os(macOS)
        app.activate()
        _ = app.windows.firstMatch.waitForExistence(timeout: 10)
        #else
        _ = app.wait(for: .runningForeground, timeout: 10)
        #endif
        Thread.sleep(forTimeInterval: 0.4)

        let pngName = "\(context).png"
        let a11yName = "\(context).a11y.txt"
        let screenshot = captureScreenshot()
        try screenshot.pngRepresentation.write(
          to: outputDirectory.appendingPathComponent(pngName),
          options: .atomic
        )
        try app.debugDescription.write(
          to: outputDirectory.appendingPathComponent(a11yName),
          atomically: true,
          encoding: .utf8
        )

        var variantFindings = try performAccessibilityAudit(
          context: context,
          textSize: size,
          screenshot: pngName
        )
        variantFindings += checkSnapshotControls(context: context, screenshot: pngName)
        allFindings += variantFindings

        let frame = app.frame
        shots.append(
          MatrixShot(
            name: context,
            theme: theme,
            textSize: size,
            width: Int(frame.width.rounded()),
            height: Int(frame.height.rounded()),
            screenshot: pngName,
            accessibilityTree: a11yName,
            findingCount: variantFindings.count
          )
        )

        app.terminate()
      }
    }

    let report = CheckReport(
      platform: currentPlatform,
      findings: allFindings,
      shots: shots,
      steps: [],
      tabOrder: []
    )
    if writeReport {
      try ReportWriter.write(report, to: outputDirectory)
    }
    return report
  }

  // MARK: - Accessibility Audit

  private func performAccessibilityAudit(
    context: String,
    textSize: TextSizePreset,
    screenshot: String
  ) throws -> [Finding] {
    var findings: [Finding] = []
    #if os(iOS)
    let tabBar = app.tabBars.firstMatch
    let tabBarRect: CGRect? = tabBar.exists ? tabBar.frame.insetBy(dx: 0, dy: -16) : nil
    let navBarRect: CGRect? = app.navigationBars.firstMatch.exists ? app.navigationBars.firstMatch.frame : nil
    let keyboardRect: CGRect? = app.keyboards.firstMatch.exists ? app.keyboards.firstMatch.frame.insetBy(dx: 0, dy: -56) : nil
    #else
    let tabBarRect: CGRect? = nil
    let navBarRect: CGRect? = nil
    let keyboardRect: CGRect? = nil
    #endif

    // At forced AX5 text size, Apple's dynamicType probe is skipped because the override pins the size.
    #if os(iOS)
    let auditTypes: XCUIAccessibilityAuditType = textSize == .normal
      ? .all
      : [.contrast, .elementDetection, .hitRegion, .sufficientElementDescription, .textClipped, .trait]
    #else
    let auditTypes: XCUIAccessibilityAuditType = .all
    #endif

    // Run contrast before dynamicType so the dynamicType probe does not shift layout during contrast sampling.
    let passes = [
      auditTypes.intersection(.contrast),
      auditTypes.subtracting(.contrast),
    ].filter { !$0.isEmpty }

    for pass in passes {
      try app.performAccessibilityAudit(for: pass) { issue in
        // Ignore Apple's own system software keyboard / predictive bar chrome.
        if issue.detailedDescription.contains("TUIPrediction") || issue.detailedDescription.contains("UIKeyboard") {
          return true
        }
        if let element = issue.element, element.exists {
          let frame = element.frame
          if let keyboardRect, keyboardRect.intersects(frame) {
            return true
          }
          if issue.auditType == .contrast, let tabBarRect, tabBarRect.intersects(frame) {
            return true
          }
          #if os(iOS)
          if issue.auditType == .dynamicType, let navBarRect, navBarRect.contains(frame) {
            return true
          }
          #endif
        }

        let elementName = issue.element.map { el in
          if !el.identifier.isEmpty { return el.identifier }
          if !el.label.isEmpty { return el.label }
          return el.debugDescription.components(separatedBy: "\n").first ?? "unknown"
        } ?? "unknown"

        let mappedKind: CheckKind
        switch issue.auditType {
        case .contrast: mappedKind = .lowContrast
        case .hitRegion: mappedKind = .smallTarget
        case .sufficientElementDescription: mappedKind = .unnamedControl
        #if os(iOS)
        case .textClipped: mappedKind = .shortenedText
        #endif
        default: mappedKind = .auditIssue
        }

        findings.append(
          Finding(
            kind: mappedKind,
            context: context,
            element: elementName,
            message: "\(issue.compactDescription) — \(issue.detailedDescription)",
            screenshot: screenshot
          )
        )
        // Return true so XCTest collects all findings into report.json instead of aborting on the first.
        return true
      }
    }

    return findings
  }

  /// Explicit snapshot pass for unnamed interactive controls, targets under 44 pt, and
  /// controls outside screen bounds (catches faults even when Apple's heuristic audit skips them).
  private func checkSnapshotControls(context: String, screenshot: String) -> [Finding] {
    guard let root = try? app.snapshot() else { return [] }
    let screen = root.frame
    let minPoints = currentPlatform.minimumTargetPoints
    var findings: [Finding] = []

    let interactiveTypes: Set<XCUIElement.ElementType> = [
      .button, .textField, .secureTextField, .textView, .switch, .checkBox,
      .radioButton, .slider, .segmentedControl, .link, .stepper, .popUpButton,
    ]

    func walk(_ node: XCUIElementSnapshot, inScroll: Bool) {
      // Skip system keyboard UI and predictive text bars outside the app's own screen.
      if node.elementType == .keyboard
        || node.identifier == "Typing Predictions"
        || node.label == "Typing Predictions" {
        return
      }
      let isInteractive = interactiveTypes.contains(node.elementType)
      if isInteractive {
        let tag = !node.identifier.isEmpty ? node.identifier : (!node.label.isEmpty ? node.label : "\(node.elementType.rawValue)")
        let trimmedLabel = node.label.trimmingCharacters(in: .whitespacesAndNewlines)
        let placeholder = node.placeholderValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if trimmedLabel.isEmpty && placeholder.isEmpty {
          findings.append(
            Finding(
              kind: .unnamedControl,
              context: context,
              element: tag,
              message: "Interactive control has no accessible name",
              measured: "empty",
              expected: "non-empty accessible name",
              screenshot: screenshot
            )
          )
        }
        let frame = node.frame
        if frame.width > 0.5 && frame.height > 0.5 {
          if frame.width + 0.5 < minPoints || frame.height + 0.5 < minPoints {
            findings.append(
              Finding(
                kind: .smallTarget,
                context: context,
                element: tag,
                message: "Interactive control is smaller than minimum target size",
                measured: String(format: "%.1fx%.1f pt", frame.width, frame.height),
                expected: String(format: ">= %.0fx%.0f pt", minPoints, minPoints),
                screenshot: screenshot
              )
            )
          }
          if !inScroll && !screen.insetBy(dx: -1, dy: -1).contains(frame) {
            findings.append(
              Finding(
                kind: screen.intersects(frame) ? .clipped : .outsideWindow,
                context: context,
                element: tag,
                message: "Control lies outside or is clipped by screen bounds",
                measured: "\(frame.integral)",
                expected: "inside \(screen.integral)",
                screenshot: screenshot
              )
            )
          } else if inScroll && (frame.minX < screen.minX - 1 || frame.maxX > screen.maxX + 1) {
            findings.append(
              Finding(
                kind: screen.intersects(frame) ? .clipped : .outsideWindow,
                context: context,
                element: tag,
                message: "Control overflows screen horizontally",
                measured: "\(frame.integral)",
                expected: "within x=\(Int(screen.minX))...\(Int(screen.maxX))",
                screenshot: screenshot
              )
            )
          }
        }
      }
      let nextInScroll = inScroll || node.elementType == .scrollView || node.elementType == .table || node.elementType == .collectionView
      for child in node.children {
        walk(child, inScroll: nextInScroll)
      }
    }

    walk(root, inScroll: false)
    return findings
  }

  // MARK: - Step Execution

  private func perform(_ step: CheckStep, context: String) throws -> (note: String?, findings: [Finding]) {
    guard let action = step.resolvedAction else {
      throw DriverError.invalidStep("Unsupported action: \(step.action)")
    }
    let timeout = step.timeout ?? 6.0

    switch action {
    case .press:
      let element = try requireElement(
        identifier: step.identifier,
        label: step.label,
        index: step.index ?? 0,
        timeout: timeout
      )
      try interactTap(element)
      return (nil, [])

    case .type:
      guard let text = step.text else {
        throw DriverError.invalidStep("type step missing 'text'")
      }
      if step.identifier != nil || step.label != nil {
        let element = try requireElement(
          identifier: step.identifier,
          label: step.label,
          index: step.index ?? 0,
          timeout: timeout
        )
        try interactTap(element)
        if step.clear == true {
          clearElement(element)
        }
        element.typeText(text)
      } else {
        app.typeText(text)
      }
      return (nil, [])

    case .choose:
      guard let choice = step.value ?? step.label ?? step.text else {
        throw DriverError.invalidStep("choose step missing 'value' or 'label'")
      }
      // First look inside the named container if identifier is given.
      if let id = step.identifier, !id.isEmpty {
        let container = app.descendants(matching: .any).matching(identifier: id).firstMatch
        if container.waitForExistence(timeout: min(timeout, 2.0)) {
          let option = container.buttons.matching(NSPredicate(format: "label == %@", choice)).firstMatch
          if option.exists {
            try interactTap(option)
            return ("chose \(choice)", [])
          }
        }
      }
      let option = try requireElement(identifier: nil, label: choice, index: step.index ?? 0, timeout: timeout)
      try interactTap(option)
      return ("chose \(choice)", [])

    case .expect:
      try expect(
        text: step.expect ?? step.text,
        identifier: step.identifier,
        label: step.label,
        value: step.value,
        absent: step.absent ?? false,
        timeout: timeout
      )
      return (nil, [])

    case .pressKey:
      guard let key = step.key else {
        throw DriverError.invalidStep("pressKey step missing 'key'")
      }
      return (try pressKey(key, modifiers: step.modifiers ?? []), [])

    case .tabTo:
      let target = step.identifier ?? step.label ?? ""
      guard !target.isEmpty else {
        throw DriverError.invalidStep("tabTo step missing 'identifier' or 'label'")
      }
      _ = try requireElement(identifier: step.identifier, label: step.label, index: 0, timeout: timeout)
      return ("verified reachable \(target)", [])

    case .switchTheme:
      guard let theme = step.theme, let mode = ThemeMode.parse(theme) else {
        throw DriverError.invalidStep("switchTheme step has invalid theme")
      }
      try sendControlUpdate(theme: mode.rawValue, textSize: nil)
      return ("theme=\(mode.rawValue)", [])

    case .setTextSize:
      guard let size = step.size, let preset = TextSizePreset.parse(size) else {
        throw DriverError.invalidStep("setTextSize step has invalid size")
      }
      currentTextSize = preset
      try sendControlUpdate(theme: nil, textSize: preset.rawValue)
      return ("textSize=\(preset.rawValue)", [])

    case .scroll:
      let direction = (step.direction ?? "down").lowercased()
      let target: XCUIElement
      if step.identifier != nil || step.label != nil {
        target = try requireElement(
          identifier: step.identifier,
          label: step.label,
          index: step.index ?? 0,
          timeout: timeout
        )
      } else if app.scrollViews.firstMatch.exists {
        target = app.scrollViews.firstMatch
      } else {
        target = app
      }
      scroll(target: target, direction: direction)
      return (nil, [])

    case .wait:
      Thread.sleep(forTimeInterval: min(step.delay ?? 0.5, 5.0))
      return (nil, [])

    case .check:
      let pngName = "\(context).png"
      var found = try performAccessibilityAudit(context: context, textSize: currentTextSize, screenshot: pngName)
      found += checkSnapshotControls(context: context, screenshot: pngName)
      return ("findings=\(found.count)", found)
    }
  }

  private func expect(
    text: String?,
    identifier: String?,
    label: String?,
    value: String?,
    absent: Bool,
    timeout: TimeInterval
  ) throws {
    let deadline = Date().addingTimeInterval(max(0.2, timeout))
    while true {
      let found: Bool
      if let identifier, !identifier.isEmpty {
        let el = app.descendants(matching: .any).matching(identifier: identifier).firstMatch
        if el.exists {
          let labelOk = label.map { el.label.contains($0) } ?? true
          let valueStr = (el.value as? String) ?? ""
          let valueOk = value.map { valueStr.contains($0) } ?? true
          let textOk = text.map { el.label.contains($0) || valueStr.contains($0) } ?? true
          found = labelOk && valueOk && textOk
        } else {
          found = false
        }
      } else if let needle = text ?? label ?? value, !needle.isEmpty {
        let pred = NSPredicate(format: "label CONTAINS[cd] %@ OR value CONTAINS[cd] %@", needle, needle)
        found = app.descendants(matching: .any).matching(pred).firstMatch.exists
      } else {
        found = false
      }

      if absent ? !found : found {
        return
      }
      if Date() >= deadline {
        let desc = text ?? value ?? label ?? identifier ?? "(criteria)"
        throw DriverError.expectationFailed(
          absent ? "Expected “\(desc)” to be absent" : "Expected “\(desc)” on screen"
        )
      }
      Thread.sleep(forTimeInterval: 0.15)
    }
  }

  // MARK: - Launch & Control File

  private func configureLaunch(
    theme: ThemeMode,
    textSize: TextSizePreset,
    scenario: String?,
    enableControlFile: Bool,
    extraArguments: [String]
  ) {
    let ackURL = URL(fileURLWithPath: controlFileURL.path + ".ack")
    try? FileManager.default.removeItem(at: controlFileURL)
    try? FileManager.default.removeItem(at: ackURL)
    controlSeq = 0
    if enableControlFile {
      app.launchEnvironment[CheckLaunchKeys.controlFileEnvironment] = controlFileURL.path
    } else {
      app.launchEnvironment.removeValue(forKey: CheckLaunchKeys.controlFileEnvironment)
    }
    var args = [
      CheckLaunchKeys.themeArgument, theme.rawValue,
      CheckLaunchKeys.textSizeArgument, textSize.rawValue,
    ]
    if let scenario, !scenario.isEmpty {
      args += [CheckLaunchKeys.scenarioArgument, scenario]
    }
    #if os(iOS)
    // Only override content size category for non-normal presets so Apple's Dynamic Type
    // accessibility audit can probe dynamic scaling on normal launches.
    switch textSize {
    case .normal:
      break
    case .large:
      args += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryXXL"]
    case .largest:
      args += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityExtraExtraExtraLarge"]
    }
    #endif
    args += extraArguments
    app.launchArguments = args
  }

  private func sendControlUpdate(theme: String?, textSize: String?) throws {
    controlSeq += 1
    let update = CheckControlUpdate(seq: controlSeq, theme: theme, textSize: textSize)
    let data = try JSONEncoder().encode(update)
    try data.write(to: controlFileURL, options: .atomic)

    let ackURL = URL(fileURLWithPath: controlFileURL.path + ".ack")
    let deadline = Date().addingTimeInterval(3.0)
    while Date() < deadline {
      if let ack = try? String(contentsOf: ackURL, encoding: .utf8)
        .trimmingCharacters(in: .whitespacesAndNewlines),
         Int(ack) == controlSeq {
        Thread.sleep(forTimeInterval: 0.25)
        return
      }
      Thread.sleep(forTimeInterval: 0.05)
    }
    throw DriverError.controlTimeout("App did not acknowledge control update seq \(controlSeq)")
  }

  // MARK: - Element Lookup & Gestures

  private func requireElement(
    identifier: String?,
    label: String?,
    index: Int,
    timeout: TimeInterval
  ) throws -> XCUIElement {
    guard identifier != nil || label != nil else {
      throw DriverError.invalidStep("Step requires 'identifier' or 'label'")
    }
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
      if let found = findElementOnce(identifier: identifier, label: label, index: index), found.exists {
        return found
      }
      Thread.sleep(forTimeInterval: 0.1)
    }
    throw DriverError.elementNotFound(
      "Element not found (identifier=\(identifier ?? "nil"), label=\(label ?? "nil"), index=\(index))"
    )
  }

  private func findElementOnce(identifier: String?, label: String?, index: Int) -> XCUIElement? {
    let queries: [XCUIElementQuery] = [
      app.buttons,
      app.textFields,
      app.secureTextFields,
      app.textViews,
      app.switches,
      app.segmentedControls,
      app.tabBars.buttons,
      app.cells,
      app.staticTexts,
      app.scrollViews,
      app.descendants(matching: .any),
    ]

    let predicate: NSPredicate
    if let identifier, let label {
      predicate = NSPredicate(format: "identifier == %@ AND label == %@", identifier, label)
    } else if let identifier {
      predicate = NSPredicate(format: "identifier == %@", identifier)
    } else if let label {
      predicate = NSPredicate(format: "label == %@", label)
    } else {
      return nil
    }

    for query in queries {
      let matches = query.matching(predicate)
      if matches.count > index {
        let candidate = matches.element(boundBy: index)
        if candidate.exists { return candidate }
      }
    }

    if let label {
      let contains = NSPredicate(format: "label CONTAINS[cd] %@", label)
      for query in queries {
        let matches = query.matching(contains)
        if matches.count > index {
          let candidate = matches.element(boundBy: index)
          if candidate.exists { return candidate }
        }
      }
    }
    return nil
  }

  private func interactTap(_ element: XCUIElement) throws {
    #if os(macOS)
    if element.isHittable {
      element.click()
    } else {
      element.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).click()
    }
    #else
    for _ in 0..<12 where !element.isHittable && app.scrollViews.firstMatch.exists {
      let midY = element.frame.midY
      if midY > app.frame.midY {
        app.scrollViews.firstMatch.swipeUp()
      } else {
        app.scrollViews.firstMatch.swipeDown()
      }
    }
    if element.isHittable {
      element.tap()
    } else {
      element.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
    }
    #endif
  }

  private func clearElement(_ element: XCUIElement) {
    #if os(macOS)
    element.typeKey("a", modifierFlags: .command)
    element.typeKey(XCUIKeyboardKey.delete, modifierFlags: [])
    #else
    if let current = element.value as? String, !current.isEmpty {
      let deletes = String(repeating: XCUIKeyboardKey.delete.rawValue, count: current.count)
      element.typeText(deletes)
    }
    #endif
  }

  private func pressKey(_ rawKey: String, modifiers: [String]) throws -> String? {
    let lower = rawKey.lowercased()
    #if os(macOS)
    let key: String
    switch lower {
    case "tab": key = XCUIKeyboardKey.tab.rawValue
    case "return", "enter": key = XCUIKeyboardKey.return.rawValue
    case "escape", "esc": key = XCUIKeyboardKey.escape.rawValue
    case "space": key = XCUIKeyboardKey.space.rawValue
    case "delete", "backspace": key = XCUIKeyboardKey.delete.rawValue
    default: key = rawKey
    }
    var flags: XCUIElement.KeyModifierFlags = []
    for mod in modifiers {
      switch mod.lowercased() {
      case "command", "cmd": flags.insert(.command)
      case "shift": flags.insert(.shift)
      case "option", "opt", "alt": flags.insert(.option)
      case "control", "ctrl": flags.insert(.control)
      default: break
      }
    }
    app.typeKey(key, modifierFlags: flags)
    return nil
    #else
    if !modifiers.isEmpty {
      return "iOS XCUITest skipped hardware modifiers \(modifiers.joined(separator: "+"))"
    }
    let text: String
    switch lower {
    case "return", "enter": text = "\n"
    case "tab": text = "\t"
    case "space": text = " "
    case "delete", "backspace": text = XCUIKeyboardKey.delete.rawValue
    default: text = rawKey
    }
    app.typeText(text)
    return nil
    #endif
  }

  private func scroll(target: XCUIElement, direction: String) {
    #if os(macOS)
    switch direction {
    case "down": target.scroll(byDeltaX: 0, deltaY: -320)
    case "up": target.scroll(byDeltaX: 0, deltaY: 320)
    case "right": target.scroll(byDeltaX: -240, deltaY: 0)
    case "left": target.scroll(byDeltaX: 240, deltaY: 0)
    default: target.scroll(byDeltaX: 0, deltaY: -320)
    }
    #else
    switch direction {
    case "down": target.swipeUp()
    case "up": target.swipeDown()
    case "right": target.swipeLeft()
    case "left": target.swipeRight()
    default: target.swipeUp()
    }
    #endif
  }

  private func captureScreenshot() -> XCUIScreenshot {
    #if os(macOS)
    return app.windows.firstMatch.exists ? app.windows.firstMatch.screenshot() : app.screenshot()
    #else
    return app.screenshot()
    #endif
  }

  private func captureStep(
    index: Int,
    name: String,
    action: String,
    passed: Bool,
    note: String?
  ) throws -> StepOutcome {
    let prefix = String(format: "%02d-%@", index, ReportWriter.sanitizeSlug(name))
    let pngName = "\(prefix).png"
    let a11yName = "\(prefix).a11y.txt"

    let screenshot = captureScreenshot()
    try screenshot.pngRepresentation.write(
      to: outputDirectory.appendingPathComponent(pngName),
      options: .atomic
    )

    let a11yTree = app.debugDescription
    try a11yTree.write(
      to: outputDirectory.appendingPathComponent(a11yName),
      atomically: true,
      encoding: .utf8
    )

    let imgAttachment = XCTAttachment(screenshot: screenshot)
    imgAttachment.name = pngName
    imgAttachment.lifetime = .keepAlways
    testCase.add(imgAttachment)

    let treeAttachment = XCTAttachment(string: a11yTree)
    treeAttachment.name = a11yName
    treeAttachment.lifetime = .keepAlways
    testCase.add(treeAttachment)

    return StepOutcome(
      index: index,
      name: name,
      action: action,
      passed: passed,
      note: note,
      screenshot: pngName,
      accessibilityTree: a11yName
    )
  }

  private var currentPlatform: PlatformTarget {
    #if os(iOS)
    return .phone
    #else
    return .mac
    #endif
  }
}
#endif
