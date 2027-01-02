import FactoryEntry
import FactoryModel
import FactoryTheme
import SwiftUI

/// Whether what is shown is how things are now, in the web board's words. It leads to the page that explains it.
struct ConnectionButton: View {
  @Environment(\.factoryTheme) private var theme
  let desk: FactoryDesk
  @Environment(PhoneNavigation.self) private var navigation: PhoneNavigation?

  /// Loading says nothing yet.
  static func word(_ state: ScreenState<Board>) -> String? {
    switch state {
    case .loading: nil
    case .fresh: "Live"
    case .stale(_, let readAt, _): "As of \(Clock.short(readAt))"
    case .failed(.offline), .failed(.noAnswer): "Offline"
    case .failed(.gone): "Project unavailable"
    case .failed: "Unavailable"
    }
  }

  var body: some View {
    let state = desk.board.state, word = Self.word(state) ?? "Connecting"
    Button {
      navigation?.showsConnection = true
    } label: {
      HStack(spacing: FactorySpacing.sm) {
        Circle().fill(theme.mark(state.isFresh ? .success : .attention)).frame(width: 7, height: 7)
        Text(word).factoryFont(.captionStrong).foregroundStyle(theme.text)
      }
    }
    .accessibilityLabel("Connection, \(word)")
  }
}

struct ConnectionSheet: View {
  @Environment(\.factoryTheme) private var theme
  @Environment(\.dismiss) private var dismiss
  let desk: FactoryDesk
  /// Only what was asked for here. The app also asks by itself every few seconds.
  @State private var isRefreshing = false

  var body: some View {
    let state = desk.board.state
    NavigationStack {
      PhoneScroll {
        FactoryBanner(tone: state.isFresh ? .success : .attention, title: title(state), message: message(state))
        Text("You can only send something while the factory answers. Nothing waits on this phone to be sent later.")
          .factoryFont(.body).foregroundStyle(theme.text)
        Text("This phone keeps no work of the factory. What is shown is cleared when the app goes to the background.")
          .factoryFont(.body).foregroundStyle(theme.text)
        Button(isRefreshing ? "Checking…" : state.isFresh ? "Refresh work" : "Try again") {
          Task {
            isRefreshing = true; await desk.refresh(); isRefreshing = false
          }
        }.buttonStyle(PhoneButtonStyle(.primary)).disabled(isRefreshing)
        SignOutButton().buttonStyle(PhoneButtonStyle(.secondary))
      }
      .navigationTitle("Connection").navigationBarTitleDisplayMode(.inline)
      .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close", systemImage: "xmark") { dismiss() } } }
    }
  }

  private func title(_ state: ScreenState<Board>) -> String {
    switch state {
    case .loading: "Connecting"
    case .fresh: "Live"
    case .stale: "No new answer"
    case .failed(.offline), .failed(.noAnswer): "No answer from the factory"
    case .failed(.gone): "Project unavailable"
    case .failed: "Work can't be shown"
    }
  }
  private func message(_ state: ScreenState<Board>) -> String {
    switch state {
    case .loading: "Asking the factory…"
    case .fresh(_, let at): "Last answer at \(Clock.short(at))."
    case .stale(_, let at, let problem):
      ["Last answer at \(Clock.short(at)). The work may be different now.", problem?.text].compactMap(\.self).joined(
        separator: " ")
    case .failed(let problem): problem.text
    }
  }
}
