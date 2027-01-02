import CoreText
import Foundation

/// Inter, the font of the web board, made from the same file. Its licence lies beside it.
enum PhoneFont {
  /// Once at the start of the app. If it fails, the system's font is shown in the same sizes.
  static func register() {
    guard let file = Bundle.main.url(forResource: "Inter", withExtension: "ttf") else { return }
    CTFontManagerRegisterFontsForURL(file as CFURL, .process, nil)
  }
}
