#!/usr/bin/env python3
"""Run screen checks on one disposable simulator. Every wait has an end, setup and cleanup included."""
import argparse
import contextlib
import json
import os
from pathlib import Path
import re
import signal
import subprocess
import sys
import tempfile
import time
import uuid

here = Path(__file__).resolve().parent
arguments = argparse.ArgumentParser(description=__doc__)
arguments.add_argument("screens", nargs="?", choices=("demo", "app"), default="demo",
                       help="the demo, which proves that the checks find what is planted, or the real screens of the app")
arguments.add_argument("--verify", metavar="LOG", help="only read whether all checks passed in what xcodebuild wrote about a run")
part = arguments.add_mutually_exclusive_group()
part.add_argument("--only", nargs="+", metavar="SCREEN", help="the run had only the checks of these screens")
part.add_argument("--without", nargs="+", metavar="SCREEN", help="the run had the checks of all but these screens")
arguments = arguments.parse_args()
if arguments.screens == "app":
    # The app takes longer to build than the demo.
    folder, project, scheme, bundle_name, suite, limit = here.parent, "Factory", "FactoryPhone", "PhoneUITests", "PhoneScreenChecks", 900
    expected = {f"test{name}" for name in ("Queue", "Board", "Item", "Request", "Decision", "Connection", "SignIn", "Start", "Approval", "Code", "Projects", "SituationsLight", "SituationsDark")}
else:
    folder, project, scheme, bundle_name, suite, limit = here / "DemoPhone", "DemoPhone", "DemoPhone", "DemoPhoneUITests", "DemoPhoneUITests", 300
    expected = {"testCleanScreenAcrossThemesTextSizesAndWalk", "testEachPlantedFaultAlone", "testAllFiveFaultsTogether",
                "testAuditThatDoesNotEndIsNamed"}
named = {f"test{name}" for name in arguments.only or arguments.without or ()}
if named - expected:
    sys.exit(f"No such checks: {sorted(named - expected)}")
expected = named if arguments.only else expected - named
timeout = int(os.getenv("FACTORY_CHECK_TIMEOUT", limit))
deadline = time.monotonic() + timeout
name = f"factory-check-iphone-{uuid.uuid4()}"
signals = (signal.SIGINT, signal.SIGTERM, signal.SIGHUP)
interrupted = False


def interrupt(signum, frame):
    global interrupted
    interrupted = True


def run(*args, cleanup=False):
    """Run one tool until the deadline; cleanup has a limit of its own and is not interrupted."""
    end = time.monotonic() + min(timeout, 60) if cleanup else deadline
    # A process group of its own, so that the tool's children stop with it.
    with tempfile.TemporaryFile() as output:
        child = subprocess.Popen(args, stdout=output, start_new_session=True)
        problem = None
        while not problem and child.poll() is None:
            if interrupted and not cleanup:
                problem = "Interrupted"
            elif time.monotonic() >= end:
                problem = "Timed out"
            time.sleep(0.05)
        if problem:
            with contextlib.suppress(OSError):  # It may have ended just now.
                os.killpg(child.pid, signal.SIGKILL)
            child.wait(timeout=5)
        elif child.returncode:
            problem = f"Exit {child.returncode}"
        output.seek(0)
        text = output.read().decode(errors="replace")
        if problem:
            print(text, file=sys.stderr)
            raise RuntimeError(f"{problem}: {' '.join(map(str, args))}")
        return text.strip()


def ours():
    groups = json.loads(run("xcrun", "simctl", "list", "devices", "-j", cleanup=True))["devices"]
    return [d["udid"] for group in groups.values() for d in group if d["name"] == name]


def remove(udid):
    """Delete the simulator. Only the list of devices tells whether that worked."""
    found = [udid] if udid else []
    try:
        # A create that was stopped can still register its device a moment later.
        end = time.monotonic() + min(timeout, 10)
        while not found and time.monotonic() < end:
            found = ours()
            time.sleep(0.5)
        for device in found:
            for step in ("shutdown", "delete"):
                try:
                    run("xcrun", "simctl", step, device, cleanup=True)
                except RuntimeError as error:
                    print(error, file=sys.stderr)
        left = ours()
    except Exception as error:
        raise RuntimeError(f"Simulator may be left behind: {name} {found}: {error}") from error
    if left:
        raise RuntimeError(f"Simulator left behind: {name} {left}")


def verify(log):
    """Each expected test began and ended once in xcodebuild's own lines, and passed. Its exit code comes before this."""
    # Asking for the result bundle instead took more than two minutes on a busy CI machine.
    banners = re.findall(r"^\*\* TEST .*\*\*$", log, re.MULTILINE)
    if banners not in (["** TEST EXECUTE SUCCEEDED **"], ["** TEST SUCCEEDED **"]):
        raise RuntimeError(f"The output must say once that the tests succeeded. Is it cut off? It says {banners}")
    line = rf"^Test Case '-\[{bundle_name}\.(\w+) (\w+)\]' (?:(started)|(passed|failed|skipped) \(\d+\.\d+ seconds\))\.$"
    lines = [(name if found == suite else f"{found}.{name}", end) for found, name, _, end in re.findall(line, log, re.MULTILINE)]
    starts = [name for name, end in lines if not end]
    ends = [(name, end) for name, end in lines if end]
    names = [name for name, _ in ends]
    problems = {
        "Missing tests": expected - set(names),
        "Not passed": {f"{name} {end}" for name, end in ends if end != "passed"},
        "Ended more than once": {name for name in names if names.count(name) > 1},
        "Unexpected tests": set(names) - expected,
        "Not one start for each end": {name for name in starts + names if starts.count(name) != names.count(name)},
    }
    if any(problems.values()):
        raise RuntimeError("; ".join(f"{problem}: {sorted(tests)}" for problem, tests in problems.items() if tests))
    print(f"Passed {len(names)} tests with zero skips")


def main():
    if arguments.verify:
        return verify(Path(arguments.verify).read_text(errors="replace"))
    build = Path(os.getenv("FACTORY_CHECK_DERIVED_DATA", folder / "DerivedData"))
    action = "test-without-building" if os.getenv("FACTORY_CHECK_NO_BUILD") == "1" else "test"
    bundle = build / f"{name}.xcresult"
    phone = os.getenv("FACTORY_CHECK_SIM_TYPE")
    if not phone:
        types = json.loads(run("xcrun", "simctl", "list", "devicetypes", "-j"))["devicetypes"]
        phones = [d for d in types if d.get("productFamily") == "iPhone"]
        pro = [d for d in phones if "Pro" in d["name"] and "Max" not in d["name"]]
        phone = (pro or phones)[-1]["identifier"]

    udid = ""
    try:
        udid = run("xcrun", "simctl", "create", name, phone)
        print(f"Created {name} ({udid}), results in {bundle}", flush=True)
        run("xcrun", "simctl", "boot", udid)
        run("xcrun", "simctl", "bootstatus", udid, "-b")
        log = run("xcodebuild", action, "-project", folder / f"{project}.xcodeproj", "-scheme", scheme, "-jobs", "4",
                  "-destination", f"platform=iOS Simulator,id={udid}", "-derivedDataPath", build,
                  "-resultBundlePath", bundle, "-parallel-testing-enabled", "NO",
                  "-test-timeouts-enabled", "YES", "-maximum-test-execution-time-allowance", "300",
                  f"-only-testing:{bundle_name}/{suite}", "CODE_SIGNING_ALLOWED=NO")
        verify(log)
    finally:
        remove(udid)


for sig in signals:
    signal.signal(sig, interrupt)
try:
    main()
    if interrupted:
        raise RuntimeError("Interrupted")
except Exception as error:
    # A failed cleanup must not hide what failed before it.
    while error:
        print(f"{type(error).__name__}: {error}", file=sys.stderr)
        error = error.__cause__ or error.__context__
    sys.exit(1)
