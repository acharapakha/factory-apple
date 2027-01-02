import FactoryBoard
import FactoryModel
import FactoryTheme
import SwiftUI

struct NeedsYouSummary: Equatable {
  enum Kind: Equatable { case allClear, staleAllClear(asOf: Date), inboxUnknown, hasAttention(count: Int, staleAsOf: Date?) }
  let kind: Kind
  /// At the tab. An old answer has none.
  let badge: String?

  static func titleLineLimit(for size: DynamicTypeSize) -> Int? { size.isAccessibilitySize ? nil : 3 }

  static func from(_ state: ScreenState<Board>) -> NeedsYouSummary? {
    guard let board = state.value else { return nil }
    let count = board.needsYouCount
    if !board.knowsAllApprovals { return NeedsYouSummary(kind: .inboxUnknown, badge: state.isFresh ? "?" : nil) }
    if board.nobodyIsNeeded {
      if case .stale(_, let readAt, _) = state { return NeedsYouSummary(kind: .staleAllClear(asOf: readAt), badge: nil) }
      return NeedsYouSummary(kind: .allClear, badge: nil)
    }
    let staleAt: Date? = if case .stale(_, let readAt, _) = state { readAt } else { nil }
    return NeedsYouSummary(kind: .hasAttention(count: count, staleAsOf: staleAt), badge: state.isFresh ? "\(count)" : nil)
  }
}

struct NeedsYouScreen: View {
  @Environment(\.factoryTheme) private var theme
  let desk: FactoryDesk
  /// Leads to all tickets of the project.
  let showTickets: () -> Void
  private var board: ScreenController<Board> { desk.board }
  /// More than this is read in the list of all tickets.
  private static let most = 6

  var body: some View {
    PhoneScroll {
      let kind = NeedsYouSummary.from(board.state)?.kind
      TabTitle("Needs you", count: count(kind))
      switch board.state {
      case .loading: LoadingRows()
      case .failed(let problem):
        FactoryEmptyState(
          title: "No answer from the factory",
          message: [
            problem.text, board.silentSince.map { "No answer since \(Clock.short($0))." },
            "We do not know whether anything needs you.",
          ].compactMap(\.self).joined(separator: " "),
          tone: .danger
        ) {
          Button("Try again") { Task { await desk.refresh() } }.buttonStyle(PhoneButtonStyle(.primary))
        }
      case .fresh(let shown, _), .stale(let shown, _, _):
        StaleBanner(state: board.state, isAsking: board.isAsking) { await desk.refresh() }
        loadedContent(shown, kind)
      }
    }
    .refreshable { await desk.refresh() }
    .navigationTitle("Needs you").navigationBarTitleDisplayMode(.inline).toolbar(removing: .title)
    .toolbar { PhoneToolbarControls() }
  }

  private func count(_ kind: NeedsYouSummary.Kind?) -> String? {
    switch kind {
    case .inboxUnknown: "Unknown"
    case .hasAttention(let count, nil): "\(count)"
    default: nil
    }
  }

  @ViewBuilder
  private func loadedContent(_ shown: Board, _ kind: NeedsYouSummary.Kind?) -> some View {
    if kind == .inboxUnknown { InboxUnknownNote() }
    switch kind {
    case .allClear: calm("Nothing waiting", .success)
    case .staleAllClear(let asOf): calm("Nothing was waiting at \(Clock.short(asOf))", .neutral)
    default: if shown.needsYouCount > 0 { DecisionList(board: shown, isFresh: board.state.isFresh) }
    }
    let work = shown.underWay
    TwoEnds {
      workHeading(work.count)
    } last: {
      link(shown)
    }
    if work.isEmpty {
      Text(noWork(shown)).factoryFont(.body).foregroundStyle(theme.textSecondary)
    }
    ForEach(work.prefix(Self.most)) { WorkCard(item: $0, board: board.state) }
    if work.count > Self.most {
      Button("Show all \(work.count) in progress", action: showTickets).buttonStyle(PhoneButtonStyle(.secondary))
    }
  }

  /// Work whose state is unknown may be under way.
  private func noWork(_ shown: Board) -> String {
    if !shown.unknown.isEmpty { return "Active work is unknown." }
    if case .stale(_, let readAt, _) = board.state { return "No agent was at work at \(Clock.short(readAt))." }
    return "No agent is at work."
  }

  private func workHeading(_ count: Int) -> some View {
    HStack(spacing: FactorySpacing.sm) {
      Text("In progress").factoryFont(.h3).foregroundStyle(theme.heading)
        .accessibilityLabel("In progress, \(count)").accessibilityAddTraits(.isHeader)
      CountTag("\(count)").accessibilityHidden(true)
    }
  }

  private func link(_ shown: Board) -> some View {
    Button(action: showTickets) {
      HStack(spacing: 2) {
        Text(verbatim: "\(shown.project) tickets"); Image(systemName: "chevron.right").font(.caption2).accessibilityHidden(true)
      }.factoryFont(.captionStrong).foregroundStyle(theme.link).frame(minHeight: FactoryMetrics.controlMin).contentShape(.rect)
    }.buttonStyle(.plain)
  }

  private func calm(_ text: String, _ tone: FactoryTone) -> some View {
    Label(text, systemImage: "checkmark.circle").factoryFont(.bodyStrong).foregroundStyle(theme.text(tone))
  }
}

struct InboxUnknownNote: View {
  var body: some View {
    FactoryBanner(
      tone: .attention, title: "Approvals could not be read",
      message: "The factory returned work items, but not the full inbox. Requests may be waiting.")
  }
}
