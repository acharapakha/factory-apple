import SwiftUI

/// The stages of a ticket as a thin bar. The words for it are the caller's: VoiceOver gets `label`.
public struct FactoryProgressBar: View {
  public enum Part: Hashable, Sendable {
    case done
    /// Somebody works on it now.
    case active
    /// The ticket stands here, and nothing moves.
    case waiting
    case ahead
    case unknown
  }
  @Environment(\.factoryTheme) private var theme
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  private let parts: [Part]
  private let label: String

  public init(_ parts: [Part], label: String) { (self.parts, self.label) = (parts, label) }

  public var body: some View {
    HStack(spacing: 2) {
      ForEach(Array(parts.enumerated()), id: \.offset) { _, part in
        segment(part).frame(height: 3).clipShape(.capsule)
      }
    }
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(label)
  }

  @ViewBuilder private func segment(_ part: Part) -> some View {
    let colors = theme.palette.progress
    switch part {
    case .done: colors.done.color
    case .waiting: theme.mark(.attention)
    case .ahead: colors.track.color
    case .unknown: Stripes(slant: 0).fill(theme.textMuted).background(colors.track.color)
    case .active:
      TimelineView(.animation(minimumInterval: 1 / 30, paused: reduceMotion)) { time in
        let shift = reduceMotion ? 0 : time.date.timeIntervalSinceReferenceDate.remainder(dividingBy: 0.9) / 0.9
        Stripes(shift: shift).fill(colors.stripe.color).background(colors.stripeSoft.color)
      }
    }
  }
}

/// Four points of each seven. `shift` is how much of one repeat they have moved.
private struct Stripes: Shape {
  var shift = 0.0
  var slant: CGFloat = 1.7

  func path(in rect: CGRect) -> Path {
    var path = Path()
    for x in stride(from: rect.minX + (shift - 2) * 7, to: rect.maxX + 7, by: 7) {
      path.addLines([
        CGPoint(x: x, y: rect.maxY), CGPoint(x: x + slant, y: rect.minY), CGPoint(x: x + slant + 4, y: rect.minY),
        CGPoint(x: x + 4, y: rect.maxY),
      ])
      path.closeSubpath()
    }
    return path
  }
}
