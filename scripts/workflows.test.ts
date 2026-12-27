import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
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
