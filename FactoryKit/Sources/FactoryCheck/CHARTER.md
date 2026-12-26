# FactoryCheck

Purpose: Check native macOS and iOS screens for agents and CI without touching the owner's pointer, keyboard, or window focus.

## Boundary

- **Owns:**
  - `FactoryCheckCore`: shared JSON step schema (`CheckPlan`, `CheckStep`, `CheckAction`), WCAG sRGB contrast math (`SRGBColor`), findings and report models (`Finding`, `CheckReport`, `ReportWriter`), and launch/control-file protocol (`CheckLaunchKeys`, `CheckLaunchState`).
  - `FactoryCheck` (macOS): offscreen `HiddenStage` for any SwiftUI or AppKit view, PNG rendering across sizes, text sizes, and light/dark themes, in-process accessibility walker (`press`, `type`, `choose`, `expect`, `pressKey`, `tabTo`, `switchTheme`, `setTextSize`, `scroll`, `wait`, `check`), Tab-order listing, and deterministic checks (`ScreenAudit`, `MacCheckRunner`).
  - `FactoryCheckDriver`: shared XCUITest driver (`PhoneCheckDriver`) for iPhone UI test targets, reading the same JSON step plans, capturing screenshots and accessibility trees per step, running Apple's accessibility audit across light/dark themes and normal/largest text sizes, and writing `report.json` + `report.md`.
  - `FactoryCheckDemo` and `factory-check-demo`: neutral sample screen with toggleable planted faults used to prove every check catches its fault and passes when clean.
  - `apps/apple/check/`: `iphone-check.sh` simulator runner script, shared sample JSON flow (`flows/demo-walk.json`), and minimal `DemoPhone` iOS test host project.
- **Does not own:** App shells, themes, models, API clients, or screens in other `FactoryKit` targets.
- **Dependencies:** Apple system frameworks only (Foundation, SwiftUI, AppKit on macOS, XCTest in `FactoryCheckDriver`). Zero third-party packages and zero dependencies on other `FactoryKit` targets; views pass colors, fonts, and data as plain parameters. Must remain excluded from any shipping app bundle product (`FactoryKit`) so test and XCTest code never ships in an app.

## Interface

- **Mac library (`FactoryCheck`):** `HiddenStage` and `MacCheckRunner.run` / `MacCheckRunner.runAppKit` accept any SwiftUI view builder or AppKit `NSView` builder taking `CheckEnvironment`, render PNGs in a window that is never shown, walk JSON steps, list Tab order, and check:
  1. Every interactive control has a non-empty accessible name (`unnamed-control`).
  2. Interactive targets meet minimum edge sizes: 24 pt on Mac, 44 pt on Phone (`small-target`).
  3. Text contrast reaches at least 4.5:1 measured from rendered sRGB pixels (`low-contrast`).
  4. Nothing is cut off or outside the window bounds (`outside-window`, `clipped`).
  5. No text is shortened without a full form (`shortened-text`).
- **iPhone script (`apps/apple/check/iphone-check.sh`):** boots a dedicated simulator (`factory-check-iphone`), runs an XCUITest target linked with `FactoryCheckDriver` (`--steps`, `--audit`, `--out`), writes pictures, `.a11y.txt`, `report.json`, and `report.md`, shuts the simulator down on exit, and exits with `1` on any finding.
- **Step files:** identical JSON action words across Mac and iPhone (`press`, `type`, `choose`, `expect`, `pressKey`, `tabTo`, `switchTheme`, `setTextSize`, `scroll`, `wait`, `check`).

## Limits

- Never requests Accessibility permissions or macOS Automation Mode; all Mac interactions stay inside the test process.
- On macOS, SwiftUI `Menu` popups cannot be opened without placing a system menu on screen; `HiddenStage` supports an explicit `onChoose` hook for those alongside native AX selection for radio groups, segmented pickers, and AppKit `NSPopUpButton`.
- When macOS Full Keyboard Access is off, AppKit's native key-view loop visits text inputs and lists; `tabOrder()` reports the exact stops AppKit visits.
