import XCTest

/// What `PhoneAudit` finds on the real screens of the app with its made-up factory. Two looks show both themes and both
/// text sizes: a color doesn't depend on the size, and the room for a text doesn't depend on the theme.
nonisolated final class PhoneScreenChecks: XCTestCase {
  @MainActor func testDarkNormal() throws { try check("solarized-dark", isLargest: false) }
  @MainActor func testPaperLargest() throws { try check("paper", isLargest: true) }

  private struct Screen {
    let name: String
    /// What starts it, and the buttons that lead on from there. Without a scenario the app asks for a login.
    let arguments, taps: [String]
    /// The text that shows that the screen is there.
    let ready: String
    let texts, controls: Set<String>
  }
  private static let secondFactor = "Pull request title, \"Ask for a second factor*"
  private static let screens = [
    Screen(name: "queue", arguments: ["-scenario", "everyday"], taps: [], ready: "7 need you",
      texts: ["Needs you", "7 need you", "More approvals", "Needs attention"], controls: ["Board", "Switch to *"]),
    Screen(name: "board", arguments: ["-scenario", "everyday", "-open", "board"], taps: [], ready: "library-map",
      texts: ["Board", "library-map"], controls: ["Needs you"]),
    Screen(name: "item", arguments: ["-scenario", "everyday", "-open", "item:item-38"], taps: [], ready: "What you can do",
      texts: ["Needs you", "Ticket title, \"Keep the filter*", "What you can do", "History"], controls: ["End item…"]),
    Screen(name: "decision", arguments: ["-scenario", "everyday", "-open", "approval:approval-41"], taps: ["Go to decision"], ready: "Your decision",
      texts: ["Critical change", secondFactor, "Read this first", "What approving would do", "Checks", "The change", "Your decision"],
      controls: ["Open work item", "Read the change", "Approve…", "Reject and end item…", "Leave for now"]),
    Screen(name: "sign-in", arguments: [], taps: [], ready: "Sign in",
      texts: ["Sign in", "Make a login for this device*"], controls: ["Address", "Login", "Sign in"]),
    Screen(name: "start", arguments: ["-scenario", "nothingOpen", "-open", "ticket:LIB-51"], taps: ["Start LIB-51…"], ready: "Ticket description",
      texts: ["Start ticket", "Ticket title, \"Warn when*", "Ticket description", "The factory accepts this ticket*"], controls: ["Go back"]),
    Screen(name: "approval", arguments: ["-scenario", "code", "-open", "approval:approval-41"], taps: ["Go to decision", "Approve…"], ready: "confirmation-line",
      texts: ["Confirm approval", secondFactor, "Read this first", "confirmation-line", "Request digest"], controls: ["Go back", "Read on"]),
    // The same confirmation, read to its end. Only then it asks for the code.
    Screen(name: "code", arguments: ["-scenario", "code", "-open", "approval:approval-41"], taps: ["Go to decision", "Approve…", "Read on"], ready: "Request digest",
      texts: ["Confirm approval", "Request digest"], controls: ["Go back", "One-time authenticator code", "Confirm approval"]),
  ]

  @MainActor private func check(_ theme: String, isLargest: Bool) throws {
    continueAfterFailure = true
    for screen in Self.screens {
      let app = XCUIApplication()
      app.launchArguments = screen.arguments + ["-theme", theme]
        + (isLargest ? ["-textSize", "ax5"] : [])
      // Before the launch: when that fails, the app must not stay behind.
      addTeardownBlock { @MainActor in app.terminate() }
      app.launch()
      for title in screen.taps {
        let button = app.buttons[title].firstMatch
        XCTAssertTrue(button.exists || button.waitForExistence(timeout: 10), "\(screen.name): no \(title)")
        repeat { button.tap() } while title == "Read on" && button.exists
      }
      let ready = app.staticTexts[screen.ready].firstMatch
      XCTAssertTrue(ready.exists || ready.waitForExistence(timeout: 10), "\(screen.name): no \(screen.ready)")
      let picture = XCTAttachment(screenshot: app.screenshot())
      picture.name = "\(screen.name)-\(theme)-\(isLargest ? "largest" : "normal")"
      picture.lifetime = .deleteOnSuccess
      add(picture)
      // Before the audit, which scrolls the page.
      if screen.name == "code" { checkCodeIsInSight(app, picture.name ?? "") }
      let (checked, findings) = try PhoneAudit.audit(app, required: screen.texts, controls: screen.controls, isLargest: isLargest)
      XCTAssertGreaterThan(checked, 3)
      XCTAssertEqual(findings.filter { !Self.isAccepted($0, on: screen.name) }, [], picture.name ?? "")
    }
  }

  /// What is right although the audit reports it. Each names the elements and why.
  private static func isAccepted(_ finding: PhoneFinding, on screen: String) -> Bool {
    switch finding.kind {
    // It is the name of a file, which the page has to show as it is.
    case .unnamed: finding.element.contains("\"src/account/second-factor.ts\"")
    // Its box takes touches, 44 pt high. The system knows only the line in it, and why it must is said at `PhoneField`.
    case .smallTarget: screen == "code" && finding.element == "One-time authenticator code"
    // They do grow, as the pictures in the largest text show. The audit says this of short texts in a list.
    case .auditIssue:
      screen == "board" && finding.detail.contains("Dynamic Type")
        && ["Ready: ", "Waiting: ", "In progress: ", "Needs you ("].contains { finding.element.hasPrefix($0) }
    default: false
    }
  }
}

extension XCTestCase {
  /// The box to fill in stands whole between the bars. Why: it came up under the lower one, and nothing led to it.
  @MainActor func checkCodeIsInSight(_ app: XCUIApplication, _ look: String) {
    let code = app.secureTextFields.firstMatch, confirm = app.buttons["Confirm approval"], top = app.navigationBars["Confirm approval"]
    let padding: CGFloat = 12
    func isInSight() -> Bool {
      code.frame.maxY + padding <= confirm.frame.minY - padding + 1 && code.frame.minY - padding >= top.frame.maxY - 1
    }
    for _ in 0..<10 where !isInSight() { _ = code.waitForNonExistence(timeout: 0.3) }
    XCTAssertTrue(isInSight() && code.isHittable, "\(look): code \(code.frame), bars \(top.frame), \(confirm.frame)")
  }
}
