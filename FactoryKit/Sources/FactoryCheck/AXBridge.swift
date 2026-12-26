#if os(macOS)
import AppKit
import Foundation

/// Typed Objective-C bridge for querying and invoking in-process AppKit/SwiftUI
/// accessibility nodes without macOS Automation Mode or Accessibility permissions.
@MainActor
enum AXBridge {
  static func object(_ element: NSObject, _ selectorName: String) -> AnyObject? {
    let selector = NSSelectorFromString(selectorName)
    guard element.responds(to: selector) else { return nil }
    return element.perform(selector)?.takeUnretainedValue()
  }

  static func string(_ element: NSObject, _ selectorName: String) -> String {
    guard let raw = object(element, selectorName) else { return "" }
    if let text = raw as? String { return text }
    if let attributed = raw as? NSAttributedString { return attributed.string }
    return ""
  }

  static func bool(_ element: NSObject, _ selectorName: String) -> Bool? {
    let selector = NSSelectorFromString(selectorName)
    guard element.responds(to: selector),
          let method = class_getInstanceMethod(object_getClass(element), selector) else {
      return nil
    }
    typealias Call = @convention(c) (NSObject, Selector) -> Bool
    return unsafeBitCast(method_getImplementation(method), to: Call.self)(element, selector)
  }

  static func rect(_ element: NSObject, _ selectorName: String) -> CGRect {
    let selector = NSSelectorFromString(selectorName)
    guard element.responds(to: selector),
          let method = class_getInstanceMethod(object_getClass(element), selector) else {
      return .null
    }
    typealias Call = @convention(c) (NSObject, Selector) -> CGRect
    return unsafeBitCast(method_getImplementation(method), to: Call.self)(element, selector)
  }

  static func setBool(_ element: NSObject, _ selectorName: String, _ value: Bool) {
    let selector = NSSelectorFromString(selectorName)
    guard element.responds(to: selector),
          let method = class_getInstanceMethod(object_getClass(element), selector) else {
      return
    }
    typealias Call = @convention(c) (NSObject, Selector, Bool) -> Void
    unsafeBitCast(method_getImplementation(method), to: Call.self)(element, selector, value)
  }
}

public struct AXNode: @unchecked Sendable {
  public let id: String
  public let label: String
  public let title: String
  public let placeholder: String
  public let titleUIText: String
  public let value: String
  public let help: String
  public let role: String
  public let subrole: String
  public let frame: CGRect
  public let scrolls: Bool
  public let scrollContainerFrame: CGRect?
  public let enabled: Bool
  public let focused: Bool
  public let selected: Bool
  public let depth: Int
  public let className: String
  public let element: NSObject

  public static let interactiveRoles: Set<String> = [
    "AXButton",
    "AXTextField",
    "AXTextArea",
    "AXCheckBox",
    "AXRadioButton",
    "AXPopUpButton",
    "AXMenuButton",
    "AXSlider",
    "AXComboBox",
    "AXSwitch",
    "AXIncrementor",
    "AXLink",
  ]

  public var isInteractiveControl: Bool {
    guard Self.interactiveRoles.contains(role) else { return false }
    if className.hasPrefix("NSScroller") || className.contains("Titlebar") || className.contains("ThemeWidget") {
      return false
    }
    return true
  }

  /// Effective accessible name announced to assistive technologies.
  public var accessibleName: String {
    if !label.isEmpty { return label }
    if !title.isEmpty { return title }
    if !titleUIText.isEmpty { return titleUIText }
    if (role == "AXTextField" || role == "AXTextArea" || role == "AXComboBox"), !placeholder.isEmpty {
      return placeholder
    }
    return ""
  }

  /// Primary text carried by this node for assertions and diagnostics.
  public var displayText: String {
    if !accessibleName.isEmpty { return accessibleName }
    if !value.isEmpty { return value }
    return ""
  }

  /// Best identifier string for reporting findings.
  public var reportTag: String {
    if !id.isEmpty { return id }
    if !accessibleName.isEmpty { return "\(role)(\(accessibleName))" }
    if !value.isEmpty { return "\(role)(\(String(value.prefix(32))))" }
    return "\(role)@\(Int(frame.origin.x)),\(Int(frame.origin.y))"
  }
}
#endif
