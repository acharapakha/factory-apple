import Foundation

/// The parts that a ticket goes through, and where it is among them. The board of the engine tells it in the same way and
/// with the same words, and like there only a record proves that a part is done.
public struct TicketPath: Hashable, Sendable {
  public enum State: Hashable, Sendable {
    case done, now, needsYou, stuck, ended
    /// Only what this kind of work says will follow.
    case expected
    /// What would have followed in a ticket that has ended.
    case notReached
    case unknown
    /// The ticket went on from the review. Nobody has recorded here whether the reviewer finished.
    case unconfirmed

    /// An old answer never says how something is now.
    public func word(isFresh: Bool) -> String {
      switch self {
      case .done: "Done"
      case .now: isFresh ? "Now" : "Was at work"
      case .needsYou: isFresh ? "Needs you" : "Needed you"
      case .stuck: isFresh ? "Stuck" : "Was stuck"
      case .ended: "Ended here"
      case .expected: "Expected"
      case .notReached: "Not reached"
      case .unknown: "Unknown"
      case .unconfirmed: "Unconfirmed"
      }
    }
  }
  public struct Part: Hashable, Sendable {
    public let name: String
    public let state: State
  }
  public let parts: [Part]
  /// It was sent back and goes through its parts once more.
  public let isAgain: Bool
  /// The kind of work isn't known, so neither is what comes before or after.
  public let isPartial: Bool

  /// The part that the ticket is in, or ended in.
  public var here: Part? { parts.first { [.now, .needsYou, .stuck, .ended].contains($0.state) } }

  /// The whole path in one line.
  public func line(isFresh: Bool) -> String {
    let at = here ?? parts.first { $0.state == .unknown }
    return [
      at.map { "\($0.name): \($0.state.word(isFresh: isFresh).lowercased())" },
      isPartial ? "what follows is unknown" : "\(parts.count { $0.state == .done }) of \(parts.count) parts done",
      isAgain ? "again after a return" : nil,
    ].compactMap(\.self).joined(separator: ", ")
  }
}

extension WorkItem {
  /// Nil when neither the kind of work nor its stage is known.
  public var path: TicketPath? {
    let facts = record.facts
    let kinds: [String: [(id: String, name: String)]] = [
      "ticket_with_review": [("implement", "Write"), ("review", "Review"), ("ship", "Ship")],
      "ticket_without_validation": [("implement", "Write"), ("ship", "Ship")],
      "research": [("brief", "Brief"), ("investigate", "Research")],
    ]
    let (isOver, isFinished) =
      switch facts.state {
      case .known(.failed), .known(.cancelled): (true, false)
      case .known(.delivered), .known(.closed): (false, true)
      default: (false, false)
      }
    let present: TicketPath.State =
      if isOver { .ended } else if status.attention == .stuck { .stuck }
      // A stopped run waits for a word of the owner, but the board calls the stage itself still the present one.
      else if status.attention == .needsYou, !isStopped { .needsYou } else { .now }
    let stages = facts.workType.flatMap { kinds[$0] }
    let here = stages?.firstIndex { $0.id == facts.stage }
    guard let stages, facts.stage == nil || here != nil else {
      guard let stage = facts.stage, !isFinished else { return nil }
      let name = stage == "validate" ? "Validation" : "Step “\(stage)”"
      return .init(parts: [.init(name: name, state: present)], isAgain: false, isPartial: true)
    }
    // The numbers of the stages go on over all passes, from 1.
    let pass = facts.stagePass
    let isAgain = if let here, let pass { pass > here + 1 } else { false }
    let ends = isOver || facts.state == .known(.stopping)
    let rest: TicketPath.State = ends ? .notReached : .expected
    let direction = "Your direction"
    var parts: [TicketPath.Part] = []
    func add(_ name: String, _ state: TicketPath.State) { parts.append(.init(name: name, state: state)) }
    for (index, stage) in stages.enumerated() {
      if isFinished {
        let proven = facts.endReason?.hasPrefix("workflow_end_unproven") != true
        switch stage.id {
        case "ship": parts += pullRequest.isMerged ? shipping(isFirstPass: true, ends: true) : Self.shipping(.unknown)
        case "review": add(stage.name, .unconfirmed)
        default:
          add(stage.name, proven ? .done : .unknown)
          if stage.id == "brief" { add(direction, proven ? .done : .unknown) }
        }
      } else if let here, index < here {
        add(stage.name, stage.id == "review" ? .unconfirmed : .done)
        if stage.id == "brief" { add(direction, .done) }
      } else if stage.id == "ship" {
        parts += index == here ? shipping(isFirstPass: pass == index + 1, ends: ends) : Self.shipping(rest)
      } else if index != here {
        add(stage.name, rest)
        if stage.id == "brief" { add(direction, rest) }
      } else if stage.id == "brief" {
        // A finished brief can still be refused, and then the ticket failed for the brief and not for the direction.
        let isWritten =
          facts.tasks?.contains { $0.phase == .known(.completed) } == true
          && (facts.state != .known(.failed) || facts.endReason == "direction_declined")
        add(stage.name, isWritten ? .done : present)
        add(direction, isWritten ? present : rest)
      } else {
        add(stage.name, present)
      }
    }
    return .init(parts: parts, isAgain: isAgain, isPartial: false)
  }

  /// Whether its run was stopped and can go on.
  public var isStopped: Bool { status.offers.contains(.resume) }

  private static let shippingNames = ["Approval", "Push and pull request", "Checks", "Merge"]
  private static func shipping(_ state: TicketPath.State) -> [TicketPath.Part] {
    shippingNames.map { .init(name: $0, state: state) }
  }
  private func shipping(isFirstPass: Bool, ends: Bool) -> [TicketPath.Part] {
    func parts(_ states: TicketPath.State...) -> [TicketPath.Part] {
      zip(Self.shippingNames, states).map { .init(name: $0, state: $1) }
    }
    if pullRequest.isMerged { return Self.shipping(.done) }
    // After a return the pull request is still that of the earlier change, so it proves nothing about this one.
    let isSent: Bool = if case .known = pullRequest { isFirstPass } else { false }
    let facts = record.facts
    if ends {
      let reason = facts.endReason ?? "", code = reason.split(separator: ":").first.map(String.init) ?? ""
      if ["rejected", "approval_expired"].contains(code) { return parts(.ended, .notReached, .notReached, .notReached) }
      let wasSent: TicketPath.State = isSent ? .done : .unknown
      guard code.hasPrefix("ci_"), code != "ci_dispatch_exhausted" else {
        return parts(wasSent, wasSent, .unknown, .unknown)
      }
      // Checks can also fail before the approval. Only these failures are those of a change that was sent.
      let ranOnIt =
        reason == "ci_returns_exhausted" || reason.hasPrefix("ci_return_unconfirmed") || reason.hasPrefix("ci_failed:")
      let before = ranOnIt ? .done : wasSent
      return parts(before, before, .ended, .notReached)
    }
    if !approvals.isEmpty { return parts(.needsYou, .expected, .expected, .expected) }
    let present: TicketPath.State =
      switch status.attention {
      case .needsYou: .needsYou
      case .stuck: .stuck
      default: .now
      }
    switch facts.waitsFor?.kind {
    case .known(.checks): return parts(.done, .done, present, .expected)
    case .known(.codeHost):
      let after: [TicketPath.Part] = [.init(name: "Code host", state: present), .init(name: "Merge", state: .expected)]
      return isSent ? parts(.done, .done) + after : after
    default: return isSent ? parts(.done, .done, .unknown, .expected) : parts(.unknown, .expected, .expected, .expected)
    }
  }
}
