import Foundation

/// How a screen is shown while it is checked. What a theme or a text size means is up to the screen.
public enum CheckTheme: String, CaseIterable, Sendable { case light, dark }
public enum CheckTextSize: String, CaseIterable, Sendable { case normal, largest }

/// What somebody does on a screen, named by accessibility identifiers.
public enum CheckStep: Sendable, Equatable {
  case type(id: String, text: String)
  case choose(container: String, option: String)
  case press(id: String)
  case expectText(id: String, text: String)
}
