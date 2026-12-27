import Foundation
import Testing

@testable import FactoryModel

private struct Cases: Decodable {
  struct Row: Decodable {
    struct Team: Decodable {
      let key: String
      let name: String
    }
    struct Problem: Decodable {
      let step: String
      let code: String
      let subject: String?
      let ticket: String?
      let matches: [Team]?
    }
    let name: String
    let state: String
    let changeOf: String?
    let repository: String?
    let linearTeam: String?
    let problem: Problem?
    var model: ProjectRow {
      ProjectRow(
        id: name, name: name, changeOf: changeOf, repository: repository, team: linearTeam, state: Open(state),
        problem: problem.map {
          .init(
            code: $0.code, step: $0.step, subject: $0.subject, ticket: $0.ticket.map { TicketKey($0) },
            teams: ($0.matches ?? []).map { .init(key: $0.key, name: $0.name) })
        })
    }
  }
  struct Said: Decodable {
    let row: Row
    let closedBecause: String?
    let text: String
  }
  struct Refused: Decodable {
    let action: String
    let code: String
    let ticket: String?
    let text: String
  }
  struct Closed: Decodable {
    let because: String
    let text: String
  }
  struct Look: Decodable {
    let state: String
    let text: String
  }
  struct Projects: Decodable {
    let rows: [Said]
    let refusals: [Refused]
    let closed: [Closed]
    let looks: [Look]
  }
  let projects: Projects
  static func read() throws -> Projects {
    let file = try #require(Bundle.module.url(forResource: "cases", withExtension: "json"))
    return try JSONDecoder().decode(Cases.self, from: Data(contentsOf: file)).projects
  }
}

/// Why: Swift only chooses between the terminal's sentences. A wrong one would send the owner to the wrong place.
@Test func sameWordsAboutProjectsAsTheTerminal() throws {
  let cases = try Cases.read()
  #expect(cases.rows.count > 100)
  for each in cases.rows { #expect(each.row.model.text(closed: each.closedBecause) == each.text) }
  // Fields that are missing say nothing: only `changeOf` makes it a change.
  let down = ProjectRow(id: "a", name: "a", state: .known(.down), problem: .init(code: "setup_failed", step: "checking"))
  #expect(!down.text().contains("The earlier settings stay"))
  for each in cases.refusals {
    let refusal = ProjectRefusal.refused(code: each.code, ticket: each.ticket.map { TicketKey($0) })
    #expect(refusal.text(of: each.action) == each.text)
  }
  for each in cases.closed { #expect(ProjectList(rows: [], closed: each.because).closedText == each.text) }
  for each in cases.looks { #expect(ProjectRow(id: "a", name: "a", state: Open(each.state)).look == each.text) }
}

/// Why: states and reasons are separate words of the factory. A new one of either kind can sound like one of the other.
@Test func aNewWordIsNotTakenForAnotherKindOfWord() {
  func text(_ state: String, _ code: String? = nil) -> String {
    ProjectRow(id: "a", name: "a", state: Open(state), problem: code.map { .init(code: $0, step: "checking") }).text()
  }
  for code in ["ready", "unknown_state", "team_in_use.subject"] { #expect(text("refused", code) == text("refused", "new")) }
  for state in ["team_in_use", "checking.change"] { #expect(text(state) == text("new")) }
}

/// A factory whose answers the test gives. It keeps what it is sent.
private actor Script: ProjectsSource {
  nonisolated let isOffered = true
  /// Nil for an answer that is lost.
  private var answers: [ProjectAnswer?]
  private let arrives: Bool
  private(set) var sent: [ProjectRequest] = []
  private(set) var lists = 0
  private(set) var receipts = 0
  var list = ProjectList(rows: [])
  private var isHeld = false
  private var isSilent = false
  private(set) var controls = 0

  init(_ answers: [ProjectAnswer?] = [], arrives: Bool = false) { (self.answers, self.arrives) = (answers, arrives) }
  func show(_ rows: [ProjectRow], closed: String? = nil) { list = ProjectList(rows: rows, closed: closed) }
  func hold(_ isHeld: Bool) { self.isHeld = isHeld }
  func fallSilent() { isSilent = true }

  func projects() async throws(SourceProblem) -> ProjectList {
    lists += 1
    if isSilent { throw .offline }
    // What the factory knew when it was asked.
    let now = list
    while isHeld { try? await Task.sleep(for: .milliseconds(1)) }
    return now
  }
  func add(_ request: ProjectRequest) async throws(AnswerLost) -> ProjectAnswer {
    sent.append(request)
    if arrives { show([Self.row(request, .checking)]) }
    isHeld = false
    guard let answer = answers.isEmpty ? nil : answers.removeFirst() else { throw AnswerLost() }
    return answer
  }
  func control(_: ProjectControl) async throws(AnswerLost) -> ProjectAnswer {
    controls += 1
    guard let answer = answers.isEmpty ? nil : answers.removeFirst() else { throw AnswerLost() }
    return answer
  }
  func outcome(of _: ProjectControl) async throws(SourceProblem) -> ProjectAnswer? {
    receipts += 1
    return nil
  }
  nonisolated func changes() -> AsyncStream<Void> {
    AsyncStream { try? await Task.sleep(for: .milliseconds(1)) }
  }
  static func row(_ request: ProjectRequest, _ state: ProjectRow.State) -> ProjectRow {
    ProjectRow(
      id: request.id.uuidString, name: "docs", request: request.id, repository: request.repository, team: request.team,
      state: .known(state), problem: state == .refused ? .init(code: "team_in_use", step: "checking") : nil)
  }
}
@MainActor private func scripted(_ script: Script) async -> ProjectsController {
  let page = ProjectsController(script)
  await page.list.refresh()
  page.form = docs
  return page
}
@MainActor private func until(_ isSo: @MainActor () async -> Bool) async {
  for _ in 0..<2000 {
    if await isSo() { return }
    try? await Task.sleep(for: .milliseconds(1))
  }
  Issue.record("It never came")
}
private let docs = ProjectForm(repository: "acme/docs", team: "DOC")

/// Why: the factory knows a request by its ID. The same one under a second ID could become a second project.
@MainActor @Test func theSameRequestKeepsItsIDUntilTheFactoryHasIt() async throws {
  let script = Script([nil, nil, nil, .done, .done])
  let page = await scripted(script)
  await page.add()
  let first = try #require(await script.sent.first)
  page.form.repository += " "
  #expect(page.addition == .unknown(first, nil) && !page.canAdd)
  await page.addAgain()
  // Also when the owner had left it at that and writes the same once more, after another one.
  page.closeAddition()
  page.form.team = "WEB"
  await page.add()
  page.closeAddition()
  page.form = docs
  await page.add()
  let sent = await script.sent
  #expect(sent.count == 4 && [sent[1], sent[3]] == [first, first] && sent[2].id != first.id)
  #expect(page.addition == .taken(first) && page.form == ProjectForm())
  // The factory has it, so the same words are a new request.
  page.form = docs
  #expect(!page.canAdd)
  await page.add()
  #expect(await script.sent.count == 4)
  page.closeAddition()
  await page.add()
  #expect(await script.sent.last?.id != first.id)
}

/// Why: a repeat that didn't get through says nothing about the request that may have.
@MainActor @Test func aFailedRepeatLeavesTheOutcomeUnknownUntilTheListSaysIt() async throws {
  let (offline, slow) = (ProjectRefusal.notSent(.offline), ProjectRefusal.refused(code: "scan_timeout"))
  let script = Script([nil, .refused(offline), .refused(slow)])
  let page = await scripted(script)
  await page.add()
  let request = try #require(await script.sent.first)
  for why in [offline, slow] {
    await page.addAgain()
    #expect(page.addition == .unknown(request, why))
  }
  await script.show([Script.row(request, .refused)])
  let running = Task { await page.run() }
  await until { page.addition == .taken(request) }
  running.cancel()
  // That the factory has it is no success. Its row says what came of it.
  #expect(page.added?.problem?.code == "team_in_use")
  // Why: with the next lost answer a refusal looked like a request under way again.
  await script.fallSilent()
  await page.list.refresh()
  #expect(!page.list.state.isFresh && page.added?.state == .known(.refused))

  let judged = Script([nil, .refused(.refused(code: "invalid_request"))])
  let other = await scripted(judged)
  await other.add()
  await other.addAgain()
  if case .refused = other.addition {} else { Issue.record("\(other.addition)") }
}

@MainActor @Test func aRepeatAfterTheOwnerLeftItStaysUnknownToo() async throws {
  let script = Script([nil, .refused(.notSent(.offline))])
  let page = await scripted(script)
  await page.add()
  page.closeAddition()
  await page.add()
  let sent = await script.sent
  #expect(sent.count == 2 && sent[0] == sent[1] && page.addition == .unknown(sent[0], .notSent(.offline)))
  await script.show([Script.row(sent[0], .checking)])
  let running = Task { await page.run() }
  await until { page.addition == .taken(sent[0]) }
  running.cancel()

  // A first attempt that never left the device is simply not done.
  let first = await scripted(Script([.refused(.notSent(.offline))]))
  await first.add()
  if case .refused = first.addition {} else { Issue.record("\(first.addition)") }
}

@MainActor @Test func aRepeatWaitsForAFactoryThatTakesRequests() async throws {
  let script = Script()
  let page = await scripted(script)
  await page.add()
  await script.show([], closed: "maintenance")
  await page.list.refresh()
  await page.addAgain()
  #expect(await script.sent.count == 1)
}

/// Why: after a new start nobody has said that it should be sent again.
@MainActor @Test func aNewStartSendsNothing() async throws {
  let script = Script()
  await scripted(script).add()
  let next = ProjectsController(script)
  let running = Task { await next.run() }
  let before = await script.lists
  await until { await script.lists > before + 3 }
  running.cancel()
  #expect(await script.sent.count == 1 && next.addition == .none)
}

/// Why: a list that was asked for before the request was sent can't have it, and would call it unknown.
@MainActor @Test func aLostAnswerIsLookedUpInAListAskedForAfterwards() async throws {
  let script = Script(arrives: true)
  let page = await scripted(script)
  await script.hold(true)
  let asking = Task { await page.list.refresh() }
  await until { await script.lists == 2 }
  await page.add()
  await asking.value
  if case .taken = page.addition {} else { Issue.record("\(page.addition)") }
  #expect(await script.lists == 3)
}

/// Why: a question that went away without an answer hid every stop and start, or came up again on the next page.
@MainActor @Test func aQuestionEndsInExactlyOneOfYesAndNo() async throws {
  let script = Script([.refused(.refused(code: "unroutable"))])
  let seen = ProjectRow(id: "a", name: "docs", project: "a", revision: "1", state: .known(.ready))
  await script.show([seen])
  let page = await scripted(script)
  page.ask(.stop, seen)
  page.closeQuestion()
  #expect(page.control == .none && page.confirm() == nil)
  #expect(await script.controls == 0)
  // The alert and the page close after the yes, too. Neither takes it back, nor what came of it.
  page.ask(.stop, seen)
  let sending = page.confirm()
  page.closeQuestion()
  if case .sending = page.control {} else { Issue.record("\(page.control)") }
  await sending?.value
  page.closeQuestion()
  if case .refused = page.control {} else { Issue.record("\(page.control)") }
  #expect(await script.controls == 1)
}

/// Why: a page that is closed while the factory is slow must not go on asking.
@MainActor @Test func aClosedPageAsksForNoReceipt() async throws {
  let script = Script()
  let seen = ProjectRow(id: "a", name: "docs", project: "a", revision: "1", state: .known(.ready))
  await script.show([seen])
  let page = await scripted(script)
  page.ask(.stop, seen)
  await page.confirm()?.value
  let running = Task { await page.run() }
  await until { await script.receipts > 2 }
  await script.hold(true)
  let before = await script.lists
  try await Task.sleep(for: .milliseconds(20))
  #expect(await script.lists <= before + 1)
  let asked = await script.receipts
  running.cancel()
  await script.hold(false)
  await running.value
  #expect(await script.receipts == asked)
}

#if DEBUG
  import FactoryStandIn
  @MainActor private func page(_ scenario: ProjectsScenario) async -> ProjectsController {
    let page = ProjectsController(StandInProjects(scenario, pace: 0.001))
    await page.list.refresh()
    return page
  }
  private func row(_ name: String, _ page: ProjectsController) async throws -> ProjectRow {
    try #require(await page.list.state.value?.rows.first { $0.name == name })
  }
  private let newsletter = ProjectForm(repository: "acme/journal", team: "NEWS")

  @MainActor @Test func anAdditionGoesItsWayInTheList() async throws {
    let page = await page(.nothing)
    #expect(!page.canAdd)
    page.form = newsletter
    await page.add()
    guard case .taken(let request) = page.addition else {
      Issue.record("\(page.addition)")
      return
    }
    for _ in 0..<2000 where try await row("journal", page).state != .known(.ready) { await page.list.refresh() }
    let made = try await row("journal", page)
    #expect(made.request == request.id && made.offer == .stop && made.isReadable)
  }

  /// Why: a stop ends a project's programs, so it needs a yes, and a refusal has to say what stands in the way.
  @MainActor @Test func aStopIsSentOnlyAfterAYesAndBoundToWhatWasSeen() async throws {
    let page = await page(.addLost)
    let seen = try await row("library-map", page)
    page.ask(.stop, seen)
    page.dismiss()
    await page.confirm()?.value
    await page.list.refresh()
    #expect(try await row("library-map", page).state == .known(.ready))

    page.ask(.stop, seen)
    await page.confirm()?.value
    #expect(page.control == .none)
    #expect(try await row("library-map", page).offer == .start)
    page.ask(.start, try await row("library-map", page))
    await page.confirm()?.value
    #expect(page.control == .none)
    #expect(try await row("library-map", page).state == .known(.ready))

    page.ask(.stop, seen)
    await page.confirm()?.value
    guard case .refused(let old, let why) = page.control else {
      Issue.record("\(page.control)")
      return
    }
    #expect(old.text(why).hasPrefix("The project has changed since you saw it."))
  }

  @MainActor @Test func aRefusedOrUnansweredStopSaysSo() async throws {
    let refused = await page(.stopRefused)
    refused.ask(.stop, try await row("library-map", refused))
    await refused.confirm()?.value
    guard case .refused(let control, let why) = refused.control else {
      Issue.record("\(refused.control)")
      return
    }
    #expect(control.text(why) == "LIB-7 is still open. Finish or cancel it, then stop the project.")

    // The receipt tells how it ended.
    let lost = await page(.stopAnswerLost)
    lost.ask(.stop, try await row("library-map", lost))
    await lost.confirm()?.value
    #expect(lost.control == .none)
    #expect(try await row("library-map", lost).state == .known(.paused))
  }

  /// Why: a button that the factory can only refuse, or that a form of the app itself would refuse, helps nobody.
  @MainActor @Test func nothingIsOfferedThatCantBeDone() async throws {
    let closed = await page(.closed)
    closed.form = newsletter
    #expect(!closed.canAdd && closed.list.state.value?.closedText != nil)
    await closed.add()
    #expect(closed.addition == .none)
    closed.ask(.stop, try await row("library-map", closed))
    #expect(closed.control == .none)
    #expect(await !page(.older).isOffered)
    #expect(await page(.notOwner).list.state == .failed(.gone))
    let silent = ProjectRow(id: "a", name: "a", project: "a", state: .known(.ready))
    #expect(ProjectList(rows: [silent]).hasNoControl && closed.list.state.value?.hasNoControl == false)
    let newer = await page(.newer)
    #expect(try await row("archive", newer).offer == nil)

    #expect(ProjectForm(repository: "https://github.com/acme/docs.git", team: "DOC").problems.isEmpty)
    let wrong = ProjectForm(repository: "docs", team: " ", name: "Docs")
    #expect(Set(wrong.problems.keys) == [.repository, .team, .name] && wrong.request() == nil)
  }

  /// Why: a refused change is about a project that still works. Alone in the list it would look like a project that failed.
  @MainActor @Test func aRefusedChangeStandsBesideItsProject() async throws {
    let list = try #require(await page(.everyday).list.state.value)
    let project = try #require(list.shown.first { $0.name == "library-map" })
    #expect(list.shown.filter { $0.name == "library-map" }.count == 1)
    #expect(list.refusedChanges(of: project).count == 1)
    // Without its project it is a row of its own.
    let alone = ProjectList(rows: list.rows.filter { $0.project != project.project })
    #expect(alone.shown.contains { $0.changeOf == project.project })
    // What was refused as an addition can be corrected.
    #expect(list.shown.first { $0.name == "handbook" }?.asForm?.repository == "acme/handbook")
  }
#endif
