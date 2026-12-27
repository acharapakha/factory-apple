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

  /// Why: after a lost answer only the list knows whether the factory has the request. A second one would be another project.
  @MainActor @Test func aLostAnswerToAnAdditionIsLookedUpAndNeverSentAgainByItself() async throws {
    let arrived = await page(.addAnswerLost)
    arrived.form = newsletter
    await arrived.add()
    guard case .taken = arrived.addition else {
      Issue.record("\(arrived.addition)")
      return
    }

    let lost = await page(.addLost)
    lost.form = newsletter
    await lost.add()
    guard case .unknown(let request) = lost.addition else {
      Issue.record("\(lost.addition)")
      return
    }
    await lost.addAgain()
    #expect(lost.addition == .unknown(request))
  }

  @MainActor @Test func anAdditionGoesItsWayInTheList() async throws {
    let page = await page(.nothing)
    #expect(!page.canAdd)
    page.form = newsletter
    await page.add()
    guard case .taken(let request) = page.addition else {
      Issue.record("\(page.addition)")
      return
    }
    page.closeForm()
    #expect(page.form == ProjectForm())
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
    await page.confirm()
    await page.list.refresh()
    #expect(try await row("library-map", page).state == .known(.ready))

    page.ask(.stop, seen)
    await page.confirm()
    #expect(page.control == .none)
    #expect(try await row("library-map", page).offer == .start)

    page.ask(.stop, seen)
    await page.confirm()
    guard case .refused(let old, let why) = page.control else {
      Issue.record("\(page.control)")
      return
    }
    #expect(old.text(why).hasPrefix("The project has changed since you saw it."))
  }

  @MainActor @Test func aRefusedOrUnansweredStopSaysSo() async throws {
    let refused = await page(.stopRefused)
    refused.ask(.stop, try await row("library-map", refused))
    await refused.confirm()
    guard case .refused(let control, let why) = refused.control else {
      Issue.record("\(refused.control)")
      return
    }
    #expect(control.text(why) == "LIB-7 is still open. Finish or cancel it, then stop the project.")

    // The receipt tells how it ended.
    let lost = await page(.stopAnswerLost)
    lost.ask(.stop, try await row("library-map", lost))
    await lost.confirm()
    #expect(lost.control == .none)
    #expect(try await row("library-map", lost).state == .known(.paused))
  }

  /// Why: a button that the factory can only refuse, or that a form of the app itself would refuse, helps nobody.
  @MainActor @Test func nothingIsOfferedThatCantBeDone() async throws {
    let closed = await page(.closed)
    closed.form = newsletter
    #expect(!closed.canAdd && closed.list.state.value?.closedText != nil)
    await closed.add()
    #expect(closed.addition == .form)
    closed.ask(.stop, try await row("library-map", closed))
    #expect(closed.control == .none)
    #expect(await !page(.older).isOffered)
    #expect(await page(.notOwner).list.state == .failed(.gone))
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
