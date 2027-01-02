import XCTest

/// What `PhoneAudit` finds on the real screens of the app with its made-up factory. Two looks show both themes and both
/// text sizes: a color doesn't depend on the size, and the room for a text doesn't depend on the theme.
nonisolated final class PhoneScreenChecks: XCTestCase {
  // One test for each, so that the time limit names the screen that hangs.
  @MainActor func testQueue() throws { try check("queue") }
  @MainActor func testBoard() throws { try check("board") }
  @MainActor func testItem() throws { try check("item") }
  @MainActor func testRequest() throws { try check("request") }
  @MainActor func testDecision() throws { try check("decision") }
  @MainActor func testConnection() throws { try check("connection") }
  @MainActor func testSignIn() throws { try check("sign-in") }
  @MainActor func testProjects() throws { try check("projects") }
  @MainActor func testStart() throws { try check("start") }
  @MainActor func testApproval() throws { try check("approval") }
  @MainActor func testCode() throws { try check("code") }

  /// Why: what a list says when there is nothing, no answer or only an old one is as much of it as the everyday look, and
  /// each needs its words. It isn't audited, for it is made of the pieces that the checks above audit.
  @MainActor func testSituationsLight() { openSituations("light") }
  @MainActor func testSituationsDark() { openSituations("dark") }
  @MainActor private func openSituations(_ look: String) {
    continueAfterFailure = true
    for screen in Self.situations { _ = open(screen, look: look, isLargest: false) }
  }

  private struct Screen {
    let name: String
    /// What starts it, and the buttons that lead on from there. Without a scenario the app asks for a login.
    let arguments, taps: [String]
    /// The text that shows that the screen is there.
    let ready: String
    var texts: Set<String> = [], controls: Set<String> = []
  }
  private static let situations = [
    Screen(name: "needs-you", arguments: ["-scenario", "everyday"], taps: [], ready: "Needs you, 6"),
    Screen(name: "nothing-waiting", arguments: ["-scenario", "nobodyNeeded"], taps: [], ready: "Nothing waiting"),
    Screen(name: "inbox-unknown", arguments: ["-scenario", "inboxUnknown"], taps: [], ready: "Needs you, Unknown"),
    Screen(name: "loading", arguments: ["-scenario", "slow"], taps: [], ready: "Asking the factory…"),
    Screen(name: "no-answer", arguments: ["-scenario", "offline"], taps: [], ready: "No answer from the factory"),
    Screen(name: "old-answer", arguments: ["-scenario", "goesOffline"], taps: [], ready: "No new answer"),
    Screen(name: "tickets", arguments: ["-scenario", "everyday", "-open", "board"], taps: [], ready: "library-map"),
    Screen(
      name: "lanes", arguments: ["-scenario", "everyday", "-open", "board"], taps: ["Choose lane*"], ready: "Ticket lane"),
    Screen(
      name: "queue-lane", arguments: ["-scenario", "everyday", "-open", "board"], taps: ["Choose lane*", "Queue*"],
      ready: "library-map"),
    Screen(
      name: "ended-lane", arguments: ["-scenario", "everyday", "-open", "board"], taps: ["Choose lane*", "Ended*"],
      ready: "library-map"),
    Screen(
      name: "empty-lane", arguments: ["-scenario", "empty", "-open", "board"], taps: [], ready: "No tickets here"),
    Screen(
      name: "ticket-at-work", arguments: ["-scenario", "everyday", "-open", "item:item-39"], taps: [], ready: "Stages"),
    Screen(
      name: "ticket-stopped", arguments: ["-scenario", "everyday", "-open", "item:item-35"], taps: [], ready: "Stages"),
    Screen(
      name: "ticket-asks", arguments: ["-scenario", "everyday", "-open", "item:item-41"], taps: [], ready: "Stages"),
    Screen(
      name: "ticket-ready", arguments: ["-scenario", "nothingOpen", "-open", "ticket:LIB-51"], taps: [],
      ready: "Dependencies"),
  ]
  private static let secondFactor = "Pull request title, \"Ask for a second factor*"
  private static let screens = [
    Screen(
      name: "queue", arguments: ["-scenario", "everyday"], taps: [], ready: "Needs you, 6",
      texts: ["Needs you, 6", "In progress, *"], controls: ["Tickets", "library-map tickets"]),
    Screen(
      name: "board", arguments: ["-scenario", "everyday", "-open", "board"], taps: [], ready: "library-map",
      texts: ["Tickets", "library-map"], controls: ["Needs you", "Choose lane, In progress, *"]),
    Screen(
      name: "item", arguments: ["-scenario", "everyday", "-open", "item:item-38"], taps: [], ready: "Stages",
      texts: ["Check failed", "Ticket title, \"Keep the filter*", "Stages", "Checks", "History"], controls: ["Cancel run…"]),
    // The top of the same page: only what is in sight is judged by its colors.
    Screen(
      name: "request", arguments: ["-scenario", "everyday", "-open", "approval:approval-41"], taps: [],
      ready: "Critical approval",
      texts: ["Critical approval", secondFactor, "Know this before you decide"], controls: ["Go to decision", "View ticket"]),
    Screen(
      name: "decision", arguments: ["-scenario", "everyday", "-open", "approval:approval-41"], taps: ["Go to decision"],
      ready: "Your decision",
      texts: [
        "Critical approval", secondFactor, "Know this before you decide", "What you approve", "Checks", "The change",
        "Your decision",
      ],
      controls: ["View ticket", "Read the change", "Approve & push…", "Reject…", "Leave for now"]),
    Screen(
      name: "connection", arguments: ["-scenario", "everyday"], taps: ["Connection, *"], ready: "Live",
      texts: ["Connection", "Live"], controls: ["Close", "Refresh work"]),
    Screen(
      name: "sign-in", arguments: [], taps: [], ready: "Sign in",
      texts: ["Sign in", "Make a login for this device*"], controls: ["Address", "Login", "Sign in"]),
    Screen(
      name: "projects", arguments: ["-projects", "everyday"], taps: [], ready: "library-map",
      texts: ["Projects", "library-map", "Not running", "A change was refused", "Add a project"],
      controls: [
        "Close", "Open reading-room", "Start old-catalogue…", "Correct and ask again: handbook", "Repository", "Add project",
      ]),
    Screen(
      name: "start", arguments: ["-scenario", "nothingOpen", "-open", "ticket:LIB-51"], taps: ["Start LIB-51…", "Read on"],
      ready: "Ticket description",
      texts: ["Start ticket", "Ticket title, \"Warn when*", "Ticket description", "The factory accepts this ticket*"],
      controls: ["Go back", "Start ticket"]),
    Screen(
      name: "approval", arguments: ["-scenario", "code", "-open", "approval:approval-41"],
      taps: ["Go to decision", "Approve & push…"],
      ready: "confirmation-line",
      texts: ["Confirm approval", secondFactor, "Know this before you decide", "confirmation-line", "Request digest"],
      controls: ["Go back", "Read on"]),
    // The same confirmation, read to its end. Only then it asks for the code.
    Screen(
      name: "code", arguments: ["-scenario", "code", "-open", "approval:approval-41"],
      taps: ["Go to decision", "Approve & push…", "Read on", "Go to the code"], ready: "Request digest",
      texts: ["Confirm approval", "Request digest"], controls: ["Go back", "One-time authenticator code", "Approve & push"]),
  ]

  @MainActor private func check(_ screenName: String) throws {
    continueAfterFailure = true
    let screen = try XCTUnwrap(Self.screens.first { $0.name == screenName })
    for (look, isLargest) in [("light", false), ("dark", true)] {
      var app = open(screen, look: look, isLargest: isLargest)
      let name = "\(screenName)-\(look)-\(isLargest ? "largest" : "normal")"
      func audit() throws -> (checked: Int, findings: [PhoneFinding]) {
        try PhoneAudit.audit(app, required: screen.texts, controls: screen.controls, isLargest: isLargest)
      }
      let checked: Int, findings: [PhoneFinding]
      do { (checked, findings) = try audit() } catch let stall as PhoneAuditStalled {
        print("\(name): \(stall). Once more after a restart of the app.")
        app = open(screen, look: look, isLargest: isLargest)
        (checked, findings) = try audit()
      }
      XCTAssertGreaterThan(checked, 3)
      let faults = findings.filter { !Self.isAccepted($0, on: screen.name) }
      XCTAssertEqual(faults, [], name)
      if !faults.isEmpty {
        // The test has failed by now. What follows only helps to find out why: twice the system's audit of the text sizes
        // found fault with texts that the recording shows growing.
        keepForDiagnosis(app, "\(name), after the audit")
        app = open(screen, look: look, isLargest: isLargest)
        do {
          let again = try audit().findings.filter { !Self.isAccepted($0, on: screen.name) }
          print("For the diagnosis only, \(name), the audit after a restart of the app: \(again)")
        } catch { print("For the diagnosis only, \(name), the audit after a restart of the app: \(error)") }
        keepForDiagnosis(app, "\(name), after the second audit")
      }
      if screenName == "board" {
        // The list makes a card only when it comes into sight, and in the largest text the first is far down.
        let card = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'LIB-33,'")).firstMatch
        for _ in 0..<10 where !card.exists { app.swipeUp() }
        XCTAssertTrue(card.exists, "No card, \(name)")
      }
      if screenName == "sign-in" {
        // Only then the button is on, and what is off is not judged by its colors.
        for field in [app.textFields["Address"], app.secureTextFields["Login"]] {
          field.tap()
          field.typeText("made-up")
        }
        let button = app.buttons["Sign in"]
        for _ in 0..<5 where !button.isHittable { app.swipeUp() }
        XCTAssertTrue(button.isEnabled && button.isHittable)
        XCTAssertGreaterThanOrEqual(try PhoneAudit.faintestContrast(in: button, isOneWord: true), 4.5, name)
      }
    }
  }

  /// Each element with its label and frame, and a picture. XCTest doesn't tell the size of a font.
  @MainActor private func keepForDiagnosis(_ app: XCUIApplication, _ name: String) {
    let size = UIApplication.shared.preferredContentSizeCategory.rawValue
    let words = "Started with \(app.launchArguments), the phone's own text size is \(size)\n\(app.debugDescription)"
    for attachment in [XCTAttachment(string: words), XCTAttachment(screenshot: app.screenshot())] {
      attachment.name = name
      add(attachment)
    }
  }

  /// Starts the app and leads to the screen. The picture is taken here, before the audit, which scrolls the page.
  @MainActor private func open(_ screen: Screen, look: String, isLargest: Bool) -> XCUIApplication {
    let app = XCUIApplication()
    app.launchArguments =
      screen.arguments + ["-look", look, "-still", "YES"]
      + (isLargest ? ["-textSize", "ax5"] : [])
    // Before the launch: when that fails, the app must not stay behind.
    addTeardownBlock { @MainActor in app.terminate() }
    app.launch()
    // In normal text all of a ticket has room.
    for title in screen.taps where !(title == "Read on" && screen.name == "start" && !isLargest) {
      let button = app.buttons.matching(NSPredicate(format: "label LIKE %@", title)).firstMatch
      XCTAssertTrue(button.exists || button.waitForExistence(timeout: 10), "\(screen.name): no \(title)")
      if title == "Read on" { readOn(app) } else { button.tap() }
    }
    let ready = app.staticTexts[screen.ready].firstMatch
    // An answer is old only after a while.
    let patience: TimeInterval = screen.name == "old-answer" ? 60 : 10
    XCTAssertTrue(ready.exists || ready.waitForExistence(timeout: patience), "\(screen.name): no \(screen.ready)")
    // What a launch opens slides in, and its texts are there before it has come to rest.
    var shot = app.screenshot()
    if screen.arguments.contains("-open") {
      for _ in 0..<10 {
        let before = shot.pngRepresentation
        _ = ready.waitForNonExistence(timeout: 0.3)
        shot = app.screenshot()
        if shot.pngRepresentation == before { break }
      }
    }
    let picture = XCTAttachment(screenshot: shot)
    let name = "\(screen.name)-\(look)-\(isLargest ? "largest" : "normal")"
    picture.name = name
    picture.lifetime = .deleteOnSuccess
    add(picture)
    if let folder = ProcessInfo.processInfo.environment["CHECK_PICTURES"] {
      XCTAssertNoThrow(try shot.pngRepresentation.write(to: URL(filePath: folder).appending(path: "\(name).png")))
    }
    // Before the audit, which scrolls the page.
    if screen.name == "code" { checkCodeIsInSight(app, name) }
    return app
  }

  /// What is right although the audit reports it. Each names the elements and why.
  private static func isAccepted(_ finding: PhoneFinding, on screen: String) -> Bool {
    switch finding.kind {
    // It is the name of a file, which the page has to show as it is.
    case .unnamed:
      ["request", "decision", "approval", "code"].contains(screen) && finding.detail != PhoneAudit.noName
        && finding.element.trimmingCharacters(in: .whitespaces) == "\"src/account/second-factor.ts\""
    // Its box takes touches, 44 pt high. The system knows only the line in it, and why it must is said at `PhoneField`.
    case .smallTarget: screen == "code" && finding.element == "One-time authenticator code"
    default: false
    }
  }
}

extension XCTestCase {
  /// The way of somebody who can't scroll by sight: the same button until all was on the screen.
  @MainActor func readOn(_ app: XCUIApplication) {
    let more = app.buttons["Read on"]
    XCTAssertTrue(more.waitForExistence(timeout: 10))
    more.tap()
    // It goes a moment after the last page has come to rest, so it must not be looked for and tapped in between.
    for _ in 0..<30 {
      if more.waitForNonExistence(timeout: 1) { break }
      more.tap()
    }
    XCTAssertFalse(more.exists)
  }

  /// The box to fill in stands whole between the bars. Why: it came up under the lower one, and nothing led to it.
  @MainActor func checkCodeIsInSight(_ app: XCUIApplication, _ look: String) {
    let code = app.secureTextFields.firstMatch, confirm = app.buttons["Approve & push"],
      top = app.navigationBars["Confirm approval"]
    let padding: CGFloat = 12
    // Until the box is whole in sight, the button that leads to it stands there instead.
    guard confirm.waitForExistence(timeout: 10) else { return XCTFail("\(look): the page doesn't get to the code") }
    func isInSight() -> Bool {
      code.frame.maxY + padding <= confirm.frame.minY - padding + 1 && code.frame.minY - padding >= top.frame.maxY - 1
    }
    for _ in 0..<10 where !isInSight() { _ = code.waitForNonExistence(timeout: 0.3) }
    XCTAssertTrue(isInSight() && code.isHittable, "\(look): code \(code.frame), bars \(top.frame), \(confirm.frame)")
  }
}
