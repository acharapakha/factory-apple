import Foundation

public struct SRGBColor: Sendable, Hashable {
  public let r: UInt8
  public let g: UInt8
  public let b: UInt8

  public init(r: UInt8, g: UInt8, b: UInt8) {
    self.r = r
    self.g = g
    self.b = b
  }

  public init(packedRGB value: UInt32) {
    self.r = UInt8((value >> 16) & 0xFF)
    self.g = UInt8((value >> 8) & 0xFF)
    self.b = UInt8(value & 0xFF)
  }

  public var packedRGB: UInt32 {
    (UInt32(r) << 16) | (UInt32(g) << 8) | UInt32(b)
  }

  public var hexString: String {
    String(format: "#%02X%02X%02X", r, g, b)
  }

  /// WCAG 2.1 relative luminance in sRGB.
  public var relativeLuminance: Double {
    func linearize(_ channel: UInt8) -> Double {
      let c = Double(channel) / 255.0
      return c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
    }
    return 0.2126 * linearize(r) + 0.7152 * linearize(g) + 0.0722 * linearize(b)
  }

  /// WCAG contrast ratio between 1.0 and 21.0.
  public func contrastRatio(against other: SRGBColor) -> Double {
    let l1 = relativeLuminance
    let l2 = other.relativeLuminance
    return (max(l1, l2) + 0.05) / (min(l1, l2) + 0.05)
  }
}

public enum ContrastThresholds {
  /// Minimum WCAG AA contrast ratio required for text.
  public static let minimumTextContrast: Double = 4.5
}
