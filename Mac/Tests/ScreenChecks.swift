// The app's target holds this folder too. Only the package next to it defines this.
#if SCREEN_TESTS
  import FactoryCheck
  import FactoryEntry
  import FactoryModel
  import FactoryStandIn
  import FactoryTheme
  import SwiftUI
  import Testing

  @testable import FactoryAPI
  @testable import FactoryMacScreens

  /// What `ScreenAudit` finds on the real screens: something missing, a control without a name or too small, text that is
  /// cut or too pale, and what stands outside the window.
  @Suite(.serialized, .timeLimit(.minutes(2))) struct ScreenChecks {
    enum Shown: String, CaseIterable {
      case queue, board, item, conversation, decision, signIn, start, approval, projects

      /// What it must say and what must be there to use, in every theme and text size.
      var required: (texts: Set<String>, controls: Set<String>) {
        switch self {
        case .queue:
          (
            [
              "7 need you", "Your decision", "Needs a look", "Pull request title, \"Ask for a second factor*",
              "4 under way, 4 ended", "Choose an entry",
            ], []
          )
        case .board:
          (["library-map", "No ready ticket can be started now*"], ["LIB-34, Ticket title*", "LIB-41, Ticket title*"])
        case .item:
          (
            [
              "Ticket title, \"Keep the filter*", "Now", "History", "Review by a second agent", "What the agents used",
              "What you can do",
            ], ["Open pull request 118", "End it…", "Close"]
          )
        case .conversation:
          (
            [
              "Conversation with the agent", "The agent asks", "“Should a postcode*", "The agent has read this.",
              "What should the agent know?", "The factory keeps this for the agent*",
            ], ["Your instruction", "Go back", "Send to the agent"]
          )
        case .decision:
          (
            [
              "Critical", "Pull request title, \"Ask for a second factor*", "Read this first", "What an approval would do",
              "Checks", "Review by a second agent", "Your answer", "You have not opened the change yet.",
            ], ["Show change", "Item LIB-41", "Approve…", "Reject…", "Leave it"]
          )
        case .signIn: (["Sign in", "Make a login for this device*"], ["Address", "Login", "Sign in"])
        case .projects:
          (
            [
              "library-map", "Not running", "Stopped", "Archived", "Setting up", "Checking", "Refused", "A change was refused",
              "Add a project",
            ],
            [
              "Stop library-map…", "Open reading-room", "Start old-catalogue…", "Correct and ask again: handbook", "Repository",
              "Linear team", "Name (optional)", "Add project",
            ]
          )
        case .start:
          (
            [
              "Ready", "Start this ticket?", "Ticket title, \"Warn when*", "Ticket description", "Comment 1 of 1",
              "The factory makes an item of it*",
            ], ["Go back", "Start this ticket"]
          )
        case .approval:
          (
            ["Approve exactly this change?", "MAKE A CRITICAL CHANGE.*", "It can be taken back only*"],
            ["One-time code from your authenticator", "Go back", "Approve this change"]
          )
        }
      }
      /// In the largest text a confirmation first has room only for what is to be read. The rest comes at its end.
      func controls(at text: CheckTextSize) -> Set<String> {
        text == .largest && (self == .start || self == .approval) ? ["Go back", "Read on"] : required.controls
      }
    }
    /// The window as it opens, in both text sizes. A long page also stands in one so high that nothing is out of sight.
    private static func windows(_ shown: Shown) -> [(Double, CheckTextSize)] {
      [(780, .normal), (780, .largest)]
        + ([.board, .item, .conversation, .decision, .projects].contains(shown) ? [(2_600, .normal)] : [])
    }

    @Test(arguments: Shown.allCases, CheckTheme.allCases) func nothingIsWrong(on shown: Shown, in theme: CheckTheme) async throws
    {
      for (height, text) in Self.windows(shown) {
        let stage = try await stage(shown, theme, text, height)
        defer { stage.close() }
        if shown.controls(at: text) != shown.required.controls {
          let (_, findings) = try ScreenAudit.audit(
            stage: stage, required: shown.required.texts, controls: shown.controls(at: text))
          #expect(findings == [], "\(shown) \(theme) unread")
          for _ in 0..<80 where stage.nodes().contains(where: { $0.says("Read on") }) {
            try stage.press(id: "Read on")
            try await Task.sleep(for: .milliseconds(60))
          }
          try await Task.sleep(for: .milliseconds(150))
        }
        let (checked, findings) = try ScreenAudit.audit(
          stage: stage, required: shown.required.texts, controls: shown.required.controls)
        #expect(checked > 10)
        #expect(findings == [], "\(shown) \(theme) \(text) \(height)")
        if shown == .signIn {
          // Only then the button is on, and what is off is not judged by its colors.
          for field in ["Address", "Login"] { try stage.type("made-up", into: field) }
          #expect(stage.nodes().contains { $0.says("Sign in") && $0.isInteractive && $0.enabled })
          #expect(
            try ScreenAudit.audit(stage: stage, controls: shown.required.controls).findings == [], "filled \(theme) \(text)")
        }
        if shown == .projects, height > 780 {
          // Whoever sends the form too early is told what each field needs.
          try stage.press(id: "Add project")
          try await Task.sleep(for: .milliseconds(150))
          let needs: Set = ["Write the owner and the repository*", "Write the key or the full name*"]
          #expect(try ScreenAudit.audit(stage: stage, required: needs).findings == [], "unfinished \(theme)")
        }
        if let folder = ProcessInfo.processInfo.environment["CHECK_PICTURES"] {
          try stage.pngData().write(
            to: URL(filePath: folder).appending(path: "check-\(shown)-\(theme)-\(text)-\(Int(height)).png"))
        }
      }
    }

    private func stage(_ shown: Shown, _ theme: CheckTheme, _ text: CheckTextSize, _ height: CGFloat) async throws -> HiddenStage
    {
      func stage(_ view: some View, when isReady: () -> Bool = { true }) async throws -> HiddenStage {
        let stage = HiddenStage(size: CGSize(width: 1_180, height: height), theme: theme, textSize: text) { theme, _ in
          view.factoryTheme(theme == .dark ? .solarizedDark : .paper)
        }
        do {
          // The screens ask and lay out in tasks of their own. What is missing after that is for the audit to say.
          let end = ContinuousClock.now + .seconds(20), texts = shown.required.texts, controls = shown.controls(at: text)
          repeat {
            try await Task.sleep(for: .milliseconds(150))
          } while ContinuousClock.now < end
            && !(isReady() && texts.union(controls).allSatisfy { text in stage.nodes().contains { $0.says(text) } })
          #expect(isReady())
          try await Task.sleep(for: .milliseconds(150))
          return stage
        } catch {
          stage.close()
          throw error
        }
      }
      if shown == .signIn {
        let settings = try #require(UserDefaults(suiteName: "checks-\(UUID().uuidString)"))
        let session = FactorySession(logins: NoLogins(), settings: settings, folder: .temporaryDirectory)
        // A window that is not on the screen counts as in the background, where the gate itself starts nothing.
        let running = Task { await session.run() }
        defer { running.cancel() }
        return try await stage(FactoryGate(session) { DeskWindow($0) })
      }
      if shown == .projects {
        let projects = ProjectsController(StandInProjects(.everyday, pace: 0.01))
        await projects.list.refresh()
        return try await stage(ProjectsPage(projects, current: "project-library-map", close: {}) { _ in nil })
      }
      let scenario: Scenario = shown == .approval ? .code : shown == .start ? .nothingOpen : .everyday
      let desk = Desk(FactoryDesk(StandInSource(scenario, pace: 0.01)))
      await desk.board.refresh()
      await desk.queue.refresh()
      switch shown {
      case .queue, .signIn, .projects: break
      // Without the queue at the side: it is folded away there, but the places of its texts would still be told.
      // The list says the same as the picture, and is there until that is made.
      case .board: return try await stage(BoardPage(desk: desk)) { text == .largest || desk.boardPlace.picture != nil }
      case .item: desk.open(.item("item-38"))
      case .conversation:
        desk.open(.item("item-40"))
        await desk.core.conversation("item-40")?.refresh()
        desk.core.confirm(.command(.instruct), about: .item("item-40"))
      case .decision, .approval:
        desk.open(.approval("approval-41"))
        await desk.core.approval("approval-41")?.card.refresh()
      case .start: desk.open(.ticket("LIB-51"))
      }
      if shown == .approval || shown == .start {
        desk.core.confirm(.command(shown == .start ? .start : .approve), about: try #require(desk.place))
        try #require(desk.core.confirmation != nil)
      }
      return try await stage(DeskView(desk: desk))
    }
  }
#endif
