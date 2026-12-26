import Foundation

public enum CheckKind: String, Codable, Sendable, CaseIterable {
  case unnamedControl = "unnamed-control"
  case smallTarget = "small-target"
  case lowContrast = "low-contrast"
  case outsideWindow = "outside-window"
  case clipped = "clipped"
  case shortenedText = "shortened-text"
  case stepFailed = "step-failed"
  case auditIssue = "audit-issue"
}

public struct Finding: Codable, Sendable, Hashable {
  public var kind: CheckKind
  public var context: String
  public var element: String
  public var message: String
  public var measured: String?
  public var expected: String?
  public var screenshot: String?

  public init(
    kind: CheckKind,
    context: String,
    element: String,
    message: String,
    measured: String? = nil,
    expected: String? = nil,
    screenshot: String? = nil
  ) {
    self.kind = kind
    self.context = context
    self.element = element
    self.message = message
    self.measured = measured
    self.expected = expected
    self.screenshot = screenshot
  }
}

public struct StepOutcome: Codable, Sendable, Equatable {
  public var index: Int
  public var name: String
  public var action: String
  public var passed: Bool
  public var note: String?
  public var screenshot: String?
  public var accessibilityTree: String?

  public init(
    index: Int,
    name: String,
    action: String,
    passed: Bool,
    note: String? = nil,
    screenshot: String? = nil,
    accessibilityTree: String? = nil
  ) {
    self.index = index
    self.name = name
    self.action = action
    self.passed = passed
    self.note = note
    self.screenshot = screenshot
    self.accessibilityTree = accessibilityTree
  }
}

public struct MatrixShot: Codable, Sendable, Equatable {
  public var name: String
  public var theme: ThemeMode
  public var textSize: TextSizePreset
  public var width: Int
  public var height: Int
  public var screenshot: String
  public var accessibilityTree: String?
  public var findingCount: Int

  public init(
    name: String,
    theme: ThemeMode,
    textSize: TextSizePreset,
    width: Int,
    height: Int,
    screenshot: String,
    accessibilityTree: String? = nil,
    findingCount: Int = 0
  ) {
    self.name = name
    self.theme = theme
    self.textSize = textSize
    self.width = width
    self.height = height
    self.screenshot = screenshot
    self.accessibilityTree = accessibilityTree
    self.findingCount = findingCount
  }
}

public struct CheckReport: Codable, Sendable, Equatable {
  public var platform: PlatformTarget
  public var passed: Bool
  public var findings: [Finding]
  public var shots: [MatrixShot]
  public var steps: [StepOutcome]
  public var tabOrder: [String]

  public init(
    platform: PlatformTarget,
    findings: [Finding] = [],
    shots: [MatrixShot] = [],
    steps: [StepOutcome] = [],
    tabOrder: [String] = []
  ) {
    self.platform = platform
    self.findings = findings
    self.shots = shots
    self.steps = steps
    self.tabOrder = tabOrder
    self.passed = findings.isEmpty && steps.allSatisfy(\.passed)
  }

  public static func merge(_ reports: [CheckReport], platform: PlatformTarget) -> CheckReport {
    CheckReport(
      platform: platform,
      findings: reports.flatMap(\.findings),
      shots: reports.flatMap(\.shots),
      steps: reports.flatMap(\.steps),
      tabOrder: reports.first(where: { !$0.tabOrder.isEmpty })?.tabOrder ?? []
    )
  }
}

public enum ReportWriter {
  public static func sanitizeSlug(_ raw: String) -> String {
    let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))
    let mapped = raw.unicodeScalars.map { allowed.contains($0) ? Character($0) : "-" }
    var collapsed = String(mapped)
    while collapsed.contains("--") {
      collapsed = collapsed.replacingOccurrences(of: "--", with: "-")
    }
    let trimmed = collapsed.trimmingCharacters(in: CharacterSet(charactersIn: "-"))
    let capped = String(trimmed.prefix(48))
    return capped.isEmpty ? "item" : capped
  }

  public static func renderMarkdown(_ report: CheckReport) -> String {
    var lines: [String] = []
    let status = report.passed ? "PASS" : "FAIL"
    lines.append("# Screen Check Report (\(report.platform.rawValue)): \(status)")
    lines.append("")
    lines.append(
      "- Shots: \(report.shots.count) | Steps: \(report.steps.count) | Findings: \(report.findings.count)"
    )

    if !report.tabOrder.isEmpty {
      lines.append("- Tab order (\(report.tabOrder.count)): `\(report.tabOrder.joined(separator: " -> "))`")
    }

    if !report.findings.isEmpty {
      lines.append("")
      lines.append("## Findings")
      lines.append("")
      for finding in report.findings {
        var detail = "- **\(finding.kind.rawValue)** [\(finding.context)] `\(finding.element)`: \(finding.message)"
        if let measured = finding.measured, let expected = finding.expected {
          detail += " (got \(measured), need \(expected))"
        }
        if let shot = finding.screenshot {
          detail += " — `\(shot)`"
        }
        lines.append(detail)
      }
    }

    if !report.steps.isEmpty {
      lines.append("")
      lines.append("## Steps")
      lines.append("")
      for step in report.steps {
        let mark = step.passed ? "ok" : "FAIL"
        var entry = "- \(String(format: "%02d", step.index)) [\(mark)] \(step.name) (`\(step.action)`)"
        if let note = step.note, !note.isEmpty {
          entry += " — \(note)"
        }
        if let shot = step.screenshot {
          entry += " (`\(shot)`)"
        }
        lines.append(entry)
      }
    }

    lines.append("")
    return lines.joined(separator: "\n")
  }

  public static func write(_ report: CheckReport, to directory: URL) throws {
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    let jsonData = try encoder.encode(report)
    try jsonData.write(to: directory.appendingPathComponent("report.json"), options: .atomic)

    let markdown = renderMarkdown(report)
    try markdown.write(
      to: directory.appendingPathComponent("report.md"),
      atomically: true,
      encoding: .utf8
    )
  }
}
