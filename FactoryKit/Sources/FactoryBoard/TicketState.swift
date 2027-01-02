import FactoryModel
import FactoryTheme

/// The state of a ticket in the word and the colour that the engine's web board has for it.
public struct TicketState: Hashable, Sendable {
  public let word: String
  public let tone: FactoryTone
  public init(_ word: String, _ tone: FactoryTone) { (self.word, self.tone) = (word, tone) }
}

extension Critical {
  /// What a request with this mark is called.
  public var request: TicketState {
    switch self {
    case .critical: .init("Critical approval", .danger)
    case .unknown: .init("Approval (risk unknown)", .neutral)
    case .notCritical: .init("Approval", .neutral)
    }
  }
}

extension WorkItem {
  public var state: TicketState {
    // The most urgent request comes first.
    if let request = approvals.first { return request.critical.request }
    if isStopped { return .init("Stopped", .attention) }
    let attention = status.attention, wait = record.facts.waitsFor
    if attention == .waiting, wait?.kind == .known(.mainRepair) { return .init("Check failed", .danger) }
    if [.waiting, .stuck].contains(attention), wait?.kind == .known(.checks),
      let reason = wait?.reason, reason.hasPrefix("ci_failed") || reason.hasPrefix("ci_return")
    {
      return .init("Check failed", .danger)
    }
    if attention == .waiting {
      switch wait?.kind {
      case .known(.checks): return .init("Waiting for checks", .neutral)
      case .known(.codeHost): return .init("Waiting for code host", .neutral)
      case .known(.runSlot): return .init("Waiting for a slot", .neutral)
      default: break
      }
    }
    // Between two runs the factory goes on by itself, and no agent works.
    if attention == .working, !isAtWork { return .init(Attention.waiting.word, .neutral) }
    let tone: FactoryTone =
      switch attention {
      case .working: .active
      case .delivered: .success
      case .failed, .stuck: .danger
      case .waiting, .needsYou, .cancelled, .unknown: .neutral
      }
    return .init(attention.word, tone)
  }

  /// Whether the factory has a run of an agent that is at work. Only then the bar moves.
  private var isAtWork: Bool {
    let working: [ItemFacts.Phase] = [
      .requested, .admitting, .provisioning, .attached, .idle, .inTurn, .recovering,
    ]
    return status.attention == .working
      && record.facts.tasks?.contains { task in
        ["running", "unknown"].contains(task.state) && working.contains { task.phase == .known($0) }
      } == true
  }

  /// The bar of its stages. Nothing in it moves for an old answer.
  public func bar(isFresh: Bool) -> [FactoryProgressBar.Part]? {
    path?.parts.map { part in
      switch part.state {
      case .done: .done
      case .now: isAtWork && isFresh ? .active : .waiting
      case .needsYou, .stuck, .ended: .waiting
      case .expected: .ahead
      case .notReached: .notReached
      case .unknown, .unconfirmed: .unknown
      }
    }
  }
}

extension BoardCard {
  /// Of a ticket that only the tracker has. Nil for the factory's own work, whose item says it.
  public var queueState: TicketState? {
    switch kind {
    case .queue(.ready): .init("Ready", .success)
    case .queue(.wasReady): .init("Previously ready", .neutral)
    case .queue(.waiting), .queue(.look): .init("Blocked", .neutral)
    case .trackerInProgress: .init("Outside the factory", .neutral)
    case .work, .approval: nil
    }
  }
}
