#if os(macOS)
import AppKit
import FactoryCheckCore
import Foundation
import SwiftUI

@MainActor
public enum MacCheckRunner {
  /// Renders every variant (size × text size × theme) into PNGs, runs all checks on each,
  /// optionally walks a JSON step plan, records Tab order, and writes report.json + report.md.
  public static func run<Content: View>(
    variants: [CheckVariant] = CheckVariant.matrix(),
    plan: CheckPlan? = nil,
    platform: PlatformTarget = .mac,
    outputDirectory: URL,
    onChoose: HiddenStage.ChooseHandler? = nil,
    @ViewBuilder content: @escaping @MainActor (CheckEnvironment) -> Content
  ) throws -> CheckReport {
    try runInternal(
      variants: variants,
      plan: plan,
      platform: platform,
      outputDirectory: outputDirectory,
      stageFactory: { env in
        HiddenStage(environment: env, onChoose: onChoose, content: content)
      }
    )
  }

  /// AppKit NSView overload of `run`.
  public static func runAppKit(
    variants: [CheckVariant] = CheckVariant.matrix(),
    plan: CheckPlan? = nil,
    platform: PlatformTarget = .mac,
    outputDirectory: URL,
    onChoose: HiddenStage.ChooseHandler? = nil,
    view: @escaping @MainActor (CheckEnvironment) -> NSView
  ) throws -> CheckReport {
    try runInternal(
      variants: variants,
      plan: plan,
      platform: platform,
      outputDirectory: outputDirectory,
      stageFactory: { env in
        HiddenStage(environment: env, onChoose: onChoose, appKitView: view)
      }
    )
  }

  private static func runInternal(
    variants: [CheckVariant],
    plan: CheckPlan?,
    platform: PlatformTarget,
    outputDirectory: URL,
    stageFactory: @MainActor (CheckEnvironment) -> HiddenStage
  ) throws -> CheckReport {
    try FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)

    var allFindings: [Finding] = []
    var matrixShots: [MatrixShot] = []
    var stepOutcomes: [StepOutcome] = []
    var tabOrder: [String] = []

    // 1. Matrix render & checks across sizes, text sizes, and both themes.
    for variant in variants {
      let env = CheckEnvironment(
        theme: variant.theme,
        textSize: variant.textSize,
        size: variant.size,
        platform: platform
      )
      let stage = stageFactory(env)
      defer { stage.close() }

      let slug = ReportWriter.sanitizeSlug(variant.name)
      let pngName = "matrix-\(slug).png"
      let a11yName = "matrix-\(slug).a11y.txt"
      let bitmap = try stage.renderBitmap()
      if let png = bitmap.representation(using: .png, properties: [:]) {
        try png.write(to: outputDirectory.appendingPathComponent(pngName), options: .atomic)
      }
      try stage.dumpTree().write(
        to: outputDirectory.appendingPathComponent(a11yName),
        atomically: true,
        encoding: .utf8
      )

      let findings = try ScreenAudit.audit(
        stage: stage,
        context: variant.name,
        screenshot: pngName,
        bitmap: bitmap
      )
      allFindings += findings

      if tabOrder.isEmpty, variant.theme == .light || variants.count == 1 {
        tabOrder = (try? stage.tabOrder()) ?? []
      }

      matrixShots.append(
        MatrixShot(
          name: variant.name,
          theme: variant.theme,
          textSize: variant.textSize,
          width: Int(variant.size.width.rounded()),
          height: Int(variant.size.height.rounded()),
          screenshot: pngName,
          accessibilityTree: a11yName,
          findingCount: findings.count
        )
      )
    }

    // 2. Optional JSON step walk.
    if let plan {
      let initialTheme = plan.initialTheme.flatMap(ThemeMode.parse) ?? .light
      let initialSize = plan.initialTextSize.flatMap(TextSizePreset.parse) ?? .normal
      let defaultWindowSize = variants.first?.size ?? CGSize(width: 840, height: 600)
      let stage = stageFactory(
        CheckEnvironment(
          theme: initialTheme,
          textSize: initialSize,
          size: defaultWindowSize,
          platform: platform
        )
      )
      defer { stage.close() }

      if tabOrder.isEmpty {
        tabOrder = (try? stage.tabOrder()) ?? []
      }

      let launchShot = try captureStep(
        stage: stage,
        index: 0,
        name: "launch",
        action: "launch",
        passed: true,
        note: nil,
        outputDirectory: outputDirectory
      )
      stepOutcomes.append(launchShot)

      for (offset, step) in plan.steps.enumerated() {
        let index = offset + 1
        let stepName = step.defaultStepName
        do {
          let (note, extraFindings) = try executeStep(
            step,
            stage: stage,
            stepContext: String(format: "%02d-%@", index, ReportWriter.sanitizeSlug(stepName)),
            outputDirectory: outputDirectory
          )
          if let delay = step.delay, delay > 0 {
            stage.settle(min(delay, 2.0))
          }
          if let expectText = step.expect {
            try stage.expect(text: expectText, absent: step.absent ?? false, timeout: step.timeout ?? 1.5)
          }
          let outcome = try captureStep(
            stage: stage,
            index: index,
            name: stepName,
            action: step.action,
            passed: extraFindings.isEmpty,
            note: note,
            outputDirectory: outputDirectory
          )
          stepOutcomes.append(outcome)
          allFindings += extraFindings
        } catch {
          let outcome = try captureStep(
            stage: stage,
            index: index,
            name: stepName,
            action: step.action,
            passed: false,
            note: error.localizedDescription,
            outputDirectory: outputDirectory
          )
          stepOutcomes.append(outcome)
          allFindings.append(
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

      if let endText = plan.end, stepOutcomes.allSatisfy(\.passed) {
        do {
          try stage.expect(text: endText, timeout: 1.5)
        } catch {
          let shot = try captureStep(
            stage: stage,
            index: plan.steps.count + 1,
            name: "end",
            action: "expect",
            passed: false,
            note: error.localizedDescription,
            outputDirectory: outputDirectory
          )
          stepOutcomes.append(shot)
          allFindings.append(
            Finding(
              kind: .stepFailed,
              context: "end",
              element: endText,
              message: error.localizedDescription,
              screenshot: shot.screenshot
            )
          )
        }
      }
    }

    let report = CheckReport(
      platform: platform,
      findings: allFindings,
      shots: matrixShots,
      steps: stepOutcomes,
      tabOrder: tabOrder
    )
    try ReportWriter.write(report, to: outputDirectory)
    return report
  }

  private static func executeStep(
    _ step: CheckStep,
    stage: HiddenStage,
    stepContext: String,
    outputDirectory: URL
  ) throws -> (note: String?, findings: [Finding]) {
    guard let action = step.resolvedAction else {
      throw CheckError.invalidStep("Unsupported step action “\(step.action)”")
    }
    switch action {
    case .press:
      try stage.press(identifier: step.identifier, label: step.label, index: step.index ?? 0)
      return (nil, [])

    case .type:
      guard let text = step.text else {
        throw CheckError.invalidStep("type step is missing 'text'")
      }
      try stage.type(
        text,
        identifier: step.identifier,
        label: step.label,
        index: step.index ?? 0,
        clear: step.clear ?? false
      )
      return (nil, [])

    case .choose:
      guard let choice = step.value ?? step.label ?? step.text else {
        throw CheckError.invalidStep("choose step is missing 'value' or 'label'")
      }
      try stage.choose(choice, identifier: step.identifier, label: step.value != nil ? step.label : nil)
      return ("chose \(choice)", [])

    case .expect:
      let targetText = step.expect ?? step.text
      try stage.expect(
        text: targetText,
        identifier: step.identifier,
        label: step.label,
        value: step.value,
        absent: step.absent ?? false,
        timeout: step.timeout ?? 1.5
      )
      return (nil, [])

    case .pressKey:
      guard let key = step.key else {
        throw CheckError.invalidStep("pressKey step is missing 'key'")
      }
      try stage.pressKey(key, modifiers: step.modifiers ?? [])
      return (nil, [])

    case .tabTo:
      try stage.tabTo(identifier: step.identifier, label: step.label)
      return (nil, [])

    case .switchTheme:
      guard let raw = step.theme, let mode = ThemeMode.parse(raw) else {
        throw CheckError.invalidStep("switchTheme step has invalid 'theme': \(step.theme ?? "nil")")
      }
      stage.update(theme: mode)
      return ("theme=\(mode.rawValue)", [])

    case .setTextSize:
      guard let raw = step.size, let preset = TextSizePreset.parse(raw) else {
        throw CheckError.invalidStep("setTextSize step has invalid 'size': \(step.size ?? "nil")")
      }
      stage.update(textSize: preset)
      return ("textSize=\(preset.rawValue)", [])

    case .scroll:
      stage.scroll(direction: step.direction ?? "down", identifier: step.identifier)
      return (nil, [])

    case .wait:
      stage.settle(min(step.delay ?? 0.25, 2.0))
      return (nil, [])

    case .check:
      let pngName = "\(stepContext).png"
      let findings = try ScreenAudit.audit(stage: stage, context: stepContext, screenshot: pngName)
      return ("findings=\(findings.count)", findings)
    }
  }

  private static func captureStep(
    stage: HiddenStage,
    index: Int,
    name: String,
    action: String,
    passed: Bool,
    note: String?,
    outputDirectory: URL
  ) throws -> StepOutcome {
    let prefix = String(format: "%02d-%@", index, ReportWriter.sanitizeSlug(name))
    let pngName = "\(prefix).png"
    let a11yName = "\(prefix).a11y.txt"
    try stage.writePNG(to: outputDirectory.appendingPathComponent(pngName))
    try stage.dumpTree().write(
      to: outputDirectory.appendingPathComponent(a11yName),
      atomically: true,
      encoding: .utf8
    )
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
}
#endif
