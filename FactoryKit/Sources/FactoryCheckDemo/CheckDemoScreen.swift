import FactoryCheck
import SwiftUI

extension CheckTextSize {
  fileprivate var scaleFactor: CGFloat { self == .largest ? 2.0 : 1.0 }
}

public enum DemoFault: String, CaseIterable, Sendable, Hashable {
  case unnamed, smallTarget = "small-target", lowContrast = "low-contrast"
  case outsideWindow = "outside-window", shortenedText = "shortened-text"

  public var elementID: String { "demo.fault.\(rawValue)" }

  public static func parseStrict(_ raw: String) throws -> Set<DemoFault> {
    var out: Set<DemoFault> = []
    for part in raw.split(separator: ",") {
      let token = part.trimmingCharacters(in: .whitespacesAndNewlines)
      if token.isEmpty { continue }
      if token == "all" { return Set(allCases) }
      guard let f = DemoFault(rawValue: token) else {
        throw NSError(domain: "FactoryCheckDemo", code: 1, userInfo: [NSLocalizedDescriptionKey: "Unknown fault: \(token)"])
      }
      out.insert(f)
    }
    return out
  }
}

extension CheckStep {
  public static let demoWalk: [CheckStep] = [
    .type(id: "demo.note", text: "Release candidate ready"),
    .choose(container: "demo.priority", option: "High"),
    .press(id: "demo.submit"),
    .expectText(id: "demo.status", text: "Recorded: High — Release candidate ready"),
  ]
}

public struct CheckDemoScreen: View {
  /// What every variant of the screen must show; an audit says nothing about what is not there.
  public static let requiredIDs: Set<String> = [
    "demo.heading", "demo.note", "demo.priority.low", "demo.priority.normal", "demo.priority.high",
    "demo.submit", "demo.status", "demo.refWithHelp",
  ]

  public let theme: CheckTheme
  public let textSize: CheckTextSize
  public let faults: Set<DemoFault>

  @State private var note = ""
  @State private var priority = "Normal"
  @State private var status = "Ready"
  @State private var taps = 0

  public init(theme: CheckTheme = .light, textSize: CheckTextSize = .normal, faults: Set<DemoFault> = []) {
    self.theme = theme; self.textSize = textSize; self.faults = faults
  }

  private var dark: Bool { theme == .dark }
  private var bg: Color { dark ? Color(red: 0.08, green: 0.09, blue: 0.11) : Color(red: 0.96, green: 0.96, blue: 0.95) }
  private var surface: Color { dark ? Color(red: 0.13, green: 0.15, blue: 0.18) : .white }
  private var ink: Color { dark ? Color(red: 0.95, green: 0.96, blue: 0.97) : Color(red: 0.08, green: 0.09, blue: 0.11) }
  private var muted: Color { dark ? Color(red: 0.76, green: 0.79, blue: 0.83) : Color(red: 0.27, green: 0.30, blue: 0.34) }
  private var accent: Color { dark ? Color(red: 0.45, green: 0.75, blue: 1.0) : Color(red: 0.06, green: 0.34, blue: 0.68) }
  private var accentInk: Color { dark ? Color(red: 0.05, green: 0.07, blue: 0.10) : .white }
  private var faint: Color { dark ? Color(red: 0.20, green: 0.22, blue: 0.26) : Color(red: 0.85, green: 0.86, blue: 0.87) }
  private var border: Color { dark ? Color(red: 0.34, green: 0.37, blue: 0.42) : Color(red: 0.68, green: 0.70, blue: 0.74) }

  #if os(iOS)
    private var minHit: CGFloat { 44 }
    private var titleFont: Font { .title2.weight(.semibold) }
    private var bodyFont: Font { .body }
    private var smallFont: Font { .footnote }
  #else
    private var minHit: CGFloat { 28 }
    private var titleFont: Font { .system(size: 18 * textSize.scaleFactor, weight: .semibold) }
    private var bodyFont: Font { .system(size: 13 * textSize.scaleFactor) }
    private var smallFont: Font { .system(size: 11 * textSize.scaleFactor) }
  #endif

  public var body: some View {
    #if os(iOS)
      let v = ScrollView { content.padding(16) }.scrollDismissesKeyboard(.immediately).frame(
        maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading
      ).background(bg)
      if textSize == .largest { v.dynamicTypeSize(.accessibility5 ... .accessibility5) } else { v }
    #else
      content.padding(16).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).background(bg)
    #endif
  }

  @ViewBuilder private var content: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text("Release Checklist").font(titleFont).foregroundStyle(ink).fixedSize(horizontal: false, vertical: true)
        .accessibilityIdentifier("demo.heading").accessibilityAddTraits(.isHeader)
      // Only the lines of a field can be touched, not the box around them: three are high enough.
      TextField("Enter note", text: $note, axis: .vertical).lineLimit(3...6).textFieldStyle(.plain).font(bodyFont)
        .foregroundStyle(ink)
        .padding(.horizontal, 10).padding(.vertical, 6).frame(minHeight: minHit).background(surface)
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(border)).accessibilityLabel("Release note").accessibilityIdentifier(
          "demo.note")
      HStack(spacing: 8) {
        ForEach(["Low", "Normal", "High"], id: \.self) { option in
          let on = priority == option
          Button {
            priority = option
          } label: {
            Text(option).font(on ? bodyFont.weight(.semibold) : bodyFont).foregroundStyle(on ? accentInk : ink)
              .padding(.horizontal, 12).frame(minWidth: minHit, minHeight: minHit).background(on ? accent : surface)
              .clipShape(RoundedRectangle(cornerRadius: 6)).overlay(
                RoundedRectangle(cornerRadius: 6).stroke(on ? accent : border))
          }.buttonStyle(.plain).accessibilityLabel(option).accessibilityAddTraits(on ? .isSelected : []).accessibilityIdentifier(
            "demo.priority.\(option.lowercased())")
        }
      }.accessibilityElement(children: .contain).accessibilityIdentifier("demo.priority")
      Button {
        let trimmed = note.trimmingCharacters(in: .whitespacesAndNewlines)
        status = "Recorded: \(priority) — \(trimmed.isEmpty ? "(none)" : trimmed)"
      } label: {
        Text("Record").font(bodyFont.weight(.semibold)).foregroundStyle(accentInk).padding(.horizontal, 14)
          .frame(minWidth: minHit, minHeight: minHit).background(accent).clipShape(RoundedRectangle(cornerRadius: 6))
      }.buttonStyle(.plain).accessibilityLabel("Record").accessibilityIdentifier("demo.submit")
      Text(status).font(bodyFont).foregroundStyle(ink).fixedSize(horizontal: false, vertical: true).accessibilityIdentifier(
        "demo.status")
      let digest = "Build digest sha256:9f84b2c1d0e7a43198bc52ef7109ab34"
      #if os(macOS)
        Text(digest).font(smallFont).foregroundStyle(muted).lineLimit(1).frame(maxWidth: 180, alignment: .leading).help(digest)
          .accessibilityHint("").accessibilityIdentifier("demo.refWithHelp")
      #else
        Text(digest).font(smallFont).foregroundStyle(muted).fixedSize(horizontal: false, vertical: true).accessibilityIdentifier(
          "demo.refWithHelp")
      #endif
      if faults.contains(.unnamed) {
        Button {
          taps += 1
        } label: {
          Circle().fill(accent).frame(width: minHit, height: minHit)
        }
        .buttonStyle(.plain).accessibilityLabel("").accessibilityIdentifier(DemoFault.unnamed.elementID)
      }
      if faults.contains(.smallTarget) {
        Button {
          taps += 1
        } label: {
          Image(systemName: "plus").foregroundStyle(accentInk).frame(width: 16, height: 16).background(accent)
        }
        .buttonStyle(.plain).accessibilityLabel("Tiny").accessibilityIdentifier(DemoFault.smallTarget.elementID)
      }
      if faults.contains(.lowContrast) {
        Text("Low contrast notice").font(bodyFont).foregroundStyle(faint).padding(4).background(bg).accessibilityIdentifier(
          DemoFault.lowContrast.elementID)
      }
      if faults.contains(.shortenedText) {
        Text("Release archive verification failed because two signatures did not match the build manifest")
          .font(bodyFont).foregroundStyle(ink).lineLimit(1).frame(width: 110, alignment: .leading).accessibilityIdentifier(
            DemoFault.shortenedText.elementID)
      }
      if faults.contains(.outsideWindow) {
        Button {
          taps += 1
        } label: {
          Text("Edge").font(bodyFont.weight(.semibold)).foregroundStyle(accentInk).padding(.horizontal, 12).frame(
            minHeight: minHit
          ).background(accent)
        }
        .buttonStyle(.plain).accessibilityLabel("Edge").accessibilityIdentifier(DemoFault.outsideWindow.elementID).offset(x: 900)
      }
    }
  }
}
