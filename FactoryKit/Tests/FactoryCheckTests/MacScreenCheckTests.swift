#if os(macOS)
import AppKit
import FactoryCheck
import FactoryCheckCore
import FactoryCheckDemo
import Foundation
import Testing

@Suite("Mac Screen Checker", .serialized)
@MainActor
struct MacScreenCheckTests {
  private func tempOutputDir(_ name: String) -> URL {
    FileManager.default.temporaryDirectory
      .appendingPathComponent("factory-check-\(name)-\(UUID().uuidString)")
  }

  private func hasPNGHeader(_ url: URL) throws -> Bool {
    let data = try Data(contentsOf: url)
    guard data.count >= 8 else { return false }
    return Array(data.prefix(8)) == [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
  }

  @Test("Clean SwiftUI demo screen passes matrix across sizes, text sizes and both themes")
  func cleanDemoScreenPasses() throws {
    let out = tempOutputDir("clean-matrix")
    defer { try? FileManager.default.removeItem(at: out) }

    let variants = CheckVariant.matrix(
      sizes: [
        ("compact", CGSize(width: 640, height: 560)),
        ("standard", CGSize(width: 960, height: 680)),
      ],
      textSizes: [.normal, .largest],
      themes: [.light, .dark]
    )

    let report = try MacCheckRunner.run(
      variants: variants,
      platform: .mac,
      outputDirectory: out
    ) { env in
      CheckDemoScreen(theme: env.theme, textSize: env.textSize, faults: [])
    }

    #expect(report.passed, "Expected 0 findings on clean screen, got: \(report.findings)")
    #expect(report.findings.isEmpty)
    #expect(report.shots.count == 8)
    #expect(!report.tabOrder.isEmpty)

    // Verify PNGs, accessibility trees, report.json and report.md were written.
    for shot in report.shots {
      let pngURL = out.appendingPathComponent(shot.screenshot)
      #expect(try hasPNGHeader(pngURL))
      if let a11y = shot.accessibilityTree {
        let tree = try String(contentsOf: out.appendingPathComponent(a11y), encoding: .utf8)
        #expect(tree.contains("demo.submit"))
      }
    }
    #expect(FileManager.default.fileExists(atPath: out.appendingPathComponent("report.json").path))
    let md = try String(contentsOf: out.appendingPathComponent("report.md"), encoding: .utf8)
    #expect(md.contains("PASS"))
  }

  @Test("Planted fault: unnamed control is caught")
  func catchesUnnamedControl() throws {
    let out = tempOutputDir("fault-unnamed")
    defer { try? FileManager.default.removeItem(at: out) }

    let report = try MacCheckRunner.run(
      variants: [CheckVariant(name: "single", size: CGSize(width: 720, height: 600), textSize: .normal, theme: .light)],
      outputDirectory: out
    ) { env in
      CheckDemoScreen(theme: env.theme, textSize: env.textSize, faults: [.unnamedControl])
    }

    #expect(!report.passed)
    #expect(report.findings.contains { $0.kind == .unnamedControl && $0.element == "demo.fault.unnamed" })
  }

  @Test("Planted fault: small target is caught under Mac 24pt and Phone 44pt rules")
  func catchesSmallTarget() throws {
    let outMac = tempOutputDir("fault-small-mac")
    let outPhone = tempOutputDir("fault-small-phone")
    let outPhoneClean = tempOutputDir("clean-phone-targets")
    defer {
      try? FileManager.default.removeItem(at: outMac)
      try? FileManager.default.removeItem(at: outPhone)
      try? FileManager.default.removeItem(at: outPhoneClean)
    }

    let variant = [CheckVariant(name: "single", size: CGSize(width: 720, height: 600), textSize: .normal, theme: .light)]

    // 16x16 button fails Mac 24pt rule.
    let macReport = try MacCheckRunner.run(
      variants: variant,
      platform: .mac,
      outputDirectory: outMac
    ) { env in
      CheckDemoScreen(theme: env.theme, textSize: env.textSize, faults: [.smallTarget])
    }
    #expect(!macReport.passed)
    #expect(macReport.findings.contains { $0.kind == .smallTarget && $0.element == "demo.fault.smallTarget" })

    // 28pt Mac buttons fail the 44pt Phone rule.
    let phoneFail = try MacCheckRunner.run(
      variants: variant,
      platform: .phone,
      outputDirectory: outPhone
    ) { env in
      CheckDemoScreen(theme: env.theme, textSize: env.textSize, faults: [], minimumTargetHeight: 28)
    }
    #expect(!phoneFail.passed)
    #expect(phoneFail.findings.contains { $0.kind == .smallTarget })

    // 44pt buttons pass the 44pt Phone rule.
    let phonePass = try MacCheckRunner.run(
      variants: variant,
      platform: .phone,
      outputDirectory: outPhoneClean
    ) { env in
      CheckDemoScreen(theme: env.theme, textSize: env.textSize, faults: [], minimumTargetHeight: 44)
    }
    #expect(phonePass.passed, "Expected 44pt controls to pass phone check, got: \(phonePass.findings)")
  }

  @Test("Planted fault: low text contrast is measured from pixels in both themes")
  func catchesLowContrastInBothThemes() throws {
    let out = tempOutputDir("fault-contrast")
    defer { try? FileManager.default.removeItem(at: out) }

    let variants = [
      CheckVariant(name: "light", size: CGSize(width: 720, height: 600), textSize: .normal, theme: .light),
      CheckVariant(name: "dark", size: CGSize(width: 720, height: 600), textSize: .normal, theme: .dark),
    ]

    let report = try MacCheckRunner.run(
      variants: variants,
      outputDirectory: out
    ) { env in
      CheckDemoScreen(theme: env.theme, textSize: env.textSize, faults: [.lowContrast])
    }

    #expect(!report.passed)
    let contrastHits = report.findings.filter {
      $0.kind == .lowContrast && $0.element == "demo.fault.lowContrast"
    }
    #expect(contrastHits.contains { $0.context == "light" })
    #expect(contrastHits.contains { $0.context == "dark" })
  }

  @Test("Planted fault: element outside window bounds is caught")
  func catchesOutsideWindow() throws {
    let out = tempOutputDir("fault-outside")
    defer { try? FileManager.default.removeItem(at: out) }

    let report = try MacCheckRunner.run(
      variants: [CheckVariant(name: "single", size: CGSize(width: 720, height: 600), textSize: .normal, theme: .light)],
      outputDirectory: out
    ) { env in
      CheckDemoScreen(theme: env.theme, textSize: env.textSize, faults: [.outsideWindow])
    }

    #expect(!report.passed)
    #expect(report.findings.contains {
      ($0.kind == .outsideWindow || $0.kind == .clipped) && $0.element == "demo.fault.outsideWindow"
    })
  }

  @Test("Planted fault: shortened text without full form is caught, while text with help passes")
  func catchesShortenedTextWithoutFullForm() throws {
    let out = tempOutputDir("fault-shortened")
    defer { try? FileManager.default.removeItem(at: out) }

    let report = try MacCheckRunner.run(
      variants: [CheckVariant(name: "single", size: CGSize(width: 720, height: 600), textSize: .normal, theme: .light)],
      outputDirectory: out
    ) { env in
      CheckDemoScreen(theme: env.theme, textSize: env.textSize, faults: [.shortenedText])
    }

    #expect(!report.passed)
    #expect(report.findings.contains {
      $0.kind == .shortenedText && $0.element == "demo.fault.shortenedText"
    })
    #expect(!report.findings.contains { $0.element == "demo.refWithFullForm" })
  }

  @Test("All five planted faults are found in one run")
  func catchesAllPlantedFaultsTogether() throws {
    let out = tempOutputDir("fault-all")
    defer { try? FileManager.default.removeItem(at: out) }

    let report = try MacCheckRunner.run(
      variants: [CheckVariant(name: "all", size: CGSize(width: 720, height: 700), textSize: .normal, theme: .light)],
      outputDirectory: out
    ) { env in
      CheckDemoScreen(theme: env.theme, textSize: env.textSize, faults: Set(DemoFault.allCases))
    }

    #expect(!report.passed)
    let kinds = Set(report.findings.map(\.kind))
    #expect(kinds.contains(.unnamedControl))
    #expect(kinds.contains(.smallTarget))
    #expect(kinds.contains(.lowContrast))
    #expect(kinds.contains(.shortenedText))
    #expect(kinds.contains(.outsideWindow) || kinds.contains(.clipped))
  }

  @Test("JSON step plan walks press, type, choose, expect, theme and text size")
  func stepWalkSucceedsAndDetectsExpectFailure() throws {
    let outOk = tempOutputDir("walk-ok")
    let outFail = tempOutputDir("walk-fail")
    defer {
      try? FileManager.default.removeItem(at: outOk)
      try? FileManager.default.removeItem(at: outFail)
    }

    let plan = CheckPlan(
      name: "demo-walk",
      initialTheme: "light",
      initialTextSize: "normal",
      steps: [
        CheckStep(action: "type", name: "enter-note", identifier: "demo.note", text: "Ship build 42"),
        CheckStep(action: "choose", name: "pick-high", identifier: "demo.priority", value: "High"),
        CheckStep(action: "press", name: "record", identifier: "demo.submit"),
        CheckStep(action: "expect", name: "see-status", text: "Recorded: High — Ship build 42"),
        CheckStep(action: "switchTheme", name: "dark-mode", theme: "dark"),
        CheckStep(action: "setTextSize", name: "largest-text", size: "largest"),
        CheckStep(action: "check", name: "audit-dark-largest"),
      ],
      end: "Release Checklist"
    )

    let okReport = try MacCheckRunner.run(
      variants: [],
      plan: plan,
      outputDirectory: outOk
    ) { env in
      CheckDemoScreen(theme: env.theme, textSize: env.textSize, faults: [])
    }

    #expect(okReport.passed, "Walk failed with findings: \(okReport.findings)")
    #expect(okReport.steps.count == 8) // launch + 7 steps
    for step in okReport.steps {
      #expect(step.passed)
      if let png = step.screenshot {
        #expect(try hasPNGHeader(outOk.appendingPathComponent(png)))
      }
    }

    let failingPlan = CheckPlan(
      name: "bad-expect",
      steps: [
        CheckStep(action: "expect", name: "missing-text", text: "Text That Does Not Exist", timeout: 0.2),
      ]
    )
    let failReport = try MacCheckRunner.run(
      variants: [],
      plan: failingPlan,
      outputDirectory: outFail
    ) { env in
      CheckDemoScreen(theme: env.theme, textSize: env.textSize, faults: [])
    }
    #expect(!failReport.passed)
    #expect(failReport.findings.contains { $0.kind == .stepFailed })
  }

  @Test("AppKit NSView works cleanly and catches planted faults and walks NSPopUpButton")
  func appKitViewCleanFaultsAndWalk() throws {
    let outClean = tempOutputDir("appkit-clean")
    let outFaults = tempOutputDir("appkit-faults")
    defer {
      try? FileManager.default.removeItem(at: outClean)
      try? FileManager.default.removeItem(at: outFaults)
    }

    let plan = CheckPlan(
      name: "appkit-walk",
      steps: [
        CheckStep(action: "type", name: "type-title", identifier: "ak.field", text: "Ready"),
        CheckStep(action: "choose", name: "choose-level", identifier: "ak.popup", value: "Urgent"),
        CheckStep(action: "press", name: "press-apply", identifier: "ak.apply"),
        CheckStep(action: "expect", name: "check-status", text: "Urgent: Ready"),
      ]
    )

    let cleanReport = try MacCheckRunner.runAppKit(
      variants: [CheckVariant(name: "appkit-light", size: CGSize(width: 520, height: 340), textSize: .normal, theme: .light)],
      plan: plan,
      outputDirectory: outClean
    ) { env in
      DemoAppKitView(env: env, faults: [])
    }

    #expect(cleanReport.passed, "Clean AppKit view had findings: \(cleanReport.findings)")
    let allAppKitStepsPassed = cleanReport.steps.allSatisfy(\.passed)
    #expect(allAppKitStepsPassed)
    #expect(!cleanReport.tabOrder.isEmpty)

    let faultReport = try MacCheckRunner.runAppKit(
      variants: [CheckVariant(name: "appkit-faults", size: CGSize(width: 520, height: 340), textSize: .normal, theme: .light)],
      outputDirectory: outFaults
    ) { env in
      DemoAppKitView(env: env, faults: Set(DemoFault.allCases))
    }

    #expect(!faultReport.passed)
    let kinds = Set(faultReport.findings.map(\.kind))
    #expect(kinds.contains(.unnamedControl))
    #expect(kinds.contains(.smallTarget))
    #expect(kinds.contains(.lowContrast))
    #expect(kinds.contains(.shortenedText))
    #expect(kinds.contains(.outsideWindow) || kinds.contains(.clipped))
  }
}

@MainActor
private final class DemoAppKitView: NSView {
  private let inputField = NSTextField(frame: NSRect(x: 20, y: 240, width: 240, height: 28))
  private let popup = NSPopUpButton(frame: NSRect(x: 20, y: 196, width: 160, height: 28), pullsDown: false)
  private let statusLabel = NSTextField(labelWithString: "Waiting")

  override var isFlipped: Bool { false }

  init(env: CheckEnvironment, faults: Set<DemoFault>) {
    super.init(frame: CGRect(origin: .zero, size: env.size))
    wantsLayer = true
    layer?.backgroundColor = NSColor(srgbRed: 0.96, green: 0.96, blue: 0.95, alpha: 1).cgColor

    let heading = NSTextField(labelWithString: "AppKit Panel")
    heading.font = NSFont.systemFont(ofSize: 16, weight: .semibold)
    heading.textColor = NSColor(srgbRed: 0.08, green: 0.09, blue: 0.11, alpha: 1)
    heading.frame = NSRect(x: 20, y: 290, width: 200, height: 24)
    heading.setAccessibilityIdentifier("ak.heading")
    addSubview(heading)

    inputField.placeholderAttributedString = NSAttributedString(
      string: "Summary",
      attributes: [
        .foregroundColor: NSColor(srgbRed: 0.28, green: 0.30, blue: 0.34, alpha: 1),
        .font: NSFont.systemFont(ofSize: 13),
      ]
    )
    inputField.setAccessibilityLabel("Summary")
    inputField.setAccessibilityIdentifier("ak.field")
    addSubview(inputField)

    popup.addItems(withTitles: ["Standard", "Urgent"])
    popup.setAccessibilityLabel("Level")
    popup.setAccessibilityIdentifier("ak.popup")
    addSubview(popup)

    let apply = NSButton(title: "Apply", target: self, action: #selector(handleApply))
    apply.frame = NSRect(x: 200, y: 196, width: 90, height: 28)
    apply.setAccessibilityIdentifier("ak.apply")
    addSubview(apply)

    statusLabel.font = NSFont.systemFont(ofSize: 14)
    statusLabel.textColor = NSColor(srgbRed: 0.08, green: 0.09, blue: 0.11, alpha: 1)
    statusLabel.frame = NSRect(x: 20, y: 150, width: 320, height: 22)
    statusLabel.setAccessibilityIdentifier("ak.status")
    addSubview(statusLabel)

    if faults.contains(.unnamedControl) {
      let unnamed = NSButton(title: "", target: nil, action: nil)
      unnamed.frame = NSRect(x: 20, y: 108, width: 32, height: 28)
      unnamed.setAccessibilityIdentifier("ak.fault.unnamed")
      addSubview(unnamed)
    }

    if faults.contains(.smallTarget) {
      let tiny = NSButton(title: "X", target: nil, action: nil)
      tiny.bezelStyle = .inline
      tiny.frame = NSRect(x: 70, y: 112, width: 16, height: 16)
      tiny.setAccessibilityLabel("Tiny")
      tiny.setAccessibilityIdentifier("ak.fault.small")
      addSubview(tiny)
    }

    if faults.contains(.lowContrast) {
      let faint = NSTextField(labelWithString: "Faint AppKit warning")
      faint.font = NSFont.systemFont(ofSize: 14)
      faint.textColor = NSColor(srgbRed: 0.86, green: 0.86, blue: 0.85, alpha: 1)
      faint.frame = NSRect(x: 20, y: 76, width: 220, height: 22)
      faint.setAccessibilityIdentifier("ak.fault.contrast")
      addSubview(faint)
    }

    if faults.contains(.shortenedText) {
      let truncated = NSTextField(labelWithString: "This single-line AppKit label is far too long for its narrow frame")
      truncated.font = NSFont.systemFont(ofSize: 14)
      truncated.textColor = NSColor(srgbRed: 0.08, green: 0.09, blue: 0.11, alpha: 1)
      truncated.maximumNumberOfLines = 1
      truncated.lineBreakMode = .byTruncatingTail
      truncated.frame = NSRect(x: 20, y: 44, width: 110, height: 20)
      truncated.setAccessibilityIdentifier("ak.fault.shortened")
      addSubview(truncated)
    }

    if faults.contains(.outsideWindow) {
      let outside = NSButton(title: "Outside", target: nil, action: nil)
      outside.frame = NSRect(x: 700, y: 44, width: 80, height: 28)
      outside.setAccessibilityIdentifier("ak.fault.outside")
      addSubview(outside)
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) is not supported")
  }

  @objc private func handleApply() {
    let level = popup.titleOfSelectedItem ?? "Standard"
    statusLabel.stringValue = "\(level): \(inputField.stringValue)"
  }
}
#endif
