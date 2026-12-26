import FactoryCheckCore
import FactoryCheckDemo
import SwiftUI

@MainActor
@Observable
final class DemoAppState {
  var theme: ThemeMode
  var textSize: TextSizePreset
  let faults: Set<DemoFault>
  private let controlURL: URL?
  private var lastSeq: Int = 0
  private var timer: Timer?

  init() {
    let launch = CheckLaunchState.fromProcessInfo()
    self.theme = launch.theme
    self.textSize = launch.textSize
    self.faults = DemoFault.parseList(launch.faults.joined(separator: ","))
    self.controlURL = launch.controlFilePath.map { URL(fileURLWithPath: $0) }
    startControlPolling()
  }

  private func startControlPolling() {
    guard let controlURL else { return }
    timer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
      MainActor.assumeIsolated {
        self?.pollControlFile(at: controlURL)
      }
    }
  }

  private func pollControlFile(at url: URL) {
    guard let data = try? Data(contentsOf: url),
          let update = try? JSONDecoder().decode(CheckControlUpdate.self, from: data),
          update.seq > lastSeq else {
      return
    }
    lastSeq = update.seq
    if let rawTheme = update.theme, let parsed = ThemeMode.parse(rawTheme) {
      theme = parsed
    }
    if let rawSize = update.textSize, let parsed = TextSizePreset.parse(rawSize) {
      textSize = parsed
    }
    let ackURL = URL(fileURLWithPath: url.path + ".ack")
    try? "\(update.seq)".write(to: ackURL, atomically: true, encoding: .utf8)
  }
}

@main
struct DemoPhoneApp: App {
  @State private var state = DemoAppState()

  var body: some Scene {
    WindowGroup {
      CheckDemoScreen(
        theme: state.theme,
        textSize: state.textSize,
        faults: state.faults
      )
      .preferredColorScheme(state.theme == .dark ? .dark : .light)
    }
  }
}
