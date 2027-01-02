import FactoryModel
import Foundation
import Observation

/// Which factory this app is signed in to, from its start to a source that the screens can use. There is one for the
/// whole app, shared by all windows: it owns the login and the commands of which no end is known.
///
/// What this device stores is in one of four conditions:
/// - Nothing: no address.
/// - Being replaced: an address and the mark of the login that is to be kept there, written before the login. Any other
///   login that is found there is the one before. It is never used and has to go, and until it has gone nobody gets in. No
///   notes belong to this device's login then, so no removal takes any along.
/// - Signed in: an address and whose notes there are, written after the login.
/// - Leaving: a mark is set as well. It is set before anything goes, and it goes last. The only way out is to remove all.
///
/// Only `keep`, `removeOther` and `remove` change that, one at a time and in the order of the taps (`inOrder`).
///
/// An iPhone keeps no data of the factory: its notes and the project stay in memory, and nothing of the address is shown
/// again after the app has been in the background (`goToBackground`). The login stays in the Keychain.
@MainActor @Observable
public final class FactorySession {
  public enum State: Sendable {
    case opening
    /// The owner has just signed in or chosen, and the factory is asked. The loop leaves this alone.
    case entering
    /// The owner has to give an address and a login.
    case signedOut(SignInProblem?)
    /// The login and its notes are being removed, or that failed. There is no way back to the screens.
    case leaving(failed: Bool)
    /// The login is there, but the factory or this device can't be asked yet. It is tried again.
    case waiting(SourceProblem)
    /// Without any project it waits for the first one.
    case choosing([FactoryProject])
    /// Nobody can say what became of a command from before. The owner asks again or gives up on it.
    case unsettled(FactoryCommand, CommandState.Unresolved)
    /// Notes that this login can't ask about: files that can't be understood, and commands of an earlier login. The
    /// owner has to know of them. They stay.
    case unclear(unreadable: Int, ofOthers: Int)
    /// The desk lives as long as this sign-in.
    case open(FactoryDesk)
  }
  public enum SignInProblem: Hashable, Sendable {
    case address
    case login
    case source(SourceProblem)
  }
  /// How a command ended that no screen asks about any more.
  public struct End: Sendable {
    public let command: FactoryCommand
    public let answer: CommandAnswer
  }

  /// Identifies the sign-in that showed a recovery button, even when the next one has the same notes.
  public private(set) var signInID = UUID()
  public private(set) var state = State.opening
  /// The page with all projects of the factory. It lives as long as this sign-in, also when no project can be opened.
  public private(set) var projects: ProjectsController?
  /// The same page where it may stand over what is shown. Without any project it is what is shown.
  public var projectsToShow: ProjectsController? {
    switch state {
    case .open: projects
    case .choosing(let choice) where !choice.isEmpty: projects
    default: nil
    }
  }
  /// The project on the screens.
  public var openProject: String? { if case .open = state { source?.project } else { nil } }
  /// The project that the factory is just being asked for, to open it. Until it answers, no other one can be opened.
  public private(set) var opening: String?
  /// Shown one by one, from the first. Each stays noted until the owner has seen it.
  public private(set) var ends: [End] = []
  /// An end that the owner has read and that this device can't put away now. It stays, and OK can be pressed again.
  package private(set) var stuckEnd: FactoryCommand.ID?
  @ObservationIgnored private var leaving: Set<FactoryCommand.ID> = []
  /// The end to show now. It waits for the screens, which then show the way to an approval.
  package var shownEnd: End? { if case .open = state { ends.first } else { nil } }
  /// The owner wants to send what an earlier login has sent, too, and nobody can say how that ended.
  public private(set) var stuck: FactoryCommand?
  /// False when this device can't keep the login, so that it is asked for again at the next start.
  public private(set) var keepsLogin = true
  /// The Keychain or the files have not answered for a while. What was asked of them can't be taken back and still comes to
  /// pass, so everything after it waits, and goes on by itself with the answer.
  public private(set) var isKeptWaiting = false
  /// The folder with the notes that could not be removed, when the login itself is gone.
  public private(set) var stuckNotes: URL?
  /// Of the login that this device keeps or has kept. Empty when nothing of a login is left.
  public private(set) var address: String { didSet { settings.set(address, forKey: Self.addressKey) } }

  @ObservationIgnored private let logins: any LoginStore
  @ObservationIgnored private let settings: UserDefaults
  @ObservationIgnored private let folder: URL
  @ObservationIgnored private let every: Duration
  /// On the iPhone: the notes stay in memory, and the project is not saved.
  @ObservationIgnored private let memory: NotesInMemory?
  @ObservationIgnored private var chosenProject: String?
  /// Files of an earlier version are removed once at the start.
  @ObservationIgnored private var hasRemovedEarlier = false
  @ObservationIgnored private let patience: Duration
  /// A login that the device's own store didn't take, as in a Mac app without a signing team.
  @ObservationIgnored private var held: (login: String, address: URL)?
  @ObservationIgnored private var connection: (transport: Transport, login: LiveLogin)?
  @ObservationIgnored private var source: HTTPSource?
  @ObservationIgnored private var desk: FactoryDesk?
  /// The owner knows of the unclear notes.
  @ObservationIgnored private var passedUnclear = false
  /// The step of `run` that is under way. Going to the background gives it up, so that the return doesn't wait for it.
  @ObservationIgnored private var stepping: UUID?
  /// The last of the steps that read or change what is stored.
  @ObservationIgnored private var last: Task<Void, Never>?
  /// Each step ends the ones before it, so that a late answer changes nothing.
  @ObservationIgnored private var turn = 0
  private static let (addressKey, projectKey) = ("factoryAddress", "factoryProject")
  private static let (whoseKey, leavingKey) = ("factoryNotesOf", "factoryLeaving")
  private static let expectedKey = "factoryLoginToKeep"
  /// The mark of the present login in its notes. Those of anybody else are never removed.
  private var whose: String? {
    get { settings.string(forKey: Self.whoseKey) }
    set { settings.set(newValue, forKey: Self.whoseKey) }
  }
  /// The mark of the login that is being kept.
  private var expected: String? {
    get { settings.string(forKey: Self.expectedKey) }
    set { settings.set(newValue, forKey: Self.expectedKey) }
  }
  /// The project that was open last. The iPhone doesn't save it, so it asks the factory at each start.
  private var lastProject: String? {
    get { memory == nil ? settings.string(forKey: Self.projectKey) : chosenProject }
    set { if memory == nil { settings.set(newValue, forKey: Self.projectKey) } else { chosenProject = newValue } }
  }
  private var isLeaving: Bool {
    get { settings.bool(forKey: Self.leavingKey) }
    set { settings.set(newValue, forKey: Self.leavingKey) }
  }

  /// `service` names the app in the Keychain.
  public convenience init(service: String) {
    #if os(iOS)
      let keepsNothing = true
    #else
      let keepsNothing = false
    #endif
    self.init(
      logins: KeychainLogins(service: service), settings: .standard, folder: SavedCommands.folder, keepsNothing: keepsNothing)
  }
  /// `keepsNothing` is the iPhone: its notes and its project are not written to the device.
  init(
    logins: any LoginStore, settings: UserDefaults, folder: URL, askEvery every: Duration = .seconds(5),
    patience: Duration = .seconds(10), keepsNothing: Bool = false
  ) {
    self.logins = logins
    self.settings = settings
    self.folder = folder
    self.every = every
    memory = keepsNothing ? NotesInMemory() : nil
    self.patience = patience
    address = settings.string(forKey: Self.addressKey) ?? ""
  }

  /// Opens what this device is signed in to, tries again while that can't be asked, and follows what was accepted. Each
  /// window starts it with `.task`; together they ask no more than one. A window that closes interrupts no question.
  public func run() async {
    while !Task.isCancelled {
      if stepping == nil {
        let mine = UUID()
        stepping = mine
        // The app can leave before the task begins, and then this step is no more.
        await Task { if stepping == mine { await step() } }.value
        if stepping == mine { stepping = nil }
      }
      try? await Task.sleep(for: every)
    }
  }
  private func step() async {
    switch state {
    case .opening, .waiting: await open()
    case .unsettled: await settle()
    case .open: await follow()
    case .choosing(let projects) where projects.isEmpty: await lookForTheFirst()
    case .entering, .signedOut, .leaving, .choosing, .unclear: break
    }
  }

  private func lookForTheFirst() async {
    guard let connection, let found = try? await HTTPSource.discover(connection.transport), !found.projects.isEmpty,
      case .choosing(let none) = state, none.isEmpty, connection.login === self.connection?.login
    else { return }
    await enter(found.projects, connection)
  }

  /// Takes a login that was made for this device in the terminal. It is kept only when the factory knows it, and only
  /// after what an earlier sign-out has left is gone.
  public func signIn(address text: String, login: String) async {
    leave(.entering)
    let mine = turn
    let isGone = await inOrder {
      guard self.turn == mine, self.isLeaving else { return true }
      return await self.remove()
    }
    guard turn == mine else { return }
    guard isGone else { return leave(.leaving(failed: true)) }
    let login = login.trimmingCharacters(in: .whitespacesAndNewlines)
    guard let address = Self.address(text), let new = connect(address, login) else {
      return state = .signedOut(.address)
    }
    guard Transport.canBeLogin(login) else { return state = .signedOut(.login) }
    connection = new
    do throws(SourceProblem) {
      let found = try await HTTPSource.discover(new.transport)
      guard await inOrder({ await self.keep(login, for: address, in: mine) }), turn == mine else { return }
      await enter(found, new)
    } catch {
      if turn == mine { leave(.signedOut(.source(error))) }
    }
  }
  public func choose(_ project: FactoryProject) async {
    guard case .choosing = state, let connection else { return }
    state = .entering
    lastProject = project.id
    await enter([project], connection)
  }

  /// Opens another project, also one that was added since the sign-in. What was sent to the one before stays noted. The
  /// page with the projects closes only here, with the switch.
  public func open(project id: String) async throws(SourceProblem) {
    switch state {
    case .open, .choosing: break
    default: return
    }
    guard let connection, opening == nil else { return }
    let mine = turn
    let found: FactoryOffer
    do {
      opening = id
      // After the connection has gone, `opening` can be that of another switch.
      defer { if self.connection?.login === connection.login { opening = nil } }
      found = try await HTTPSource.discover(connection.transport)
    }
    guard turn == mine, connection.login === self.connection?.login else { return }
    guard let project = found.projects.first(where: { $0.id == id }) else { throw .gone }
    turn += 1
    signInID = UUID()
    let (entered, saved) = (turn, source?.saved)
    // On a phone the notes are in memory, so this waits for nothing. Nothing may be left when the app goes right now.
    if memory != nil {
      saved?.close()
      desk?.drop()
    }
    (source, desk, ends, stuck, stuckEnd, passedUnclear) = (nil, nil, [], nil, nil, false)
    state = .entering
    projects?.isShown = false
    lastProject = id
    // A late answer writes nothing any more. Its note is there, and the next time in this project asks for the receipt.
    // This waits for a note that is just being written, and a sign-out waits for this.
    await inOrder { try? await self.aside { saved?.close() } }
    guard turn == entered else { return }
    await enter([project], connection)
  }

  /// Asks for the receipt of the command from before once more.
  public func ask() async {
    if case .unsettled = state { await settle() }
  }
  /// The owner looks at the present state and decides anew. This doesn't say that nothing was done. False when this
  /// device can't forget the command now.
  public func giveUp(_ id: FactoryCommand.ID?, signIn: UUID) async -> Bool {
    guard signIn == signInID else { return true }
    switch state {
    case .unsettled(let command, _) where command.id == id:
      guard let source else { return false }
      let isGone = await source.forget(command)
      guard source === self.source else { return true }
      guard isGone else { return false }
    case .unclear where id == nil: passedUnclear = true
    default: return true
    }
    await settle()
    return true
  }
  /// The owner has seen how exactly this command ended. It stays in `ends` until its note is gone: as long as it is there,
  /// nothing takes the note for a new result.
  public func seen(_ id: FactoryCommand.ID) async {
    guard let source, let end = ends.first(where: { $0.command.id == id }), leaving.insert(id).inserted else { return }
    defer { leaving.remove(id) }
    let isGone = await source.forget(end.command)
    guard source === self.source else { return }
    stuckEnd = isGone ? nil : id
    guard isGone else { return }
    ends.removeAll { $0.command.id == id }
    desk?.seen(end.command, end.answer)
  }

  /// The owner has checked what `stuck` did, or leaves it at that. Only with `sendAgain` its note goes, so that the
  /// same thing can be sent anew; this sends nothing. It says why nothing has changed when the factory or this device
  /// can't tell now whether that is right, and the question stays.
  public func answerStuck(_ id: FactoryCommand.ID, signIn: UUID, sendAgain: Bool) async -> SourceProblem? {
    guard signIn == signInID, let command = stuck, command.id == id, let source else { return nil }
    if sendAgain { do throws(SourceProblem) { try await source.release(command) } catch { return error } }
    if source === self.source, stuck == command { stuck = nil }
    return nil
  }

  /// The app has gone to the background. An iPhone drops all that it has shown, and the next `run` asks for it again.
  /// The chosen project stays, so that the owner is not asked at each return. A request that is on its way still gets there.
  package func goToBackground() {
    guard let memory else { return }
    stepping = nil
    // A request that is on its way holds on to the desk or the page with the projects until it is answered.
    desk?.drop()
    projects?.drop()
    switch state {
    case .signedOut, .leaving: break
    default: leave(.opening, cutsOff: false)
    }
    // Only now: nothing can write a note any more.
    memory.clear()
  }

  /// Removes the login and then its notes from this device. The login itself is ended in the terminal. False when not
  /// everything could be removed; it can be tried again then, and the next start does so by itself.
  public func signOut() async -> Bool {
    isLeaving = true
    leave(.leaving(failed: false))
    let mine = turn
    let isOut = await inOrder { await self.remove() }
    if turn == mine { state = isOut ? .signedOut(nil) : .leaving(failed: true) }
    return isOut
  }

  /// After a removal that failed. Only a sign-out takes the notes along.
  public func removeAgain() async {
    guard case .leaving(failed: true) = state else { return }
    if isLeaving {
      _ = await signOut()
    } else {
      leave(.leaving(failed: false))
      let mine = turn
      let isGone = await inOrder { await self.removeOther() }
      if turn == mine { state = isGone ? .signedOut(nil) : .leaving(failed: true) }
    }
  }

  private func inOrder<Value: Sendable>(_ step: @escaping @MainActor () async -> Value) async -> Value {
    let task = Task { [last] in
      await last?.value
      return await step()
    }
    last = Task { _ = await task.value }
    return await task.value
  }
  /// False when something else was begun since, or when the login for another factory could not be removed first.
  private func keep(_ login: String, for address: URL, in mine: Int) async -> Bool {
    guard turn == mine else { return false }
    // Only one address is known, so nothing may stay behind at another one.
    if isLeaving || self.address != address.absoluteString {
      let isGone = await remove()
      guard turn == mine else { return false }
      guard isGone else {
        leave(.leaving(failed: true))
        return false
      }
    }
    let mark = SavedCommands.mark(of: login, at: address)
    // In this order, also below: wherever the app ends, the two marks are never there together.
    whose = nil
    expected = mark
    held = nil
    self.address = address.absoluteString
    lastProject = nil
    let isKept = await isWritten(login, for: address)
    if !isKept, await !removeOther() {
      if turn == mine { leave(.leaving(failed: true)) }
      return false
    }
    // Something else was begun. The next start finds this login, or a sign-out removes it.
    guard turn == mine else { return false }
    (keepsLogin, held, passedUnclear) = (isKept, isKept ? nil : (login, address), false)
    expected = nil
    whose = mark
    return true
  }
  /// Removes the login before the one that was to be kept, and no notes.
  private func removeOther() async -> Bool {
    do { if let address = Self.address(address) { try await forget(address) } } catch { return false }
    expected = nil
    return true
  }
  /// It can begin anew wherever it was cut off. What was sent before has no way to write a note any more.
  private func remove() async -> Bool {
    isLeaving = true
    (held, stuckNotes) = (nil, nil)
    do {
      if let address = Self.address(address) { try await forget(address) }
    } catch { return false }
    do { if let whose { try await clean(whose) } } catch {
      stuckNotes = folder
      return false
    }
    guard await removeEarlier() else {
      stuckNotes = folder
      return false
    }
    address = ""
    for key in [Self.projectKey, Self.whoseKey, Self.expectedKey, Self.leavingKey] { settings.removeObject(forKey: key) }
    chosenProject = nil
    return true
  }
  /// The Keychain and the files can keep it waiting, so the screens don't. Nor do they hold one of the few threads that all
  /// tasks share: with as many waiting as there are processors, nothing else in the app would go on.
  private func aside<Value: Sendable>(_ work: @escaping @Sendable () throws -> Value) async throws -> Value {
    let watch = Task {
      try? await Task.sleep(for: patience)
      if !Task.isCancelled { isKeptWaiting = true }
    }
    defer {
      watch.cancel()
      isKeptWaiting = false
    }
    return try await withCheckedThrowingContinuation { next in
      DispatchQueue.global(qos: .userInitiated).async { next.resume(with: Result(catching: work)) }
    }
  }
  private func forget(_ address: URL) async throws {
    try await aside { [logins] in try logins.forget(address) }
  }
  private func clean(_ mark: String) async throws {
    try await aside { [folder, memory] in
      if let memory { SavedCommands.removeAll(of: mark, in: memory) } else { try SavedCommands.removeAll(of: mark, in: folder) }
    }
  }
  /// What an earlier version left on an iPhone: the files of its notes and the saved project. Nothing is entered before
  /// that is done.
  private func removeEarlier() async -> Bool {
    guard memory != nil, !hasRemovedEarlier else { return true }
    settings.removeObject(forKey: Self.projectKey)
    do { try await aside { [folder] in try SavedCommands.removeFolder(folder) } } catch { return false }
    hasRemovedEarlier = true
    return true
  }
  /// The only way out of a login and out of a connection. Nothing that was learned with it stays on a screen; what is
  /// still noted is found again by the next one.
  private func leave(_ next: State, cutsOff: Bool = true) {
    turn += 1
    signInID = UUID()
    source?.saved?.close()
    if cutsOff { connection?.transport.end() } else { connection?.transport.finish() }
    (connection, source, desk, projects, ends, stuck, stuckEnd) = (nil, nil, nil, nil, [], nil, nil)
    opening = nil
    state = next
  }

  private func isWritten(_ login: String, for address: URL) async -> Bool {
    (try? await aside { [logins] in try logins.keep(login, for: address) }) != nil
  }
  private func kept(for address: URL) async -> Result<String?, any Error> {
    do { return .success(try await aside { [logins] in try logins.token(for: address) }) } catch { return .failure(error) }
  }

  private func open() async {
    // Before the files of an earlier version: a sign-out removes the login also while they can't be removed.
    if isLeaving {
      _ = await signOut()
      return
    }
    let before = turn
    let isClean = await removeEarlier()
    // The app can have left meanwhile, and then nothing is asked before it returns.
    guard turn == before else { return }
    guard isClean else { return state = .waiting(.loginUnavailable) }
    leave(state)
    let mine = turn
    guard let address = Self.address(address) else { return state = .signedOut(nil) }
    let login: String?
    do {
      login = try await held?.address == address ? held?.login : inOrder { await self.kept(for: address) }.get()
    } catch {
      if turn == mine { state = .waiting(.loginUnavailable) }
      return
    }
    guard turn == mine else { return }
    guard let login, let new = connect(address, login) else { return state = .signedOut(nil) }
    let mark = SavedCommands.mark(of: login, at: address)
    if let expected, expected != mark {
      let isGone = await inOrder { await self.removeOther() }
      if turn == mine { state = isGone ? .signedOut(nil) : .leaving(failed: true) }
      return
    }
    expected = nil
    whose = mark
    // From here on a sign-out can stop it.
    connection = new
    do throws(SourceProblem) {
      let found = try await HTTPSource.discover(new.transport)
      if turn == mine { await enter(found, new) }
    } catch {
      if turn == mine { state = error == .signedOut ? .signedOut(.source(error)) : .waiting(error) }
    }
  }

  private func enter(_ offer: FactoryOffer, _ new: (transport: Transport, login: LiveLogin)) async {
    let source = HTTPProjects(new.transport, offer, askEvery: every)
    projects = ProjectsController(source)
    // Without a project to open, the page is still there to add one.
    if offer.projects.isEmpty, source.isOffered {
      connection = new
      return state = .choosing([])
    }
    await enter(offer.projects, new)
  }
  private func enter(_ found: [FactoryProject], _ new: (transport: Transport, login: LiveLogin)) async {
    connection = new
    let last = lastProject
    guard let project = found.first(where: { $0.id == last }) ?? (found.count == 1 ? found[0] : nil) else {
      return state = found.isEmpty ? .waiting(.gone) : .choosing(found)
    }
    // Also one that was the only one: a second one that is added meanwhile raises no question at the return.
    if memory != nil { chosenProject = project.id }
    let source = HTTPSource(
      new.transport, project, login: new.login.text, commandsIn: folder, inMemory: memory, askEvery: every
    ) { [weak self, signIn = signInID] command in
      Task { @MainActor in
        // The same project can have been opened anew since.
        guard let self, self.signInID == signIn else { return }
        self.stuck = command
      }
    }
    (self.source, desk) = (source, FactoryDesk(source))
    await settle()
  }
  /// The screens come only when each command from before has an end, is known to be under way, or was given up.
  private func settle() async {
    guard let source, let desk else { return }
    turn += 1
    let mine = turn
    do throws(SourceProblem) {
      let notes = try await source.noted()
      var others = 0
      var underWay: [FactoryCommand] = []
      for note in notes.others {
        let answer = try await source.claim(note.command, input: note.input)
        guard turn == mine else { return }
        guard let answer else {
          others += 1
          continue
        }
        if answer == .accepted { underWay.append(note.command) } else { ends.append(End(command: note.command, answer: answer)) }
      }
      for command in notes.own where !ends.contains(where: { $0.command.id == command.id }) {
        var why = CommandState.Unresolved.notKnown
        var answer: CommandAnswer?
        do throws(SourceProblem) { answer = try await source.outcome(of: command) } catch { why = .notAsked(error) }
        guard turn == mine else { return }
        guard let answer else { return state = .unsettled(command, why) }
        if answer == .accepted { underWay.append(command) } else { ends.append(End(command: command, answer: answer)) }
      }
      guard turn == mine else { return }
      let isClear = notes.unreadable + others == 0 || passedUnclear
      // An approval that is under way is in no list of the factory. On the desk it has a page until it has an end.
      if isClear { for command in underWay { desk.takeUp(command) } }
      state = isClear ? .open(desk) : .unclear(unreadable: notes.unreadable, ofOthers: others)
    } catch {
      if turn == mine { state = .waiting(error) }
    }
  }
  /// What is noted when the desk doesn't know of it. It is shown whatever the factory says about it, also nothing.
  private func follow() async {
    guard let source, let desk else { return }
    func isShown(_ command: FactoryCommand) -> Bool {
      desk.holds(command.id) || ends.contains { $0.command.id == command.id }
    }
    for command in (try? await source.unattended()) ?? [] where !isShown(command) {
      var (answer, why) = (CommandAnswer?.none, CommandState.Unresolved.notKnown)
      do throws(SourceProblem) { answer = try await source.outcome(of: command) } catch { why = .notAsked(error) }
      // Its note can have gone since, because the owner has just put it away.
      let isNoted = (try? await source.unsettled())?.contains { $0.id == command.id } == true
      guard source === self.source else { return }
      if !isNoted || isShown(command) { continue }
      switch answer {
      case nil: desk.takeUp(command, why)
      case .accepted: desk.takeUp(command)
      case let end?: ends.append(End(command: command, answer: end))
      }
    }
  }

  /// A login that has ended shows the form again. What was sent before stays noted: the next login can ask for it.
  private func connect(_ address: URL, _ login: String) -> (transport: Transport, login: LiveLogin)? {
    let login = LiveLogin(login, address)
    return Transport(address: address, logins: login) { [weak self] in
      Task { @MainActor in
        guard let self, self.connection?.login === login else { return }
        self.leave(.signedOut(.source(.signedOut)))
      }
    }.map { ($0, login) }
  }
  /// One way to write an address, for a login belongs to exactly one.
  static func address(_ text: String) -> URL? {
    let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard var parts = URLComponents(string: text), let scheme = parts.scheme, let host = parts.host else { return nil }
    (parts.scheme, parts.host) = (scheme.lowercased(), host.lowercased())
    while parts.path.hasSuffix("/") { parts.path.removeLast() }
    return parts.url
  }
}

extension FactorySession.SignInProblem {
  public var text: String {
    switch self {
    case .address: "This is no address of a factory. It begins with https://, or with http://127.0.0.1 on this device."
    case .login: "This is no login. Copy the whole line that the terminal printed."
    // Without a login nothing is tried again by itself.
    case .source(.offline): "The factory can't be reached from here. Look at the address, then sign in again."
    case .source(.noAnswer): "The factory gave no usable answer. Look at the address, then sign in again."
    case .source(let problem): problem.text
    }
  }
}

/// The login of one connection. The next one is not used by what was begun before.
private final class LiveLogin: LoginStore {
  let text: String
  private let factory: URL
  init(_ text: String, _ factory: URL) { (self.text, self.factory) = (text, factory) }
  func token(for asked: URL) -> String? { asked == factory ? text : nil }
  func keep(_: String, for _: URL) {}
  func forget(_: URL) {}
}
