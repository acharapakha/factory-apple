import Foundation

public enum ThemeMode: String, Codable, Sendable, CaseIterable {
  case light
  case dark

  public static func parse(_ raw: String) -> ThemeMode? {
    switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
    case "light", "paper":
      return .light
    case "dark", "solarizeddark", "solarized-dark":
      return .dark
    default:
      return nil
    }
  }
}

public enum TextSizePreset: String, Codable, Sendable, CaseIterable {
  case normal
  case large
  case largest

  /// Multiplier applied to point sizes when a view scales fonts explicitly.
  public var scaleFactor: Double {
    switch self {
    case .normal: return 1.0
    case .large: return 1.35
    case .largest: return 2.0
    }
  }

  public static func parse(_ raw: String) -> TextSizePreset? {
    switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
    case "normal", "default", "l", "medium":
      return .normal
    case "large", "xl", "xxl", "xxxl":
      return .large
    case "largest", "ax5", "accessibility5", "text200", "max":
      return .largest
    default:
      return nil
    }
  }
}

public enum PlatformTarget: String, Codable, Sendable {
  case mac
  case phone

  /// Minimum interactive target edge in points (24 pt on Mac, 44 pt on iPhone).
  public var minimumTargetPoints: Double {
    switch self {
    case .mac: return 24.0
    case .phone: return 44.0
    }
  }
}

public enum CheckAction: String, Codable, Sendable {
  case press
  case type
  case choose
  case expect
  case pressKey
  case tabTo
  case switchTheme
  case setTextSize
  case scroll
  case wait
  case check

  public static func parse(_ raw: String) -> CheckAction? {
    switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
    case "press", "tap", "click":
      return .press
    case "type", "typetext":
      return .type
    case "choose", "select", "pick":
      return .choose
    case "expect", "assert":
      return .expect
    case "presskey", "key":
      return .pressKey
    case "tabto":
      return .tabTo
    case "switchtheme", "theme":
      return .switchTheme
    case "settextsize", "textsize":
      return .setTextSize
    case "scroll":
      return .scroll
    case "wait":
      return .wait
    case "check", "audit":
      return .check
    default:
      return nil
    }
  }
}

public struct CheckStep: Codable, Sendable, Equatable {
  public var action: String
  public var name: String?
  public var identifier: String?
  public var label: String?
  public var index: Int?
  public var text: String?
  public var value: String?
  public var clear: Bool?
  public var key: String?
  public var modifiers: [String]?
  public var direction: String?
  public var theme: String?
  public var size: String?
  public var expect: String?
  public var absent: Bool?
  public var delay: Double?
  public var timeout: Double?

  public init(
    action: String,
    name: String? = nil,
    identifier: String? = nil,
    label: String? = nil,
    index: Int? = nil,
    text: String? = nil,
    value: String? = nil,
    clear: Bool? = nil,
    key: String? = nil,
    modifiers: [String]? = nil,
    direction: String? = nil,
    theme: String? = nil,
    size: String? = nil,
    expect: String? = nil,
    absent: Bool? = nil,
    delay: Double? = nil,
    timeout: Double? = nil
  ) {
    self.action = action
    self.name = name
    self.identifier = identifier
    self.label = label
    self.index = index
    self.text = text
    self.value = value
    self.clear = clear
    self.key = key
    self.modifiers = modifiers
    self.direction = direction
    self.theme = theme
    self.size = size
    self.expect = expect
    self.absent = absent
    self.delay = delay
    self.timeout = timeout
  }

  public var resolvedAction: CheckAction? {
    CheckAction.parse(action)
  }

  public var defaultStepName: String {
    if let name, !name.isEmpty { return name }
    let detail = identifier ?? label ?? value ?? expect ?? text ?? theme ?? size ?? key ?? direction ?? "step"
    return "\(action)-\(detail)"
  }
}

public struct CheckPlan: Codable, Sendable, Equatable {
  public var name: String?
  public var scenario: String?
  public var initialTheme: String?
  public var initialTextSize: String?
  public var steps: [CheckStep]
  public var end: String?

  public init(
    name: String? = nil,
    scenario: String? = nil,
    initialTheme: String? = nil,
    initialTextSize: String? = nil,
    steps: [CheckStep],
    end: String? = nil
  ) {
    self.name = name
    self.scenario = scenario
    self.initialTheme = initialTheme
    self.initialTextSize = initialTextSize
    self.steps = steps
    self.end = end
  }

  public init(from decoder: Decoder) throws {
    if let bareSteps = try? decoder.singleValueContainer().decode([CheckStep].self) {
      self.name = nil
      self.scenario = nil
      self.initialTheme = nil
      self.initialTextSize = nil
      self.steps = bareSteps
      self.end = nil
      return
    }
    let container = try decoder.container(keyedBy: CodingKeys.self)
    self.name = try container.decodeIfPresent(String.self, forKey: .name)
    self.scenario = try container.decodeIfPresent(String.self, forKey: .scenario)
    self.initialTheme = try container.decodeIfPresent(String.self, forKey: .initialTheme)
    self.initialTextSize = try container.decodeIfPresent(String.self, forKey: .initialTextSize)
    self.steps = try container.decode([CheckStep].self, forKey: .steps)
    self.end = try container.decodeIfPresent(String.self, forKey: .end)
  }

  public static func load(from url: URL) throws -> CheckPlan {
    let data = try Data(contentsOf: url)
    return try JSONDecoder().decode(CheckPlan.self, from: data)
  }
}
