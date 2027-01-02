"""Black-box runner tests. Both Xcode commands are stand-ins."""
import os
from pathlib import Path
import subprocess
import tempfile
import unittest

RUNNER = Path(__file__).resolve().with_name("iphone-check.py")
TOOLS = r'''#!/bin/bash
set -eu
step=$2
if [[ $1 == test ]]; then step=build; fi
if [[ $step == create && $fault == create ]]; then (sleep 1; echo "$3" > device) & fi
echo "$step" >> calls
if [[ $step == create ]]; then echo "$3" > device; fi
if [[ $fault == "$step" ]]; then exec sleep 60; fi
case "$step" in
  create) echo our-device ;;
  boot|bootstatus|shutdown|delete)
    [[ $3 == our-device ]] || exit 2
    if [[ $step == delete ]]; then
      [[ $fault != rejected ]] || exit 3
      if [[ $fault != retained ]]; then : > device; fi
    fi ;;
  list)
    printf '{"devices":{"runtime":[{"name":"other","udid":"other"}'
    if [[ -s device ]]; then printf ',{"name":"%s","udid":"our-device"}' "$(cat device)"; fi
    echo ']}}' ;;
  build)
    [[ $fault != signal ]] || kill -TERM "$PPID"
    suite=DemoPhoneUITests names="testEachPlantedFaultAlone testCleanScreenAcrossThemesTextSizesAndWalk testAuditThatDoesNotEndIsNamed testAllFiveFaultsTogether"
    if [[ $fault == app ]]; then suite=PhoneScreenChecks names=$app; fi
    for name in $names; do
      end=passed
      if [[ $name == testAllFiveFaultsTogether ]]; then
        [[ $fault != missing ]] || continue
        if [[ $fault == failed || $fault == skipped ]]; then end=$fault; fi
      fi
      test="Test Case '-[${suite/ScreenChecks/UITests}.$suite $name]'"
      echo "$test started."
      echo "$test $end (1.234 seconds)."
    done
    echo "** TEST SUCCEEDED **" ;;
  *) exit 4 ;;
esac
'''

APP = [f"test{name}" for name in ("Queue", "Board", "Item", "Request", "Decision", "Connection", "SignIn", "Start", "Approval", "Code", "Projects", "SituationsLight", "SituationsDark")]
SUCCESS = "** TEST EXECUTE SUCCEEDED **"


def line(name, end="passed", suite="PhoneScreenChecks"):
    return f"Test Case '-[PhoneUITests.{suite} {name}]' {end}{'' if end == 'started' else ' (12.345 seconds)'}."


def ran(*names):
    return [line(name, end) for name in names for end in ("started", "passed")]


class RunnerTests(unittest.TestCase):
    def check_run(self, fault="", passes=False, arguments=()):
        with tempfile.TemporaryDirectory() as folder:
            for tool in ("xcrun", "xcodebuild"):
                path = Path(folder, tool)
                path.write_text(TOOLS)
                path.chmod(0o700)
            result = subprocess.run([RUNNER, *arguments], cwd=folder, timeout=30, capture_output=True, text=True,
                                    env=dict(os.environ, PATH=folder + ":" + os.environ["PATH"],
                                             FACTORY_CHECK_TIMEOUT="4", FACTORY_CHECK_SIM_TYPE="phone",
                                             FACTORY_CHECK_NO_BUILD="0", fault=fault, app=" ".join(APP)))
            self.assertEqual(result.returncode == 0, passes or not fault, result)
            calls = Path(folder, "calls").read_text().splitlines()
            self.assertIn("delete", calls)
            if fault not in ("delete", "retained", "rejected"):
                self.assertEqual(Path(folder, "device").read_text(), "")
            return result.stderr

    def test_deadlines_and_interruption(self):
        for fault in ("create", "bootstatus", "build", "delete", "signal"):
            with self.subTest(fault=fault):
                self.assertIn("Interrupted" if fault == "signal" else "Timed out", self.check_run(fault))

    def test_reports_leftover_device(self):
        for fault in ("rejected", "retained"):
            with self.subTest(fault=fault):
                self.assertIn("our-device", self.check_run(fault))

    def test_results(self):
        self.check_run()
        # A shutdown that hangs costs time only: the simulator is deleted all the same.
        self.assertIn("Timed out", self.check_run("shutdown", passes=True))
        for fault, message in (("missing", "Missing tests"), ("skipped", "skipped"), ("failed", "failed")):
            with self.subTest(fault=fault):
                self.assertIn(message, self.check_run(fault))

    def test_the_app(self):
        self.check_run("app", passes=True, arguments=["app"])

    def read(self, lines, *arguments):
        """What is wrong with the output of a run that is over, or nothing."""
        with tempfile.TemporaryDirectory() as folder:
            log = Path(folder, "log")
            log.write_text("".join(f"{line}\n" for line in lines))
            result = subprocess.run([RUNNER, "app", "--verify", log, *arguments], capture_output=True, text=True, timeout=30)
            self.assertEqual(result.returncode == 0, not result.stderr, result)
            return result.stderr

    def test_output_of_another_run(self):
        good = [*ran(*APP), SUCCESS]
        self.assertEqual(self.read(good), "")
        without = [text for text in good if text != line("testCode")]
        for case, lines, message in (
            ("missing", without, "Missing tests: ['testCode']"),
            ("skipped", [*without, line("testCode", "skipped")], "Not passed: ['testCode skipped']"),
            ("failed", [*without, line("testCode", "failed")], "Not passed: ['testCode failed']"),
            ("passed on a retry", [line("testCode", "failed"), *good], "Ended more than once: ['testCode']"),
            ("passed twice", [line("testCode"), *good], "Ended more than once: ['testCode']"),
            ("unknown", [line("testNew"), *good], "Unexpected tests: ['testNew']"),
            ("another suite", [line("testCode", suite="Others"), *good], "Unexpected tests: ['Others.testCode']"),
            ("empty", [], "cut off"),
            ("cut off", good[:-1], "cut off"),
            ("failed after all", [*good, "** TEST EXECUTE FAILED **"], "FAILED"),
            ("succeeded twice", [*good, SUCCESS], "must say once"),
            ("began again and didn't end", [*good, line("testCode", "started")], "Not one start for each end: ['testCode']"),
            ("an unknown test that didn't end", [line("testNew", "started"), *good], "Not one start for each end: ['testNew']"),
            ("ended without a start", [text for text in good if text != line("testCode", "started")], "Not one start for each end"),
            ("without a test", [SUCCESS], "Missing tests"),
            ("written by the app", [*without, f"2026-01-01 App[1:2] {line('testCode')}"], "Missing tests: ['testCode']"),
            ("quoted by the app", [*without, f"{line('testCode')} said the app"], "Missing tests: ['testCode']"),
            ("an end written by the app", [*good[:-1], f"App: {SUCCESS}"], "cut off"),
        ):
            with self.subTest(case):
                self.assertIn(message, self.read(lines))

    def test_each_half_answers_for_its_own(self):
        code = [*ran("testCode"), SUCCESS]
        others = [*ran(*(name for name in APP if name != "testCode")), SUCCESS]
        self.assertEqual(self.read(code, "--only", "Code"), "")
        self.assertEqual(self.read(others, "--without", "Code"), "")
        self.assertIn("Missing tests: ['testCode']", self.read(others, "--only", "Code"))
        self.assertIn("Unexpected tests: ['testCode']", self.read(code, "--without", "Code"))

    def test_the_exit_code_of_xcodebuild_decides_in_ci(self):
        """The step of the workflow itself, with lines that all say passed."""
        workflow = RUNNER.parents[1].joinpath(".github/workflows/ios.yml").read_text()
        step = workflow.split("- name: Tap through the app\n")[1].split("        run: |\n")[1].split("        env:\n")[0]
        for code in (0, 65):
            with self.subTest(code), tempfile.TemporaryDirectory() as folder:
                tool = Path(folder, "xcodebuild")
                tool.write_text(f"#!/bin/bash\necho \"{line('testCode')}\"\necho '{SUCCESS}'\nexit {code}\n")
                tool.chmod(0o700)
                result = subprocess.run(["bash", "-e", "-c", step.replace("${{ matrix.tests }}", "")], cwd=folder, timeout=30,
                                        capture_output=True, text=True, env=dict(
                                            os.environ, PATH=folder + ":" + os.environ["PATH"], PHONE="phone", XCODE_NOTES="^note$"))
                self.assertEqual(result.returncode, code, result)
                self.assertEqual(Path(folder, "xcodebuild.log").read_text().splitlines(), [line("testCode"), SUCCESS])


if __name__ == "__main__":
    unittest.main()
