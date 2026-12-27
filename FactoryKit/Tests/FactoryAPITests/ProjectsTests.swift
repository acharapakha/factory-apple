import Foundation
import Synchronization
import Testing

@testable import FactoryAPI
@testable import FactoryModel

private struct TestLogin: LoginStore {
  func token(for _: URL) -> String? { "made-up-login" }
  func keep(_: String, for _: URL) {}
  func forget(_: URL) {}
}

/// A factory whose projects can be listed, added, stopped and started.
private final class Hall: Sendable {
  struct World {
    var projects = ["proj-1"]
    var operations = ["ListInstanceProjects", "RequestProject"]
    var list = Data()
    /// The status and the code of a refusal.
    var refusal: (Int, String)?
    var losesReplies = false
    /// The recovery of a decline.
    var decline: (code: String, ref: String?)?
    var receipts: [String: Data] = [:]
    var namesOtherRequest = false
  }
  let world = Mutex(World())
  func set(_ change: (inout World) -> Void) { world.withLock { change(&$0) } }

  func serve() async throws -> LocalServer {
    let versions = #"{"bootstrap":1,"families":[{"family":"public","majors":[1],"current":1,"deprecated":[]}]}"#
    @Sendable func problem(_ code: String, _ status: Int) -> LocalServer.Answer {
      .init(status: status, type: "application/problem+json", body: Data(#"{"code":"\#(code)"}"#.utf8))
    }
    @Sendable func quoted(_ words: [String]) -> String { words.map { "\"\($0)\"" }.joined(separator: ",") }
    return try await LocalServer(whole: true) { [self] question in
      let now = world.withLock { $0 }
      let parts = question.path.split(separator: "/").map(String.init)
      if question.path == "/v1/capabilities" {
        let known = #""authorizedChoices":[\#(quoted(now.projects))],"operations":[\#(quoted(now.operations))]"#
        return .init(body: Data(#"{"versions":\#(versions),\#(known)}"#.utf8))
      }
      if parts.last == "capabilities" {
        let offered = #""operations":["GetCommand","ControlProjectLifecycle"],"channels":[]"#
        return .init(body: Data(#"{"projectId":"\#(parts[2])","name":"\#(parts[2])","versions":\#(versions),\#(offered)}"#.utf8))
      }
      if parts.contains("commands") {
        return now.receipts[parts.last ?? ""].map { .init(body: $0) } ?? problem("access_denied", 404)
      }
      if question.path == "/v1/instance/projects" { return .init(body: now.list) }
      guard let sent = question.json else { return nil }
      if let (status, code) = now.refusal { return problem(code, status) }
      if question.path == "/v1/instance/project-requests" {
        if now.losesReplies { return LocalServer.Answer.none }
        let id = now.namesOtherRequest ? UUID().uuidString : sent["requestId"] as? String ?? ""
        return (try? example("projects/RequestProjectResult/checking", ["requestId": id])).map { .init(status: 202, body: $0) }
      }
      guard parts.last == "lifecycle", let id = sent["commandId"] as? String else { return nil }
      let input: NSDictionary = [
        "operationName": "ControlProjectLifecycle", "target": parts[2], "payload": sent["payload"] ?? NSNull(),
        "preconditions": ["expectedRevision": sent["expectedRevision"] ?? NSNull()],
      ]
      let bytes = (try? JSONSerialization.data(withJSONObject: input, options: [.sortedKeys, .withoutEscapingSlashes])) ?? Data()
      var said: [String: Any] = [
        "projectId": parts[2], "commandId": id, "operationName": "ControlProjectLifecycle",
        "originalSchemaId": sent["schemaId"] ?? "", "normalizedInputDigest": HTTPSource.digest(bytes),
      ]
      if let (code, ref) = now.decline {
        let recovery = ref.map { ["variant": "ref", "recoveryRef": $0] } ?? ["variant": "none"]
        said.merge(["disposition": "declined", "resultingRef": NSNull(), "decline": ["code": code, "recovery": recovery]]) { $1 }
      }
      guard let receipt = try? example("commands/CommandReceipt/applied", said) else { return nil }
      set { $0.receipts[id] = receipt }
      return now.losesReplies ? LocalServer.Answer.none : .init(status: 202, body: receipt)
    }
  }
}

private func connect(_ server: LocalServer) async throws -> HTTPProjects {
  let transport = try #require(Transport(address: server.address, logins: TestLogin()))
  return HTTPProjects(transport, try await HTTPSource.discover(transport), askEvery: .seconds(5))
}
private let request = ProjectRequest(id: UUID(), repository: "acme/docs", team: "DOC", name: nil)

/// Why: one row of a newer factory must not take all other projects from the owner.
@Test func theListIsReadAlsoFromANewerFactory() async throws {
  let hall = Hall()
  let server = try await hall.serve()
  let source = try await connect(server)
  hall.set { $0.list = (try? example("projects/InstanceProjects/projects-and-requests")) ?? Data() }
  let known = try await source.projects()
  #expect(known.rows.map(\.name) == ["factory", "docs", "site"] && known.closed == "maintenance")
  #expect(known.rows[2].problem?.subject == "factory" && known.rows[2].asForm?.team == "Factory")

  let row = #"{"name":"docs","projectId":"p","revision":"3","state":"melting","added":{"a":1}}"#
  let refused = #"{"name":"docs","changeOf":"p","state":"refused","problem":{"step":"new","code":"new","ticket":"DOC-12"}}"#
  let grown = #"{"acceptsProjects":false,"closedBecause":"new","added":1,"projects":[\#(row),\#(refused),\#(refused)]}"#
  hall.set { $0.list = Data(grown.utf8) }
  let newer = try await source.projects()
  #expect(newer.rows.map(\.state) == [.other("melting"), .known(.refused), .known(.refused)] && newer.closed == "new")
  #expect(newer.refusedChanges(of: newer.rows[0]).first?.problem?.ticket == "DOC-12")
  #expect(Set(newer.rows.map(\.id)).count == 3)
  #expect(server.questions.last?.path == "/v1/instance/projects")
}

@Test func aProjectIsAskedForAsTheContractSays() async throws {
  let hall = Hall()
  let server = try await hall.serve()
  let source = try await connect(server)
  #expect(try await source.add(request) == .done)
  #expect(
    server.questions.last?.json == [
      "requestId": request.id.uuidString.lowercased(), "repository": "acme/docs", "linearTeam": "DOC",
    ])
  hall.set { $0.refusal = (403, "quarantined") }
  #expect(try await source.add(request) == .refused(.refused(code: "quarantined")))
  // The factory may have it, or answers for another one. Neither says that nothing was done.
  hall.set { $0.refusal = (503, "POLICY_STORE_UNAVAILABLE") }
  await #expect(throws: AnswerLost.self) { try await source.add(request) }
  hall.set { ($0.refusal, $0.namesOtherRequest) = (nil, true) }
  await #expect(throws: AnswerLost.self) { try await source.add(request) }
}

@Test func aStopNamesWhatWasSeenAndItsReceiptSaysHowItEnded() async throws {
  let hall = Hall()
  let server = try await hall.serve()
  let source = try await connect(server)
  func stop() throws -> ProjectControl {
    let row = ProjectRow(id: "a", name: "docs", project: "proj-1", revision: "3", state: .known(.ready))
    return try #require(ProjectControl(.stop, row))
  }
  #expect(try await source.control(try stop()) == .done)
  let sent = try #require(server.questions.last)
  #expect(sent.path == "/v1/projects/proj-1/lifecycle")
  #expect(sent.json?["payload"] as? NSDictionary == ["variant": "suspend"] && sent.json?["expectedRevision"] as? String == "3")

  hall.set { $0.decline = ("unroutable", "open_item:DOC-12") }
  #expect(try await source.control(try stop()) == .refused(.refused(code: "unroutable", ticket: "DOC-12")))
  hall.set { $0.decline = ("unroutable", "item-1") }
  #expect(try await source.control(try stop()) == .refused(.refused(code: "unroutable")))

  hall.set { ($0.decline, $0.losesReplies) = (nil, true) }
  let lost = try stop()
  await #expect(throws: AnswerLost.self) { try await source.control(lost) }
  #expect(try await source.outcome(of: lost) == .done)
  #expect(try await source.outcome(of: try stop()) == nil)
}

/// Why: without a project the app had no way in, and one that was added needed a new sign-in.
@MainActor @Test func anAddedProjectOpensInTheSameSignIn() async throws {
  let hall = Hall()
  hall.set { $0.projects = [] }
  let server = try await hall.serve()
  let suite = "projects-\(UUID().uuidString)"
  let settings = try #require(UserDefaults(suiteName: suite))
  defer { settings.removePersistentDomain(forName: suite) }
  let folder = URL.temporaryDirectory.appending(path: suite, directoryHint: .isDirectory)
  let session = FactorySession(logins: TestLogin(), settings: settings, folder: folder, askEvery: .milliseconds(20))
  await session.signIn(address: server.address.absoluteString, login: "made-up-login")
  guard case .choosing(let none) = session.state, none.isEmpty else {
    Issue.record("\(session.state)")
    return
  }
  let page = try #require(session.projects)
  await #expect(throws: SourceProblem.gone) { try await session.open(project: "proj-2") }
  // The first one opens by itself.
  hall.set { $0.projects = ["proj-1"] }
  let running = Task { await session.run() }
  defer { running.cancel() }
  for _ in 0..<500 {
    if case .open = session.state { break }
    try await Task.sleep(for: .milliseconds(20))
  }
  if case .open = session.state {} else { Issue.record("\(session.state)") }
  hall.set { $0.projects = ["proj-1", "proj-2"] }
  for id in ["proj-2", "proj-1"] {
    try await session.open(project: id)
    guard case .open = session.state else {
      Issue.record("\(session.state)")
      return
    }
    #expect(settings.string(forKey: "factoryProject") == id)
  }
  #expect(session.projects === page)
  #expect(await session.signOut())
  #expect(session.projects == nil)

  // An older factory has no such page, and nothing to choose from.
  hall.set { ($0.projects, $0.operations) = ([], []) }
  await session.signIn(address: server.address.absoluteString, login: "made-up-login")
  guard case .waiting(.gone) = session.state else {
    Issue.record("\(session.state)")
    return
  }
  #expect(session.projects?.isOffered == false)
}
