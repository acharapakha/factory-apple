import FactoryBoard
import FactoryModel
import FactoryTheme
import SwiftUI

struct ItemDetailScreen: View {
  @Environment(\.factoryTheme) private var theme
  @Environment(\.scenePhase) private var phase
  let itemID: ItemID
  let desk: FactoryDesk
  let command: CommandController
  private var board: ScreenController<Board> { desk.board }
  @State private var detail: ScreenController<ItemDetail>

  init(itemID: ItemID, desk: FactoryDesk, command: CommandController) {
    self.itemID = itemID; self.desk = desk; self.command = command
    _detail = State(initialValue: .detail(of: itemID, desk.source))
  }

  var body: some View {
    PhoneScroll {
      StaleBanner(state: board.state, isAsking: board.isAsking) { await desk.refresh() }
      if board.state.isFresh { StaleBanner(state: detail.state, isAsking: detail.isAsking) { await detail.refresh() } }
      if let item = board.state.value?.item(itemID) {
        itemBody(item)
      } else if case .failed(let problem) = board.state {
        FactoryEmptyState(title: "Could not load item", message: problem.text, tone: .danger) {
          Button("Try again") { Task { await refresh() } }.buttonStyle(PhoneButtonStyle(.primary))
        }
      } else if case .loading = board.state {
        LoadingCard("Loading item…")
      } else {
        FactoryEmptyState(title: "Item not found", message: "This item is no longer on the board.", tone: .neutral)
      }
    }
    .safeAreaInset(edge: .bottom, spacing: 0) {
      VStack(spacing: 0) {
        CommandDock(controller: command)
        if let sentDecision { CommandDock(controller: sentDecision) } else { actions }
      }
    }
    .refreshable { await refresh() }
    .navigationTitle(board.state.value?.item(itemID)?.ticket.rawValue ?? itemID.rawValue)
    .navigationBarTitleDisplayMode(.inline).toolbarVisibility(.hidden, for: .tabBar)
    .task(id: phase == .background) {
      guard phase != .background else { return }
      async let d: Void = detail.run(); async let c: Void = command.run(); _ = await (d, c)
    }
  }

  /// After a refusal the project has to be readable again before anything of it is asked for.
  private func refresh() async { await desk.refresh(); await detail.refresh() }

  @ViewBuilder
  private func itemBody(_ item: WorkItem) -> some View {
    let status = item.status(in: board.state), isFresh = board.state.isFresh, path = item.path
    let isEnded = [.delivered, .failed, .cancelled].contains(status.attention)
    TicketHeader(
      project: board.state.value?.project, state: item.state, title: item.outsideTitle, bar: item.bar(isFresh: isFresh),
      barText: path?.line(isFresh: isFresh) ?? "", isFresh: isFresh)

    FactoryCard {
      VStack(alignment: .leading, spacing: FactorySpacing.xs) {
        Text(status.now).factoryFont(.bodyStrong).foregroundStyle(theme.heading).fixedSize(horizontal: false, vertical: true)
        Text("Next: \(status.next)").factoryFont(.body).foregroundStyle(theme.text).fixedSize(horizontal: false, vertical: true)
        if let command = status.recoveryCommand {
          Text(verbatim: command).factoryFont(.codeSmall).foregroundStyle(theme.textStrong).textSelection(.enabled)
        }
      }
    }
    // One request stands at the bottom as a button. Several have to be told apart.
    if item.approvals.count > 1 {
      SectionHeading(title: "Waiting for your decision")
      RequestList(item: item, now: board.state.value?.asOf ?? .now, isFresh: isFresh)
    }
    actionNote(item, status: status)
    if let path { StageList(path: path, isFresh: isFresh) }
    ReviewSection(detail: detail, decides: nil, showsStaleBanner: !isFresh)

    SectionHeading(title: "History")
    FactoryCard {
      FactoryKeyValueRow("Started", value: Clock.short(item.startedAt))
      if let changed = item.record.facts.lastChange {
        FactoryKeyValueRow(isEnded ? "Ended" : "Last step", value: Clock.short(changed))
      }
      forEachApprovalTime(item.approvals)
      if let until = item.record.facts.waitUntil {
        FactoryKeyValueRow("Waits until", value: Clock.short(until), tone: .attention)
      }
    }

    SectionHeading(title: "Pull request")
    FactoryCard {
      switch item.pullRequest {
      case .none: Text("No pull request yet.").factoryFont(.body).foregroundStyle(theme.textSecondary)
      case .unknown:
        Text("The factory cannot tell whether a pull request was opened.").factoryFont(.body).foregroundStyle(
          theme.text(.attention))
      case .known(let repo, let number, let url, let mergedAs):
        FactoryKeyValueRow("Pull request", value: "\(repo) #\(number)", monospacedValue: true)
        if let mergedAs {
          FactoryKeyValueRow("Merged as", value: String(mergedAs.prefix(12)), tone: .success, monospacedValue: true)
        }
        if let url {
          Link(destination: url) { Label("Open pull request #\(number)", systemImage: "arrow.up.right.square") }.buttonStyle(
            PhoneButtonStyle(.secondary))
        }
      }
    }

    if let ticket = desk.ticket(item.ticket), let url = desk.link(to: ticket) {
      Link(destination: url) { Label("Open \(ticket.key.rawValue) in tracker", systemImage: "arrow.up.right.square") }
        .buttonStyle(PhoneButtonStyle(.secondary))
    }

    if let value = detail.state.value { usageSection(value.usage) }
  }

  @ViewBuilder
  private func forEachApprovalTime(_ approvals: [ApprovalSummary]) -> some View {
    ForEach(approvals) { approval in
      FactoryKeyValueRow("Approval asked", value: Clock.short(approval.askedAt))
    }
  }

  /// Why the bar at the bottom has no buttons, when there is something to do.
  @ViewBuilder
  private func actionNote(_ item: WorkItem, status: ItemStatus) -> some View {
    if !item.status.offers.isEmpty {
      if !command.isAvailable || (!command.offers(.resume) && !command.offers(.cancel)) {
        Text("This action is not offered from here. Use the terminal.").factoryFont(.detail).foregroundStyle(theme.textSecondary)
      } else if status.offers.isEmpty {
        Text("Refresh first before taking action on old data.").factoryFont(.detail).foregroundStyle(theme.text(.attention))
      }
    }
  }

  /// A decision on a request of this item whose end nobody has read yet.
  private var sentDecision: CommandController? {
    desk.outstanding.lazy.compactMap { subject -> CommandController? in
      guard case .approval(let id) = subject, let approval = desk.approval(id), approval.listed?.item == itemID,
        approval.command.state != .ready
      else { return nil }
      return approval.command
    }.first
  }

  /// What can be done now. While something sent is not settled, its result stands there alone.
  @ViewBuilder private var actions: some View {
    let offers = desk.offers(.item(itemID))
    let request = board.state.isFresh ? board.state.value?.item(itemID)?.approvals : nil
    let single = request?.count == 1 ? request?.first : nil
    if command.problem == nil, command.state == .ready, single != nil || offers.contains(.resume) || offers.contains(.cancel) {
      PhoneDock(note: nil, tone: .neutral) {
        if let single {
          NavigationLink(value: PhoneRoute.approval(single.id)) { Text("Review change") }.buttonStyle(PhoneButtonStyle(.primary))
        }
        if offers.contains(.resume) {
          Button("Resume…") { desk.confirm(.command(.resume), about: .item(itemID)) }.buttonStyle(PhoneButtonStyle(.primary))
        }
        if offers.contains(.cancel) {
          Button("Cancel run…") { desk.confirm(.command(.cancel), about: .item(itemID)) }.buttonStyle(PhoneButtonStyle(.danger))
        }
      }
    }
  }

  @ViewBuilder
  private func usageSection(_ usage: Usage?) -> some View {
    SectionHeading(title: "Usage")
    if let usage {
      FactoryCard {
        FactoryKeyValueRow(
          "Agent time", value: usage.agentTime.map { Clock.span(minutes: Int($0.components.seconds / 60)) } ?? "None counted")
        FactoryKeyValueRow("Turns", value: usage.turns.formatted(), monospacedValue: true)
        if let tokens = usage.tokens {
          FactoryKeyValueRow("New input", value: tokens.newInput.map { $0.formatted() } ?? "Unknown", monospacedValue: true)
          FactoryKeyValueRow("Cached input", value: tokens.cachedInput.map { $0.formatted() } ?? "Unknown", monospacedValue: true)
          FactoryKeyValueRow("Output", value: tokens.output.formatted(), monospacedValue: true)
        } else {
          FactoryKeyValueRow("Tokens", value: "None counted")
        }
        Text(
          usage.turnsWithoutTokens > 0
            ? "\(usage.turnsWithoutTokens == 1 ? "1 turn has" : "\(usage.turnsWithoutTokens.formatted()) turns have") no token count. Cost is not recorded."
            : "Cost is not recorded."
        ).factoryFont(.caption).foregroundStyle(theme.textSecondary)
      }
    } else {
      Text("Usage could not be read.").factoryFont(.detail).foregroundStyle(theme.textSecondary)
    }
  }
}

struct ReviewVerdictBadge: Equatable {
  let text: String, tone: FactoryTone, staleNote: String?
  static func make(verdict: Open<Review.Answer.Verdict>, detailState: ScreenState<ItemDetail>) -> ReviewVerdictBadge {
    let stale = detailState.staleNote
    let (base, tone): (String, FactoryTone) =
      switch verdict {
      case .known(.approve): ("No objection", stale == nil ? .success : .neutral)
      case .known(.askOwner): ("It asks you to look at the change", .attention)
      case .other: ("Unrecognized verdict", .attention)
      }
    return ReviewVerdictBadge(text: stale == nil ? base : "Last known: \(base)", tone: tone, staleNote: stale)
  }
}

struct ReviewSection: View {
  @Environment(\.factoryTheme) private var theme
  let detail: ScreenController<ItemDetail>
  /// The change on whose page this stands. Nil on the page of an item, which decides nothing.
  let decides: ChangeAnswer?
  var showsStaleBanner = true

  var body: some View {
    SectionHeading(title: "Review by a second agent", detail: "It decides nothing.")
    if showsStaleBanner { StaleBanner(state: detail.state, isAsking: detail.isAsking) { await detail.refresh() } }
    switch detail.state {
    case .loading: LoadingCard("Reading review…")
    case .failed(let problem):
      VStack(alignment: .leading, spacing: FactorySpacing.sm) {
        FactoryBanner(tone: .attention, title: "Review could not be read", message: problem.text)
        Button("Try again") { Task { await detail.refresh() } }.buttonStyle(PhoneButtonStyle(.secondary))
      }
    case .fresh(let value, _), .stale(let value, _, _):
      if let review = value.review {
        switch review {
        case .none: Text("No review by a second agent is recorded.").factoryFont(.detail).foregroundStyle(theme.textSecondary)
        case .underWay(let s):
          FactoryCard(tone: .info, toneLabel: "") {
            FactoryStateChip("Under way", tone: .info, showsIndicator: false)
            FactoryKeyValueRow("Commit", value: String(s.commit.prefix(12)), monospacedValue: true)
          }
        case .unanswered(let s):
          FactoryBanner(
            tone: .attention, title: "No valid answer",
            message: "The review of commit \(s.commit.prefix(12)) ended without a usable answer.")
        case .answered(let s, _) where !review.isAbout(decides):
          FactoryBanner(
            tone: .attention, title: "Not about this change",
            message: "\(Review.isNotAboutText) It read commit \(s.commit.prefix(12)).")
        case .answered(let s, let answer):
          let badge = ReviewVerdictBadge.make(verdict: answer.verdict, detailState: detail.state)
          let cardTone: FactoryTone? = badge.tone == .attention ? .attention : nil
          FactoryCard(tone: cardTone, toneLabel: "") {
            FactoryStateChip(badge.text, tone: badge.tone, showsIndicator: cardTone == nil)
            QuoteBlock(text: answer.summary, source: "In its own words · commit \(s.commit.prefix(12))")
            ForEach(Array(answer.reasons.enumerated()), id: \.offset) { _, r in
              QuoteBlock(text: r.text, source: r.paths.isEmpty ? nil : "In \(r.paths.joined(separator: ", "))")
            }
            if !answer.lookedAt.isEmpty { FactoryKeyValueRow("Looked at", value: answer.lookedAt.joined(separator: "; ")) }
          }
        }
      } else {
        Text("Review could not be read.").factoryFont(.detail).foregroundStyle(theme.textSecondary)
      }
    }
  }
}
