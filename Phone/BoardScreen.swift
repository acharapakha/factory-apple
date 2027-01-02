import FactoryBoard
import FactoryEntry
import FactoryModel
import FactoryTheme
import SwiftUI

/// The groups of a project's tickets, with the names that the web board has for them.
enum TicketLane: String, CaseIterable, Identifiable {
  case inProgress = "In progress", needsYou = "Needs you", queue = "Queue", delivered = "Delivered", ended = "Ended"
  var id: Self { self }
}

struct BoardScreen: View {
  @Environment(\.factoryTheme) private var theme
  let desk: FactoryDesk
  @State private var model = BoardModel()
  @Binding var lane: TicketLane
  @State private var choosesLane = false
  private var queue: ScreenController<TicketQueue> { desk.queue }
  private var board: ScreenController<Board> { desk.board }

  var body: some View {
    let boardState = board.state, queueState = queue.state
    TimelineView(.periodic(from: .now, by: 5)) { time in
      PhoneScroll {
        TabTitle("Tickets")
        switch model.projection.phase {
        case .loading: LoadingRows()
        case .failed(let message):
          FactoryEmptyState(title: "No answer", message: message, tone: .danger) {
            Button("Try again") { Task { await refresh() } }.buttonStyle(PhoneButtonStyle(.primary))
          }
        default: tickets(model.projection)
        }
      }
      .task(id: BoardModel.key(board: boardState, queue: queueState, now: time.date)) {
        await model.update(board: boardState, queue: queueState, now: time.date)
      }
    }
    .onChange(of: BoardProjection.accessRefusal(board: boardState, queue: queueState), initial: true) {
      model.clearOnAccessRefusal(board: boardState, queue: queueState)
    }
    .refreshable { await refresh() }
    .navigationTitle("Tickets").navigationBarTitleDisplayMode(.inline).toolbar(removing: .title)
    .toolbar { PhoneToolbarControls(showsProjects: false) }
    .sheet(isPresented: $choosesLane) {
      LaneSheet(lanes: lanes.map { ($0, count($0)) }, lane: $lane).presentationBackground(theme.background)
    }
  }

  private func refresh() async { async let q: Void = queue.refresh(); async let b: Void = board.refresh(); _ = await (q, b) }

  @ViewBuilder private func tickets(_ projection: BoardProjection) -> some View {
    if let project = projection.projectName {
      ProjectsLink { leadsOn in
        HStack(spacing: FactorySpacing.sm) {
          Image(systemName: "shippingbox").foregroundStyle(theme.textSecondary).accessibilityHidden(true)
          Text(verbatim: project).factoryFont(.h3).foregroundStyle(theme.heading)
          Spacer(minLength: 0)
          if leadsOn {
            Image(systemName: "chevron.down").font(.footnote.weight(.semibold)).foregroundStyle(theme.textSecondary)
              .accessibilityHidden(true)
          }
        }
        .padding(.horizontal, 14).padding(.vertical, FactorySpacing.sm).frame(minHeight: 52).modifier(Panel())
      }
    }
    ForEach(projection.notices) { FactoryBanner(tone: $0.tone, title: $0.title, message: $0.message) }
    Button {
      choosesLane = true
    } label: {
      HStack(spacing: FactorySpacing.sm) {
        Text(lane.rawValue).factoryFont(.h3).foregroundStyle(theme.heading)
        CountTag(count(lane))
        Image(systemName: "chevron.down").font(.footnote.weight(.semibold)).foregroundStyle(theme.textSecondary)
      }.frame(minHeight: FactoryMetrics.controlMin).contentShape(.rect)
    }
    .buttonStyle(.plain).accessibilityElement(children: .ignore)
    .accessibilityLabel("Choose lane, \(lane.rawValue), \(count(lane))").accessibilityAddTraits(.isButton)
    LazyVStack(alignment: .leading, spacing: FactorySpacing.md) { rows(projection) }
  }

  @ViewBuilder private func rows(_ projection: BoardProjection) -> some View {
    let shown = board.state.value
    switch lane {
    case .needsYou:
      if let shown, shown.needsYouCount > 0 {
        DecisionList(board: shown, isFresh: board.state.isFresh)
      } else if shown?.knowsAllApprovals == true {
        empty(isKnown: board.state.isFresh)
      }
    case .inProgress:
      let cards = projection.columns[BoardColumn.inProgress.rawValue]
      ForEach(cards) { card in
        if case .work(let id, _, _) = card.kind, let item = shown?.item(id) {
          WorkCard(item: item, board: board.state, note: card.ticketNote)
        } else if case .trackerInProgress = card.kind {
          QueueCard(card: card, isFresh: projection.isCurrent)
        }
      }
      if cards.isEmpty {
        empty(isKnown: projection.phase == .noTracker ? board.state.isFresh : projection.isCurrent && projection.isComplete)
      }
    case .queue:
      if let hold = projection.startHold {
        Text(verbatim: "No ready ticket can be started now. \(hold)").factoryFont(.caption).foregroundStyle(theme.textSecondary)
      }
      let cards = queued(projection)
      ForEach(cards) { QueueCard(card: $0, isFresh: projection.isCurrent) }
      if cards.isEmpty {
        if projection.phase == .noTracker {
          FactoryCard {
            Text("No ticket tracker").factoryFont(.bodyStrong)
            Text("This project has no ticket tracker that the factory can read.").factoryFont(.caption)
          }
        } else {
          empty(isKnown: projection.isCurrent && projection.isComplete)
        }
      }
      if projection.backlogCount > 0 || !projection.isBacklogComplete {
        Text("Not marked as to do (backlog and triage): \(projection.backlogText).").factoryFont(.caption)
          .foregroundStyle(theme.textSecondary)
      }
    case .delivered, .ended:
      let items = ended(lane)
      ForEach(items) { WorkCard(item: $0, board: board.state) }
      if items.isEmpty { empty(isKnown: board.state.isFresh) }
      if shown?.hasOlder == true {
        Text("Older items exist on the factory and are not shown here.").factoryFont(.caption).foregroundStyle(
          theme.textSecondary)
      }
    }
  }

  /// That there is none is only said of a whole answer that is not old.
  private func empty(isKnown: Bool) -> some View {
    FactoryCard {
      VStack(alignment: .leading, spacing: FactorySpacing.xs) {
        Text(isKnown ? "No tickets here" : "No tickets loaded").factoryFont(.bodyStrong).foregroundStyle(theme.heading)
        Text("Choose another lane or project.").factoryFont(.caption).foregroundStyle(theme.textSecondary)
      }
    }
  }

  private func queued(_ projection: BoardProjection) -> [BoardCard] {
    [.ready, .waiting, .later].flatMap { (column: BoardColumn) in projection.columns[column.rawValue] }
  }
  private func ended(_ lane: TicketLane) -> [WorkItem] {
    (board.state.value?.ended ?? []).filter { ($0.status.attention == .delivered) == (lane == .delivered) }
  }
  /// The last one only when there is something in it.
  private var lanes: [TicketLane] { TicketLane.allCases.filter { $0 != .ended || lane == .ended || !ended(.ended).isEmpty } }

  private func count(_ lane: TicketLane) -> String {
    let projection = model.projection, shown = board.state.value
    switch lane {
    case .inProgress: return projection.countText(for: .inProgress).capitalized
    case .needsYou: return shown.map { $0.knowsAllApprovals ? "\($0.needsYouCount)" : "Unknown" } ?? "Unknown"
    case .queue:
      if projection.phase != .noTracker, queue.state.value?.answer == nil { return "Unknown" }
      return "\(queued(projection).count)\(projection.isComplete ? "" : "+")"
    case .delivered, .ended: return shown.map { "\(ended(lane).count)\($0.hasOlder ? "+" : "")" } ?? "Unknown"
    }
  }
}

private struct LaneSheet: View {
  @Environment(\.factoryTheme) private var theme
  @Environment(\.dismiss) private var dismiss
  let lanes: [(lane: TicketLane, count: String)]
  @Binding var lane: TicketLane

  var body: some View {
    NavigationStack {
      PhoneScroll {
        VStack(spacing: 0) {
          ForEach(lanes, id: \.lane) { option in
            Button {
              lane = option.lane; dismiss()
            } label: {
              HStack(spacing: FactorySpacing.sm) {
                Text(option.lane.rawValue).factoryFont(.bodyStrong).foregroundStyle(theme.heading)
                Spacer(minLength: 0)
                Text(option.count).factoryFont(.caption).foregroundStyle(theme.textSecondary)
                Image(systemName: "checkmark").foregroundStyle(theme.link).opacity(option.lane == lane ? 1 : 0)
                  .accessibilityHidden(true)
              }.padding(.horizontal, 14).frame(minHeight: 48).contentShape(.rect)
            }.buttonStyle(.plain).accessibilityAddTraits(option.lane == lane ? .isSelected : [])
          }
        }.modifier(Panel())
      }
      .navigationTitle("Ticket lane").navigationBarTitleDisplayMode(.inline)
      .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close", systemImage: "xmark") { dismiss() } } }
    }.presentationDetents([.medium, .large])
  }
}

struct TicketDetailView: View {
  @Environment(\.factoryTheme) private var theme
  @Environment(\.scenePhase) private var phase
  let ticketKey: TicketKey
  let desk: FactoryDesk
  let command: CommandController
  /// The board of all tickets, because a circle shows only there.
  @State private var model = BoardModel()
  private var board: ScreenController<Board> { desk.board }
  private var queue: ScreenController<TicketQueue> { desk.queue }

  var body: some View {
    let ticket = desk.ticket(ticketKey)
    let startedItem = board.state.value?.openWork.first { $0.ticket == ticketKey }
    PhoneScroll {
      StaleBanner(state: queue.state, isAsking: queue.isAsking) { await queue.refresh() }
      if queue.state.isFresh {
        StaleBanner(state: board.state, isAsking: board.isAsking) { await desk.refresh() }
        // The factory can answer at once with what the tracker said a while ago.
        ForEach(model.projection.notices.filter { ["tracker-failure", "answer-old"].contains($0.id) }) {
          FactoryBanner(tone: $0.tone, title: $0.title, message: $0.message)
        }
      }

      if let ticket {
        let card = model.projection.ticket(ticket.key)
        let isFresh = model.projection.isCurrent && queue.state.isFresh && board.state.isFresh
        TicketHeader(
          project: board.state.value?.project,
          state: card?.queueState ?? (startedItem != nil || ticket.isStarted ? TicketState("Started", .active) : nil),
          title: ticket.outsideTitle, isFresh: isFresh)
        FactoryCard {
          FactoryKeyValueRow("Priority", value: ticket.priority.word.replacingOccurrences(of: "_", with: " ").capitalized)
          FactoryKeyValueRow("Created", value: Clock.short(ticket.createdAt))
        }
        if let startedItem {
          NavigationLink(value: PhoneRoute.item(startedItem.id)) {
            Label("Open work item", systemImage: "doc.text")
          }.buttonStyle(PhoneButtonStyle(.primary))
        } else if !ticket.isStarted {
          startExplanation
        }

        SectionHeading(title: "Dependencies")
        if ticket.dependsOn.isEmpty {
          Text("Waits for nothing.").factoryFont(.body).foregroundStyle(theme.textSecondary)
        } else {
          FactoryCard {
            ForEach(ticket.dependsOn, id: \.key) { dep in
              let (state, tone): (String, FactoryTone) =
                switch dep.state {
                case .known(.closed): ("Closed", .success)
                case .known(.cancelled): ("Cancelled", .danger)
                case .known(.open): ("Open", .info)
                case .known(.unknown), .other: ("State unknown", .attention)
                }
              FactoryKeyValueRow(dep.key.rawValue, value: state, tone: tone)
            }
          }
        }
        if let url = desk.link(to: ticket) {
          Link(destination: url) { Label("Open \(ticket.key.rawValue) in tracker", systemImage: "arrow.up.right.square") }
            .buttonStyle(PhoneButtonStyle(.secondary))
        }
      } else if case .failed(let problem) = queue.state {
        // Nothing of the ticket is shown to a login that may not read the queue.
        FactoryEmptyState(title: "Could not read tickets", message: problem.text, tone: .danger) {
          Button("Try again") {
            Task {
              await queue.refresh(); await desk.refresh()
            }
          }.buttonStyle(PhoneButtonStyle(.primary))
        }
      } else if case .loading = queue.state {
        LoadingCard("Reading tickets…")
      } else {
        FactoryEmptyState(title: "Ticket not listed", message: StartHold.notListed.text, tone: .neutral)
      }
    }
    .safeAreaInset(edge: .bottom, spacing: 0) {
      VStack(spacing: 0) {
        CommandDock(controller: command)
        if startedItem == nil, desk.offers(.ticket(ticketKey)).contains(.start) {
          PhoneDock(note: nil, tone: .neutral) {
            Button("Start…") { desk.confirm(.command(.start), about: .ticket(ticketKey)) }
              .buttonStyle(PhoneButtonStyle(.primary)).accessibilityLabel("Start \(ticketKey.rawValue)…")
          }
        }
      }
    }
    .refreshable {
      async let q: Void = queue.refresh(); async let b: Void = board.refresh(); _ = await (q, b)
    }
    .navigationTitle(ticketKey.rawValue).navigationBarTitleDisplayMode(.inline).toolbarVisibility(.hidden, for: .tabBar)
    .task(id: phase == .background) {
      guard phase != .background else { return }; await command.run()
    }
    .task(id: BoardModel.key(board: board.state, queue: queue.state, now: .now)) {
      await model.update(board: board.state, queue: queue.state)
    }
  }

  @ViewBuilder
  private var startExplanation: some View {
    if !command.offers(.start) {
      Text("Starting tickets is not offered from here. Use the terminal.").factoryFont(.detail).foregroundStyle(
        theme.textSecondary)
    } else if command.problem != nil || command.state.isUnsettled {
      Text("What you sent last is not settled yet. It stands below.").factoryFont(.detail).foregroundStyle(theme.textSecondary)
    } else if command.state != .ready {
      Text("First read the result below and tap OK.").factoryFont(.detail).foregroundStyle(theme.textSecondary)
    } else if let hold = desk.startHold(of: ticketKey) {
      Text(hold.text).factoryFont(.detail).foregroundStyle(theme.text(.attention))
    }
  }
}
