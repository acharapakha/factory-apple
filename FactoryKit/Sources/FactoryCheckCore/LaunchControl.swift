import Foundation

/// Shared launch arguments and control-file protocol used between an app under test
/// and the XCUITest driver so a run can change theme and text size without relaunching.
public enum CheckLaunchKeys {
  public static let themeArgument = "-FACTORY_CHECK_THEME"
  public static let textSizeArgument = "-FACTORY_CHECK_TEXT_SIZE"
  public static let scenarioArgument = "-FACTORY_CHECK_SCENARIO"
  public static let faultsArgument = "-FACTORY_CHECK_FAULTS"
  public static let controlFileEnvironment = "FACTORY_CHECK_CONTROL_FILE"
  public static let stepsFileEnvironment = "FACTORY_CHECK_STEPS_FILE"
  public static let outputDirEnvironment = "FACTORY_CHECK_OUTPUT_DIR"
  public static let auditModeEnvironment = "FACTORY_CHECK_AUDIT"
  public static let faultsEnvironment = "FACTORY_CHECK_FAULTS"
}

public struct CheckControlUpdate: Codable, Sendable, Equatable {
  public var seq: Int
  public var theme: String?
  public var textSize: String?

  public init(seq: Int, theme: String? = nil, textSize: String? = nil) {
    self.seq = seq
    self.theme = theme
    self.textSize = textSize
  }
}

public struct CheckLaunchState: Sendable, Equatable {
  public var theme: ThemeMode
  public var textSize: TextSizePreset
  public var scenario: String?
  public var faults: [String]
  public var controlFilePath: String?

  public init(
    theme: ThemeMode = .light,
    textSize: TextSizePreset = .normal,
    scenario: String? = nil,
    faults: [String] = [],
    controlFilePath: String? = nil
  ) {
    self.theme = theme
    self.textSize = textSize
    self.scenario = scenario
    self.faults = faults
    self.controlFilePath = controlFilePath
  }

  public static func fromProcessInfo(_ info: ProcessInfo = .processInfo) -> CheckLaunchState {
    let args = info.arguments
    func argumentValue(_ flag: String) -> String? {
      guard let idx = args.firstIndex(of: flag), idx + 1 < args.count else { return nil }
      return args[idx + 1]
    }
    let theme = argumentValue(CheckLaunchKeys.themeArgument).flatMap(ThemeMode.parse) ?? .light
    let textSize = argumentValue(CheckLaunchKeys.textSizeArgument).flatMap(TextSizePreset.parse) ?? .normal
    let scenario = argumentValue(CheckLaunchKeys.scenarioArgument)
    let rawFaults = argumentValue(CheckLaunchKeys.faultsArgument) ?? ""
    let faults = rawFaults
      .split(separator: ",")
      .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
      .filter { !$0.isEmpty }
    let controlPath = info.environment[CheckLaunchKeys.controlFileEnvironment]
    return CheckLaunchState(
      theme: theme,
      textSize: textSize,
      scenario: scenario,
      faults: faults,
      controlFilePath: controlPath
    )
  }
}
