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
if [[ $1 == xcresulttool ]]; then step=$4; fi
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
    echo "Executed 1 test, with 0 failures" ;;
  tests)
    if [[ $fault == app ]]; then
      echo '{"testNodes":[{"nodeType":"Test Suite","name":"Other","children":['
      echo '{"nodeType":"Test Case","name":"needsAFactory()","result":"Skipped"}]},'
      echo '{"nodeType":"Test Suite","name":"PhoneScreenChecks","children":['
      for name in Queue Board Item Request Decision SignIn Start Approval; do
        printf '{"nodeType":"Test Case","name":"test%s()","result":"Passed"},' "$name"
      done
      echo '{"nodeType":"Test Case","name":"testCode()","result":"Passed"}]}]}'
      exit
    fi
    echo '{"testNodes":[{"nodeType":"Test Suite","name":"DemoPhoneUITests","children":['
    echo '{"nodeType":"Test Case","name":"testEachPlantedFaultAlone()","result":"Passed"}'
    if [[ $fault != missing ]]; then
      echo ',{"nodeType":"Test Case","name":"testCleanScreenAcrossThemesTextSizesAndWalk()","result":"Passed"}'
      result=Passed
      if [[ $fault == Failed || $fault == Skipped ]]; then result=$fault; fi
      printf ',{"nodeType":"Test Case","name":"testAllFiveFaultsTogether()","result":"%s"}' "$result"
    fi
    echo ']}]}' ;;
  *) exit 4 ;;
esac
'''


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
                                             FACTORY_CHECK_NO_BUILD="0", fault=fault))
            self.assertEqual(result.returncode == 0, passes or not fault, result)
            calls = Path(folder, "calls").read_text().splitlines()
            if "--verify" in arguments:
                self.assertEqual(calls, ["tests"])
                return result.stderr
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
        for fault, message in (("missing", "Missing tests"), ("Skipped", "Skipped"), ("Failed", "Failed")):
            with self.subTest(fault=fault):
                self.assertIn(message, self.check_run(fault))

    def test_app_and_result_of_another_run(self):
        self.check_run("app", passes=True, arguments=["app"])
        # What was skipped elsewhere is no matter, but the checks of the app must be there.
        self.check_run("app", passes=True, arguments=["app", "--verify", "bundle"])
        self.assertIn("Missing tests", self.check_run("missing", arguments=["app", "--verify", "bundle"]))
        # CI divides the checks between two runs. Each answers for its own.
        verify = ["app", "--verify", "bundle"]
        self.assertIn("Missing tests: ['testCode']", self.check_run("missing", arguments=[*verify, "--only", "Code"]))
        self.assertNotIn("testCode", self.check_run("missing", arguments=[*verify, "--without", "Code"]))


if __name__ == "__main__":
    unittest.main()
