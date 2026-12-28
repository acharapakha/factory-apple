import assert from "node:assert/strict";
import { execFileSync } from "node:child_process";
import { chmodSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { test } from "node:test";

// Why: a stalled simulator needs its own limit, so the job can still report which check began last.
for (const job of ["ui-tests", "behavior-tests"])
  test(`the steps on the simulator time out before the job ${job}`, () => {
    const ios = readFileSync(new URL("../.github/workflows/ios.yml", import.meta.url), "utf8");
    const block = ios.split(`\n  ${job}:`)[1]?.split(/\n {2}\w/)[0] ?? "";
    const [limit = 0, ...steps] = [...block.matchAll(/timeout-minutes: (\d+)/g)].map(([, minutes]) => Number(minutes));
    assert.ok(steps.length >= 2);
    assert.ok(steps.reduce((sum, minutes) => sum + minutes) < limit);
  });

// Why: what is kept for a failure must not hold a red job up or stand in front of the first error, and a green job needs none.
test("collecting what a failed test left has its own limit and decides nothing", () => {
  const ios = readFileSync(new URL("../.github/workflows/ios.yml", import.meta.url), "utf8");
  const steps = (ios.split("\n  ui-tests:")[1]?.split(/\n {2}\w/)[0] ?? "").split(/\n {6}- /);
  const collecting = steps.filter((step) => /machine\.txt/.test(step));
  assert.equal(collecting.length, 2);
  for (const step of collecting) {
    assert.match(step, /\bif: failure\(\)/);
    assert.match(step, /\n {8}continue-on-error: true/);
    assert.match(step, /\n {8}timeout-minutes: \d/);
  }
  assert.match(collecting[1] ?? "", /\n {12}result\.xcresult\n/);
});

// Why: a step that may fail leaves its job green, whatever its exit code says.
test("neither the tests on the phone nor the reading of their results may fail in silence", () => {
  const ios = readFileSync(new URL("../.github/workflows/ios.yml", import.meta.url), "utf8");
  const [head = "", ...steps] = (ios.split("\n  ui-tests:")[1]?.split(/\n {2}\w/)[0] ?? "").split(/\n {6}- /);
  const deciding = steps.filter((step) => /xcodebuild test-without-building|--verify/.test(step));
  assert.equal(deciding.length, 2);
  for (const part of [head, ...deciding]) assert.doesNotMatch(part, /continue-on-error/);
});

// Why: a commit in the queue can hold more than its last change, and what is left out there reaches main untested.
test("the queue and main start what changed since the commit they name, and everything if they can't read it", (t) => {
  const ci = readFileSync(new URL("../.github/workflows/ci.yml", import.meta.url), "utf8");
  const script = ci
    .split("- id: select")[1]
    ?.split("run: |\n")[1]
    ?.split(/\n {0,8}\S/)[0]
    ?.replace(/^ {10}/gm, "");
  assert.ok(script);
  // A pull request's event has a "before" too: its own last commit.
  assert.match(ci, /BASE: \$\{\{ github\.event\.merge_group\.base_sha \|\| github\.event_name == 'push' && github\.event\.before \|\| 'HEAD\^1' \}\}/);
  const root = mkdtempSync(join(tmpdir(), "queue-"));
  t.after(() => rmSync(root, { recursive: true }));
  const temp = join(root, ".git");
  const run = (program: string, args: string[], env = {}) =>
    execFileSync(program, args, { cwd: root, encoding: "utf8", env: { ...process.env, ...env }, stdio: "pipe" }).trim();
  const git = (...args: string[]) =>
    run("git", ["-c", "user.name=a", "-c", "user.email=a@example.invalid", "-c", "core.hooksPath=/dev/null", ...args]);
  const commit = (path: string, text: string) => {
    mkdirSync(dirname(join(root, path)), { recursive: true });
    writeFileSync(join(root, path), text);
    chmodSync(join(root, path), 0o755);
    git("add", "-A");
    git("commit", "-qm", path);
    return git("rev-parse", "HEAD");
  };
  git("init", "-q");
  git("remote", "add", "origin", root);
  const whole = commit("Mac/App.swift", "");
  commit("FactoryKit/Shared.swift", "");
  const base = commit("scripts/already-tested.py", '#!/bin/sh\necho "asked: $*"\n');
  commit("Phone/App.swift", "");
  commit("README.md", "");
  const chosen = (EVENT: string, BASE: string) => {
    rmSync(join(temp, "changed"), { force: true });
    return run("bash", ["-e", "-c", script], { EVENT, BASE, RUNNER_TEMP: temp, GITHUB_OUTPUT: join(temp, "output") });
  };
  const last = git("rev-parse", "HEAD^1");
  for (const event of ["merge_group", "push"]) {
    assert.equal(chosen(event, base), "mac=false\nasked: ios");
    assert.equal(chosen(event, last), "mac=false\nios=false");
    assert.equal(chosen(event, whole), "asked: mac ios");
    // Then no older proof counts either.
    assert.match(chosen(event, "0".repeat(40)), /^::notice::.*\nmac=true\nios=true$/);
  }
  assert.equal(chosen("pull_request", base), "mac=false\nios=true");
  assert.equal(chosen("schedule", ""), "mac=true\nios=true");
});
