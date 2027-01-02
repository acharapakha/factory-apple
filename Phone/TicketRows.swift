import FactoryBoard
import FactoryEntry
import FactoryModel
import FactoryTheme
import SwiftUI

/// One thing that waits for the owner. An item with several requests is one, and its page lists them.
enum Decision: Identifiable {
  case approval(ApprovalSummary, WorkItem?)
  case item(WorkItem)

  var id: PhoneRoute {
    switch self {
    case .approval(let request, _): .approval(request.id)
    case .item(let item): .item(item.id)
    }
  }

  var state: TicketState {
    switch self {
    case .approval(let request, _): request.critical.request
    case .item(let item): item.asks.map { TicketState($0, item.state.tone) } ?? item.state
    }
  }
  /// The ticket's own title, as on its page. Of several requests each has the one it was asked with.
  var title: OutsideTitle? {
    switch self {
    case .approval(let request, let item):
      if let item, item.approvals.count == 1 { item.outsideTitle } else { request.outsideTitle }
    case .item(let item): item.outsideTitle
    }
  }
  var since: Date? {
    switch self {
    case .approval(let request, _): request.askedAt
    case .item(let item): item.status.since
    }
  }
  var key: String? {
    switch self {
    case .approval(_, let item): item?.ticket.rawValue
    case .item(let item): item.ticket.rawValue
    }
  }
  var symbol: String {
    guard case .approval(let request, _) = self else { return "exclamationmark.circle" }
    return switch request.critical {
    case .critical: "exclamationmark.shield"
    case .unknown: "questionmark.circle"
    case .notCritical: "checkmark.circle"
    }
  }

  /// As many as `Board.needsYouCount` says: first the requests, the most urgent one on top.
  static func all(in board: Board) -> [Decision] {
    var seen = Set<ItemID>()
    let asked = board.approvals.compactMap { request -> Decision? in
      guard let item = board.item(request.item) else { return .approval(request, nil) }
      guard seen.insert(item.id).inserted else { return nil }
      return item.approvals.count == 1 ? .approval(request, item) : .item(item)
    }
    return asked + (board.needsYou + board.unknown).map(Decision.item)
  }
}

extension WorkItem {
  /// What the owner is asked for, where the board's word is only that somebody is needed.
  fileprivate var asks: String? {
    let facts = record.facts
    guard approvals.isEmpty, status.attention == .needsYou, !isStopped else { return nil }
    if facts.state == .known(.awaitingType) { return "Kind of work" }
    switch facts.tasks?.lazy.compactMap(\.phase).first(where: {
      [.known(.awaitingInput), .known(.awaitingApproval)].contains($0)
    }) {
    case .known(.awaitingInput): return "Agent question"
    case .known(.awaitingApproval): return "Agent permission"
    default: return facts.stage == "brief" ? "Choice of direction" : nil
    }
  }
}

struct DecisionList: View {
  @Environment(\.factoryTheme) private var theme
  let board: Board
  let isFresh: Bool

  var body: some View {
    VStack(spacing: 0) {
      let all = Decision.all(in: board)
      ForEach(all) { decision in
        if decision.id != all.first?.id { Rectangle().fill(theme.border).frame(height: FactoryMetrics.borderWidth) }
        DecisionRow(decision: decision, project: board.project, now: board.asOf, isFresh: isFresh)
      }
    }.modifier(Panel(isFresh: isFresh))
  }
}

/// The requests of one item.
struct RequestList: View {
  let item: WorkItem
  let now: Date
  let isFresh: Bool
  var body: some View {
    VStack(spacing: 0) {
      ForEach(item.approvals) { request in
        DecisionRow(decision: .approval(request, item), project: nil, now: now, isFresh: isFresh)
      }
    }.modifier(Panel(isFresh: isFresh))
  }
}

private struct DecisionRow: View {
  @Environment(\.factoryTheme) private var theme
  @Environment(\.dynamicTypeSize) private var dynamicTypeSize
  let decision: Decision
  let project: String?
  let now: Date
  let isFresh: Bool

  var body: some View {
    NavigationLink(value: decision.id) {
      HStack(spacing: FactorySpacing.sm) {
        HStack(alignment: .top, spacing: FactorySpacing.md) {
          if !dynamicTypeSize.isAccessibilitySize {
            Image(systemName: decision.symbol).font(.system(size: 18)).foregroundStyle(theme.text(tone))
              .frame(width: 36, height: 36)
              .background(theme.fill(tone), in: .rect(cornerRadius: FactoryRadius.element)).accessibilityHidden(true)
          }
          VStack(alignment: .leading, spacing: 2) {
            TwoEnds {
              word
            } last: {
              age
            }
            OutsideTitleView(
              decision.title, .bodyStrong, lines: NeedsYouSummary.titleLineLimit(for: dynamicTypeSize), showsSource: false)
            Text(verbatim: [project, decision.key].compactMap(\.self).joined(separator: " · "))
              .factoryFont(.caption).foregroundStyle(theme.textSecondary)
          }.frame(maxWidth: .infinity, alignment: .leading)
        }
        Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(theme.textSecondary)
          .accessibilityHidden(true)
      }
      .padding(FactorySpacing.md).contentShape(.rect)
    }.buttonStyle(.plain)
  }

  // An old answer doesn't say what is urgent now, nor how long it waits.
  private var tone: FactoryTone { isFresh ? decision.state.tone : .neutral }
  private var word: some View {
    Text(decision.state.word).factoryFont(.captionStrong).foregroundStyle(theme.text(tone))
  }
  @ViewBuilder private var age: some View {
    if let since = decision.since, isFresh {
      Text(Clock.age(of: since, at: now)).factoryFont(.caption).foregroundStyle(theme.textSecondary)
    }
  }
}

/// A piece of the factory's own work.
struct WorkCard: View {
  let item: WorkItem
  let board: ScreenState<Board>
  var note: String?

  var body: some View {
    let path = item.path
    NavigationLink(value: PhoneRoute.item(item.id)) {
      TicketCard(
        key: item.ticket.rawValue, state: item.state, title: item.outsideTitle, detail: item.status(in: board).now, note: note,
        stage: path?.here?.name, bar: item.bar(isFresh: board.isFresh), barText: path?.line(isFresh: board.isFresh) ?? "",
        isFresh: board.isFresh)
    }.buttonStyle(.plain)
  }
}

/// A ticket that only the tracker has.
struct QueueCard: View {
  let card: BoardCard
  let isFresh: Bool

  var body: some View {
    NavigationLink(value: PhoneRoute.ticket(card.id)) {
      TicketCard(
        key: card.id.rawValue, state: card.queueState ?? TicketState(card.stateWord, card.tone), title: card.outsideTitle,
        detail: card.shortReason, stage: card.priorityText, isFresh: isFresh)
    }.buttonStyle(.plain)
  }
}

private struct TicketCard: View {
  @Environment(\.factoryTheme) private var theme
  @Environment(\.dynamicTypeSize) private var dynamicTypeSize
  let key: String
  let state: TicketState
  let title: OutsideTitle?
  let detail: String
  var note: String?
  var stage: String?
  var bar: [FactoryProgressBar.Part]?
  var barText = ""
  let isFresh: Bool

  var body: some View {
    VStack(alignment: .leading, spacing: FactorySpacing.xs) {
      TwoEnds {
        name
      } last: {
        chip
      }
      OutsideTitleView(title, .bodyStrong, lines: NeedsYouSummary.titleLineLimit(for: dynamicTypeSize), showsSource: false)
      if !detail.isEmpty {
        Text(verbatim: detail).factoryFont(.caption).foregroundStyle(theme.textSecondary).multilineTextAlignment(.leading)
          .fixedSize(horizontal: false, vertical: true)
      }
      if let note { Text(note).factoryFont(.captionStrong).foregroundStyle(theme.text(.attention)) }
      if let stage { Text(stage).factoryFont(.caption).foregroundStyle(theme.textSecondary).padding(.top, FactorySpacing.xs) }
      if let bar { FactoryProgressBar(bar, label: barText).padding(.top, FactorySpacing.xs) }
    }
    .padding(.horizontal, 14).padding(.top, FactorySpacing.md).padding(.bottom, FactorySpacing.md)
    .frame(maxWidth: .infinity, alignment: .leading).modifier(Panel(isFresh: isFresh)).contentShape(.rect)
  }

  private var name: some View { Text(verbatim: key).factoryFont(.captionStrong).foregroundStyle(theme.text) }
  private var chip: some View { FactoryStateChip(state.word, tone: isFresh ? state.tone : .neutral) }
}

/// Two short texts at the ends of a line. In the largest text sizes they stand below each other. They stay the same two
/// texts then, so that VoiceOver keeps its place.
struct TwoEnds<First: View, Last: View>: View {
  @Environment(\.dynamicTypeSize) private var dynamicTypeSize
  @ViewBuilder let first: First
  @ViewBuilder let last: Last

  var body: some View {
    let isLarge = dynamicTypeSize.isAccessibilitySize
    let layout =
      isLarge
      ? AnyLayout(VStackLayout(alignment: .leading, spacing: FactorySpacing.xs))
      : AnyLayout(HStackLayout(spacing: FactorySpacing.sm))
    layout {
      first.layoutPriority(1)
      last.frame(maxWidth: isLarge ? nil : .infinity, alignment: .trailing)
    }
  }
}

/// The surface of a card and of a list. That of an old answer is paler.
struct Panel: ViewModifier {
  @Environment(\.factoryTheme) private var theme
  var isFresh = true
  func body(content: Content) -> some View {
    let shape = RoundedRectangle(cornerRadius: FactoryRadius.container, style: .continuous)
    content.background(isFresh ? theme.surface : theme.surfaceAlt, in: shape).clipShape(shape)
      .overlay(shape.strokeBorder(theme.border, lineWidth: FactoryMetrics.borderWidth))
  }
}

/// The title of a tab, with how many things are in it. It stands on the page, for the bar has no room for the number.
struct TabTitle: View {
  @Environment(\.factoryTheme) private var theme
  let title: String
  var count: String?
  init(_ title: String, count: String? = nil) { (self.title, self.count) = (title, count) }

  var body: some View {
    ViewThatFits(in: .horizontal) {
      HStack(spacing: FactorySpacing.sm) { words }
      VStack(alignment: .leading, spacing: FactorySpacing.xs) { words }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }
  @ViewBuilder private var words: some View {
    Text(title).factoryFont(.h1).foregroundStyle(theme.heading)
      .accessibilityLabel([title, count].compactMap(\.self).joined(separator: ", ")).accessibilityAddTraits(.isHeader)
    if let count { CountTag(count, isStrong: true).accessibilityHidden(true) }
  }
}

struct CountTag: View {
  @Environment(\.factoryTheme) private var theme
  let count: String
  var isStrong = false
  init(_ count: String, isStrong: Bool = false) { (self.count, self.isStrong) = (count, isStrong) }
  var body: some View {
    Text(count).factoryFont(isStrong ? .bodyStrong : .caption).foregroundStyle(isStrong ? theme.link : theme.textSecondary)
      .padding(.horizontal, 7).padding(.vertical, 1)
      .background(isStrong ? theme.accentMuted : theme.surfaceAlt, in: .rect(cornerRadius: FactoryRadius.inner))
  }
}

/// Stands in for a page that is on its way, in the shape of what comes.
struct LoadingRows: View {
  @Environment(\.factoryTheme) private var theme
  var body: some View {
    Text("Asking the factory…").factoryFont(.body).foregroundStyle(theme.textSecondary)
    VStack(spacing: 0) {
      ForEach(0..<3, id: \.self) { _ in
        VStack(alignment: .leading, spacing: FactorySpacing.sm) {
          line(0.45, 14); line(0.92, 18); line(0.64, 14)
        }.padding(FactorySpacing.lg)
      }
    }.modifier(Panel()).accessibilityHidden(true)
  }
  private func line(_ part: CGFloat, _ height: CGFloat) -> some View {
    RoundedRectangle(cornerRadius: FactoryRadius.inner).fill(theme.palette.progress.track.color).frame(height: height)
      .containerRelativeFrame(.horizontal, alignment: .leading) { width, _ in (width - 64) * part }
      .frame(maxWidth: .infinity, alignment: .leading)
  }
}

/// The mark of the product at the top of a tab.
struct FactoryMark: ToolbarContent {
  @Environment(\.factoryTheme) private var theme
  var body: some ToolbarContent {
    ToolbarItem(placement: .topBarLeading) {
      Canvas { context, size in
        context.scaleBy(x: size.width / 32, y: size.height / 32)
        for block in [
          CGRect(x: 2, y: 2, width: 8, height: 28), .init(x: 12, y: 2, width: 18, height: 8),
          .init(x: 12, y: 14, width: 12, height: 8),
        ] {
          context.fill(Path(roundedRect: block, cornerRadius: 2), with: .color(theme.link))
        }
      }.frame(width: 24, height: 24).accessibilityHidden(true)
    }.sharedBackgroundVisibility(.hidden)
  }
}
