import Foundation

/// What the owner and the agent that writes the change have said to each other about one item, the oldest first.
public struct Conversation: Hashable, Sendable {
  /// Who would read the next instruction, and up to where the owner has read. The factory takes an instruction only for
  /// exactly this.
  public struct Writer: Hashable, Sendable {
    public let run: String
    public let revision: String
    public let reviewedThrough: Int
    public init(run: String, revision: String, reviewedThrough: Int) {
      (self.run, self.revision, self.reviewedThrough) = (run, revision, reviewedThrough)
    }
  }
  public struct Entry: Identifiable, Hashable, Sendable {
    public enum Said: Hashable, Sendable {
      case instruction(String, Delivery)
      /// The agent's own words. A screen shows them as a quote.
      case question(String, options: [String], Question)
      /// What the owner has chosen, in the agent's words. Nil when its question is not here.
      case choice(String?, Delivery)
      case unknown
    }
    public enum DeliveryWord: String, Sendable { case pending, received, cancelled }
    public enum QuestionWord: String, Sendable { case open, answered, cancelled }
    public typealias Delivery = Open<DeliveryWord>
    public typealias Question = Open<QuestionWord>
    public let id: String
    public let said: Said
    public init(id: String, _ said: Said) { (self.id, self.said) = (id, said) }
  }
  /// Nil while no agent could read an instruction.
  public let writer: Writer?
  public let entries: [Entry]
  public init(writer: Writer?, entries: [Entry]) { (self.writer, self.entries) = (writer, entries) }

  /// Whether there is anything to show or to do.
  public var isEmpty: Bool { writer == nil && entries.isEmpty }
  /// What the agent has asked since the owner last said something. It has to be read before the next instruction.
  public var newQuestions: [Entry] {
    entries.reversed().prefix {
      switch $0.said {
      case .instruction, .choice: false
      case .question, .unknown: true
      }
    }.reversed()
  }
  /// The bytes that the factory keeps of one whole conversation, so no instruction can be longer.
  static let longest = 65_536
}

extension Conversation.Entry {
  public var speaker: String {
    switch said {
    case .instruction, .choice: "You"
    case .question: "The agent asks"
    case .unknown: "Unknown"
    }
  }
  public var text: String {
    switch said {
    case .instruction(let text, _), .question(let text, _, _): text
    case .choice(let option, _): option ?? "You answered a question that is no longer shown here."
    case .unknown: "This app is too old to show this entry."
    }
  }
  /// Whether the text is somebody's own words and not this app's.
  public var isQuote: Bool {
    switch said {
    case .instruction, .question, .choice(_?, _): true
    case .choice(nil, _), .unknown: false
    }
  }
  public var options: [String] { if case .question(_, let options, _) = said { options } else { [] } }
  /// How far it has come. Nil when there is nothing to say about that.
  public var note: String? {
    switch said {
    case .instruction(_, let delivery), .choice(_, let delivery):
      switch delivery {
      case .known(.pending): "Waits for the next turn of the agent."
      case .known(.received): "The agent has read this."
      case .known(.cancelled): "Cancelled. Nobody has confirmed that the agent got this."
      case .other: "Unknown whether the agent has read this."
      }
    case .question(_, _, let question):
      switch question {
      case .known(.open): "It waits for your answer. This app can't send one yet."
      case .known(.answered): "This question is answered."
      case .known(.cancelled): "The agent no longer asks this."
      case .other: "Unknown whether it still waits for an answer."
      }
    case .unknown: nil
    }
  }
}
