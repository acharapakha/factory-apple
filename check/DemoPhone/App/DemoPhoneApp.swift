import FactoryCheckDemo
import SwiftUI

@main
struct DemoPhoneApp: App {
  private let theme: DemoTheme
  private let textSize: DemoTextSize
  private let faults: Set<DemoFault>

  init() {
    let args = ProcessInfo.processInfo.arguments
    func arg(_ flag: String) -> String? { args.firstIndex(of: flag).flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil } }
    theme = arg("-DEMO_THEME").flatMap(DemoTheme.init(rawValue:)) ?? .light
    textSize = arg("-DEMO_TEXT_SIZE").flatMap(DemoTextSize.init(rawValue:)) ?? .normal
    do { faults = try arg("-DEMO_FAULTS").map(DemoFault.parseStrict) ?? [] }
    catch { fatalError("Invalid -DEMO_FAULTS: \(error.localizedDescription)") }
  }

  var body: some Scene {
    WindowGroup {
      CheckDemoScreen(theme: theme, textSize: textSize, faults: faults)
        .preferredColorScheme(theme == .dark ? .dark : .light)
    }
  }
}
