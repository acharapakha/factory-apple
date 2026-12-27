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
