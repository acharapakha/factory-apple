import FactoryBoard
import FactoryModel
import Foundation
import Testing

/// Why: a card says where a ticket stands by a word and a bar. A wrong part there claims work that nobody has seen, and
/// another word than on the web board makes two states out of one.
struct TicketStateTests {
  private static let now = Date(timeIntervalSince1970: 1_767_528_000)

  private static func item(_ facts: ItemFacts, asks critical: Critical? = nil) throws -> WorkItem {
    let record = ItemRecord(id: "item-1", ticket: "TK-1", title: "One", startedAt: now, facts: facts)
    let approvals = critical.map {
      [ApprovalSummary(id: "appr-1", item: "item-1", title: "One", askedAt: now, critical: $0, digest: "d", isDecidable: true)]
    }
    let board = Board(
      project: "demo", asOf: now, records: [record], hasOlder: false, approvals: approvals ?? [], knowsAllApprovals: true)
    return try #require(board.item("item-1"))
  }
  private static func facts(
    _ state: ItemFacts.State, _ stage: String?, pass: Int? = nil, phase: ItemFacts.Phase? = nil, end: String? = nil,
    waits: ItemFacts.Wait? = nil, pull: PullRequest = .none, type: String? = "ticket_with_review"
  ) -> ItemFacts {
    ItemFacts(
      state: .known(state), lastChange: now, stage: stage, tasks: phase.map { [.init(state: "running", phase: .known($0))] },
      endReason: end, waitsFor: waits, pullRequest: pull, stagePass: pass, workType: type)
  }
  private static let sent = PullRequest.known(repository: "a/b", number: 1, url: nil, mergedAs: nil)
  private static let merged = PullRequest.known(repository: "a/b", number: 1, url: nil, mergedAs: "abc")

  @Test func wordsAreThoseOfTheWebBoard() throws {
    let ship = Self.facts(.running, "ship", pass: 3, phase: .completed)
    #expect(try Self.item(ship, asks: .notCritical).state == .init("Approval", .neutral))
    #expect(try Self.item(ship, asks: .critical([])).state == .init("Critical approval", .danger))
    #expect(try Self.item(ship, asks: .unknown).state == .init("Approval (risk unknown)", .neutral))
    #expect(try Self.item(Self.facts(.running, "implement", pass: 1, phase: .inTurn)).state == .init("Working", .active))
    // The run is over, and the factory goes on by itself.
    #expect(try Self.item(ship).state == .init("Waiting", .neutral))
    func waiting(_ kind: ItemFacts.WaitKind, _ reason: String? = nil) throws -> TicketState {
      try Self.item(Self.facts(.running, "ship", pass: 3, waits: .init(.known(kind), reason: reason), pull: Self.sent)).state
    }
    #expect(try waiting(.checks) == .init("Waiting for checks", .neutral))
    #expect(try waiting(.checks, "ci_failed:unit") == .init("Check failed", .danger))
    #expect(try waiting(.mainRepair) == .init("Check failed", .danger))
    #expect(try waiting(.runSlot) == .init("Waiting for a slot", .neutral))
  }

  @Test func onlyWhatIsProvenIsDone() throws {
    func states(_ facts: ItemFacts, asks: Critical? = nil) throws -> [TicketPath.State] {
      try #require(try Self.item(facts, asks: asks).path).parts.map(\.state)
    }
    #expect(
      try states(Self.facts(.running, "implement", pass: 1, phase: .inTurn))
        == [.now, .expected, .expected, .expected, .expected, .expected])
    #expect(
      try states(Self.facts(.running, "ship", pass: 3, phase: .completed), asks: .notCritical)
        == [.done, .unconfirmed, .needsYou, .expected, .expected, .expected])
    #expect(
      try states(Self.facts(.running, "ship", pass: 3, waits: .init(.known(.checks)), pull: Self.sent))
        == [.done, .unconfirmed, .done, .done, .now, .expected])
    #expect(
      try states(Self.facts(.running, "ship", pass: 3, waits: .init(.known(.checks), reason: "ci_failed:unit"), pull: Self.sent))
        == [.done, .unconfirmed, .done, .done, .now, .expected])
    #expect(
      try states(Self.facts(.delivered, "ship", pass: 3, pull: Self.merged))
        == [.done, .unconfirmed, .done, .done, .done, .done])
    #expect(
      try states(Self.facts(.failed, "ship", pass: 3, end: "rejected"))
        == [.done, .unconfirmed, .ended, .notReached, .notReached, .notReached])
    #expect(
      try Self.item(Self.facts(.failed, "ship", pass: 3, end: "rejected")).bar(isFresh: true)?.suffix(3)
        == [.notReached, .notReached, .notReached])
    // After a return the pull request is that of the earlier change.
    let again = try #require(try Self.item(Self.facts(.running, "ship", pass: 6, pull: Self.sent)).path)
    #expect(again.isAgain && again.parts.map(\.state).suffix(4) == [.unknown, .expected, .expected, .expected])
  }

  @Test func anUnknownKindOfWorkPromisesNothing() throws {
    let path = try #require(try Self.item(Self.facts(.running, "polish", phase: .inTurn, type: "something_new")).path)
    #expect(path.isPartial && path.parts.map(\.name) == ["Step “polish”"])
    #expect(try Self.item(Self.facts(.running, "validate", phase: .inTurn, type: nil)).path?.here?.name == "Validation")
    #expect(try Self.item(Self.facts(.running, nil, phase: .inTurn, type: nil)).path == nil)
    #expect(path.line(isFresh: false) == "Step “polish”: was at work, what follows is unknown")
  }
}
