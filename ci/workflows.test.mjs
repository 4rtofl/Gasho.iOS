// SPDX-FileCopyrightText: 2026 4rtofl
//
// SPDX-License-Identifier: MPL-2.0

// Tests of what the workflow says (.github/workflows/ci.yml), read as text: when TestFlight is uploaded to, what a pull
// request that changes nothing the app is made of leaves out (ci/light.mjs), and that the simulator's steps end within
// their limits. They do not run a workflow.
//
//   node --test ci/workflows.test.mjs

import assert from "node:assert/strict";
import fs from "node:fs";
import path from "node:path";
import { test } from "node:test";

const root = path.join(import.meta.dirname, "..");
const read = (file) => fs.readFileSync(path.join(root, file), "utf8");

/** The lines of the job `name` of a workflow: from its key, two spaces in, to the next job's. */
function job(text, name) {
  const lines = text.split("\n");
  const start = lines.indexOf(`  ${name}:`);
  assert.notEqual(start, -1, `no job ${name}`);
  const rest = lines.slice(start + 1);
  const end = rest.findIndex((line) => /^ {2}[\w-]+:/.test(line));
  return rest.slice(0, end === -1 ? rest.length : end).join("\n");
}

/** The `if:` of a job, on one line. */
function condition(body) {
  const m = /^ {4}if: (>-\n(?: {6}.*\n)+|.*\n)/m.exec(body);
  assert.ok(m, "the job has no if");
  return m[1].replace(/\s+/g, " ");
}

/** The steps of a job, each as its own lines, without the comments. */
function steps(body) {
  const [, list] = body.replace(/^ *#.*\n/gm, "").split(/^ {4}steps:\n/m);
  return list.split(/^(?= {6}- )/m);
}

/** The value of a key of a job (4 spaces in) or of a step (8, or after its dash). */
const key = (text, name) => new RegExp(`^(?: {4}| {6}- | {8})${name}: (.*)$`, "m").exec(text)?.[1];

/** The keys of a job itself, without its steps. */
const head = (body) => body.split(/^ {4}steps:$/m)[0];

/** What a step is known by. */
const label = (step) => key(step, "name") ?? key(step, "run") ?? key(step, "uses");

const ci = read(".github/workflows/ci.yml");
const web = job(ci, "web");
const ios = job(ci, "ios");
const judging = steps(web).find((step) => key(step, "id") === "light") ?? "";
/** How a step or a runner asks for the judgement: an empty one leaves everything to run. */
const NOT_LIGHT = { web: "steps.light.outputs.light != 'true'", ios: "needs.web.outputs.light != 'true'" };
const unguarded = (body, guard) => steps(body).filter((step) => !key(step, "if")?.includes(guard));

// 完了の条件 1・2
test("a push to main does not upload to TestFlight", () => {
  const when = condition(job(ci, "testflight"));
  assert.match(when, /github\.event_name == 'workflow_dispatch'/);
  assert.doesNotMatch(when, /push|refs\/heads\/main/);
});

// 完了の条件 4：判定は、必須のチェックの web の中の手順。落ちても出力が空になるだけで、job ごと落ちれば web が落ちる
test("a judgement that fails leaves out nothing", () => {
  assert.equal(key(judging, "continue-on-error"), "true");
  // main's copy, not the pull request's; without one (bash -e), the step fails.
  assert.match(judging, /git show HEAD\^1:ci\/light\.mjs > "\$RUNNER_TEMP\/light\.mjs"\n +node "\$RUNNER_TEMP\/light\.mjs"/);
  assert.match(judging, /HEAD_SHA: \$\{\{ github\.event\.pull_request\.head\.sha \}\}/);
  assert.match(steps(web)[0], /uses: actions\/checkout@[^]*fetch-depth: 2/);
  assert.match(web, /^ {4}outputs:\n {6}light: \$\{\{ steps\.light\.outputs\.light \}\}$/m);

  // No job before the required ones, whose failure would skip them: a skipped check counts as passed.
  assert.equal(key(head(web), "needs"), undefined);
  assert.equal(key(head(web), "if"), undefined);
  assert.equal(key(head(web), "continue-on-error"), undefined);
  assert.equal(key(head(ios), "needs"), "web");
  assert.equal(key(head(ios), "continue-on-error"), undefined);

  // Nothing heavy waits for "light" to be false by name: only for it not to be true.
  for (const line of ci.split("\n").filter((one) => /outputs\.light\b/.test(one) && !/^ *(#|light:)/.test(one))) {
    assert.match(line, /outputs\.light [!=]= 'true'/);
  }
});

// 完了の条件 5
test("only a pull request to main is judged: a push and a run by hand leave out nothing", () => {
  assert.equal(key(judging, "if"), "github.event_name == 'pull_request' && github.base_ref == 'main'");
  assert.equal(ci.match(/light=true/g), null, "only ci/light.mjs says so");
});

// 完了の条件 6：job は飛ばさず、手順だけを省く。飛ばした job の名前の式は計算されず、必須のチェックが付かない
test("the required checks keep their names and their jobs", () => {
  assert.equal(key(head(job(ci, "fmt")), "name"), "${{ github.event_name == 'workflow_dispatch' && 'fmt (by hand)' || 'fmt' }}");
  assert.equal(key(head(web), "name"), "web");
  assert.equal(key(head(ios), "name"), "${{ inputs.skip_ios && 'ios (skipped)' || 'ios' }}");
  assert.equal(condition(ios).trim(), "${{ !inputs.skip_ios }}");
  assert.doesNotMatch(ci, /^ *paths(-ignore)?:/m);
});

// 完了の条件 7
test("a light pull request takes no Mac, and waits for no page that is not built", () => {
  assert.equal(key(head(ios), "runs-on"), "${{ needs.web.outputs.light == 'true' && 'ubuntu-latest' || 'macos-26-intel' }}");
  const [note, ...others] = unguarded(ios, NOT_LIGHT.ios);
  assert.deepEqual(others, []);
  assert.equal(key(note, "if"), "needs.web.outputs.light == 'true'");
  assert.match(key(note, "run"), /^echo /);
  assert.equal(key(head(web), "runs-on"), "ubuntu-latest");
  assert.equal(key(head(job(ci, "fmt")), "runs-on"), "ubuntu-latest");
});

// A guard that another condition could get around (`||`) is none.
test("each guard holds whatever else the step asks for", () => {
  for (const [name, guard] of Object.entries(NOT_LIGHT)) {
    for (const step of steps(job(ci, name))) {
      const when = key(step, "if");
      if (when?.includes(guard)) assert.doesNotMatch(when, /\|\|/, label(step));
    }
  }
});

// 完了の条件 8
test("a light pull request still has its licenses checked and the light tests run", () => {
  const fmt = job(ci, "fmt");
  assert.doesNotMatch(fmt, /outputs\.light/);
  assert.deepEqual(steps(fmt).filter((step) => key(step, "if")), []);
  const runs = steps(fmt).map((step) => key(step, "run")).filter(Boolean);
  for (const run of [
    "pipx run reuse==6.3.0 lint",
    "python3 -B -I ci/test_check_events.py",
    "node --test ci/workflows.test.mjs",
    "node --test ci/light.test.mjs",
    "ci/redact-copy.sh",
  ]) {
    assert.ok(runs.includes(run), run);
  }
  assert.ok(runs.some((run) => run.startsWith("ci/gpui-on-main.sh ")));
  const left = unguarded(web, NOT_LIGHT.web).filter((step) => step !== judging);
  assert.deepEqual(left.map((step) => key(step, "run") ?? key(step, "uses").split("@")[0]), [
    "actions/checkout",
    "actions/setup-node",
    "node --test web/host.test.mjs",
  ]);
});

// 4rtofl/Gasho.iOS#47：クラッシュの報告は、10 分より遅れて書かれることがある
test("the waits for the crash reports are long, and end before the steps are cut off", () => {
  /** What a script's line `name=<seconds>` or `name="${NAME:-<seconds>}"` says. */
  const seconds = (script, name) => Number(new RegExp(`^${name}=(?:"\\$\\{\\w+:-)?(\\d+)`, "m").exec(script)?.[1]);
  const limit = (script) => 60 * Number(key(steps(ios).find((step) => key(step, "run")?.startsWith(script)), "timeout-minutes"));
  const smoke = read("ci/sim-smoke.sh");
  const until = seconds(smoke, "reports_until");
  // A minute for what comes after: the copies and the checks.
  assert.ok(until <= limit("ci/sim-smoke.sh") - 60, `${until}`);
  // More than 10 minutes are left even when the module and the first screen took all they may.
  const left = until - seconds(smoke, "running_timeout") - seconds(smoke, "ready_timeout");
  assert.ok(left > 600, `${left}`);
  assert.ok(seconds(read("ci/sim-test.sh"), "reports_until") <= limit("ci/sim-test.sh") - 120);
  const both = limit("ci/sim-smoke.sh") + limit("ci/sim-test.sh");
  assert.ok(both < 60 * Number(key(head(ios), "timeout-minutes")), "the job's own limit is not reached");
});
