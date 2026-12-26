#if os(macOS)
import FactoryCheck
import FactoryCheckCore
import FactoryCheckDemo
import Foundation

@main
@MainActor
struct FactoryCheckDemoCLI {
  static func main() {
    let args = Array(CommandLine.arguments.dropFirst())
    var outPath = "/tmp/factory-check-demo-out"
    var faultsRaw = ""
    var stepsPath: String?
    var platform: PlatformTarget = .mac
    var runMatrix = true

    var idx = 0
    while idx < args.count {
      switch args[idx] {
      case "--out":
        if idx + 1 < args.count { outPath = args[idx + 1]; idx += 1 }
      case "--faults":
        if idx + 1 < args.count { faultsRaw = args[idx + 1]; idx += 1 }
      case "--steps":
        if idx + 1 < args.count { stepsPath = args[idx + 1]; idx += 1 }
      case "--platform":
        if idx + 1 < args.count, let p = PlatformTarget(rawValue: args[idx + 1]) {
          platform = p
          idx += 1
        }
      case "--no-matrix":
        runMatrix = false
      case "--help", "-h":
        printUsage()
        exit(0)
      default:
        break
      }
      idx += 1
    }

    let faults = DemoFault.parseList(faultsRaw)
    let outURL = URL(fileURLWithPath: outPath)

    do {
      let plan: CheckPlan?
      if let stepsPath {
        plan = try CheckPlan.load(from: URL(fileURLWithPath: stepsPath))
      } else {
        plan = nil
      }

      let variants = runMatrix ? CheckVariant.matrix() : []
      let report = try MacCheckRunner.run(
        variants: variants,
        plan: plan,
        platform: platform,
        outputDirectory: outURL
      ) { env in
        CheckDemoScreen(
          theme: env.theme,
          textSize: env.textSize,
          faults: faults,
          minimumTargetHeight: env.platform == .phone ? 44 : 28
        )
      }

      print(ReportWriter.renderMarkdown(report))
      print("Output written to: \(outURL.path)")
      exit(report.passed ? 0 : 1)
    } catch {
      fputs("factory-check-demo error: \(error.localizedDescription)\n", stderr)
      exit(1)
    }
  }

  private static func printUsage() {
    print(
      """
      Usage: factory-check-demo [--out <folder>] [--faults <csv|all>] [--steps <steps.json>] [--platform mac|phone] [--no-matrix]
      Fault names: \(DemoFault.allCases.map(\.rawValue).joined(separator: ", "))
      """
    )
  }
}
#else
@main
struct FactoryCheckDemoCLIStub {
  static func main() {}
}
#endif
