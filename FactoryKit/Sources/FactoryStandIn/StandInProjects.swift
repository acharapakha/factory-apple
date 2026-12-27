// No release has a made-up factory in it.
#if DEBUG
  import FactoryModel
  import Foundation

  /// The made-up situations of the page with the projects. Start an app in one with `-projects <name>`.
  public enum ProjectsScenario: String, CaseIterable, Identifiable, Sendable {
    /// Each state once, with a refused addition and a refused change.
    case everyday
    /// The factory has no project yet.
    case nothing
    /// The factory is being updated, so nothing can be asked for.
    case closed
    /// A name that means several teams.
    case ambiguous
    /// The request arrives, but its answer is lost.
    case addAnswerLost
    /// The request never arrives, and neither does an answer.
    case addLost
    /// A ticket is open, so the project can't be stopped.
    case stopRefused
    /// A stop arrives, but its answer is lost.
    case stopAnswerLost
    /// A newer factory with a state and a reason that this app doesn't know.
    case newer
    /// A factory that can't list or add projects.
    case older
    /// This login may not see all projects.
    case notOwner
    case offline

    public var id: String { rawValue }
    public static var fromLaunch: ProjectsScenario? {
      UserDefaults.standard.string(forKey: "projects").map { ProjectsScenario(rawValue: $0) ?? .everyday }
    }
  }

  /// Projects that exist only in this process. An added one goes its way in some seconds.
  public actor StandInProjects: ProjectsSource {
    public nonisolated let isOffered: Bool
    private let scenario: ProjectsScenario
    /// How many seconds a second of a scenario takes. Tests make it short.
    private let pace: Double
    private var rows: [ProjectRow]
    private var receipts: [UUID: ProjectAnswer] = [:]

    public init(_ scenario: ProjectsScenario = .everyday, pace: Double = 1, now: Date = Date()) {
      (self.scenario, self.pace) = (scenario, pace)
      isOffered = scenario != .older
      rows = Self.rows(scenario, now)
    }

    private static func rows(_ scenario: ProjectsScenario, _ now: Date) -> [ProjectRow] {
      func project(_ name: String, _ state: ProjectRow.State, changeOf: String? = nil) -> ProjectRow {
        ProjectRow(
          id: "project-\(name)", name: name, project: "project-\(name)", revision: changeOf == nil ? "1" : nil,
          changeOf: changeOf, state: .known(state), since: now.addingTimeInterval(-90))
      }
      func refused(_ name: String, _ problem: ProjectRow.Problem) -> ProjectRow {
        ProjectRow(
          id: "refused-\(name)", name: name, request: UUID(), repository: "acme/\(name)", team: "Docs",
          state: .known(.refused), since: now.addingTimeInterval(-300), problem: problem)
      }
      let ready = project("library-map", .ready)
      switch scenario {
      case .nothing: return []
      case .ambiguous:
        let teams = [ProjectRow.Team(key: "DOC", name: "Docs"), .init(key: "DOCS", name: "Docs of the library")]
        return [ready, refused("handbook", .init(code: "team_ambiguous", step: "checking", teams: teams))]
      case .newer:
        return [
          ready,
          ProjectRow(id: "a", name: "archive", project: "project-archive", revision: "1", state: .other("melting")),
          refused("handbook", .init(code: "moon_phase", step: "checking")),
        ]
      case .everyday, .closed:
        return [
          ready, project("reading-room", .down), project("old-catalogue", .paused), project("museum", .archived),
          project("shop", .settingUp, changeOf: "project-shop"),
          ProjectRow(
            id: "added-newsletter", name: "newsletter", request: UUID(), repository: "acme/newsletter", team: "NEWS",
            state: .known(.checking), since: now.addingTimeInterval(-5)),
          refused("handbook", .init(code: "team_in_use", step: "checking", subject: "library-map")),
          ProjectRow(
            id: "change-library-map", name: "library-map", changeOf: "project-library-map", state: .known(.refused),
            since: now.addingTimeInterval(-600), problem: .init(code: "ticket_open", step: "checking", ticket: "LIB-7")),
        ]
      default: return [ready, project("old-catalogue", .paused)]
      }
    }

    public func projects() async throws(SourceProblem) -> ProjectList {
      await wait(0.2)
      switch scenario {
      case .offline: throw .offline
      case .notOwner: throw .gone
      default: return ProjectList(rows: rows, closed: scenario == .closed ? "maintenance" : nil)
      }
    }

    public func add(_ request: ProjectRequest) async throws(AnswerLost) -> ProjectAnswer {
      await wait(0.5)
      if scenario == .addLost { throw AnswerLost() }
      if scenario == .closed { return .refused(.refused(code: "POLICY_STORE_UNAVAILABLE")) }
      if !rows.contains(where: { $0.request == request.id }) {
        let name = request.name ?? request.repository.split(separator: "/").last?.lowercased() ?? "project"
        let isTaken = rows.contains { $0.name == name && $0.project != nil }
        func row(_ state: ProjectRow.State, project: String? = nil, _ problem: ProjectRow.Problem? = nil) -> ProjectRow {
          ProjectRow(
            id: request.id.uuidString, name: name, project: project, revision: state == .ready ? "1" : nil,
            request: request.id, repository: request.repository, team: request.team, state: .known(state), since: Date(),
            problem: problem)
        }
        rows.append(row(.checking))
        let made = "project-\(name)"
        let way =
          isTaken
          ? [row(.refused, .init(code: "name_in_use", step: "checking", subject: name))]
          : [row(.settingUp, project: made), row(.starting, project: made), row(.ready, project: made)]
        Task {
          for next in way {
            await wait(3)
            replace(next)
          }
        }
      }
      if scenario == .addAnswerLost { throw AnswerLost() }
      return .done
    }
    private func replace(_ row: ProjectRow) {
      if let place = rows.firstIndex(where: { $0.id == row.id }) { rows[place] = row }
    }

    public func control(_ control: ProjectControl) async throws(AnswerLost) -> ProjectAnswer {
      await wait(0.5)
      let answer = answer(to: control)
      receipts[control.id] = answer
      if scenario == .stopAnswerLost { throw AnswerLost() }
      return answer
    }
    private func answer(to control: ProjectControl) -> ProjectAnswer {
      guard let row = rows.first(where: { $0.project == control.project }), row.revision == control.revision,
        row.offer == control.action
      else { return .refused(.refused(code: "stale_revision")) }
      if scenario == .stopRefused, control.action == .stop {
        return .refused(.refused(code: "unroutable", ticket: "LIB-7"))
      }
      replace(
        ProjectRow(
          id: row.id, name: row.name, project: row.project, revision: "\((Int(control.revision) ?? 0) + 1)",
          request: row.request, repository: row.repository, team: row.team,
          state: .known(control.action == .stop ? .paused : .ready), since: Date()))
      return .done
    }
    public func outcome(of control: ProjectControl) async throws(SourceProblem) -> ProjectAnswer? {
      await wait(0.2)
      return receipts[control.id]
    }

    public nonisolated func changes() -> AsyncStream<Void> {
      let (stream, continuation) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
      let ticking = Task { [pace] in
        while (try? await Task.sleep(for: .seconds(2 * pace))) != nil { continuation.yield() }
      }
      continuation.onTermination = { _ in ticking.cancel() }
      return stream
    }
    private func wait(_ seconds: Double) async { try? await Task.sleep(for: .seconds(seconds * pace)) }
  }
#endif
