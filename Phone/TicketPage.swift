import FactoryBoard
import FactoryModel
import FactoryTheme
import SwiftUI

/// The top of a ticket's page: the project, the state, the title and the bar of its stages.
struct TicketHeader: View {
  @Environment(\.factoryTheme) private var theme
  let project: String?
  let state: TicketState?
  let title: OutsideTitle?
  var otherwise = "Untitled ticket"
  var bar: [FactoryProgressBar.Part]?
  let isFresh: Bool

  var body: some View {
    TwoEnds {
      name
    } last: {
      chip
    }
    OutsideTitleView(title, .h2, isHeading: true, otherwise: otherwise)
    // The list of the stages says the same in words.
    if let bar { FactoryProgressBar(bar, label: "").accessibilityHidden(true) }
  }

  @ViewBuilder private var name: some View {
    if let project {
      HStack(spacing: FactorySpacing.sm) {
        Image(systemName: "shippingbox").accessibilityHidden(true); Text(verbatim: project)
      }.factoryFont(.caption).foregroundStyle(theme.textSecondary)
    }
  }
  @ViewBuilder private var chip: some View {
    if let state { FactoryStateChip(state.word, tone: isFresh ? state.tone : .neutral) }
  }
}

/// Each stage in words. Only a record makes one done.
struct StageList: View {
  @Environment(\.factoryTheme) private var theme
  let path: TicketPath
  let isFresh: Bool

  var body: some View {
    SectionHeading(
      title: "Stages",
      detail: path.isAgain
        ? "It was sent back and goes through them again." : path.isPartial ? "What comes before and after isn't known." : nil)
    VStack(spacing: 0) {
      ForEach(path.parts, id: \.name) { part in
        if part != path.parts.first { Rectangle().fill(theme.border).frame(height: FactoryMetrics.borderWidth) }
        let isHere = part == path.here
        TwoEnds {
          name(part)
        } last: {
          word(part)
        }.frame(maxWidth: .infinity, alignment: .leading)
          .factoryFont(isHere ? .bodyStrong : .body)
          .foregroundStyle(isHere && isFresh ? theme.link : theme.text)
          .padding(.horizontal, 14).padding(.vertical, 10)
          .accessibilityElement(children: .ignore).accessibilityLabel(part.name)
          .accessibilityValue(part.state.word(isFresh: isFresh)).accessibilityAddTraits(.isStaticText)
      }
    }.modifier(Panel(isFresh: isFresh))
  }

  private func name(_ part: TicketPath.Part) -> some View { Text(verbatim: part.name) }
  private func word(_ part: TicketPath.Part) -> some View {
    HStack(spacing: FactorySpacing.xs) {
      if part.state == .done {
        Image(systemName: "checkmark").font(.footnote.weight(.semibold)).foregroundStyle(theme.text(.success))
      }
      Text(part.state.word(isFresh: isFresh))
        .foregroundStyle(part == path.here && isFresh ? theme.link : part.state == .done ? theme.text : theme.textSecondary)
    }
  }
}
