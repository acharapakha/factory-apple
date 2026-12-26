import CoreGraphics
import FactoryCheckCore
import Foundation

public struct CheckEnvironment: Sendable, Equatable {
  public var theme: ThemeMode
  public var textSize: TextSizePreset
  public var size: CGSize
  public var platform: PlatformTarget

  public init(
    theme: ThemeMode = .light,
    textSize: TextSizePreset = .normal,
    size: CGSize = CGSize(width: 840, height: 600),
    platform: PlatformTarget = .mac
  ) {
    self.theme = theme
    self.textSize = textSize
    self.size = size
    self.platform = platform
  }
}

public struct CheckVariant: Sendable, Equatable {
  public var name: String
  public var size: CGSize
  public var textSize: TextSizePreset
  public var theme: ThemeMode

  public init(name: String, size: CGSize, textSize: TextSizePreset, theme: ThemeMode) {
    self.name = name
    self.size = size
    self.textSize = textSize
    self.theme = theme
  }

  public static func matrix(
    sizes: [(String, CGSize)] = [
      ("compact", CGSize(width: 640, height: 520)),
      ("standard", CGSize(width: 960, height: 680)),
    ],
    textSizes: [TextSizePreset] = [.normal, .largest],
    themes: [ThemeMode] = ThemeMode.allCases
  ) -> [CheckVariant] {
    var result: [CheckVariant] = []
    for (sizeName, size) in sizes {
      for textSize in textSizes {
        for theme in themes {
          result.append(
            CheckVariant(
              name: "\(sizeName)-\(textSize.rawValue)-\(theme.rawValue)",
              size: size,
              textSize: textSize,
              theme: theme
            )
          )
        }
      }
    }
    return result
  }
}

public enum CheckError: Error, LocalizedError {
  case missingElement(String)
  case disabledElement(String)
  case actionFailed(String)
  case renderFailed(String)
  case invalidStep(String)
  case expectationFailed(String)

  public var errorDescription: String? {
    switch self {
    case .missingElement(let msg): return msg
    case .disabledElement(let msg): return msg
    case .actionFailed(let msg): return msg
    case .renderFailed(let msg): return msg
    case .invalidStep(let msg): return msg
    case .expectationFailed(let msg): return msg
    }
  }
}
