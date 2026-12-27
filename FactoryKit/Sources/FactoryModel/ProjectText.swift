import Foundation

// The sentences are the terminal's, which the board has too. This only chooses between them, and a test holds it to that.

extension ProjectRow {
  /// The state in a word or two, for a mark beside the name.
  public var look: String { Words.projectLooks[state.word] ?? Words.projectLooks["unknown"] ?? "" }

  /// What it is doing, or why it was refused. `closed` is why the factory takes no requests now.
  public func text(closed: String? = nil) -> String {
    // States and codes share a table, and a newer code can be the word of a state.
    let word: String =
      if let problem {
        Self.knows(code: problem.code) ? problem.code : "unknown_problem"
      } else {
        State(rawValue: state.word) == nil ? "unknown_state" : state.word
      }
    let holds = [
      "change": changeOf != nil, "subject": problem?.subject != nil, "ticket": problem?.ticket != nil,
      "similar": problem?.teams.isEmpty == false, "restart": closed == "restart_needed", "going": state != .known(.refused),
    ]
    let facts = (Words.projectFacts[word] ?? []).filter { holds[$0] == true }
    return filled(
      Words.projects[([word] + facts).joined(separator: ".")] ?? "",
      [
        "name": name, "repository": repository, "team": team.map(quoted), "step": problem?.step,
        "subject": problem?.subject, "ticket": problem?.ticket?.rawValue, "teams": problem.map { Self.list($0.teams) },
      ])
  }
  private static func knows(code: String) -> Bool {
    Words.projects[code] != nil && State(rawValue: code) == nil && !code.contains(".") && code != "unknown_state"
  }
  private static func list(_ teams: [Team]) -> String {
    let named = teams.prefix(10).map { "\($0.key) (\(quoted($0.name)))" }
    return (named + (teams.count > 10 ? ["and \(teams.count - 10) more"] : [])).joined(separator: ", ")
  }
}

/// In one pass, so that a value that looks like a place for another one stays as it is.
private func filled(_ template: String, _ values: [String: String?]) -> String {
  template.replacing(/\{([a-z]+)\}/) { match in (values[String(match.1)] ?? nil).map(written) ?? String(match.0) }
}
private func quoted(_ text: String) -> String {
  let encoder = JSONEncoder()
  encoder.outputFormatting = .withoutEscapingSlashes
  return (try? encoder.encode(text)).map { String(decoding: $0, as: UTF8.self) } ?? ""
}

extension ProjectList {
  /// Why nothing can be asked for now.
  public var closedText: String? { closed.map { Words.projectsClosed[$0] ?? Words.projectsClosed["unknown"] ?? "" } }
}

extension ProjectControl {
  public var title: String { action == .stop ? "Stop this project?" : "Start this project?" }
  public var question: String {
    filled(action == .stop ? Words.projectStopQuestion : Words.projectStartQuestion, ["name": name])
  }
  public func text(_ refusal: ProjectRefusal) -> String { refusal.text(of: action.rawValue) }
}
extension ProjectRequest {
  public func text(_ refusal: ProjectRefusal) -> String { refusal.text(of: "add") }
}
extension ProjectRefusal {
  func text(of action: String) -> String {
    switch self {
    case .notSent(let problem): return "Nothing was sent. \(problem.textOnce)"
    case .refused(let code, let ticket):
      let known = Words.projectRefusals["\(action).\(code)"] == nil ? "unknown" : code
      let named = ticket.flatMap { _ in Words.projectRefusals["\(action).\(known).ticket"] }
      return filled(named ?? Words.projectRefusals["\(action).\(known)"] ?? "", ["ticket": ticket?.rawValue])
    }
  }
}

public enum ProjectsText {
  public static let forOwner = Words.projectsForOwner
  public static let older = Words.olderFactory
  /// A list that has no row with a revision comes from a factory that can only list and add.
  public static let noControl = "This factory can't stop or start a project yet. Update the factory."
  public static let addLost =
    "The answer was lost. Nobody knows whether the factory has the request. Sending the same one again adds nothing twice."
  public static let controlLost = "The answer was lost. Nobody knows yet whether it was done. Look at the list."
}
