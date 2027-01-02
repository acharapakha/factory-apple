import FactoryAPI
import FactoryModel
import FactoryTheme
import SwiftUI

/// All projects of the factory: how each one stands, what can be done with it, and a form to add one. Both apps show the
/// same page, over their screens or, while there is no project, in their place.
public struct ProjectsPage: View {
  @Bindable private var projects: ProjectsController
  private let current, opening: String?
  private let open: (String) async -> SourceProblem?
  private let close: (() -> Void)?
  @Environment(\.factoryTheme) private var theme
  @Environment(\.scenePhase) private var phase
  @State private var notOpened: SourceProblem?
  @FocusState private var writing: ProjectForm.Field?
  @AccessibilityFocusState private var heard: ProjectForm.Field?

  /// `current` is the project on the screens behind it, and `opening` the one that is to come there.
  /// Without `close` there is nothing to go back to.
  public init(
    _ projects: ProjectsController, current: String?, opening: String? = nil, close: (() -> Void)?,
    open: @escaping (String) async -> SourceProblem?
  ) {
    (self.projects, self.current, self.opening, self.open, self.close) = (projects, current, opening, open, close)
  }

  public var body: some View {
    VStack(spacing: 0) {
      header
      // Here and not at its card: the project can have left the list, or have nothing to press any more.
      if let notice {
        let banner = FactoryBanner(tone: notice.tone, title: notice.title, message: notice.message) {
          Button("OK") { projects.dismiss() }
        }
        .frame(maxWidth: 680).padding(FactorySpacing.lg)
        ViewThatFits(in: .vertical) {
          banner
          ScrollView { banner }
        }
        .buttonStyle(PageButtonStyle())
      }
      ScrollViewReader { place in
        ScrollView {
          VStack(alignment: .leading, spacing: FactorySpacing.lg) {
            if projects.isOffered {
              answer(place)
            } else {
              FactoryEmptyState(title: "Not on this factory", message: ProjectsText.older, tone: .attention)
            }
          }
          .buttonStyle(PageButtonStyle())
          .frame(maxWidth: 680)
          .padding(FactorySpacing.lg)
          .frame(maxWidth: .infinity)
        }
        #if os(iOS)
          .scrollDismissesKeyboard(.interactively)
        #endif
      }
    }
    .factoryFont(.body).foregroundStyle(theme.text)
    .background(theme.background.ignoresSafeArea())
    .task(id: phase == .background) { if phase != .background { await projects.run() } }
    .onDisappear { projects.closeQuestion() }
    .announced(notice.map { "\($0.title). \($0.message)" })
    .alert(
      projects.asked?.title ?? "",
      isPresented: Binding(get: { projects.asked != nil }, set: { if !$0 { projects.closeQuestion() } }),
      presenting: projects.asked
    ) { control in
      Button(control.action == .stop ? "Stop" : "Start") { projects.confirm() }
      Button("Cancel", role: .cancel) { projects.dismiss() }
    } message: {
      Text(verbatim: $0.question)
    }
    .alert("Not opened", isPresented: Binding(get: { notOpened != nil }, set: { if !$0 { notOpened = nil } })) {
    } message: {
      Text(notOpened?.textOnce ?? "")
    }
  }

  private var header: some View {
    HStack {
      Text("Projects").factoryFont(.h3).foregroundStyle(theme.heading).accessibilityAddTraits(.isHeader)
      Spacer(minLength: FactorySpacing.md)
      if let close { Button("Close", action: close).buttonStyle(PageButtonStyle()).keyboardShortcut(.cancelAction) }
    }
    .padding(.horizontal, FactorySpacing.lg).padding(.vertical, FactorySpacing.md)
    .background(theme.surface)
  }

  /// How a stop or a start ended, or that nobody knows.
  private var notice: (tone: FactoryTone, title: String, message: String)? {
    switch projects.control {
    case .none, .asking, .sending: nil
    case .unknown(let control): (.attention, "No answer about \(control.name)", ProjectsText.controlLost)
    case .refused(let control, let why):
      (.danger, "\(control.name) was not \(control.action == .stop ? "stopped" : "started")", control.text(why))
    }
  }

  @ViewBuilder private func answer(_ place: ScrollViewProxy) -> some View {
    switch projects.list.state {
    case .loading: ProgressView("Asking the factory").frame(maxWidth: .infinity)
    case .failed(.gone): FactoryEmptyState(title: "Not for this login", message: ProjectsText.forOwner, tone: .attention)
    case .failed(let problem): FactoryEmptyState(title: "No answer", message: problem.text, tone: .attention)
    case .fresh(let list, _), .stale(let list, _, _):
      if let note = projects.list.state.staleNote { FactoryBanner(tone: .attention, title: "Old answer", message: note) }
      if let closed = list.closedText { FactoryBanner(tone: .info, title: "No requests now", message: closed) }
      if list.hasNoControl { FactoryBanner(tone: .info, title: "Only to look at", message: ProjectsText.noControl) }
      if list.rows.isEmpty {
        FactoryEmptyState(title: "No project yet", message: "Add the first one below.", tone: .neutral)
      }
      ForEach(list.shown) { row in
        ProjectCard(
          row: row, closed: list.closed, refusedChanges: list.refusedChanges(of: row),
          isCurrent: row.project != nil && row.project == current, opening: opening,
          projects: projects
        ) {
          if let project = row.project { notOpened = await open(project) }
        } correct: { form in
          projects.form = form
          (writing, heard) = (.repository, .repository)
          withAnimation { place.scrollTo(ProjectFormCard.place, anchor: .top) }
        }
      }
      ProjectFormCard(projects: projects, writing: $writing, heard: $heard).id(ProjectFormCard.place)
    }
  }
}

private struct ProjectCard: View {
  let row: ProjectRow
  let closed: String?
  let refusedChanges: [ProjectRow]
  let isCurrent: Bool
  let opening: String?
  let projects: ProjectsController
  let open: () async -> Void
  let correct: (ProjectForm) -> Void
  @Environment(\.factoryTheme) private var theme

  var body: some View {
    FactoryCard {
      Text(verbatim: row.name).factoryFont(.h4).foregroundStyle(theme.heading).accessibilityAddTraits(.isHeader)
      FactoryStateChip(row.look, tone: row.tone)
      Text(verbatim: row.text(closed: closed)).fixedSize(horizontal: false, vertical: true)
      if isCurrent {
        Text("This project is open.").factoryFont(.detail).foregroundStyle(theme.textSecondary)
          .fixedSize(horizontal: false, vertical: true)
      }
      if let repository = row.repository, let team = row.team {
        Text(verbatim: "\(repository), Linear team \(team)").factoryFont(.detail)
          .foregroundStyle(theme.textSecondary).fixedSize(horizontal: false, vertical: true)
      }
      ForEach(refusedChanges) { change in
        FactoryBanner(tone: .attention, title: "A change was refused", message: change.text(closed: closed))
      }
      standing
      if (row.isReadable && !isCurrent) || row.offer != nil || row.asForm != nil {
        ViewThatFits(in: .horizontal) {
          HStack(spacing: FactorySpacing.sm) { buttons }
          VStack(alignment: .leading, spacing: FactorySpacing.sm) { buttons }
        }
      }
    }
  }

  @ViewBuilder private var standing: some View {
    if let opening, opening == row.project { ProgressView("Asking the factory to open it") }
    if case .sending(let control) = projects.control, control.project == row.project {
      ProgressView("Asking the factory to \(control.action == .stop ? "stop" : "start") it")
    }
  }

  @ViewBuilder private var buttons: some View {
    if row.isReadable, !isCurrent {
      Button("Open") { Task { await open() } }.accessibilityLabel("Open \(row.name)")
        .disabled(opening != nil)
    }
    if let action = row.offer, projects.takesRequests, projects.control.control == nil {
      let title = action == .stop ? "Stop…" : "Start…"
      Button(title) { projects.ask(action, row) }.accessibilityLabel("\(action == .stop ? "Stop" : "Start") \(row.name)…")
    }
    if let form = row.asForm, projects.takesRequests, projects.addition.isOpen {
      Button("Correct and ask again") { correct(form) }.accessibilityLabel("Correct and ask again: \(row.name)")
    }
  }
}

extension ProjectRow {
  fileprivate var tone: FactoryTone {
    switch state {
    case .known(.checking), .known(.settingUp), .known(.starting): .active
    case .known(.ready): .success
    case .known(.down), .known(.refused): .danger
    case .known(.paused), .known(.archived), .other: .neutral
    }
  }
}

private struct ProjectFormCard: View {
  static let place = "add"
  @Bindable var projects: ProjectsController
  @Environment(\.factoryTheme) private var theme
  /// The owner wanted to send what has to be corrected first, so each field says what.
  @State private var isChecked = false
  @FocusState.Binding var writing: ProjectForm.Field?
  @AccessibilityFocusState.Binding var heard: ProjectForm.Field?

  var body: some View {
    FactoryCard {
      Text("Add a project").factoryFont(.h4).foregroundStyle(theme.heading).accessibilityAddTraits(.isHeader)
      field(.repository, "Repository", hint: "On GitHub, such as acme/docs", $projects.form.repository)
      field(.team, "Linear team", hint: "Its key or its full name", $projects.form.team)
      field(.name, "Name (optional)", hint: "Without one the factory takes the repository's", $projects.form.name)
      standing
      switch projects.addition {
      case .unknown:
        Button("Send the same request again") { Task { await projects.addAgain() } }.disabled(!projects.takesRequests)
        Button("Leave it") { projects.closeAddition() }
      case .taken: Button("OK") { projects.closeAddition() }
      case .none, .sending, .refused:
        Button("Add project", action: send).disabled(!projects.takesRequests || !projects.addition.isOpen)
      }
    }
    .announced(words(projects.addition).map { "\($0.1). \($0.2)" })
  }

  private func send() {
    let wrong = [ProjectForm.Field.repository, .team, .name].first { projects.form.problems[$0] != nil }
    (isChecked, writing) = (wrong != nil, wrong)
    guard let wrong, let problem = projects.form.problems[wrong] else {
      Task { await projects.add() }
      return
    }
    heard = wrong
    // The focus reads only the field, and says nothing when it is there already. Without the priority its move is louder.
    var said = AttributedString(problem)
    said.accessibilitySpeechAnnouncementPriority = .high
    AccessibilityNotification.Announcement(said).post()
  }

  @ViewBuilder private var standing: some View {
    if let (tone, title, message) = words(projects.addition) {
      FactoryBanner(tone: tone, title: title, message: message)
    } else if case .sending = projects.addition {
      ProgressView("Asking the factory")
    }
  }
  private func words(_ addition: ProjectAddition) -> (FactoryTone, String, String)? {
    switch addition {
    case .none, .sending: return nil
    case .unknown(_, nil): return (.attention, "Outcome unknown", ProjectsText.addLost)
    case .unknown(let request, let why?):
      return (.attention, "Outcome still unknown", "The repeat failed. \(request.text(why)) \(ProjectsText.addLost)")
    case .refused(let request, let why): return (.danger, "Not done", request.text(why))
    case .taken:
      // The factory has it, which is no success yet.
      guard let row = projects.added, row.state == .known(.refused) else {
        return (.info, "The factory has the request", "The list above shows how it goes on.")
      }
      return (.danger, "Not added", row.text())
    }
  }

  @ViewBuilder private func field(_ field: ProjectForm.Field, _ label: String, hint: String, _ text: Binding<String>) -> some View
  {
    let problem = !isChecked && (text.wrappedValue.isEmpty || writing == field) ? nil : projects.form.problems[field]
    VStack(alignment: .leading, spacing: FactorySpacing.xs) {
      Text(label).factoryFont(.detailStrong).foregroundStyle(theme.heading).accessibilityHidden(true)
      TextField(label, text: text, prompt: Text(verbatim: "")).textFieldStyle(.plain)
        .accessibilityLabel(label)
        .focused($writing, equals: field).accessibilityFocused($heard, equals: field).foregroundStyle(theme.textStrong)
        .autocorrectionDisabled().submitLabel(field == .name ? .go : .next)
        .onSubmit {
          switch field {
          case .repository: writing = .team
          case .team: writing = .name
          case .name: send()
          }
        }
        #if os(iOS)
          .textInputAutocapitalization(.never)
        #endif
        .padding(.horizontal, FactorySpacing.md).padding(.vertical, FactorySpacing.sm)
        .frame(minHeight: FactoryMetrics.controlMin)
        .contentShape(.rect).onTapGesture { writing = field }
        .background(theme.surfaceAlt, in: .rect(cornerRadius: FactoryRadius.element))
        .overlay(
          RoundedRectangle(cornerRadius: FactoryRadius.element).strokeBorder(
            writing == field ? theme.focus : theme.borderControl,
            lineWidth: writing == field ? FactoryMetrics.focusWidth : FactoryMetrics.borderWidth))
      Text(problem ?? hint).factoryFont(.detail).foregroundStyle(problem == nil ? theme.textSecondary : theme.text(.attention))
        .fixedSize(horizontal: false, vertical: true)
    }
    .disabled(!projects.addition.isOpen)
  }
}

private struct PageButtonStyle: ButtonStyle {
  @Environment(\.factoryTheme) private var theme
  @Environment(\.isEnabled) private var isEnabled
  @Environment(\.isFocused) private var isFocused
  func makeBody(configuration: Configuration) -> some View {
    let shape = RoundedRectangle(cornerRadius: FactoryRadius.element, style: .continuous)
    configuration.label.factoryFont(.bodyStrong).foregroundStyle(isEnabled ? theme.textStrong : theme.textMuted)
      .padding(.horizontal, FactorySpacing.lg).padding(.vertical, FactorySpacing.sm)
      .frame(minHeight: FactoryMetrics.controlMin)
      .background(configuration.isPressed ? theme.surfacePopover : theme.surfaceAlt, in: shape)
      .overlay(shape.strokeBorder(isEnabled ? theme.borderControl : theme.border, lineWidth: FactoryMetrics.borderWidth))
      .contentShape(.rect)
      .factoryFocusRing(isFocused)
  }
}

extension View {
  /// VoiceOver says what came of a request, wherever on the page its focus is.
  fileprivate func announced(_ said: String?) -> some View {
    onChange(of: said) { _, now in if let now { AccessibilityNotification.Announcement(now).post() } }
  }
}

/// Opens the page with all projects. It shows nothing on the made-up factory.
public struct ProjectsButton: View {
  @Environment(FactorySession.self) private var session: FactorySession?
  public init() {}
  public var body: some View {
    if let projects = session?.projectsToShow { Button("Projects", systemImage: "square.stack") { projects.isShown = true } }
  }
}

/// The name of the open project, which leads to all projects. Where there are none to choose from it is no button.
public struct ProjectsLink<Name: View>: View {
  @Environment(FactorySession.self) private var session: FactorySession?
  private let name: (_ leadsOn: Bool) -> Name
  public init(@ViewBuilder name: @escaping (_ leadsOn: Bool) -> Name) { self.name = name }
  public var body: some View {
    if let projects = session?.projectsToShow {
      Button {
        projects.isShown = true
      } label: {
        name(true)
      }.buttonStyle(.plain).accessibilityHint("Shows all projects")
    } else {
      name(false)
    }
  }
}
