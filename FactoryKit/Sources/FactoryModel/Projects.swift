import Foundation

/// A project of the factory, or a request to add or change one.
public struct ProjectRow: Identifiable, Hashable, Sendable {
  public enum State: String, CaseIterable, Sendable {
    case checking
    case settingUp = "setting_up"
    case starting, ready, down
    /// The owner has stopped it.
    case paused
    case refused, archived
  }
  public struct Team: Hashable, Sendable {
    public let key: String
    public let name: String
    public init(key: String, name: String) { (self.key, self.name) = (key, name) }
  }
  public struct Problem: Hashable, Sendable {
    public let code: String
    public let step: String
    /// The project that has what was asked for.
    public let subject: String?
    public let ticket: TicketKey?
    /// The teams that the name could mean.
    public let teams: [Team]
    public init(code: String, step: String, subject: String? = nil, ticket: TicketKey? = nil, teams: [Team] = []) {
      (self.code, self.step, self.subject, self.ticket, self.teams) = (code, step, subject, ticket, teams)
    }
  }
  public let id: String
  public let name: String
  /// Nil until the factory has made the project.
  public let project: String?
  /// What a stop or a start has seen. Nil from a factory that is older than both.
  public let revision: String?
  /// Whether the project is known to offer a stop and a start to this login.
  public let isControlled: Bool
  /// Only for the login that has asked.
  public let request: UUID?
  /// The project that a request wants to change. This alone tells a change from an addition.
  public let changeOf: String?
  public let repository: String?
  public let team: String?
  public let state: Open<State>
  public let since: Date?
  public let problem: Problem?

  public init(
    id: String, name: String, project: String? = nil, revision: String? = nil, isControlled: Bool = true,
    request: UUID? = nil,
    changeOf: String? = nil, repository: String? = nil, team: String? = nil, state: Open<State>, since: Date? = nil,
    problem: Problem? = nil
  ) {
    (self.id, self.name, self.project, self.revision, self.request) = (id, name, project, revision, request)
    (self.changeOf, self.repository, self.team, self.state) = (changeOf, repository, team, state)
    (self.since, self.problem, self.isControlled) = (since, problem, isControlled)
  }

  /// Whether its board can be opened.
  public var isReadable: Bool {
    project != nil && [.known(.ready), .known(.down), .known(.paused), .known(.archived)].contains(state)
  }
  /// What can be asked of it now, or nil.
  public var offer: ProjectControl.Action? {
    guard isControlled, project != nil, revision != nil else { return nil }
    return switch state {
    case .known(.ready), .known(.down): .stop
    case .known(.paused): .start
    default: nil
    }
  }
  /// The refused addition as a form to correct and send anew.
  public var asForm: ProjectForm? {
    guard state == .known(.refused), changeOf == nil, let repository, let team else { return nil }
    return ProjectForm(repository: repository, team: team, name: name)
  }
}

public struct ProjectList: Hashable, Sendable {
  public let rows: [ProjectRow]
  /// Why nothing about projects can be asked for now.
  public let closed: String?
  /// The rows to show, without the refused changes that stand beside their project.
  public let shown: [ProjectRow]
  private let refused: [String: [ProjectRow]]

  public init(rows: [ProjectRow], closed: String? = nil) {
    (self.rows, self.closed) = (rows, closed)
    let projects = Set(rows.compactMap(\.project))
    func changed(_ row: ProjectRow) -> String? {
      guard row.project == nil, row.state == .known(.refused), let project = row.changeOf else { return nil }
      return projects.contains(project) ? project : nil
    }
    shown = rows.filter { changed($0) == nil }
    refused = Dictionary(grouping: rows.filter { changed($0) != nil }) { $0.changeOf ?? "" }
  }
  /// A factory that is older than the stop and the start gives no project a revision.
  public var hasNoControl: Bool {
    let settled = rows.filter { $0.project != nil && [.known(.ready), .known(.down), .known(.paused)].contains($0.state) }
    return !settled.isEmpty && settled.allSatisfy { $0.revision == nil }
  }
  public func refusedChanges(of row: ProjectRow) -> [ProjectRow] { row.project.flatMap { refused[$0] } ?? [] }
}

/// What the owner writes to add a project.
public struct ProjectForm: Hashable, Sendable {
  public enum Field: Hashable, Sendable { case repository, team, name }
  public var repository: String
  public var team: String
  /// Empty for the name that the factory makes of the repository.
  public var name: String
  public init(repository: String = "", team: String = "", name: String = "") {
    (self.repository, self.team, self.name) = (repository, team, name)
  }

  /// The fields that the factory would not take, with what to write. The factory checks all of it again.
  public var problems: [Field: String] {
    var found: [Field: String] = [:]
    let (repository, team, name) = trimmed
    if repository.wholeMatch(of: /(https:\/\/github\.com\/)?[A-Za-z0-9-]{1,39}\/[A-Za-z0-9._-]{1,104}\/?/.ignoresCase()) == nil {
      found[.repository] = "Write the owner and the repository, such as acme/docs, or the address on GitHub."
    }
    if team.isEmpty || team.unicodeScalars.count > 100 { found[.team] = "Write the key or the full name of the Linear team." }
    if !name.isEmpty, name.wholeMatch(of: /[a-z][a-z0-9-]{0,63}/) == nil {
      found[.name] = "Use small letters, digits and hyphens, and begin with a letter."
    }
    return found
  }
  /// Nil while something has to be corrected.
  public func request(_ id: UUID = UUID()) -> ProjectRequest? {
    guard problems.isEmpty else { return nil }
    let (repository, team, name) = trimmed
    return ProjectRequest(id: id, repository: repository, team: team, name: name.isEmpty ? nil : name)
  }
  private var trimmed: (String, String, String) {
    let parts = [repository, team, name].map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
    return (parts[0], parts[1], parts[2])
  }
}

/// The factory stores a request once by its ID, so the same one can be sent again.
public struct ProjectRequest: Identifiable, Hashable, Sendable {
  public let id: UUID
  public let repository: String
  public let team: String
  public let name: String?
  public init(id: UUID, repository: String, team: String, name: String?) {
    (self.id, self.repository, self.team, self.name) = (id, repository, team, name)
  }
}

/// A stop or a start, bound to what the owner saw.
public struct ProjectControl: Identifiable, Hashable, Sendable {
  public enum Action: String, Sendable { case stop, start }
  public let id: UUID
  public let action: Action
  public let project: String
  public let name: String
  public let revision: String
  /// Nil when the row doesn't offer it.
  public init?(_ action: Action, _ row: ProjectRow, id: UUID = UUID()) {
    guard row.offer == action, let project = row.project, let revision = row.revision else { return nil }
    (self.id, self.action, self.project, self.name, self.revision) = (id, action, project, row.name, revision)
  }
}

public enum ProjectRefusal: Hashable, Sendable {
  /// It surely never left this device.
  case notSent(SourceProblem)
  case refused(code: String, ticket: TicketKey? = nil)
}
public enum ProjectAnswer: Hashable, Sendable {
  case done
  case refused(ProjectRefusal)
}

/// The projects of a whole factory. It belongs to a login and not to one project, so it answers also when none is ready.
public protocol ProjectsSource: Sendable {
  /// False for an older factory, which can't list or add projects.
  var isOffered: Bool { get }
  func projects() async throws(SourceProblem) -> ProjectList
  /// Sent as often as it is called. `done` says only that the factory has the request; the list says what came of it.
  func add(_ request: ProjectRequest) async throws(AnswerLost) -> ProjectAnswer
  func control(_ control: ProjectControl) async throws(AnswerLost) -> ProjectAnswer
  /// What became of a stop or a start, or nil when the factory gives no receipt for it. This never sends it.
  func outcome(of control: ProjectControl) async throws(SourceProblem) -> ProjectAnswer?
  /// Gives a sign whenever it is worth asking again.
  func changes() -> AsyncStream<Void>
}
