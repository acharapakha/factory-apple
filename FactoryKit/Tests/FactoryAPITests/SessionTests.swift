@testable import FactoryModel
import Foundation
import Synchronization
import Testing

@testable import FactoryAPI

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif
import FactoryEntry
import SwiftUI

/// Holds back a call to the device's store until the test goes on.
private final class Pause: Sendable {
  let isReached = Mutex(false)
  let goOn = DispatchSemaphore(value: 0)
  func wait() {
    isReached.withLock { $0 = true }
    goOn.wait()
  }
}

/// Keeps logins in memory. It can refuse to, like a Mac app without a team.
private final class MemoryLogins: LoginStore {
  struct Full: Error {}
  let keepsForever = Mutex(false)
  /// Runs while a login is being removed.
  let removing = Mutex<(@Sendable () -> Void)?>(nil)
  /// Runs while this login is being written.
  let keeping = Mutex<(@Sendable (String) -> Void)?>(nil)
  /// Runs when one was written or removed.
  let changed = Mutex<(@Sendable () -> Void)?>(nil)
  let kept = Mutex<[URL: String]>([:])
  let refuses: Mutex<Bool>
  init(refuses: Bool = false) { self.refuses = Mutex(refuses) }
  func token(for factory: URL) -> String? {
    #expect(!Thread.isMainThread)
    return kept.withLock { $0[factory] }
  }
  func keep(_ token: String, for factory: URL) throws {
    #expect(!Thread.isMainThread)
    keeping.withLock { $0 }?(token)
    if refuses.withLock({ $0 }) { throw Full() }
    kept.withLock { $0[factory] = token }
    changed.withLock { $0 }?()
  }
  func forget(_ factory: URL) throws {
    #expect(!Thread.isMainThread)
    removing.withLock { $0 }?()
    if keepsForever.withLock({ $0 }) { throw Full() }
    kept.withLock { $0[factory] = nil }
    changed.withLock { $0 }?()
  }
}

/// A factory that knows its logins and shows a receipt only to whoever sent the command.
private final class Gate: Sendable {
  struct World {
    var people = ["made-up-1": "alice"]
    var projects = ["proj-1"]
    /// Paths that get no answer for now.
    var holds: String?
    /// The digest of each command, for each person. Two people can have one with the same ID.
    var sent: [String: [String: String]] = [:]
    /// How far each command is. Without that there is no receipt.
    var disposition: String?
    var hasNoReceipt: Set<String> = []
    /// What a command is, when it is no start.
    var kinds: [String: FactoryCommand.Kind] = [:]
    /// Receipts can't be read for now.
    var isBroken = false
  }
  let world = Mutex(World())
  func set(_ change: (inout World) -> Void) { world.withLock { change(&$0) } }

  func serve() async throws -> LocalServer {
    let versions = #"{"bootstrap":1,"families":[{"family":"public","majors":[1],"current":1,"deprecated":[]}]}"#
    return try await LocalServer(whole: true) { [self] question in
      func problem(_ code: String, _ status: Int) -> LocalServer.Answer {
        .init(status: status, type: "application/problem+json", body: Data(#"{"code":"\#(code)"}"#.utf8))
      }
      func answer(_ json: String) -> LocalServer.Answer { .init(body: Data(json.utf8)) }
      while world.withLock({ $0.holds.map(question.path.contains) == true }) { Thread.sleep(forTimeInterval: 0.005) }
      let known = world.withLock { $0.people }.first { question.head.contains("Bearer \($0.key)\r\n") }
      guard let person = known?.value else { return problem("unauthenticated", 401) }
      if question.path == "/v1/capabilities" {
        let ids = world.withLock { $0.projects }.map { "\"\($0)\"" }.joined(separator: ",")
        return answer(#"{"versions":\#(versions),"authorizedChoices":[\#(ids)],"operations":[]}"#)
      }
      let parts = question.path.split(separator: "/").map(String.init)
      if parts.last == "capabilities" {
        let id = parts[2]
        return answer(
          #"{"projectId":"\#(id)","name":"Name of \#(id)","versions":\#(versions),"operations":["SubmitIntake","GetTicket","GetTicketQueue","GetCommand"],"channels":[]}"#
        )
      }
      if parts.last == "tickets" { return (try? queue(change: ["projectId": parts[2]])).map { .init(body: $0) } }
      if let sent = question.json, let id = sent["commandId"] as? String,
        let ticket = (sent["payload"] as? NSDictionary)?["ticketRef"] as? String
      {
        let input =
          #"{"operationName":"SubmitIntake","payload":{"ticketRef":"\#(ticket)"},"preconditions":{"expectedRevision":"\#(textRevision)"},"target":"\#(ticket)"}"#
        set { $0.sent[person, default: [:]][id] = HTTPSource.digest(Data(input.utf8)) }
      }
      guard parts.contains("commands"), let id = parts.last else { return LocalServer.Answer.none }
      let world = world.withLock { $0 }
      if world.isBroken { return problem("internal", 503) }
      guard let input = world.sent[person]?[id], !world.hasNoReceipt.contains(id), let disposition = world.disposition,
        let receipt = try? example(
          "commands/CommandReceipt/applied",
          [
            "projectId": parts[2], "commandId": id, "operationName": (world.kinds[id] ?? .start).operations[0],
            "disposition": disposition, "originalSchemaId": (world.kinds[id] ?? .start).schema,
            "normalizedInputDigest": input,
          ])
      else { return problem("access_denied", 404) }
      return .init(body: receipt)
    }
  }
}

/// One device with the app on it. The session's loop runs from the start of the app to its end, as in the app.
@MainActor private final class Device {
  let logins: MemoryLogins
  let settings: UserDefaults
  let folder: URL
  let suite = "session-\(UUID().uuidString)"
  /// An iPhone, which keeps no data of the factory.
  let isPhone: Bool
  private var running: [Task<Void, Never>] = []
  static func newFolder() -> URL {
    URL.temporaryDirectory.appending(path: "session-\(UUID().uuidString)", directoryHint: .isDirectory)
  }
  init(_ logins: MemoryLogins = MemoryLogins(), folder: URL = newFolder(), isPhone: Bool = false) throws {
    (self.logins, self.folder, self.isPhone) = (logins, folder, isPhone)
    settings = try #require(UserDefaults(suiteName: suite))
  }
  func clear() {
    running.forEach { $0.cancel() }
    settings.removePersistentDomain(forName: suite)
  }
  /// The app with two windows, once there is something to show.
  func start() async -> FactorySession {
    running.forEach { $0.cancel() }
    let session = FactorySession(
      logins: logins, settings: settings, folder: folder, askEvery: .milliseconds(10), keepsNothing: isPhone)
    await resume(session)
    return session
  }
  /// The app goes to the background: its windows stop asking.
  func leave(_ session: FactorySession) async {
    running.forEach { $0.cancel() }
    for task in running { await task.value }
    session.goToBackground()
  }
  /// The windows ask again.
  func resume(_ session: FactorySession) async {
    running = [Task { await session.run() }, Task { await session.run() }]
    await until { if case .opening = session.state { false } else { true } }
  }
  /// Signs out, and does `meanwhile` while the login is being removed.
  func signOut(_ session: FactorySession, meanwhile: () async throws -> Void) async rethrows -> Bool {
    let pause = Pause()
    logins.removing.withLock { $0 = { pause.wait() } }
    async let isOut = session.signOut()
    do {
      defer {
        logins.removing.withLock { $0 = nil }
        pause.goOn.signal()
      }
      await until { pause.isReached.withLock { $0 } }
      try await meanwhile()
    }
    return await isOut
  }
  var notes: [URL] {
    let all = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil)?.allObjects as? [URL] ?? []
    return all.filter { $0.pathExtension == "json" }
  }
}
@MainActor private func until(_ isSo: @MainActor () async throws -> Bool) async rethrows {
  for _ in 0..<500 {
    if try await isSo() { return }
    try? await Task.sleep(for: .milliseconds(10))
  }
  Issue.record("It never came")
}
@MainActor private func desk(_ session: FactorySession) -> FactoryDesk? {
  if case .open(let desk) = session.state { desk } else { nil }
}
@MainActor private func source(_ session: FactorySession) -> HTTPSource? { desk(session)?.source as? HTTPSource }

@MainActor @Test func aLoginIsPastedOnceAndEndsWithTheSignOut() async throws {
  let server = try await Gate().serve()
  let device = try Device()
  defer { device.clear() }
  let session = await device.start()
  guard case .signedOut(nil) = session.state else {
    Issue.record("\(session.state)")
    return
  }
  await session.signIn(address: "http://factory.example.com", login: "made-up-1")
  if case .signedOut(.address) = session.state {} else { Issue.record("\(session.state)") }
  await session.signIn(address: server.address.absoluteString, login: "two words")
  if case .signedOut(.login) = session.state {} else { Issue.record("\(session.state)") }
  // Why: a login that the factory refuses must not take the place of anything.
  await session.signIn(address: server.address.absoluteString, login: "wrong")
  if case .signedOut(.source(.signedOut)) = session.state {} else { Issue.record("\(session.state)") }
  #expect(device.logins.kept.withLock { $0.isEmpty })

  await session.signIn(address: " \(server.address.absoluteString)/ ", login: "made-up-1\n")
  #expect(source(session)?.takes(.start) == true && session.keepsLogin)
  let next = await device.start()
  let open = try #require(source(next))

  await #expect(throws: AnswerLost.self) { try await open.send(FactoryCommand(start)) }
  #expect(device.notes.count == 1)
  #expect(await next.signOut())
  #expect(device.notes.isEmpty)
  #expect(device.logins.kept.withLock { $0.isEmpty })
  // Why: a screen that is still there must not go on with a login that the owner has ended.
  await #expect(throws: SourceProblem.signedOut) { try await open.board() }
  if case .signedOut(nil) = await device.start().state {} else { Issue.record("Still signed in") }
}

/// Why: a factory takes longer to answer than the loop waits, and a sign-in must not end because of that.
@MainActor @Test func theLoopLeavesASignInAlone() async throws {
  let gate = Gate()
  let server = try await gate.serve()
  let device = try Device()
  defer { device.clear() }
  let session = await device.start()
  gate.set { $0.holds = "capabilities" }
  async let signingIn: Void = session.signIn(address: server.address.absoluteString, login: "made-up-1")
  await until { !server.questions.isEmpty }
  try await Task.sleep(for: .milliseconds(100))
  if case .entering = session.state {} else { Issue.record("\(session.state)") }
  gate.set { $0.holds = nil }
  await signingIn
  #expect(source(session) != nil)
}

/// Why: whoever goes on without knowing about the last command could do the same thing twice.
@MainActor @Test func anUnsettledCommandStandsBeforeTheScreens() async throws {
  let gate = Gate()
  let server = try await gate.serve()
  let device = try Device()
  defer { device.clear() }
  let session = await device.start()
  await session.signIn(address: server.address.absoluteString, login: "made-up-1")
  let command = FactoryCommand(start)
  _ = try? await source(session)?.send(command)

  let next = await device.start()
  guard case .unsettled(let found, .notKnown) = next.state, found.id == command.id else {
    Issue.record("\(next.state)")
    return
  }
  // Another project can't be opened from here, so the page with the projects doesn't come over it.
  #expect(next.projects != nil && next.projectsToShow == nil && next.openProject == nil)
  // The loop is just asking once more. What it brings then is no longer wanted.
  gate.set { $0.holds = "/commands/" }
  let before = server.questions.count
  await until { server.questions.count > before }
  #expect(await next.giveUp(found.id, signIn: next.signInID))
  gate.set { $0.holds = nil }
  for _ in 0..<30 {
    #expect(source(next) != nil)
    try await Task.sleep(for: .milliseconds(2))
  }
  #expect(device.notes.isEmpty)
  #expect(server.questions.filter { $0.head.hasPrefix("POST") }.count == 1)
}

/// Why: the command or the sign-in can change between a tap and the task it starts.
@MainActor @Test func stopAskingAppliesOnlyToTheNoticeShown() async throws {
  let gate = Gate()
  let server = try await gate.serve()
  let device = try Device()
  defer { device.clear() }
  let session = await device.start()
  func enter() async { await session.signIn(address: server.address.absoluteString, login: "made-up-1") }
  await enter()
  let (first, second) = (FactoryCommand(start), FactoryCommand(nextStart))
  _ = try? await source(session)?.send(first)
  _ = try? await source(session)?.send(second)
  await enter()
  let old = session.signInID
  await enter()
  _ = await session.giveUp(first.id, signIn: old)
  #expect(device.notes.count == 2)
  gate.set { ($0.disposition, $0.hasNoReceipt) = ("applied", [second.id.wire]) }
  await until { if case .unsettled(let command, _) = session.state { command.id == second.id } else { false } }
  _ = await session.giveUp(first.id, signIn: session.signInID)
  #expect(device.notes.count == 2)
}

/// Why: a refusal, or an end that came late, would otherwise be known to nobody.
@MainActor @Test func theEndOfACommandFromBeforeIsShownOnce() async throws {
  let gate = Gate()
  let server = try await gate.serve()
  let device = try Device()
  defer { device.clear() }
  let session = await device.start()
  await session.signIn(address: server.address.absoluteString, login: "made-up-1")
  let command = FactoryCommand(start)
  _ = try? await source(session)?.send(command)

  gate.set { $0.disposition = "applied" }
  let next = await device.start()
  await until { source(next) != nil }
  #expect(next.ends.map(\.command.id) == [command.id] && next.ends.map(\.answer) == [.done])
  // An app that ends before the owner has seen it shows it again.
  let again = await device.start()
  #expect(again.ends.map(\.command.id) == [command.id] && source(again) != nil)
  await again.seen(command.id)
  #expect(again.ends.isEmpty && device.notes.isEmpty)
  #expect(await device.start().ends.isEmpty)
}

/// Why: what is under way from before has no page. When its receipt couldn't be read later, nothing led to it any more.
@MainActor @Test func whatIsUnderWayFromBeforeStaysInReach() async throws {
  let gate = Gate()
  let server = try await gate.serve()
  let device = try Device()
  defer { device.clear() }
  let session = await device.start()
  await session.signIn(address: server.address.absoluteString, login: "made-up-1")
  let command = FactoryCommand(start)
  _ = try? await source(session)?.send(command)
  gate.set { $0.disposition = "accepted" }
  let next = await device.start()
  let desk = try #require(desk(next))
  func controller() -> CommandController? { desk.command(start.subject) }
  let noted = FactoryCommand(.start("LIB-7", seen: nil, revision: nil), id: command.id)
  #expect(desk.outstanding == [start.subject] && controller()?.state.isUnsettled == true)
  // Neither a factory that gives no answer nor one that has lost it takes it away.
  gate.set { $0.isBroken = true }
  await desk.follow()
  #expect(desk.outstanding == [start.subject])
  // What the factory has accepted stays so, and the page has to say that the last question told nothing.
  #expect(controller()?.state == .accepted(noted, unresolved: .notAsked(.noAnswer)))
  gate.set { ($0.isBroken, $0.hasNoReceipt) = (false, [command.id.wire]) }
  await desk.follow()
  #expect(desk.outstanding == [start.subject] && device.notes.count == 1)
  #expect(controller()?.state == .accepted(noted, unresolved: .notKnown))
  gate.set { ($0.hasNoReceipt, $0.disposition) = ([], "applied") }
  await desk.follow()
  guard case .done(let done) = controller()?.state, done.id == command.id else {
    Issue.record("\(String(describing: controller()?.state))")
    return
  }
  await controller()?.dismiss()
  await until { device.notes.isEmpty }
  #expect(desk.outstanding.isEmpty && next.ends.isEmpty)
}

/// Why: the factory no longer lists what is approved. After the OK nothing else would lead to it.
@MainActor @Test func anApprovalFromBeforeStaysOnTheDesk() async throws {
  let gate = Gate()
  let server = try await gate.serve()
  let device = try Device()
  defer { device.clear() }
  let session = await device.start()
  await session.signIn(address: server.address.absoluteString, login: "made-up-1")
  let digest = Digest("sha256:" + String(repeating: "a", count: 64))
  let command = FactoryCommand(.approve("appr-1", digest: digest, code: nil))
  let notes = SavedCommands(in: device.folder, factory: server.address, project: "proj-1", login: "made-up-1")
  try notes.keep(command, input: digest.rawValue)
  gate.set {
    ($0.disposition, $0.kinds) = ("applied", [command.id.wire: .approve])
    $0.sent["alice"] = [command.id.wire: digest.rawValue]
  }
  let next = await device.start()
  #expect(next.shownEnd?.command.id == command.id && next.shownEnd?.answer == .done)
  await next.seen(command.id)
  #expect(device.notes.isEmpty && next.ends.isEmpty)
  let desk = try #require(desk(next))
  #expect(desk.approval("appr-1")?.digest == digest && desk.approval("appr-1")?.end == .approved)
}

/// Why: a result that the desk shows would else stand above the screens a second time.
@MainActor @Test func whatTheDeskHoldsIsNotShownTwice() async throws {
  let gate = Gate()
  gate.set { $0.disposition = "applied" }
  let server = try await gate.serve()
  let device = try Device()
  defer { device.clear() }
  let session = await device.start()
  await session.signIn(address: server.address.absoluteString, login: "made-up-1")
  let desk = try #require(desk(session))
  #expect(desk.open(start.subject))
  await desk.command(start.subject)?.send(start)
  await desk.follow()
  guard case .done(let command) = desk.command(start.subject)?.state else {
    Issue.record("\(String(describing: desk.command(start.subject)?.state))")
    return
  }
  // The session has looked for commands that nobody asks about more than once by then.
  let source = try #require(source(session))
  try await until { try await source.unattended().map(\.id) == [command.id] }
  try await Task.sleep(for: .milliseconds(100))
  #expect(session.ends.isEmpty && desk.outstanding == [start.subject])
}

/// Why: a different person must neither see nor drop what was sent, and the same one with a new login has to go on.
@MainActor @Test func whatWasSentBelongsToWhoSentIt() async throws {
  let gate = Gate()
  let server = try await gate.serve()
  let device = try Device(MemoryLogins(refuses: true))
  defer { device.clear() }
  let session = await device.start()
  await session.signIn(address: server.address.absoluteString, login: "made-up-1")
  // It works until the app ends, and says that it doesn't last.
  let open = try #require(source(session))
  #expect(!session.keepsLogin)
  _ = try? await open.send(FactoryCommand(start))
  gate.set { ($0.people, $0.disposition) = (["bobs": "bob", "made-up-2": "alice"], "applied") }
  _ = try? await open.board()
  await until { if case .signedOut(.source(.signedOut)) = session.state { true } else { false } }

  await session.signIn(address: session.address, login: "bobs")
  guard case .unclear(0, 1) = session.state else {
    Issue.record("\(session.state)")
    return
  }
  // A receipt of Bob's own under the same ID is about something else.
  let other = String(try #require(device.notes.first).deletingPathExtension().lastPathComponent)
  gate.set { $0.sent["bob"] = [other: "sha256:" + String(repeating: "0", count: 64)] }
  await session.signIn(address: session.address, login: "bobs")
  if case .unclear(0, 1) = session.state {} else { Issue.record("\(session.state)") }

  #expect(await session.giveUp(nil, signIn: session.signInID))
  let bobs = try #require(source(session))
  #expect(try await bobs.unsettled() == [] && session.ends.isEmpty)
  // Perhaps it is the same person after all, so the same thing is not sent twice.
  #expect(try await bobs.send(FactoryCommand(start)) == .refused(.earlierUnsettled))
  #expect(await session.signOut())
  #expect(device.notes.count == 1)

  await session.signIn(address: server.address.absoluteString, login: "made-up-2")
  #expect(source(session) != nil && session.ends.count == 1)
}

/// Why: sign-out can finish while the factory is still answering about an earlier login.
@MainActor @Test func aLateReceiptCannotTakeOverANoteAfterSignOut() async throws {
  let gate = Gate()
  let server = try await gate.serve()
  let device = try Device()
  defer { device.clear() }
  let session = await device.start()
  let old = SavedCommands(in: device.folder, factory: server.address, project: "proj-1", login: "earlier")
  let command = FactoryCommand(start)
  let input = "sha256:" + String(repeating: "a", count: 64)
  try old.keep(command, input: input)
  gate.set {
    $0.sent["alice"] = [command.id.wire: input]
    ($0.disposition, $0.holds) = ("applied", "/commands/")
  }
  async let entering: Void = session.signIn(address: server.address.absoluteString, login: "made-up-1")
  await until { server.questions.last?.path.contains(command.id.wire) == true }
  #expect(await session.signOut())
  gate.set { $0.holds = nil }
  await entering
  #expect(try old.all().own.map(\.id) == [command.id])
}

/// Why: a factory that stumbles once must not turn a command of the same person into one of somebody else.
@MainActor @Test func aRenewedLoginWaitsForTheReceipt() async throws {
  let gate = Gate()
  let server = try await gate.serve()
  let device = try Device()
  defer { device.clear() }
  let session = await device.start()
  await session.signIn(address: server.address.absoluteString, login: "made-up-1")
  _ = try? await source(session)?.send(FactoryCommand(start))
  gate.set { ($0.people, $0.disposition, $0.isBroken) = (["made-up-2": "alice"], "accepted", true) }
  let next = await device.start()
  await next.signIn(address: server.address.absoluteString, login: "made-up-2")
  if case .waiting = next.state {} else { Issue.record("\(next.state)") }
  gate.set { $0.isBroken = false }
  await until { source(next) != nil }
  #expect(try await source(next)?.send(FactoryCommand(start)) == .refused(.earlierUnsettled))
  #expect(server.questions.filter { $0.head.hasPrefix("POST") }.count == 1)
}

/// A renewed login that wants to send what the earlier one has sent, of two notes.
@MainActor private func renewed(_ gate: Gate, _ device: Device, _ server: LocalServer) async -> FactorySession {
  let session = await device.start()
  await session.signIn(address: server.address.absoluteString, login: "made-up-1")
  _ = try? await source(session)?.send(FactoryCommand(start))
  _ = try? await source(session)?.send(FactoryCommand(nextStart))
  gate.set { $0.people = ["made-up-2": "alice"] }
  let next = await device.start()
  await next.signIn(address: server.address.absoluteString, login: "made-up-2")
  _ = await next.giveUp(nil, signIn: next.signInID)
  try? await Task.sleep(for: .milliseconds(150))
  return next
}

/// Why: a command that never arrived has no receipt, ever, and would forbid the same thing on this device for good.
@MainActor @Test func aCheckedCommandCanBeSentAgain() async throws {
  let gate = Gate()
  let server = try await gate.serve()
  let device = try Device()
  defer { device.clear() }
  let session = await renewed(gate, device, server)
  func posts() -> Int { server.questions.filter { $0.head.hasPrefix("POST") }.count }
  let open = try #require(source(session))
  #expect(try await open.send(FactoryCommand(start)) == .refused(.earlierUnsettled))
  await until { session.stuck?.action.subject == start.subject }
  let first = try #require(session.stuck?.id)
  _ = try await open.send(FactoryCommand(nextStart))
  await until { session.stuck?.action.subject == nextStart.subject }
  _ = await session.answerStuck(first, signIn: session.signInID, sendAgain: true)
  #expect(session.stuck?.action.subject == nextStart.subject && device.notes.count == 2)
  _ = try await open.send(FactoryCommand(start))
  await until { session.stuck?.id == first }
  #expect(await session.answerStuck(try #require(session.stuck?.id), signIn: session.signInID, sendAgain: true) == nil)
  #expect(session.stuck == nil && posts() == 2)
  #expect(try await open.noted().others.map(\.command.action) == [.start("LIB-8", seen: nil, revision: nil)])
  _ = try? await open.send(FactoryCommand(start))
  #expect(posts() == 3)
}

/// Why: the desk of the project before stays in memory for a while. What it still does or learns belongs to nobody.
@MainActor @Test func aProjectThatWasLeftSendsAndShowsNothingAnyMore() async throws {
  let gate = Gate()
  gate.set { $0.projects = ["proj-1", "proj-2"] }
  let server = try await gate.serve()
  let device = try Device()
  defer { device.clear() }
  device.settings.set("proj-1", forKey: "factoryProject")
  let session = await device.start()
  await session.signIn(address: server.address.absoluteString, login: "made-up-1")
  if case .choosing(let projects) = session.state { await session.choose(projects[0]) }
  let (before, old) = (try #require(desk(session)), try #require(source(session)))
  try await session.open(project: "proj-2")
  #expect(desk(session) != nil && desk(session) !== before)
  #expect(try await old.send(FactoryCommand(start)) == .refused(.notSaved))
  await #expect(throws: AnswerLost.self) { try await source(session)?.send(FactoryCommand(start)) }
  #expect(server.questions.filter { $0.head.hasPrefix("POST") }.map(\.path) == ["/v1/projects/proj-2/intakes"])
}

/// Why: a second tap ended with the first one's switch, and closed the page as if its own project had come.
@MainActor @Test func onlyOneProjectIsOpenedAtATimeAndOnlyTheSwitchClosesThePage() async throws {
  let gate = Gate()
  gate.set { $0.projects = ["proj-1", "proj-2", "proj-3"] }
  let server = try await gate.serve()
  let device = try Device()
  defer { device.clear() }
  device.settings.set("proj-1", forKey: "factoryProject")
  let session = await device.start()
  await session.signIn(address: server.address.absoluteString, login: "made-up-1")
  if case .choosing(let projects) = session.state { await session.choose(projects[0]) }
  let page = try #require(session.projectsToShow)
  page.isShown = true
  gate.set { $0.holds = "capabilities" }
  let first = Task { try await session.open(project: "proj-2") }
  await until { session.opening == "proj-2" }
  let before = server.questions.count
  let second = Task { try await session.open(project: "proj-3") }
  try await Task.sleep(for: .milliseconds(50))
  #expect(page.isShown && session.openProject == "proj-1" && server.questions.count <= before + 1)
  gate.set { $0.holds = nil }
  try await second.value
  try await first.value
  #expect(session.openProject == "proj-2" && !page.isShown && session.opening == nil)
  // One that is gone leaves the page as it is, and another one can be opened.
  page.isShown = true
  await #expect(throws: SourceProblem.gone) { try await session.open(project: "proj-9") }
  #expect(page.isShown && session.openProject == "proj-2" && session.opening == nil)
}

@MainActor @Test func aLateQuestionOfAProjectThatWasLeftIsNotShownWhenItIsOpenAgain() async throws {
  let gate = Gate()
  let server = try await gate.serve()
  let device = try Device()
  defer { device.clear() }
  let session = await renewed(gate, device, server)
  gate.set { $0.projects = ["proj-1", "proj-2"] }
  let old = try #require(source(session))
  gate.set { $0.holds = "commands" }
  let before = server.questions.count
  let late = Task { try await old.send(FactoryCommand(start)) }
  await until { server.questions[before...].contains { $0.path.contains("commands") } }
  try await session.open(project: "proj-2")
  #expect(source(session)?.project == "proj-2")
  let again = Task { try await session.open(project: "proj-1") }
  await until { if case .entering = session.state { true } else { false } }
  gate.set { $0.holds = nil }
  #expect(try await late.value == .refused(.earlierUnsettled))
  try await again.value
  try await Task.sleep(for: .milliseconds(50))
  #expect(session.stuck == nil)
}

/// Why: who sends again while the first one's end can still be learned may do it twice for nothing.
@MainActor @Test func nothingIsSentAgainWhileItsEndCanBeLearned() async throws {
  let gate = Gate()
  let server = try await gate.serve()
  let device = try Device()
  defer { device.clear() }
  let session = await renewed(gate, device, server)
  let open = try #require(source(session))
  gate.set { $0.isBroken = true }
  #expect(try await open.send(FactoryCommand(start)) == .refused(.earlierUnsettled))
  try await Task.sleep(for: .milliseconds(30))
  #expect(session.stuck == nil)
  gate.set { $0.isBroken = false }
  _ = try await open.send(FactoryCommand(start))
  await until { session.stuck != nil }
  // Why: without an answer nothing was dropped, and a question that went away looked as if it had been.
  gate.set { $0.isBroken = true }
  #expect(await session.answerStuck(try #require(session.stuck?.id), signIn: session.signInID, sendAgain: true) != nil)
  #expect(session.stuck != nil && device.notes.count == 2)
  gate.set { $0.isBroken = false }
  // The receipt comes after all, between the offer and the answer: the note stays, and its end is shown.
  gate.set { $0.disposition = "applied" }
  #expect(await session.answerStuck(try #require(session.stuck?.id), signIn: session.signInID, sendAgain: true) == nil)
  #expect(device.notes.count == 2)
  await until { session.ends.first?.command.action.subject == start.subject }
  #expect(try await open.send(FactoryCommand(nextStart)) == .refused(.earlierUnsettled))
  try await Task.sleep(for: .milliseconds(30))
  #expect(session.stuck == nil)
}

/// Why: the banner of one person's command must not stand over the sign-in of the next.
@MainActor @Test func whatHasEndedLeavesWithTheLogin() async throws {
  let gate = Gate()
  let server = try await gate.serve()
  let device = try Device()
  defer { device.clear() }
  let session = await device.start()
  await session.signIn(address: server.address.absoluteString, login: "made-up-1")
  let (first, second) = (FactoryCommand(start), FactoryCommand(nextStart))
  _ = try? await source(session)?.send(first)
  _ = try? await source(session)?.send(second)
  gate.set { ($0.disposition, $0.hasNoReceipt) = ("applied", [second.id.wire]) }
  let next = await device.start()
  guard case .unsettled(let found, _) = next.state, found.id == second.id else {
    Issue.record("\(next.state)")
    return
  }
  #expect(next.ends.map(\.command.id) == [first.id])
  // Its note is all that the screens know of it, so it can't be put away before there are any.
  #expect(next.shownEnd == nil)
  let folder = try #require(device.notes.first).deletingLastPathComponent().path()
  gate.set { $0.people = [:] }
  try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: folder)
  await until { if case .signedOut = next.state { true } else { false } }
  try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder)
  #expect(next.ends.isEmpty && device.notes.count == 2)
}

/// Why: two windows show the same end, and both can be answered before either has changed.
@MainActor @Test func anOKIsForOneEndOnly() async throws {
  let gate = Gate()
  let server = try await gate.serve()
  let device = try Device()
  defer { device.clear() }
  let session = await device.start()
  await session.signIn(address: server.address.absoluteString, login: "made-up-1")
  let (first, second) = (FactoryCommand(start), FactoryCommand(nextStart))
  _ = try? await source(session)?.send(first)
  _ = try? await source(session)?.send(second)
  gate.set { $0.disposition = "applied" }
  let next = await device.start()
  async let one: Void = next.seen(first.id)
  async let two: Void = next.seen(first.id)
  _ = await (one, two)
  #expect(next.ends.map(\.command.id) == [second.id] && device.notes.count == 1)
  // Why: an end whose note stays comes back as a new one at the next start, so it can't be called read.
  let folder = try #require(device.notes.first).deletingLastPathComponent().path()
  try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder)
  await next.seen(second.id)
  #expect(next.ends.map(\.command.id) == [second.id] && next.stuckEnd == second.id)
  try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder)
  await next.seen(second.id)
  #expect(next.ends.isEmpty && next.stuckEnd == nil && device.notes.isEmpty)
}

/// Why: of two windows that send the same at once, only one may.
@MainActor @Test func twoWindowsSendOnce() async throws {
  let server = try await Gate().serve()
  let device = try Device()
  defer { device.clear() }
  let session = await device.start()
  await session.signIn(address: server.address.absoluteString, login: "made-up-1")
  let open = try #require(source(session))
  let windows = [CommandController(open), CommandController(open)]
  async let one: Void = windows[0].send(start)
  async let two: Void = windows[1].send(start)
  _ = await (one, two)
  #expect(server.questions.filter { $0.head.hasPrefix("POST") }.count == 1)
}

/// Why: an owner who can't go on must be able to leave, and has to know when that failed.
@MainActor @Test func everyPageBeforeTheScreensCanBeLeft() async throws {
  let gate = Gate()
  gate.set { $0.projects = ["proj-1", "proj-2"] }
  let server = try await gate.serve()
  let device = try Device()
  defer { device.clear() }
  let session = await device.start()
  func signIn() async { await session.signIn(address: server.address.absoluteString, login: "made-up-1") }
  await signIn()
  if case .choosing = session.state {} else { Issue.record("\(session.state)") }
  #expect(await session.signOut())

  gate.set { $0.projects = ["proj-1"] }
  await signIn()
  _ = try? await source(session)?.send(FactoryCommand(start))
  await signIn()
  guard case .unsettled(let found, _) = session.state else {
    Issue.record("\(session.state)")
    return
  }
  let folder = try #require(device.notes.first).deletingLastPathComponent().path()
  try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder)
  #expect(await !session.giveUp(found.id, signIn: session.signInID))
  try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder)
  device.logins.keepsForever.withLock { $0 = true }
  #expect(await !session.signOut())
  #expect(saysNotRemoved(session) && device.notes.count == 1)
  device.logins.keepsForever.withLock { $0 = false }
  #expect(await session.signOut())
  if case .signedOut(nil) = session.state {} else { Issue.record("\(session.state)") }
  #expect(device.notes.isEmpty)
}

/// Why: the login was gone, but its page stayed, and the app said that the sign-out was done.
@MainActor @Test(.timeLimit(.minutes(1))) func aCheckDuringTheSignOutDoesNotKeepThePage() async throws {
  let gate = Gate()
  let server = try await gate.serve()
  let device = try Device()
  defer { device.clear() }
  let session = await device.start()
  await session.signIn(address: server.address.absoluteString, login: "made-up-1")
  _ = try? await source(session)?.send(FactoryCommand(start))
  await session.signIn(address: server.address.absoluteString, login: "made-up-1")
  guard case .unsettled = session.state else {
    Issue.record("\(session.state)")
    return
  }
  gate.set { $0.holds = "/commands/" }
  let before = server.questions.count
  let asking = Task { await session.ask() }
  await until { server.questions.count > before }
  let isOut = await device.signOut(session) {
    // The answer to an earlier check comes now, and there is a new one.
    gate.set { ($0.disposition, $0.holds) = ("applied", nil) }
    await asking.value
    await session.ask()
    if case .leaving(failed: false) = session.state {} else { Issue.record("\(session.state)") }
  }
  #expect(isOut)
  if case .signedOut(nil) = session.state {} else { Issue.record("\(session.state)") }
}

/// Why: whoever ends the login in the terminal first gets a refusal during the sign-out, and the form came before the
/// login was gone.
@MainActor @Test(.timeLimit(.minutes(1))) func aRefusalDuringTheSignOutChangesNothing() async throws {
  let gate = Gate()
  let server = try await gate.serve()
  let device = try Device()
  defer { device.clear() }
  let session = await device.start()
  await session.signIn(address: server.address.absoluteString, login: "made-up-1")
  let open = try #require(source(session))
  gate.set { $0.holds = "/v1/" }
  let before = server.questions.count
  let reading = Task { try? await open.board() }
  await until { server.questions.count > before }
  let isOut = await device.signOut(session) {
    gate.set { ($0.people, $0.holds) = ([:], nil) }
    _ = await reading.value
    if case .leaving(failed: false) = session.state {} else { Issue.record("\(session.state)") }
  }
  #expect(isOut && session.address.isEmpty)
  if case .signedOut(nil) = session.state {} else { Issue.record("\(session.state)") }
}

/// Why: a login is removed by its address alone, so the old sign-out took the new login along.
@MainActor @Test(.timeLimit(.minutes(1))) func aSignInWaitsForTheSignOut() async throws {
  let gate = Gate()
  gate.set { $0.people["made-up-2"] = "alice" }
  let server = try await gate.serve()
  let device = try Device()
  defer { device.clear() }
  let session = await device.start()
  await session.signIn(address: server.address.absoluteString, login: "made-up-1")
  func isKept() -> Bool { device.logins.kept.withLock { $0.values.contains("made-up-2") } }
  var entering: Task<Void, Never>?
  let isOut = await device.signOut(session) {
    entering = Task { await session.signIn(address: server.address.absoluteString, login: "made-up-2") }
    // One that doesn't wait is through long before this ends.
    for _ in 0..<50 where !isKept() { try? await Task.sleep(for: .milliseconds(5)) }
  }
  await entering?.value
  #expect(isOut && isKept() && source(session) != nil)
}

/// Why: what is entered with a login that goes can write a note after the notes were removed.
@MainActor @Test(.timeLimit(.minutes(1))) func nothingIsEnteredDuringTheSignOut() async throws {
  let gate = Gate()
  gate.set { $0.projects = ["proj-1", "proj-2"] }
  let server = try await gate.serve()
  let device = try Device()
  defer { device.clear() }
  let session = await device.start()
  func signIn() async { await session.signIn(address: server.address.absoluteString, login: "made-up-1") }
  await signIn()
  guard case .choosing(let projects) = session.state else {
    Issue.record("\(session.state)")
    return
  }
  let isOut = await device.signOut(session) {
    await session.choose(projects[0])
    if case .leaving(failed: false) = session.state {} else { Issue.record("\(session.state)") }
  }
  #expect(isOut)

  // Without a project the loop asks again and again. One such question is on its way when the sign-out begins.
  gate.set { $0.projects = [] }
  await signIn()
  gate.set { $0.holds = "capabilities" }
  let before = server.questions.count
  await until { server.questions.count > before }
  let isOutToo = await device.signOut(session) {
    let asked = server.questions.count
    gate.set { ($0.projects, $0.holds) = (["proj-1"], nil) }
    // Long enough for the rest of that round, and for several more.
    try? await Task.sleep(for: .milliseconds(100))
    if case .leaving(failed: false) = session.state {} else { Issue.record("\(session.state)") }
    #expect(server.questions.count == asked)
  }
  #expect(isOutToo)
  if case .signedOut(nil) = session.state {} else { Issue.record("\(session.state)") }
}

/// Why: with the login gone nobody knew any more whose notes were left, and the app called that signed out.
@MainActor @Test func aSignOutThatFailedHalfWayIsFinishedLater() async throws {
  let gate = Gate()
  let server = try await gate.serve()
  let device = try Device()
  defer { device.clear() }
  let session = await device.start()
  await session.signIn(address: server.address.absoluteString, login: "made-up-1")
  _ = try? await source(session)?.send(FactoryCommand(start))
  gate.set { $0.projects = [] }
  await session.signIn(address: server.address.absoluteString, login: "made-up-1")
  gate.set { $0.holds = "capabilities" }
  let before = server.questions.count
  await until { server.questions.count > before }

  let folder = try #require(device.notes.first).deletingLastPathComponent().path()
  try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder)
  #expect(await !session.signOut())
  #expect(device.logins.kept.withLock { $0.isEmpty })
  #expect(await !session.signOut())
  gate.set { $0.holds = nil }
  let next = await device.start()
  await until { saysNotRemoved(next) }
  try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder)
  #expect(await next.signOut())
  #expect(device.notes.isEmpty)
  if case .signedOut(nil) = next.state {} else { Issue.record("\(next.state)") }
}

/// Why: a login that was still being written came after the sign-out and stayed.
@MainActor @Test(.timeLimit(.minutes(1))) func aSignOutWaitsForALoginThatIsBeingKept() async throws {
  let server = try await Gate().serve()
  let device = try Device()
  defer { device.clear() }
  let session = await device.start()
  let pause = Pause()
  device.logins.keeping.withLock { $0 = { _ in pause.wait() } }
  let entering = Task { await session.signIn(address: server.address.absoluteString, login: "made-up-1") }
  await until { pause.isReached.withLock { $0 } }
  var isOver = false
  let leaving = Task {
    defer { isOver = true }
    return await session.signOut()
  }
  // One that doesn't wait is through long before this ends.
  for _ in 0..<50 where !isOver { try? await Task.sleep(for: .milliseconds(5)) }
  pause.goOn.signal()
  await entering.value
  #expect(await leaving.value)
  #expect(device.logins.kept.withLock { $0.isEmpty } && session.address.isEmpty)
  if case .signedOut(nil) = session.state {} else { Issue.record("\(session.state)") }
}

/// Why: each login that the Keychain keeps waiting held a thread that all tasks share. On a machine with three processors
/// three of them stopped the whole app.
@MainActor @Test(.timeLimit(.minutes(1))) func loginsThatAreBeingKeptHoldNobodyElseUp() async throws {
  let server = try await Gate().serve()
  let devices = try (0...ProcessInfo.processInfo.activeProcessorCount).map { _ in try Device() }
  defer { devices.forEach { $0.clear() } }
  let pauses = devices.map { _ in Pause() }
  var sessions: [FactorySession] = []
  for (device, pause) in zip(devices, pauses) {
    sessions.append(await device.start())
    device.logins.keeping.withLock { $0 = { _ in pause.wait() } }
  }
  // They end in any case, also when no task can go on.
  DispatchQueue.global().asyncAfter(deadline: .now() + 20) { for pause in pauses { pause.goOn.signal() } }
  // Waits on the main thread alone, which is not one of those that are shared.
  func wait(until isSo: () -> Bool) async {
    for _ in 0..<1000 where !isSo() {
      await withCheckedContinuation { next in DispatchQueue.main.asyncAfter(deadline: .now() + 0.01) { next.resume() } }
    }
  }
  let entering = sessions.map { session in
    Task { await session.signIn(address: server.address.absoluteString, login: "made-up-1") }
  }
  await wait { pauses.allSatisfy { $0.isReached.withLock { $0 } } }
  #expect(pauses.allSatisfy { $0.isReached.withLock { $0 } })
  let other = Pause()
  Task.detached { other.isReached.withLock { $0 = true } }
  await wait { other.isReached.withLock { $0 } }
  #expect(other.isReached.withLock { $0 } && devices.allSatisfy { $0.logins.kept.withLock { $0.isEmpty } })
  for pause in pauses { pause.goOn.signal() }
  for task in entering { await task.value }
}

/// Why: a Keychain that never answered left a page that only said that it was busy. What it was asked still comes to pass,
/// so a sign-out has to come after it, or the login is back.
@MainActor @Test(.timeLimit(.minutes(1))) func aKeychainThatDoesNotAnswerIsNamed() async throws {
  let server = try await Gate().serve()
  let device = try Device()
  defer { device.clear() }
  let session = FactorySession(
    logins: device.logins, settings: device.settings, folder: device.folder, patience: .milliseconds(50))
  let pause = Pause()
  device.logins.keeping.withLock { $0 = { _ in pause.wait() } }
  let entering = Task { await session.signIn(address: server.address.absoluteString, login: "made-up-1") }
  await until { session.isKeptWaiting }
  let removals = Mutex(0)
  device.logins.removing.withLock { $0 = { removals.withLock { $0 += 1 } } }
  let leaving = Task { await session.signOut() }
  await until { if case .leaving(failed: false) = session.state { true } else { false } }
  try await Task.sleep(for: .milliseconds(100))
  #expect(session.isKeptWaiting && removals.withLock { $0 } == 0)
  pause.goOn.signal()
  await entering.value
  #expect(await leaving.value)
  #expect(!session.isKeptWaiting && isSignedOut(session, device))
}

/// Why: the new login opened the screens while the old one at the same address could not be removed. The next start then
/// opened with the old one, for somebody else. And trying again took notes along that keep a request from going out twice.
@MainActor @Test(.timeLimit(.minutes(1))) func nobodyGetsInWhileTheLoginBeforeStays() async throws {
  let gate = Gate()
  gate.set { $0.people["bobs"] = "bob" }
  let server = try await gate.serve()
  let device = try Device()
  defer { device.clear() }
  let session = await device.start()
  await session.signIn(address: server.address.absoluteString, login: "bobs")
  _ = try? await source(session)?.send(FactoryCommand(start))
  await session.signIn(address: server.address.absoluteString, login: "made-up-1")
  let notes = device.notes
  let pause = Pause()
  device.logins.refuses.withLock { $0 = true }
  device.logins.keepsForever.withLock { $0 = true }
  device.logins.removing.withLock { $0 = { pause.wait() } }
  let entering = Task { await session.signIn(address: server.address.absoluteString, login: "bobs") }
  await until { pause.isReached.withLock { $0 } }
  // The app ends here, while the Keychain doesn't answer, and starts again.
  device.logins.removing.withLock { $0 = nil }
  let next = await device.start()
  #expect(saysNotRemoved(next))
  pause.goOn.signal()
  await entering.value
  #expect(saysNotRemoved(session))
  device.logins.keepsForever.withLock { $0 = false }
  // Two taps on "Try again" remove it once.
  let removals = Mutex(0)
  device.logins.removing.withLock { $0 = { removals.withLock { $0 += 1 } } }
  let taps = [Task { await next.removeAgain() }, Task { await next.removeAgain() }]
  for tap in taps { await tap.value }
  #expect(removals.withLock { $0 } == 1)
  if case .signedOut(nil) = next.state {} else { Issue.record("\(next.state)") }
  #expect(device.logins.kept.withLock { $0.isEmpty } && notes.count == 1 && device.notes == notes)
  let other = try await gate.serve()
  await next.signIn(address: other.address.absoluteString, login: "made-up-1")
  #expect(next.address == other.address.absoluteString && device.notes == notes)
}

/// Why: the desk of a login that is gone stayed on the screen when only its notes could not be removed.
@MainActor @Test func noDeskStaysWithoutItsLogin() async throws {
  let server = try await Gate().serve()
  let device = try Device()
  defer { device.clear() }
  let session = await device.start()
  await session.signIn(address: server.address.absoluteString, login: "made-up-1")
  _ = try? await source(session)?.send(FactoryCommand(start))
  let folder = try #require(device.notes.first).deletingLastPathComponent().path()
  try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder)
  #expect(await !session.signOut())
  #expect(saysNotRemoved(session) && session.stuckNotes == device.folder)
  try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder)
}

/// Why: the second window said that not everything could be removed while the first was still removing it.
@MainActor @Test(.timeLimit(.minutes(1))) func twoWindowsSignOutOnce() async throws {
  let server = try await Gate().serve()
  let device = try Device()
  defer { device.clear() }
  let session = await device.start()
  await session.signIn(address: server.address.absoluteString, login: "made-up-1")
  let open = try #require(source(session))
  for isRemoved in [false, true] {
    device.logins.keepsForever.withLock { $0 = !isRemoved }
    var second: Task<Bool, Never>?
    let first = await device.signOut(session) {
      var hasBegun = false
      second = Task {
        hasBegun = true
        return await session.signOut()
      }
      await until { hasBegun }
      // Why: nothing may be sent with a login that goes.
      await #expect(throws: SourceProblem.signedOut) { try await open.board() }
    }
    let results = [first, await second?.value]
    #expect(results == [isRemoved, isRemoved])
  }
}

/// Why: a sign-out ends what is being entered. When it fails, the page has to say so and not wait for ever.
@MainActor @Test func aFailedSignOutEndsWhatIsBeingEntered() async throws {
  let gate = Gate()
  let server = try await gate.serve()
  let device = try Device()
  defer { device.clear() }
  let session = await device.start()
  func signIn() async { await session.signIn(address: server.address.absoluteString, login: "made-up-1") }
  await signIn()
  _ = try? await source(session)?.send(FactoryCommand(start))
  gate.set { $0.holds = "/commands/" }
  let entering = Task { await signIn() }
  await until { server.questions.last?.path.contains("/commands/") == true }
  device.logins.keepsForever.withLock { $0 = true }
  #expect(await !session.signOut())
  gate.set { $0.holds = nil }
  await entering.value
  #expect(saysNotRemoved(session))
}

/// Why: a file that this app can't read may stand for something that was done.
@MainActor @Test func anUnreadableNoteIsShownAndKept() async throws {
  let server = try await Gate().serve()
  let device = try Device()
  defer { device.clear() }
  let session = await device.start()
  await session.signIn(address: server.address.absoluteString, login: "made-up-1")
  _ = try? await source(session)?.send(FactoryCommand(start))
  try Data("?".utf8).write(to: #require(device.notes.first))
  let next = await device.start()
  guard case .unclear(1, 0) = next.state else {
    Issue.record("\(next.state)")
    return
  }
  #expect(await next.giveUp(nil, signIn: next.signInID))
  #expect(source(next) != nil && device.notes.count == 1)
}

@MainActor @Test func oneOfSeveralProjectsIsChosenOnce() async throws {
  let gate = Gate()
  gate.set { $0.projects = ["proj-1", "proj-2"] }
  let server = try await gate.serve()
  let device = try Device()
  defer { device.clear() }
  let session = await device.start()
  await session.signIn(address: server.address.absoluteString, login: "made-up-1")
  guard case .choosing(let projects) = session.state else {
    Issue.record("\(session.state)")
    return
  }
  #expect(projects.map(\.name) == ["Name of proj-1", "Name of proj-2"])
  await session.choose(projects[1])
  #expect(source(session)?.project == "proj-2")
  #expect(source(await device.start())?.project == "proj-2")
}

/// Why: what an old question brings must not undo what the owner has chosen since.
@MainActor @Test func aLateAnswerChangesNothing() async throws {
  let gate = Gate()
  gate.set { $0.projects = ["proj-1", "proj-2"] }
  let server = try await gate.serve()
  let device = try Device()
  defer { device.clear() }
  let session = await device.start()
  await session.signIn(address: server.address.absoluteString, login: "made-up-1")
  guard case .choosing(let projects) = session.state else {
    Issue.record("\(session.state)")
    return
  }
  // The first choice has a command to ask about, and the answer takes its time.
  await session.choose(projects[0])
  let old = try #require(source(session))
  _ = try? await old.send(FactoryCommand(start))
  device.settings.removeObject(forKey: "factoryProject")
  let next = await device.start()
  gate.set { $0.holds = "/commands/" }
  async let first: Void = next.choose(projects[0])
  await until { server.questions.last?.path.contains("/commands/") == true }
  await next.choose(projects[1])
  if case .entering = next.state {} else { Issue.record("\(next.state)") }

  // Another login takes over while the old one's question is on its way, and that is then refused.
  #expect(await next.signOut())
  gate.set { $0.people = ["made-up-2": "alice"] }
  await next.signIn(address: server.address.absoluteString, login: "made-up-2")
  guard case .choosing = next.state else {
    Issue.record("\(next.state)")
    return
  }
  await next.choose(projects[1])
  gate.set { $0.holds = nil }
  await first
  _ = try? await old.board()
  try await Task.sleep(for: .milliseconds(50))
  #expect(source(next)?.project == "proj-2")
}

// MARK: The order of sign-ins and sign-outs, and an app that ends in between

@MainActor private func saysNotRemoved(_ session: FactorySession) -> Bool {
  if case .leaving(failed: true) = session.state { true } else { false }
}
/// Nothing in the Keychain, no address and no note, and the app says so.
@MainActor private func isSignedOut(_ session: FactorySession, _ device: Device) -> Bool {
  guard case .signedOut(nil) = session.state else { return false }
  return session.address.isEmpty && device.notes.isEmpty && device.logins.kept.withLock { $0.isEmpty }
}

/// Why: macOS puts files of its own into any folder, and one of them made each sign-out fail for ever.
@MainActor @Test func aStrayFileBlocksNobody() async throws {
  let server = try await Gate().serve()
  let device = try Device()
  defer { device.clear() }
  let session = await device.start()
  await session.signIn(address: server.address.absoluteString, login: "made-up-1")
  _ = try? await source(session)?.send(FactoryCommand(start))
  let own = try #require(device.notes.first).deletingLastPathComponent()
  try Data().write(to: device.folder.appending(path: ".DS_Store"))
  try Data().write(to: own.appending(path: ".DS_Store"))
  // A write that the end of the app cut off, and a folder of somebody else. Neither can be read.
  let cutOff = try #require(device.notes.first).appendingPathExtension("new")
  let foreign = device.folder.appending(path: "foreign", directoryHint: .isDirectory)
  try FileManager.default.copyItem(at: #require(device.notes.first), to: cutOff)
  try FileManager.default.createDirectory(at: foreign, withIntermediateDirectories: false)
  for file in [cutOff, foreign] {
    try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: file.path())
  }
  let stray = own.appending(path: "folder.json", directoryHint: .isDirectory)
  try FileManager.default.createDirectory(at: stray, withIntermediateDirectories: false)
  let next = await device.start()
  if case .unsettled = next.state {} else { Issue.record("\(next.state)") }
  #expect(await next.signOut())
  try FileManager.default.removeItem(at: stray)
  #expect(isSignedOut(next, device) && !FileManager.default.fileExists(atPath: cutOff.path()))
}

/// Why: the first of two sign-ins could be written last, over the newer login or after a sign-out.
@MainActor @Test(.timeLimit(.minutes(1)), arguments: [false, true])
func theLastOfTwoSignInsIsKept(thenSignsOut: Bool) async throws {
  let gate = Gate()
  gate.set { $0.people["made-up-2"] = "alice" }
  let server = try await gate.serve()
  let device = try Device()
  defer { device.clear() }
  let session = await device.start()
  func signIn(_ login: String) async { await session.signIn(address: server.address.absoluteString, login: login) }
  let pause = Pause()
  device.logins.keeping.withLock { $0 = { login in if login == "made-up-1" { pause.wait() } } }
  let first = Task { await signIn("made-up-1") }
  await until { pause.isReached.withLock { $0 } }
  let second = Task { await signIn("made-up-2") }
  func isKept() -> Bool { device.logins.kept.withLock { $0.values.contains("made-up-2") } }
  // One that doesn't wait is through long before this ends.
  for _ in 0..<50 where !isKept() { try? await Task.sleep(for: .milliseconds(5)) }
  let leaving = thenSignsOut ? Task { await session.signOut() } : nil
  try await Task.sleep(for: .milliseconds(50))
  pause.goOn.signal()
  await first.value
  await second.value
  if let leaving {
    #expect(await leaving.value)
    #expect(isSignedOut(session, device))
  } else {
    #expect(isKept() && source(session) != nil)
  }
}

/// Why: whoever signed in after a sign-out that had failed erased the only trace of what it had left.
@MainActor @Test func aSignInFinishesTheSignOutBeforeIt() async throws {
  let gate = Gate()
  gate.set { $0.people["made-up-2"] = "bob" }
  let server = try await gate.serve()
  let device = try Device()
  defer { device.clear() }
  let session = await device.start()
  func signIn(_ login: String) async { await session.signIn(address: server.address.absoluteString, login: login) }
  await signIn("made-up-1")
  _ = try? await source(session)?.send(FactoryCommand(start))
  device.logins.keepsForever.withLock { $0 = true }
  #expect(await !session.signOut())
  // Neither a login that is refused nor one that is no login hides that.
  for login in ["wrong", "two words"] {
    await signIn(login)
    #expect(saysNotRemoved(session))
  }
  device.logins.keepsForever.withLock { $0 = false }
  let folder = try #require(device.notes.first).deletingLastPathComponent().path()
  try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder)
  await signIn("made-up-2")
  #expect(saysNotRemoved(session) && device.logins.kept.withLock { $0.isEmpty })
  try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder)
  await signIn("made-up-2")
  #expect(source(session) != nil && device.notes.isEmpty)
}

/// Why: a login was written before its address, so an app that ended in between never found it again.
@MainActor @Test(.timeLimit(.minutes(1))) func aLoginIsFoundWhenTheAppEndsWhileItIsKept() async throws {
  let server = try await Gate().serve()
  let device = try Device()
  defer { device.clear() }
  let session = await device.start()
  let pause = Pause()
  device.logins.keeping.withLock { $0 = { _ in pause.wait() } }
  let entering = Task { await session.signIn(address: server.address.absoluteString, login: "made-up-1") }
  await until { pause.isReached.withLock { $0 } }
  // The app ends before the login is there, and then right after.
  if case .signedOut(nil) = await device.start().state {} else { Issue.record("There is no login yet") }
  device.logins.kept.withLock { $0[server.address] = "made-up-1" }
  let next = await device.start()
  await until { source(next) != nil }
  pause.goOn.signal()
  await entering.value
}

/// Why: an app that ended before the new login was written opened with the one before, for somebody else. A sign-out in
/// that time took notes of the new one along, which keep a request from going out twice.
@MainActor @Test(.timeLimit(.minutes(1)), arguments: [false, true])
func aLoginThatIsBeingReplacedIsNotUsed(signsOut: Bool) async throws {
  let gate = Gate()
  gate.set { $0.people["bobs"] = "bob" }
  let server = try await gate.serve()
  let device = try Device()
  defer { device.clear() }
  let session = await device.start()
  await session.signIn(address: server.address.absoluteString, login: "bobs")
  _ = try? await source(session)?.send(FactoryCommand(start))
  await session.signIn(address: server.address.absoluteString, login: "made-up-1")
  let notes = device.notes
  let pause = Pause()
  device.logins.keeping.withLock { $0 = { _ in pause.wait() } }
  device.logins.refuses.withLock { $0 = true }
  let entering = Task { await session.signIn(address: server.address.absoluteString, login: "bobs") }
  await until { pause.isReached.withLock { $0 } }
  if signsOut {
    let leaving = Task { await session.signOut() }
    await until { if case .leaving(failed: false) = session.state { true } else { false } }
    pause.goOn.signal()
    #expect(await leaving.value)
  } else {
    let next = await device.start()
    if case .signedOut(nil) = next.state {} else { Issue.record("\(next.state)") }
    pause.goOn.signal()
  }
  await entering.value
  #expect(device.logins.kept.withLock { $0.isEmpty } && notes.count == 1 && device.notes == notes)
}

/// Why: only one address is known, so the login for the one before stayed on the device for good.
@MainActor @Test(.timeLimit(.minutes(1))) func anotherFactoryTakesThePlaceOfTheFirst() async throws {
  let (gate, other) = (Gate(), Gate())
  let (server, second) = (try await gate.serve(), try await other.serve())
  let device = try Device()
  defer { device.clear() }
  let session = await device.start()
  await session.signIn(address: server.address.absoluteString, login: "made-up-1")
  let open = try #require(source(session))
  _ = try? await open.send(FactoryCommand(start))
  gate.set { $0.people = [:] }
  _ = try? await open.board()
  await until { if case .signedOut(.source(.signedOut)) = session.state { true } else { false } }
  // Why: a login that the new factory refuses must not cost the owner the notes.
  await session.signIn(address: second.address.absoluteString, login: "wrong")
  #expect(device.notes.count == 1 && session.address == server.address.absoluteString)

  device.logins.keepsForever.withLock { $0 = true }
  await session.signIn(address: second.address.absoluteString, login: "made-up-1")
  #expect(saysNotRemoved(session) && device.logins.kept.withLock { Array($0.keys) } == [server.address])
  device.logins.keepsForever.withLock { $0 = false }
  await session.signIn(address: second.address.absoluteString, login: "made-up-1")
  #expect(source(session) != nil && device.notes.isEmpty)
  #expect(device.logins.kept.withLock { Array($0.keys) } == [second.address])
  #expect(await session.signOut())
  #expect(isSignedOut(session, device))
}

/// Why: a refusal after a failed sign-out led to the form, and nothing there told of the login that was still kept.
@MainActor @Test func aRefusalAfterAFailedSignOutHidesNothing() async throws {
  let gate = Gate()
  let server = try await gate.serve()
  let device = try Device()
  defer { device.clear() }
  let session = await device.start()
  await session.signIn(address: server.address.absoluteString, login: "made-up-1")
  let open = try #require(source(session))
  device.logins.keepsForever.withLock { $0 = true }
  #expect(await !session.signOut())
  let asked = server.questions.count
  gate.set { $0.people = [:] }
  _ = try? await open.board()
  try await Task.sleep(for: .milliseconds(100))
  #expect(saysNotRemoved(session) && server.questions.count == asked)
}

/// Why: the sign-out didn't know of a login that was still being tried, and requests went on with it.
@MainActor @Test func nothingIsAskedWithALoginAfterTheSignOut() async throws {
  let gate = Gate()
  gate.set { ($0.projects, $0.holds) = (["proj-1", "proj-2"], "/v1/capabilities") }
  let server = try await gate.serve()
  let device = try Device()
  defer { device.clear() }
  let session = await device.start()
  let entering = Task { await session.signIn(address: server.address.absoluteString, login: "made-up-1") }
  await until { !server.questions.isEmpty }
  #expect(await session.signOut())
  gate.set { $0.holds = nil }
  await entering.value
  #expect(server.questions.count == 1 && isSignedOut(session, device))
}

/// Why: an app that ended during a sign-out asked for the device to be unlocked for ever, and removed nothing.
@MainActor @Test(.timeLimit(.minutes(1))) func aCutOffSignOutFinishesItself() async throws {
  let server = try await Gate().serve()
  let device = try Device()
  defer { device.clear() }
  let session = await device.start()
  await session.signIn(address: server.address.absoluteString, login: "made-up-1")
  _ = try? await source(session)?.send(FactoryCommand(start))
  let folder = try #require(device.notes.first).deletingLastPathComponent().path()
  try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder)
  #expect(await !session.signOut())
  #expect(saysNotRemoved(session))
  // The app ended before the login was gone, and the device is locked at the next start.
  device.logins.kept.withLock { $0[server.address] = "made-up-1" }
  let locked = await device.start()
  await until { saysNotRemoved(locked) }
  try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder)
  let next = await device.start()
  await until { isSignedOut(next, device) }
}

/// Why: a sign-in that waited for one sign-out went on after the next one, and its login stayed.
@MainActor @Test(.timeLimit(.minutes(1))) func aLaterSignOutEndsASignInThatWaits() async throws {
  let gate = Gate()
  gate.set { $0.people["made-up-2"] = "alice" }
  let server = try await gate.serve()
  let device = try Device()
  defer { device.clear() }
  let session = await device.start()
  await session.signIn(address: server.address.absoluteString, login: "made-up-1")
  var later: [Task<Void, Never>] = []
  let isOut = await device.signOut(session) {
    for step in 0..<3 {
      var hasBegun = false
      later.append(
        Task {
          hasBegun = true
          if step == 2 {
            _ = await session.signOut()
          } else {
            await session.signIn(address: server.address.absoluteString, login: "made-up-2")
          }
        })
      await until { hasBegun }
    }
  }
  for task in later { await task.value }
  #expect(isOut && isSignedOut(session, device))
}

/// Why: when the Keychain refused the login of the next person, their sign-out took the notes of the one before along.
@MainActor @Test func aSignOutLeavesTheNotesOfSomebodyElse() async throws {
  let gate = Gate()
  gate.set { $0.people["bobs"] = "bob" }
  let server = try await gate.serve()
  let device = try Device()
  defer { device.clear() }
  let session = await device.start()
  await session.signIn(address: server.address.absoluteString, login: "made-up-1")
  _ = try? await source(session)?.send(FactoryCommand(start))
  let hers = device.notes
  device.logins.refuses.withLock { $0 = true }
  await session.signIn(address: server.address.absoluteString, login: "bobs")
  #expect(await session.giveUp(nil, signIn: session.signInID))
  _ = try? await source(session)?.send(FactoryCommand(nextStart))
  #expect(device.notes.count == 2)
  // Why: the next start asks for a login, as the app says, and doesn't open with that of somebody else.
  #expect(!session.keepsLogin && device.logins.kept.withLock { $0.isEmpty })
  #expect(await session.signOut())
  #expect(hers.count == 1 && device.notes.map(\.lastPathComponent) == hers.map(\.lastPathComponent))
}

/// Why: a question that was on its way went on with the login after the sign-out.
@MainActor @Test(.timeLimit(.minutes(1))) func theSignOutEndsWhatIsOnItsWay() async throws {
  let gate = Gate()
  let server = try await gate.serve()
  let device = try Device()
  defer { device.clear() }
  defer { gate.set { $0.holds = nil } }
  let session = await device.start()
  await session.signIn(address: server.address.absoluteString, login: "made-up-1")
  let open = try #require(source(session))
  gate.set { $0.holds = "/v1/" }
  let before = server.questions.count
  var isOver = false
  let reading = Task {
    _ = try? await open.board()
    isOver = true
  }
  await until { server.questions.count > before }
  #expect(await session.signOut())
  // The factory still holds its answer back.
  for _ in 0..<100 where !isOver { try await Task.sleep(for: .milliseconds(5)) }
  #expect(isOver)
  await reading.value
}

/// Ends the transport at the moment that it takes the login.
private final class EndingLogins: LoginStore {
  let transport = Mutex<Transport?>(nil)
  func token(for _: URL) -> String? {
    transport.withLock { $0 }?.end()
    return "made-up-1"
  }
  func keep(_: String, for _: URL) {}
  func forget(_: URL) {}
}
/// Why: a request that had the login already was sent after the sign-out, because it began a moment later.
@MainActor @Test func aRequestThatHasTheLoginDoesNotBeginAfterTheEnd() async throws {
  let server = try await Gate().serve()
  let logins = EndingLogins()
  let transport = try #require(Transport(address: server.address, logins: logins))
  logins.transport.withLock { $0 = transport }
  await #expect(throws: SourceProblem.signedOut) { try await transport.ask(Wire.getCapabilities()) }
  #expect(server.questions.isEmpty)
}

/// Why: the app can end after each single thing that it stores. The next start has to find a login or finish its removal.
@MainActor @Test(.timeLimit(.minutes(2))) func anAppThatEndsAnywhereLeavesNothingBehind() async throws {
  let gates = [Gate(), Gate()]
  for gate in gates { gate.set { ($0.people["made-up-2"], $0.disposition) = ("alice", "applied") } }
  let servers = [try await gates[0].serve(), try await gates[1].serve()]
  let device = try Device()
  defer { device.clear() }
  let session = await device.start()
  let (logins, folder, suite) = (device.logins, device.folder, device.suite)
  let points = Mutex<[Data]>([])
  /// All that is stored now, as it would be found after the end of the app.
  let look: @Sendable () -> Void = {
    let copy = URL.temporaryDirectory.appending(path: "session-\(UUID().uuidString)", directoryHint: .isDirectory)
    try? FileManager.default.copyItem(at: folder, to: copy)
    let kept = logins.kept.withLock { $0.map { [$0.key.absoluteString, $0.value] } }
    let all: [Any] = [UserDefaults.standard.persistentDomain(forName: suite) ?? [:], kept, copy.path()]
    if let data = try? PropertyListSerialization.data(fromPropertyList: all, format: .binary, options: 0) {
      points.withLock { $0.append(data) }
    }
  }
  logins.changed.withLock { $0 = look }
  let center = NotificationCenter.default
  let observer = center.addObserver(forName: UserDefaults.didChangeNotification, object: device.settings, queue: nil) { _ in
    look()
  }
  for (login, server) in [("made-up-1", servers[0]), ("made-up-2", servers[0]), ("made-up-1", servers[1])] {
    await session.signIn(address: server.address.absoluteString, login: login)
    _ = try? await source(session)?.send(FactoryCommand(start))
  }
  #expect(await session.signOut())
  center.removeObserver(observer)
  let found = points.withLock { $0 }
  // Each login and each setting was one, so this can't pass by looking at nothing.
  #expect(found.count > 15)

  for (point, data) in found.enumerated() {
    let all = try #require(PropertyListSerialization.propertyList(from: data, format: nil) as? [Any])
    let next = try Device(folder: URL(filePath: #require(all[2] as? String), directoryHint: .isDirectory))
    defer { next.clear() }
    for (key, value) in try #require(all[0] as? [String: Any]) { next.settings.set(value, forKey: key) }
    // Else a later removal takes notes along whose login was already being replaced.
    let marks = ["factoryLoginToKeep", "factoryNotesOf"].compactMap(next.settings.string)
    #expect(marks.count < 2, "point \(point)")
    for login in try #require(all[1] as? [[String]]) {
      let address = try #require(URL(string: login[0]))
      next.logins.kept.withLock { $0[address] = login[1] }
    }
    let after = await next.start()
    await until { if case .leaving(failed: false) = after.state { false } else { true } }
    if case .signedOut = after.state {
      // A sign-in that was cut off has an address and leaves the notes of the login before, which can still be asked about.
      #expect((next.notes.isEmpty || !after.address.isEmpty) && next.logins.kept.withLock { $0.isEmpty }, "point \(point)")
    } else {
      #expect(source(after) != nil, "point \(point): \(after.state)")
      #expect(next.logins.kept.withLock { $0.keys.map(\.absoluteString) } == [after.address], "point \(point)")
      #expect(await after.signOut())
      #expect(isSignedOut(after, next), "point \(point)")
    }
  }
}

/// Why: "Go on" in a second window did nothing during a sign-out that then failed, and the page stayed as it was.
@MainActor @Test(.timeLimit(.minutes(1))) func goingOnDuringTheSignOutChangesNothing() async throws {
  let server = try await Gate().serve()
  let device = try Device()
  defer { device.clear() }
  let old = SavedCommands(in: device.folder, factory: server.address, project: "proj-1", login: "earlier")
  try old.keep(FactoryCommand(start), input: "sha256:" + String(repeating: "a", count: 64))
  let session = await device.start()
  await session.signIn(address: server.address.absoluteString, login: "made-up-1")
  guard case .unclear = session.state else {
    Issue.record("\(session.state)")
    return
  }
  let shown = session.signInID
  device.logins.keepsForever.withLock { $0 = true }
  let isOut = await device.signOut(session) { _ = await session.giveUp(nil, signIn: shown) }
  #expect(!isOut && saysNotRemoved(session))
}

#if os(macOS)
  /// Marks where the screens are.
  private struct Below: NSViewRepresentable {
    final class Mark: NSView {}
    func makeNSView(context: Context) -> Mark { Mark() }
    func updateNSView(_: Mark, context: Context) {}
  }
#else
  private struct Below: UIViewRepresentable {
    final class Mark: UIView {}
    func makeUIView(context: Context) -> Mark { Mark() }
    func updateUIView(_: Mark, context: Context) {}
  }
  /// These tests run without an app, so there is no scene to put a window in.
  @diagnose(DeprecatedDeclaration, as: ignored, reason: "Every other way to make a window needs a scene.")
  @MainActor private func windowWithoutScene(_ frame: CGRect) -> UIWindow { UIWindow(frame: frame) }
#endif

/// Why: in the largest words these notices are higher than a phone on its side, and their buttons are the only way on.
@MainActor @Test func whatStandsAboveTheScreensScrollsWithItsButtons() async throws {
  let gate = Gate()
  let server = try await gate.serve()
  let device = try Device()
  defer { device.clear() }
  let stuck = await renewed(gate, device, server)
  _ = try await source(stuck)?.send(FactoryCommand(start))
  await until { stuck.stuck != nil }
  /// The window is never on the screen. The last value is the height that a notch and a home bar leave free.
  func look(_ session: FactorySession, _ text: DynamicTypeSize, _ size: CGSize) async throws -> (Bool?, CGRect, CGFloat) {
    let root = FactoryGate(session) { _ in Below() }.environment(\.dynamicTypeSize, text)
    #if os(macOS)
      let window = NSWindow(
        contentRect: CGRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
      window.isReleasedWhenClosed = false
      let host = NSHostingView(rootView: root)
      host.sizingOptions = []
      window.contentView = host
      window.setContentSize(size)
      func all(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(all) }
      await until {
        host.layoutSubtreeIfNeeded()
        return all(host).contains { $0 is Below.Mark && $0.frame.height > 0 }
      }
      let views = all(host)
      let below = try #require(views.first { $0 is Below.Mark })
      defer { window.close() }
      let free = size.height
      let scrolls = views.compactMap { $0 as? NSScrollView }.first.map {
        ($0.documentView?.frame.height ?? 0) > $0.contentView.bounds.height && $0.contentView.bounds.height > size.height * 0.3
      }
    #else
      let controller = UIHostingController(rootView: root)
      let window = windowWithoutScene(CGRect(origin: .zero, size: size))
      window.rootViewController = controller
      window.isHidden = false
      defer { window.isHidden = true }
      let host = controller.view!
      func all(_ view: UIView) -> [UIView] { [view] + view.subviews.flatMap(all) }
      await until {
        host.layoutIfNeeded()
        return all(host).contains { $0 is Below.Mark && $0.frame.height > 0 }
      }
      let views = all(host)
      let below = try #require(views.first { $0 is Below.Mark })
      let free = size.height - host.safeAreaInsets.top - host.safeAreaInsets.bottom
      let scrolls = views.compactMap { $0 as? UIScrollView }.first.map {
        $0.contentSize.height > $0.bounds.height && $0.bounds.height > size.height * 0.3
      }
    #endif
    return (scrolls, below.convert(below.bounds, to: host), free)
  }
  let size = CGSize(width: 700, height: 340)
  let (scroll, below, free) = try await look(stuck, .accessibility5, size)
  #expect(scroll == true)
  #expect(below.height > free * 0.4)

  // Without a notice the screens have it all.
  #expect(await stuck.answerStuck(try #require(stuck.stuck?.id), signIn: stuck.signInID, sendAgain: false) == nil)
  let alone = try await look(stuck, .accessibility5, size)
  #expect(abs(alone.1.height - alone.2) < 1)

  // The same for what has ended.
  gate.set { $0.disposition = "applied" }
  let ended = await device.start()
  await until { ended.shownEnd != nil }
  #expect(try await look(ended, .accessibility5, CGSize(width: 320, height: 200)).0 == true)
  #expect(try await look(ended, .large, size).0 == nil)
}

/// Why: all data of the factory lives on the owner's computer. The phone may show it and stores nothing of it, also not
/// what an earlier version of the app has left there.
@MainActor @Test func aPhoneStoresNothingOfTheFactory() async throws {
  let gate = Gate()
  gate.set { $0.projects = ["proj-1", "proj-2"] }
  let server = try await gate.serve()
  let device = try Device(isPhone: true)
  defer { device.clear() }
  let earlier = SavedCommands(in: device.folder, factory: server.address, project: "proj-1", login: "made-up-1")
  try earlier.keep(FactoryCommand(start), input: "sha256:made-up")
  device.settings.set("proj-1", forKey: "factoryProject")
  func isClean() -> Bool {
    !FileManager.default.fileExists(atPath: device.folder.path(percentEncoded: false))
      && device.settings.string(forKey: "factoryProject") == nil
  }

  let session = await device.start()
  #expect(isClean())
  await session.signIn(address: server.address.absoluteString, login: "made-up-1")
  guard case .choosing(let projects) = session.state else {
    Issue.record("\(session.state)")
    return
  }
  await session.choose(projects[0])
  let command = FactoryCommand(start)
  _ = try? await source(session)?.send(command)
  // The note is there for as long as the app runs, and in no file.
  #expect(try await source(session)?.unsettled().map(\.id) == [command.id])
  #expect(isClean())
  // The next start asks for the project again.
  let next = await device.start()
  guard case .choosing = next.state else {
    Issue.record("\(next.state)")
    return
  }
}

/// Why: what is on a screen must not stay in the memory of a phone that is put away. The chosen project stays, so that the
/// owner is not asked again at each return.
@MainActor @Test func aPhoneDropsInTheBackgroundWhatItShowed() async throws {
  let gate = Gate()
  gate.set { $0.projects = ["proj-1", "proj-2"] }
  let server = try await gate.serve()
  let device = try Device(isPhone: true)
  defer { device.clear() }
  let session = await device.start()
  await session.signIn(address: server.address.absoluteString, login: "made-up-1")
  guard case .choosing(let projects) = session.state else {
    Issue.record("\(session.state)")
    return
  }
  await session.choose(projects[1])
  _ = try? await source(session)?.send(FactoryCommand(start))
  var held = desk(session)
  weak let shown = held
  await held?.queue.refresh()
  #expect(held?.queue.state.value != nil)

  await device.leave(session)
  guard case .opening = session.state else {
    Issue.record("\(session.state)")
    return
  }
  #expect(session.projects == nil && session.ends.isEmpty && session.stuck == nil)
  // Also whoever still holds the desk, as a request on its way does, finds nothing there.
  #expect(held?.queue.state.value == nil)
  held = nil
  await until { shown == nil }

  await device.resume(session)
  #expect(session.openProject == "proj-2")
  let next = try #require(desk(session))
  #expect(next.outstanding.isEmpty)
  #expect(try await source(session)?.unsettled() == [])
}

/// Why: a sign-out is a way past the page that says the files can't be removed, and they must not stay for good.
@MainActor @Test func aPhoneEntersNothingWhileEarlierFilesStay() async throws {
  let server = try await Gate().serve()
  let device = try Device(isPhone: true)
  defer { device.clear() }
  let earlier = SavedCommands(in: device.folder, factory: server.address, project: "proj-1", login: "made-up-1")
  try earlier.keep(FactoryCommand(start), input: "sha256:made-up")
  let kept = try #require(device.notes.first).deletingLastPathComponent().path(percentEncoded: false)
  func allow(_ mode: Int) throws { try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: kept) }
  try allow(0o500)
  defer { try? allow(0o700) }

  let session = await device.start()
  #expect(await session.signOut())
  await session.signIn(address: server.address.absoluteString, login: "made-up-1")
  if case .signedOut(.source(.loginUnavailable)) = session.state {} else { Issue.record("\(session.state)") }
  try allow(0o700)
  await session.signIn(address: server.address.absoluteString, login: "made-up-1")
  #expect(desk(session) != nil && device.notes.isEmpty)
}

#if os(iOS)
  /// Why: the system tells only the app that it has left. Without the screens passing that on, nothing would be dropped.
  @MainActor @Test func theScreensOfAPhoneSayThatTheAppHasLeft() async throws {
    let server = try await Gate().serve()
    let device = try Device(isPhone: true)
    defer { device.clear() }
    let session = await device.start()
    await session.signIn(address: server.address.absoluteString, login: "made-up-1")
    #expect(desk(session) != nil)
    let window = windowWithoutScene(CGRect(x: 0, y: 0, width: 400, height: 800))
    window.rootViewController = UIHostingController(rootView: FactoryGate(session) { _ in Color.clear })
    window.isHidden = false
    defer { window.isHidden = true }
    // Not before the screens are up does anybody listen.
    await until {
      NotificationCenter.default.post(name: UIApplication.didEnterBackgroundNotification, object: nil)
      return desk(session) == nil
    }
  }
#endif
