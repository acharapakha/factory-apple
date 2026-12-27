import FactoryModel
import Foundation

/// The projects of the real factory.
struct HTTPProjects: ProjectsSource {
  private let transport: Transport
  let isOffered: Bool
  /// Whether the factory can stop and start a project. Nil when it has no project that says so.
  private let controls: Bool?
  private let every: Duration

  init(_ transport: Transport, _ offer: FactoryOffer, askEvery every: Duration) {
    (self.transport, self.every) = (transport, every)
    isOffered = ["ListInstanceProjects", "RequestProject"].allSatisfy(offer.operations.contains)
    controls = offer.projects.isEmpty ? nil : offer.projects.contains { $0.operations.contains(Self.lifecycle) }
  }

  func projects() async throws(SourceProblem) -> ProjectList {
    let list = try await transport.ask(Wire.listInstanceProjects())
    var ids: Set<String> = []
    let rows = list.projects.enumerated().map { place, row in
      // An ID of the factory where there is one. A refusal that somebody else asked for has none.
      let known = row.projectId ?? row.requestId ?? "\(row.name) \(row.since?.timeIntervalSince1970 ?? 0)"
      let id = ids.insert(known).inserted ? known : "\(known) \(place)"
      return ProjectRow(row, id: id, isControlled: controls != false)
    }
    return ProjectList(rows: rows, closed: list.acceptsProjects ? nil : list.closedBecause?.word ?? "unknown")
  }

  func add(_ request: ProjectRequest) async throws(AnswerLost) -> ProjectAnswer {
    let body = Wire.RequestProjectInput(
      requestId: request.id.wire, repository: request.repository, linearTeam: request.team, name: request.name)
    switch await transport.send(Wire.requestProject(body)) {
    case .answered(let taken):
      guard taken.requestId == body.requestId else { throw AnswerLost() }
      return .done
    case .refused(let code): return .refused(.refused(code: code))
    case .notSent(let problem): return .refused(.notSent(problem))
    case .lost: throw AnswerLost()
    }
  }

  // MARK: Stop and start

  private static let lifecycle = "ControlProjectLifecycle"

  func control(_ control: ProjectControl) async throws(AnswerLost) -> ProjectAnswer {
    switch await transport.send(write(control)) {
    case .answered(let receipt):
      guard let answer = answer(receipt, to: control) else { throw AnswerLost() }
      return answer
    case .refused(let code): return .refused(.refused(code: code))
    case .notSent(let problem): return .refused(.notSent(problem))
    case .lost: throw AnswerLost()
    }
  }
  func outcome(of control: ProjectControl) async throws(SourceProblem) -> ProjectAnswer? {
    do throws(SourceProblem) {
      let receipt = try await transport.ask(Wire.getCommand(projectId: control.project, commandId: control.id.wire))
      return answer(receipt, to: control)
    } catch {
      if error == .gone { return nil }
      throw error
    }
  }
  private func write(_ control: ProjectControl) -> Write<Wire.ProjectLifecycleCommand> {
    Wire.controlProjectLifecycle(
      projectId: control.project, command: control.id, expectedRevision: control.revision,
      payload: control.action == .stop ? .suspend : .resume)
  }
  /// Nil for a receipt that settles nothing.
  private func answer(_ receipt: Wire.CommandReceipt, to control: ProjectControl) -> ProjectAnswer? {
    let write = write(control)
    let input = HTTPSource.Input(
      operationName: write.operation, target: control.project, preconditions: ["expectedRevision": control.revision],
      payload: write.body.payload)
    guard let digest = input.digest,
      HTTPSource.isSound(receipt, of: control.project, control.id, write.operation, write.body.schemaId, digest)
    else { return nil }
    switch receipt.disposition {
    case .known(.applied): return .done
    case .known(.declined):
      let start = "open_item:"
      let named: String? = if case .ref(let ref) = receipt.decline?.recovery { ref.recoveryRef } else { nil }
      // Without the start it is the ID of an item, which says nothing to anybody.
      let ticket = named.flatMap { $0.hasPrefix(start) ? TicketKey(String($0.dropFirst(start.count))) : nil }
      return .refused(.refused(code: receipt.decline?.code.word ?? "declined", ticket: ticket))
    case .known(.accepted), .other: return nil
    }
  }

  func changes() -> AsyncStream<Void> {
    let (stream, continuation) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
    let ticking = Task { [every] in
      while (try? await Task.sleep(for: every)) != nil { continuation.yield() }
    }
    continuation.onTermination = { _ in ticking.cancel() }
    return stream
  }
}

extension ProjectRow {
  fileprivate init(_ row: Wire.InstanceProjects.Project, id: String, isControlled: Bool) {
    self.init(
      id: id, name: row.name, project: row.projectId, revision: isControlled ? row.revision : nil,
      request: row.requestId.flatMap(UUID.init), changeOf: row.changeOf, repository: row.repository, team: row.linearTeam,
      state: Open(row.state.word), since: row.since,
      problem: row.problem.map { problem in
        Problem(
          code: problem.code.word, step: problem.step.word, subject: problem.subject,
          ticket: problem.ticket.map { TicketKey($0) },
          teams: (problem.matches ?? []).map { Team(key: $0.key, name: $0.name) })
      })
  }
}
