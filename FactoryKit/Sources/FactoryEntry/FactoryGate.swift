import FactoryAPI
import FactoryModel
import FactoryTheme
import SwiftUI

/// Stands before the screens of both apps: it signs in, chooses the project and settles a command from before. The
/// screens inside it get the desk of the real factory. The app owns the one session and gives it to every window.
public struct FactoryGate<Screens: View>: View {
  private let session: FactorySession
  @Environment(\.scenePhase) private var phase
  @Environment(\.factoryTheme) private var theme
  private let screens: (FactoryDesk) -> Screens

  public init(_ session: FactorySession, @ViewBuilder screens: @escaping (FactoryDesk) -> Screens) {
    self.session = session
    self.screens = screens
  }

  public var body: some View {
    VStack(spacing: 0) {
      // In large words it can be higher than the window. Then it scrolls with its buttons, and the screens keep their half.
      if session.shownEnd != nil || session.stuck != nil {
        ViewThatFits(in: .vertical) {
          notice
          ScrollView { notice }
        }
      }
      if case .open(let desk) = session.state {
        screens(desk)
      } else {
        page
          .frame(maxWidth: .infinity, maxHeight: .infinity)
          .background(theme.background)
          .factoryTheme(theme)
      }
    }
    .sheet(isPresented: Binding(get: { session.projectsToShow?.isShown == true }, set: { session.projects?.isShown = $0 })) {
      if let projects = session.projectsToShow {
        projectsPage(projects) { projects.isShown = false }
          .factoryTheme(theme)
          #if os(macOS)
            .frame(minWidth: 560, idealWidth: 720, minHeight: 420, idealHeight: 640)
          #endif
      }
    }
    .environment(session)
    .task(id: phase == .background) { if phase != .background { await session.run() } }
    #if os(iOS)
      .background(PrivacyCover(theme: theme))
      // Of the app, not of one window: another one may still show the screens.
      .onReceive(NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification)) { _ in
        session.goToBackground()
      }
    #endif
  }

  private func projectsPage(_ projects: ProjectsController, close: (() -> Void)?) -> some View {
    ProjectsPage(projects, current: session.openProject, opening: session.opening, close: close) { id in
      do throws(SourceProblem) { try await session.open(project: id) } catch { return error }
      return nil
    }
  }

  @ViewBuilder private var notice: some View {
    if let end = session.shownEnd {
      FactoryBanner(
        tone: end.answer == .done ? .success : .attention, title: "A request from before has ended",
        message: "\(end.command.action.text). \(end.answer.text)"
          + (session.stuckEnd == end.command.id ? " \(CommandController.stuckText)" : "")
      ) {
        Button("OK") { Task { await session.seen(end.command.id) } }.controlSize(.large)
      }
      .padding(FactorySpacing.sm)
      .background(theme.background)
      .factoryTheme(theme)
    } else if let command = session.stuck {
      StuckNote(session: session, command: command, signIn: session.signInID)
        .padding(FactorySpacing.sm)
        .background(theme.background)
        .factoryTheme(theme)
    }
  }

  @ViewBuilder private var page: some View {
    if session.isKeptWaiting { silence } else { statePage }
  }
  private var silence: some View {
    Notice(
      title: "This device doesn't answer",
      message:
        "The Keychain or the files of this app give no answer. The app goes on by itself as soon as they do. If this stays, restart the device. The next start tries again. If that doesn't help, end the login in the terminal with login revoke. \(lastWay)"
    ) {
      if case .leaving = session.state {} else { SignOutButton() }
    }
  }
  /// Nobody stays shut out for good when the Keychain never gives the login back.
  #if os(iOS)
    // The iPhone shows nobody its Keychain. Without the app's settings the login is not looked for any more.
    private var lastWay: String {
      "If it still stays, look on the board first what became of your last requests. Then delete this app and install it again."
    }
    private func notesStay(_: URL) -> String {
      "The login is gone, but notes of its requests are still on this device. Unlock the device and try again. \(lastWay)"
    }
  #else
    private var lastWay: String {
      "If it still stays, open the app Keychain Access and delete \(Bundle.main.bundleIdentifier ?? "the entry of this app") under iCloud or Local Items."
    }
    private func notesStay(_ folder: URL) -> String {
      "The login is gone, but notes of its requests are still on this Mac. Allow yourself in the Finder to read and write the folder \(folder.path(percentEncoded: false)) and all in it, then try again."
    }
  #endif
  @ViewBuilder private var statePage: some View {
    switch session.state {
    case .opening, .entering, .open: ProgressView("Asking the factory")
    case .signedOut(let problem): SignInForm(session: session, problem: problem)
    case .leaving(failed: false): ProgressView("Signing out")
    case .leaving(failed: true):
      Notice(
        title: "Not everything could be removed",
        message: session.stuckNotes.map(notesStay)
          ?? "The login is still on this device. Unlock the device and try again. If that doesn't help, restart it. If it stays all the same, end it in the terminal with login revoke. Then nobody can use it. \(lastWay)"
      ) {
        Button("Try again") { Task { await session.removeAgain() } }
      }
    case .waiting(let problem):
      Notice(title: "No answer", message: problem.text) { SignOutButton() }
    case .choosing(let choice) where choice.isEmpty:
      if let projects = session.projects {
        VStack(spacing: 0) {
          projectsPage(projects, close: nil)
          SignOutButton().buttonStyle(.bordered).controlSize(.large).padding(FactorySpacing.md)
        }
      }
    case .choosing(let projects):
      Notice(title: "Choose a project", message: nil, tone: .neutral) {
        ForEach(projects) { project in
          Button(project.name) { Task { await session.choose(project) } }
        }
        ProjectsButton()
        SignOutButton()
      }
    case .unsettled(let command, let why):
      Notice(title: "A request from before has no answer", message: "\(command.action.text). \(why.text)") {
        Button("Ask again") { Task { await session.ask() } }
        GoOnButton(title: "Stop asking and go on", session: session, id: command.id, signIn: session.signInID)
        SignOutButton()
      }
    case .unclear(let unreadable, let ofOthers):
      Notice(
        title: "Requests from before are not settled",
        message: [
          ofOthers > 0 ? "Sent with an earlier login: \(ofOthers). The factory shows this login no receipt." : nil,
          unreadable > 0 ? "Notes that this app can't read: \(unreadable)." : nil,
          "They may have been carried out. Look at the present state before you decide anew.",
          keepsNotes ? "They stay noted on this device." : nil,
        ].compactMap(\.self).joined(separator: " ")
      ) {
        GoOnButton(title: "Go on", session: session, id: nil, signIn: session.signInID)
        SignOutButton()
      }
    }
  }
}

/// The iPhone has its notes only in memory, so no text there speaks of notes on the device.
#if os(iOS)
  private let keepsNotes = false
#else
  private let keepsNotes = true
#endif

private struct Notice<Actions: View>: View {
  let title: String
  let message: String?
  var tone = FactoryTone.attention
  @ViewBuilder let actions: Actions

  var body: some View {
    ScrollView {
      FactoryEmptyState(title: title, message: message, tone: tone) {
        VStack(alignment: .leading, spacing: FactorySpacing.sm) { actions }
          .buttonStyle(.bordered).controlSize(.large)
      }
      .frame(maxWidth: 560)
      .padding(FactorySpacing.lg)
    }
    .defaultScrollAnchor(.center, for: .alignment)
  }
}

/// The one way on when no receipt can come. It names only what the owner has just tried to send.
private struct StuckNote: View {
  let session: FactorySession
  let command: FactoryCommand
  let signIn: UUID
  @State private var problem: SourceProblem?

  var body: some View {
    FactoryEmptyState(
      title: "The same request was sent before",
      message:
        "\(command.action.text): an earlier login on this device has sent it, and this login can't learn how it ended. Check on the board or in the terminal first whether it was done. A second one could act twice.",
      tone: .attention
    ) {
      VStack(alignment: .leading, spacing: FactorySpacing.sm) {
        Button("I have checked, let me send it again") {
          Task { problem = await session.answerStuck(command.id, signIn: signIn, sendAgain: true) }
        }
        Button("Not now") { Task { _ = await session.answerStuck(command.id, signIn: signIn, sendAgain: false) } }
      }
      .buttonStyle(.bordered).controlSize(.large)
    }
    .alert("Not possible now", isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) {
    } message: {
      Text("\(problem?.textOnce ?? "") The earlier request stays noted, and nothing was sent.")
    }
  }
}

private struct GoOnButton: View {
  let title: String
  let session: FactorySession
  let id: FactoryCommand.ID?
  let signIn: UUID
  @State private var failed = false

  var body: some View {
    Button(title) { Task { failed = await !session.giveUp(id, signIn: signIn) } }
      .alert("Not everything could be removed", isPresented: $failed) {
      } message: {
        Text("Unlock the device and try again.")
      }
  }
}

private struct SignInForm: View {
  let session: FactorySession
  let problem: FactorySession.SignInProblem?
  @Environment(\.factoryTheme) private var theme
  @State private var address = ""
  @State private var login = ""
  @FocusState private var writing: String?
  #if os(iOS)
    // The name stands in an empty field, where in large words only one word has room.
    private static let prompts = (address: "", login: "")
    private static let hint = " An address looks like \("http://127.0.0.1:8090")."
  #else
    private static let prompts = (address: "http://127.0.0.1:8090", login: "From the terminal")
    private static let hint = ""
  #endif

  var body: some View {
    Form {
      Section {
        TextField(
          "Address", text: $address,
          prompt: Text(verbatim: Self.prompts.address).foregroundStyle(theme.textSecondary)
        ).signInField("Address", $writing, isEmpty: address.isEmpty)
        SecureField("Login", text: $login, prompt: Text(verbatim: Self.prompts.login).foregroundStyle(theme.textSecondary))
          .signInField("Login", $writing, isEmpty: login.isEmpty)
      } header: {
        Text("Sign in").factoryFont(.h3).foregroundStyle(theme.heading)
      } footer: {
        VStack(alignment: .leading, spacing: FactorySpacing.md) {
          Text("Make a login for this device in the terminal with login create, and paste it here once.\(Self.hint)")
            .factoryFont(.detail).foregroundStyle(theme.textSecondary)
          if let problem { FactoryBanner(tone: .attention, title: "Not signed in", message: problem.text) }
        }
      }
      .listRowBackground(theme.surface)
      Button {
        let given = login
        // It doesn't stay on the screen, whatever comes of it.
        login = ""
        Task { await session.signIn(address: address, login: given) }
      } label: {
        // The system's own words on a button of the Mac don't grow.
        Text("Sign in").factoryFont(.bodyStrong)
      }
      .keyboardShortcut(.defaultAction)
      .disabled(address.isEmpty || login.isEmpty)
      .listRowBackground(theme.surface)
      if !session.address.isEmpty {
        Section {
          SignOutButton()
        } footer: {
          Text(
            keepsNotes
              ? "This device may still keep a login for \(session.address) and notes of its requests. Signing out removes them, and so does signing in to another factory."
              : "This device may still keep a login for \(session.address). Signing out removes it, and so does signing in to another factory."
          )
          .factoryFont(.detail).foregroundStyle(theme.textSecondary)
        }
        .listRowBackground(theme.surface)
      }
    }
    .formStyle(.grouped)
    .scrollContentBackground(.hidden)
    .autocorrectionDisabled()
    .factoryFont(.body)
    #if os(macOS)
      // The fields of a form are else only as high as their line, too low to hit.
      .textFieldStyle(.roundedBorder).controlSize(.large)
    #endif
    #if os(iOS)
      .textInputAutocapitalization(.never)
    #endif
    .onAppear { address = session.address }
  }
}

extension View {
  /// On the iPhone only the line of a field can be touched, and its name is nowhere to be seen. As a prompt VoiceOver
  /// would read it a second time.
  fileprivate func signInField(_ name: String, _ writing: FocusState<String?>.Binding, isEmpty: Bool) -> some View {
    #if os(iOS)
      accessibilityLabel(name).focused(writing, equals: name)
        .overlay(alignment: .leading) { if isEmpty { FieldName(name: name) } }
        .padding(.horizontal, FactorySpacing.md).frame(minHeight: FactoryMetrics.controlMin).contentShape(.rect)
        .onTapGesture { writing.wrappedValue = name }.overlay { FieldEdge() }.listRowSeparator(.hidden)
    #else
      self
    #endif
  }
}

#if os(iOS)
  private struct FieldEdge: View {
    @Environment(\.factoryTheme) private var theme
    var body: some View {
      RoundedRectangle(cornerRadius: FactoryRadius.element, style: .continuous)
        .strokeBorder(theme.borderControl, lineWidth: FactoryMetrics.borderWidth).allowsHitTesting(false)
    }
  }
  private struct FieldName: View {
    @Environment(\.factoryTheme) private var theme
    let name: String
    var body: some View {
      Text(name).foregroundStyle(theme.textSecondary).allowsHitTesting(false).accessibilityHidden(true)
    }
  }
#endif

/// Ends the sign-in on this device. It shows nothing on the made-up factory.
public struct SignOutButton: View {
  @Environment(FactorySession.self) private var session: FactorySession?
  @State private var asks = false
  public init() {}

  public var body: some View {
    if let session {
      Button("Sign out", systemImage: "rectangle.portrait.and.arrow.right") { asks = true }
        .confirmationDialog("Sign out on this device?", isPresented: $asks) {
          Button("Sign out", role: .destructive) { Task { _ = await session.signOut() } }
        } message: {
          Text(
            session.keepsLogin
              ? (keepsNotes
                ? "The login and the notes of its requests are removed from this device."
                : "The login is removed from this device.")
              : "This app can't keep the login, so it asks for it again at each start.")
        }
    }
  }
}
