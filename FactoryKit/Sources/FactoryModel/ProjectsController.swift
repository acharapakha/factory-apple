import Foundation
import Observation

/// The way of one request for a project. It changes only through `apply`.
public enum ProjectAddition: Hashable, Sendable {
  case form
  case sending(ProjectRequest)
  /// It may have arrived. The list is asked, for each request is in it.
  case looking(ProjectRequest)
  /// The list doesn't have it. Only the owner sends it again.
  case unknown(ProjectRequest)
  case refused(ProjectRequest, ProjectRefusal)
  case taken(ProjectRequest)

  public enum Event: Hashable, Sendable {
    case send(ProjectRequest)
    case answered(ProjectRequest.ID, ProjectAnswer)
    case lost(ProjectRequest.ID)
    case notListed(ProjectRequest.ID)
    /// The form is closed, or something in it is changed.
    case edit
  }
  @discardableResult
  public mutating func apply(_ event: Event) -> Bool {
    switch (self, event) {
    case (.form, .send(let request)), (.refused, .send(let request)): self = .sending(request)
    case (.unknown(let request), .send(let again)) where again == request: self = .sending(request)
    case (.sending(let request), .answered(let id, let answer)) where id == request.id,
      (.looking(let request), .answered(let id, let answer)) where id == request.id,
      (.unknown(let request), .answered(let id, let answer)) where id == request.id:
      self = if case .refused(let why) = answer { .refused(request, why) } else { .taken(request) }
    case (.sending(let request), .lost(let id)) where id == request.id: self = .looking(request)
    case (.looking(let request), .notListed(let id)) where id == request.id: self = .unknown(request)
    case (.refused, .edit), (.unknown, .edit), (.taken, .edit): self = .form
    default: return false
    }
    return true
  }
  public var isUnderWay: Bool {
    switch self {
    case .sending, .looking: true
    case .form, .unknown, .refused, .taken: false
    }
  }
}

/// The way of one stop or start. It changes only through `apply`, and nothing is sent without `confirm`.
public enum ProjectControlState: Hashable, Sendable {
  case none
  case asking(ProjectControl)
  case sending(ProjectControl)
  case unknown(ProjectControl)
  case refused(ProjectControl, ProjectRefusal)

  public enum Event: Hashable, Sendable {
    case ask(ProjectControl)
    case confirm
    case answered(ProjectControl.ID, ProjectAnswer)
    case lost(ProjectControl.ID)
    case dismiss
  }
  @discardableResult
  public mutating func apply(_ event: Event) -> Bool {
    switch (self, event) {
    case (.none, .ask(let control)): self = .asking(control)
    case (.asking(let control), .confirm): self = .sending(control)
    case (.sending(let control), .answered(let id, let answer)) where id == control.id,
      (.unknown(let control), .answered(let id, let answer)) where id == control.id:
      self = if case .refused(let why) = answer { .refused(control, why) } else { .none }
    case (.sending(let control), .lost(let id)) where id == control.id: self = .unknown(control)
    case (.asking, .dismiss), (.unknown, .dismiss), (.refused, .dismiss): self = .none
    default: return false
    }
    return true
  }
  public var control: ProjectControl? {
    switch self {
    case .none: nil
    case .asking(let control), .sending(let control), .unknown(let control), .refused(let control, _): control
    }
  }
}

/// The page with the projects. This device notes nothing of what is sent: a request is in the list by its ID, and a stop
/// or a start names the revision that it has seen, so an old one changes nothing. After a new start of the app the list
/// alone says how things stand, and nothing is sent again by itself.
@MainActor @Observable
public final class ProjectsController {
  public let list: ScreenController<ProjectList>
  public var form = ProjectForm() {
    didSet { if form != oldValue { addition.apply(.edit) } }
  }
  public private(set) var addition = ProjectAddition.form
  public private(set) var control = ProjectControlState.none
  @ObservationIgnored private let source: any ProjectsSource

  public init(_ source: any ProjectsSource, now: @escaping @Sendable () -> Date = { Date() }) {
    self.source = source
    list = ScreenController(changes: source.changes, now: now) { () throws(SourceProblem) in try await source.projects() }
  }

  /// False for an older factory. The page then says so and asks nothing.
  public var isOffered: Bool { source.isOffered }
  /// Whether a request can be sent now: the list is current, and the factory takes requests.
  public var takesRequests: Bool { isOffered && list.state.isFresh(at: list.now()) && list.state.value?.closed == nil }
  public var canAdd: Bool { takesRequests && !addition.isUnderWay && form.problems.isEmpty }

  /// A view starts it with `.task`.
  public func run() async {
    guard isOffered else { return }
    let asking = Task { [weak self, changes = source.changes()] in
      for await _ in changes { await self?.askAgain() }
    }
    defer { asking.cancel() }
    await list.run()
  }

  /// Sends what the form says.
  public func add() async {
    guard canAdd, let request = form.request(sameAs(addition)) else { return }
    await send(request)
  }
  /// An unchanged form keeps its ID after a refusal, so that the factory can never have it twice. The one that the factory
  /// knows with other details gets a new one.
  private func sameAs(_ addition: ProjectAddition) -> UUID {
    guard case .refused(let request, let why) = addition, why != .refused(code: "IDEMPOTENCY_CONFLICT") else { return UUID() }
    return request.id
  }
  /// Sends the request whose answer was lost once more. The factory keeps it only once.
  public func addAgain() async {
    guard case .unknown(let request) = addition else { return }
    await send(request)
  }
  private func send(_ request: ProjectRequest) async {
    guard addition.apply(.send(request)) else { return }
    do throws(AnswerLost) {
      addition.apply(.answered(request.id, try await source.add(request)))
    } catch {
      addition.apply(.lost(request.id))
      // A question from before could not have it.
      await list.refresh()
      await list.refresh()
      if !isListed(request) { addition.apply(.notListed(request.id)) }
    }
    if isListed(request) { addition.apply(.answered(request.id, .done)) }
    if case .taken = addition { await list.refresh() }
  }
  private func isListed(_ request: ProjectRequest) -> Bool {
    list.state.isFresh && list.state.value?.rows.contains { $0.request == request.id } == true
  }
  /// The owner has seen what came of the form. It is empty after a request that the factory has.
  public func closeForm() {
    if case .taken = addition { form = ProjectForm() }
    addition.apply(.edit)
  }

  /// Asks the owner. Nothing is sent before `confirm`.
  public func ask(_ action: ProjectControl.Action, _ row: ProjectRow) {
    guard takesRequests, let control = ProjectControl(action, row) else { return }
    self.control.apply(.ask(control))
  }
  public func confirm() async {
    guard case .asking(let control) = control, self.control.apply(.confirm) else { return }
    do throws(AnswerLost) {
      self.control.apply(.answered(control.id, try await source.control(control)))
    } catch {
      self.control.apply(.lost(control.id))
      await askAgain()
    }
    await list.refresh()
  }
  public func dismiss() { control.apply(.dismiss) }

  private func askAgain() async {
    if case .unknown(let request) = addition, isListed(request) { addition.apply(.answered(request.id, .done)) }
    guard case .unknown(let control) = control else { return }
    if let answer = try? await source.outcome(of: control) { self.control.apply(.answered(control.id, answer)) }
  }
}
