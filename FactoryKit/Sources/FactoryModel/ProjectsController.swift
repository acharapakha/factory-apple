import Foundation
import Observation

/// The way of one request for a project. It changes only through `apply`.
public enum ProjectAddition: Hashable, Sendable {
  /// Nothing is asked for, so the form can be sent.
  case none
  case sending(ProjectRequest, isRepeat: Bool)
  /// It may have arrived, and the list doesn't have it. Only the owner sends it again. The refusal is that of a repeat.
  case unknown(ProjectRequest, ProjectRefusal?)
  case refused(ProjectRequest, ProjectRefusal)
  /// The factory has it. Only the list says what comes of it.
  case taken(ProjectRequest)

  public enum Event: Hashable, Sendable {
    /// A repeat is one whose earlier answer was lost, also when the owner had left it at that.
    case send(ProjectRequest, isRepeat: Bool)
    case answered(ProjectRequest.ID, ProjectAnswer)
    case lost(ProjectRequest.ID)
    /// The owner has seen it, or leaves it at that.
    case close
  }
  @discardableResult
  public mutating func apply(_ event: Event) -> Bool {
    switch (self, event) {
    case (.none, .send(let request, let isRepeat)), (.refused, .send(let request, let isRepeat)):
      self = .sending(request, isRepeat: isRepeat)
    case (.unknown(let request, _), .send(let again, _)) where again == request: self = .sending(request, isRepeat: true)
    case (.sending(let request, _), .answered(let id, .done)) where id == request.id,
      (.unknown(let request, _), .answered(let id, .done)) where id == request.id:
      self = .taken(request)
    case (.sending(let request, let isRepeat), .answered(let id, .refused(let why))) where id == request.id:
      // Most refusals of a repeat say nothing about the attempt before it.
      self = isRepeat && !why.isAboutTheRequest ? .unknown(request, why) : .refused(request, why)
    case (.sending(let request, _), .lost(let id)) where id == request.id: self = .unknown(request, nil)
    case (.unknown, .close), (.refused, .close), (.taken, .close): self = .none
    default: return false
    }
    return true
  }
  /// Whether a new request can be made. One without an end comes first.
  public var isOpen: Bool {
    switch self {
    case .none, .refused: true
    case .sending, .unknown, .taken: false
    }
  }
}
extension ProjectRefusal {
  fileprivate var isAboutTheRequest: Bool {
    [.refused(code: "IDEMPOTENCY_CONFLICT"), .refused(code: "invalid_request")].contains(self)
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
    didSet { if form != oldValue, case .refused = addition { addition.apply(.close) } }
  }
  public private(set) var addition = ProjectAddition.none
  /// The requests whose answers were lost, until the factory is known to have them or not. The same content is never sent under a second ID.
  @ObservationIgnored private var unanswered: [ProjectRequest] = []
  public private(set) var control = ProjectControlState.none
  /// Whether an app shows the page over its screens.
  public var isShown = false
  @ObservationIgnored private let source: any ProjectsSource

  public init(_ source: any ProjectsSource, now: @escaping @Sendable () -> Date = { Date() }) {
    self.source = source
    list = ScreenController(changes: source.changes, now: now) { () throws(SourceProblem) in try await source.projects() }
  }

  /// The phone has left: the list and the form go at once, also while a request that is on its way still holds this.
  package func drop() {
    list.invalidate()
    (form, addition, control, unanswered) = (ProjectForm(), .none, .none, [])
  }

  /// False for an older factory. The page then says so and asks nothing.
  public var isOffered: Bool { source.isOffered }
  /// Whether a request can be sent now: the list is current, and the factory takes requests.
  public var takesRequests: Bool { isOffered && list.state.isFresh(at: list.now()) && list.state.value?.closed == nil }
  public var canAdd: Bool { takesRequests && addition.isOpen && form.problems.isEmpty }

  /// The row of the request that the factory has, also in an old answer: what was refused stays refused.
  public var added: ProjectRow? {
    if case .taken(let request) = addition { list.state.value?.rows.first { $0.request == request.id } } else { nil }
  }

  /// A view starts it with `.task`.
  public func run() async {
    guard isOffered else { return }
    await list.run { [weak self] in await self?.settle() }
  }

  /// Sends what the form says.
  public func add() async {
    guard canAdd, let request = form.request() else { return }
    await send(unanswered.first { form.request($0.id) == $0 } ?? request)
  }
  /// Sends the request whose answer was lost once more. The factory keeps it only once.
  public func addAgain() async {
    guard takesRequests, case .unknown(let request, _) = addition else { return }
    await send(request)
  }
  private func send(_ request: ProjectRequest) async {
    guard addition.apply(.send(request, isRepeat: unanswered.contains(request))) else { return }
    do throws(AnswerLost) {
      let answer = try await source.add(request)
      end(request, answer)
      if answer == .done { await list.refresh() }
    } catch {
      // A question from before could not have it.
      if list.isAsking { await list.refresh() }
      await list.refresh()
      if listed(request) != nil { return end(request, .done) }
      addition.apply(.lost(request.id))
      if !unanswered.contains(request) { unanswered.append(request) }
    }
  }
  private func end(_ request: ProjectRequest, _ answer: ProjectAnswer) {
    guard addition.apply(.answered(request.id, answer)) else { return }
    if case .unknown = addition { return }
    unanswered.removeAll { $0 == request }
    if answer == .done { form = ProjectForm() }
  }
  private func listed(_ request: ProjectRequest) -> ProjectRow? {
    list.state.isFresh ? list.state.value?.rows.first { $0.request == request.id } : nil
  }
  /// The owner has seen what came of the request, or leaves an unanswered one at that.
  public func closeAddition() { addition.apply(.close) }

  /// Asks the owner. Nothing is sent before `confirm`.
  public func ask(_ action: ProjectControl.Action, _ row: ProjectRow) {
    guard takesRequests, let control = ProjectControl(action, row) else { return }
    self.control.apply(.ask(control))
  }
  /// What the owner is being asked about.
  public var asked: ProjectControl? { if case .asking(let control) = control { control } else { nil } }
  /// The question has ended when this returns, so nothing that closes it afterwards takes the yes back.
  @discardableResult
  public func confirm() -> Task<Void, Never>? {
    guard case .asking(let control) = control, self.control.apply(.confirm) else { return nil }
    return Task { await send(control) }
  }
  private func send(_ control: ProjectControl) async {
    do throws(AnswerLost) {
      self.control.apply(.answered(control.id, try await source.control(control)))
    } catch {
      self.control.apply(.lost(control.id))
      await settle()
    }
    await list.refresh()
  }
  public func dismiss() { control.apply(.dismiss) }
  /// The question went away, with an answer or without one. Without one that is a no.
  public func closeQuestion() { if asked != nil { dismiss() } }

  /// After each answer of the list, as long as the page is there.
  private func settle() async {
    if case .unknown(let request, _) = addition, listed(request) != nil { end(request, .done) }
    guard case .unknown(let control) = control, !Task.isCancelled else { return }
    if let answer = try? await source.outcome(of: control) { self.control.apply(.answered(control.id, answer)) }
  }
}
