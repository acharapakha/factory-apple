# FactoryCheck

Purpose: Offscreen macOS screen checker for XCTest and companion iOS XCUITest demo proving five UI checks without touching the owner's mouse, keyboard, or focus.

## Boundary

- **Owns:**
  - `FactoryCheckDemo`: compact neutral SwiftUI demo screen with five independently toggleable faults and shared typed walk steps.
  - `CheckTheme`, `CheckTextSize`, `CheckStep`: the variants of a screen. `FactoryCheckDemo` depends on `FactoryCheck`, never the other way round.
  - `FactoryCheck` (macOS): `HiddenStage` (unshown window, single hosting controller preserving state across theme/text-size updates, sRGB rendering, scoped in-process AX interactions) and `ScreenAudit` (a required text or control that is missing, unnamed control, 24 pt target size, pixel-measured 4.5:1 text contrast, window bounds, and `Text.Layout.isTruncated` shortened text with matching full-form check).
  - `FactoryCheckTests` and `apps/apple/check/` (`PhoneAudit.swift` with the checks of an iPhone screen, `DemoPhone` host + XCUITest + `iphone-check.py` disposable simulator runner with its own test).
- **Does not own:** The lists of real screens. They stand with the apps, in `Mac/Tests/ScreenChecks.swift` and `PhoneUITests/PhoneScreenChecks.swift`, and call the checks here. App shells, themes, models, API clients, or custom report/step frameworks.
- **Dependencies:** Apple system frameworks only (Foundation, SwiftUI, AppKit on macOS, XCTest in tests). Must not be linked into any shipping app product.

## Interface

- **Mac:** `HiddenStage` and `ScreenAudit.audit(stage:required:controls:)` inside a test, attaching PNGs via `XCTAttachment`. Close every stage: the last one restores the activation policy and accessibility setting of the test host.
- **iPhone:** `apps/apple/check/iphone-check.py` creates a unique disposable simulator, runs `DemoPhoneUITests` (`performAccessibilityAudit` + explicit 44 pt / unnamed / bounds checks across light/dark and normal/largest text sizes, plus clean and individual/combined planted-fault proofs), and deletes that simulator on exit. Setup, tests and cleanup all have a deadline (`FACTORY_CHECK_TIMEOUT` for the run). `iphone-check.py app` does the same with the real screens, and `app --verify <bundle>` only reads whether their checks passed in a test run that already ended.

## Limits

- An exception stands in the code beside the check, with the element's name and the reason.
- On the Mac the window's toolbar isn't checked, nor text that a container cuts off without shortening it. Text out of sight isn't measured.
- Never requests macOS Accessibility permissions or Automation Mode, and never posts system input events.
- Fails whenever an audit checks zero elements, a required element is missing from any variant, an expected iPhone test did not pass, or the simulator is left behind (named in the error).
