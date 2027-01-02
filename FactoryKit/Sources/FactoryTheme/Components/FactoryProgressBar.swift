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
    /// The ticket ended before it.
    case notReached
    case unknown
  }
  @Environment(\.factoryTheme) private var theme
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
    case .notReached: Color.clear
    case .unknown: Stripes(slant: 0).fill(theme.textMuted).background(colors.track.color)
    case .active: MovingStripes(stripe: colors.stripe.color, soft: colors.stripeSoft.color)
    }
  }
}

private struct MovingStripes: View {
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  let stripe, soft: Color
  @State private var hasMoved = false
  #if DEBUG
    /// A UI test waits until nothing moves any more. With `-still YES` that isn't for ever.
    private static let isStill = UserDefaults.standard.bool(forKey: "still")
  #else
    private static let isStill = false
  #endif

  var body: some View {
    let moves = !reduceMotion && !Self.isStill
    // One repeat further the picture is the same, so the way back is not seen.
    Stripes().fill(stripe).offset(x: hasMoved && moves ? Stripes.repeats : 0)
      .animation(moves ? .linear(duration: 0.9).repeatForever(autoreverses: false) : nil, value: hasMoved)
      .background(soft).geometryGroup()
      .onAppear { hasMoved = true }
  }
}

/// Four points of each seven.
private struct Stripes: Shape {
  static let repeats: CGFloat = 7
  var slant: CGFloat = 1.7

  func path(in rect: CGRect) -> Path {
    var path = Path()
    for x in stride(from: rect.minX - 2 * Self.repeats, to: rect.maxX, by: Self.repeats) {
      path.addLines([
        CGPoint(x: x, y: rect.maxY), CGPoint(x: x + slant, y: rect.minY), CGPoint(x: x + slant + 4, y: rect.minY),
        CGPoint(x: x + 4, y: rect.maxY),
      ])
      path.closeSubpath()
    }
    return path
  }
}
