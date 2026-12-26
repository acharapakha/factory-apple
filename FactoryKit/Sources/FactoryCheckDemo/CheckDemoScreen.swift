import FactoryCheckCore
import SwiftUI

public enum DemoFault: String, CaseIterable, Sendable, Hashable {
  case unnamedControl = "unnamed"
  case smallTarget = "small-target"
  case lowContrast = "low-contrast"
  case outsideWindow = "outside-window"
  case shortenedText = "shortened-text"

  public static func parseList(_ raw: String) -> Set<DemoFault> {
    var result: Set<DemoFault> = []
    for part in raw.split(separator: ",") {
      let token = part.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
      if token == "all" {
        return Set(Self.allCases)
      }
      if let fault = Self(rawValue: token) {
        result.insert(fault)
      }
    }
    return result
  }
}

public struct DemoPalette: Sendable {
  public let background: Color
  public let surface: Color
  public let ink: Color
  public let secondaryInk: Color
  public let accent: Color
  public let accentInk: Color
  public let faintInk: Color
  public let border: Color

  public init(
    background: Color,
    surface: Color,
    ink: Color,
    secondaryInk: Color,
    accent: Color,
    accentInk: Color,
    faintInk: Color,
    border: Color
  ) {
    self.background = background
    self.surface = surface
    self.ink = ink
    self.secondaryInk = secondaryInk
    self.accent = accent
    self.accentInk = accentInk
    self.faintInk = faintInk
    self.border = border
  }

  public static func defaults(for theme: ThemeMode) -> DemoPalette {
    switch theme {
    case .light:
      return DemoPalette(
        background: Color(red: 0.96, green: 0.96, blue: 0.95),
        surface: Color(red: 1.0, green: 1.0, blue: 1.0),
        ink: Color(red: 0.08, green: 0.09, blue: 0.11),
        secondaryInk: Color(red: 0.27, green: 0.30, blue: 0.34),
        accent: Color(red: 0.06, green: 0.34, blue: 0.68),
        accentInk: Color(red: 1.0, green: 1.0, blue: 1.0),
        faintInk: Color(red: 0.84, green: 0.85, blue: 0.86),
        border: Color(red: 0.72, green: 0.74, blue: 0.77)
      )
    case .dark:
      return DemoPalette(
        background: Color(red: 0.08, green: 0.09, blue: 0.11),
        surface: Color(red: 0.13, green: 0.15, blue: 0.18),
        ink: Color(red: 0.95, green: 0.96, blue: 0.97),
        secondaryInk: Color(red: 0.76, green: 0.79, blue: 0.83),
        accent: Color(red: 0.45, green: 0.75, blue: 1.0),
        accentInk: Color(red: 0.05, green: 0.07, blue: 0.10),
        faintInk: Color(red: 0.22, green: 0.24, blue: 0.28),
        border: Color(red: 0.32, green: 0.35, blue: 0.40)
      )
    }
  }
}

/// Neutral sample screen used to prove every check catches its planted fault
/// and passes cleanly when no fault is planted.
public struct CheckDemoScreen: View {
  public let theme: ThemeMode
  public let textSize: TextSizePreset
  public let palette: DemoPalette
  public let faults: Set<DemoFault>
  public let minimumTargetHeight: CGFloat

  @State private var noteText: String = ""
  @State private var priority: String = "Normal"
  @State private var statusText: String = "Ready"
  @State private var pinCount: Int = 0

  public init(
    theme: ThemeMode = .light,
    textSize: TextSizePreset = .normal,
    palette: DemoPalette? = nil,
    faults: Set<DemoFault> = [],
    minimumTargetHeight: CGFloat? = nil
  ) {
    self.theme = theme
    self.textSize = textSize
    self.palette = palette ?? DemoPalette.defaults(for: theme)
    self.faults = faults
    #if os(iOS)
    self.minimumTargetHeight = minimumTargetHeight ?? 44
    #else
    self.minimumTargetHeight = minimumTargetHeight ?? 28
    #endif
  }

  #if os(iOS)
  private var headingFont: Font { .title2.weight(.semibold) }
  private var bodyFont: Font { .body }
  private var captionFont: Font { .footnote }
  private var swiftUIDynamicType: DynamicTypeSize {
    switch textSize {
    case .normal: return .large
    case .large: return .xxLarge
    case .largest: return .accessibility5
    }
  }
  #else
  private var headingFont: Font { .system(size: 20 * CGFloat(textSize.scaleFactor), weight: .semibold) }
  private var bodyFont: Font { .system(size: 14 * CGFloat(textSize.scaleFactor)) }
  private var captionFont: Font { .system(size: 12 * CGFloat(textSize.scaleFactor)) }
  #endif

  public var body: some View {
    #if os(iOS)
    let scroll = ScrollView {
      contentBody
        .padding(16)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    .background(palette.background)
    if textSize == .normal {
      scroll
    } else {
      scroll.dynamicTypeSize(swiftUIDynamicType...swiftUIDynamicType)
    }
    #else
    contentBody
      .padding(20)
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
      .background(palette.background)
    #endif
  }

  @ViewBuilder
  private var contentBody: some View {
    VStack(alignment: .leading, spacing: 14) {
      VStack(alignment: .leading, spacing: 4) {
        Text("Release Checklist")
          .font(headingFont)
          .foregroundStyle(palette.ink)
          .fixedSize(horizontal: false, vertical: true)
          .accessibilityIdentifier("demo.heading")
          .accessibilityAddTraits(.isHeader)

        Text("Prepare a short note and pick a priority before recording.")
          .font(captionFont)
          .foregroundStyle(palette.secondaryInk)
          .fixedSize(horizontal: false, vertical: true)
          .accessibilityIdentifier("demo.subtitle")
      }

      VStack(alignment: .leading, spacing: 10) {
        Text("Note")
          .font(captionFont.weight(.medium))
          .foregroundStyle(palette.secondaryInk)
          .accessibilityIdentifier("demo.noteLabel")

        #if os(iOS)
        TextField("Enter release note", text: $noteText, axis: .vertical)
          .textFieldStyle(.plain)
          .font(bodyFont)
          .foregroundStyle(palette.ink)
          .padding(.horizontal, 10)
          .padding(.vertical, 8)
          .frame(minHeight: minimumTargetHeight)
          .background(palette.surface)
          .overlay(
            RoundedRectangle(cornerRadius: 6)
              .stroke(palette.border, lineWidth: 1)
          )
          .accessibilityLabel("Release note")
          .accessibilityIdentifier("demo.note")
        #else
        TextField("Enter release note", text: $noteText)
          .textFieldStyle(.plain)
          .font(bodyFont)
          .foregroundStyle(palette.ink)
          .padding(.horizontal, 10)
          .frame(minHeight: minimumTargetHeight)
          .background(palette.surface)
          .overlay(
            RoundedRectangle(cornerRadius: 6)
              .stroke(palette.border, lineWidth: 1)
          )
          .accessibilityLabel("Release note")
          .accessibilityIdentifier("demo.note")
        #endif

        Text("Priority")
          .font(captionFont.weight(.medium))
          .foregroundStyle(palette.secondaryInk)
          .accessibilityIdentifier("demo.priorityLabel")

        HStack(spacing: 8) {
          ForEach(["Low", "Normal", "High"], id: \.self) { option in
            let isSelected = priority == option
            Button {
              priority = option
            } label: {
              Text(option)
                .font(isSelected ? bodyFont.weight(.semibold) : bodyFont)
                .foregroundStyle(isSelected ? palette.accentInk : palette.ink)
                .padding(.horizontal, 12)
                .frame(minWidth: minimumTargetHeight, minHeight: minimumTargetHeight)
                .background(isSelected ? palette.accent : palette.surface)
                .clipShape(RoundedRectangle(cornerRadius: 6))
                .overlay(
                  RoundedRectangle(cornerRadius: 6)
                    .stroke(isSelected ? palette.accent : palette.border, lineWidth: 1)
                )
            }
            .buttonStyle(.plain)
            .accessibilityLabel(option)
            .accessibilityAddTraits(isSelected ? .isSelected : [])
            .accessibilityIdentifier("demo.priority.\(option.lowercased())")
          }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("demo.priority")
      }
      .padding(14)
      .background(palette.surface)
      .clipShape(RoundedRectangle(cornerRadius: 8))
      .overlay(
        RoundedRectangle(cornerRadius: 8)
          .stroke(palette.border, lineWidth: 1)
      )

      // On macOS, a shortened reference WITH a `.help(...)` full form proves the full-form rule.
      // On iOS (no hover tooltips), the full digest wraps so nothing is ever clipped.
      let fullRef = "Build digest sha256:9f84b2c1d0e7a43198bc52ef7109ab34cdef0123"
      #if os(macOS)
      Text(fullRef)
        .font(captionFont)
        .foregroundStyle(palette.secondaryInk)
        .lineLimit(1)
        .frame(maxWidth: 220, alignment: .leading)
        .help(fullRef)
        .accessibilityIdentifier("demo.refWithFullForm")
      #else
      Text(fullRef)
        .font(captionFont)
        .foregroundStyle(palette.secondaryInk)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityIdentifier("demo.refWithFullForm")
      #endif

      HStack(spacing: 10) {
        Button {
          let trimmed = noteText.trimmingCharacters(in: .whitespacesAndNewlines)
          let detail = trimmed.isEmpty ? "(no note)" : trimmed
          statusText = "Recorded: \(priority) — \(detail)"
        } label: {
          Text("Record")
            .font(bodyFont.weight(.semibold))
            .foregroundStyle(palette.accentInk)
            .padding(.horizontal, 16)
            .frame(minWidth: minimumTargetHeight, minHeight: minimumTargetHeight)
            .background(palette.accent)
            .clipShape(RoundedRectangle(cornerRadius: 6))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Record")
        .accessibilityIdentifier("demo.submit")

        Button {
          noteText = ""
          priority = "Normal"
          statusText = "Ready"
        } label: {
          Text("Reset")
            .font(bodyFont.weight(.medium))
            .foregroundStyle(palette.ink)
            .padding(.horizontal, 14)
            .frame(minWidth: minimumTargetHeight, minHeight: minimumTargetHeight)
            .background(palette.surface)
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .overlay(
              RoundedRectangle(cornerRadius: 6)
                .stroke(palette.border, lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Reset")
        .accessibilityIdentifier("demo.reset")
      }

      Text(statusText)
        .font(bodyFont.weight(.medium))
        .foregroundStyle(palette.ink)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityIdentifier("demo.status")

      // MARK: - Optional Planted Faults

      if faults.contains(.unnamedControl) {
        Button {
          pinCount += 1
        } label: {
          Circle()
            .fill(palette.accent)
            .frame(width: minimumTargetHeight, height: minimumTargetHeight)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("")
        .accessibilityIdentifier("demo.fault.unnamed")
      }

      if faults.contains(.smallTarget) {
        Button {
          pinCount += 1
        } label: {
          Text("Go")
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(palette.accentInk)
            .frame(width: 16, height: 16)
            .background(palette.accent)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Tiny pin")
        .accessibilityIdentifier("demo.fault.smallTarget")
      }

      if faults.contains(.lowContrast) {
        Text("Faint status notice that fails contrast")
          .font(bodyFont)
          .foregroundStyle(palette.faintInk)
          .padding(4)
          .background(palette.background)
          .accessibilityIdentifier("demo.fault.lowContrast")
      }

      if faults.contains(.shortenedText) {
        Text("Release archive verification failed because two signatures did not match the expected build manifest")
          .font(bodyFont)
          .foregroundStyle(palette.ink)
          .lineLimit(1)
          .frame(width: 120, alignment: .leading)
          .accessibilityIdentifier("demo.fault.shortenedText")
      }

      if faults.contains(.outsideWindow) {
        Button {
          pinCount += 1
        } label: {
          Text("Overflow")
            .font(bodyFont.weight(.semibold))
            .foregroundStyle(palette.accentInk)
            .padding(.horizontal, 12)
            .frame(minHeight: minimumTargetHeight)
            .background(palette.accent)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Overflow")
        .accessibilityIdentifier("demo.fault.outsideWindow")
        .offset(x: 900)
      }
    }
  }
}
