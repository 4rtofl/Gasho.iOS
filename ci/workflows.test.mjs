// SPDX-FileCopyrightText: 2026 4rtofl
//
// SPDX-License-Identifier: MPL-2.0

// Tests of what the workflow says (.github/workflows/ci.yml), read as text: when TestFlight is uploaded to. They do not
// run a workflow.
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

const ci = read(".github/workflows/ci.yml");

// 完了の条件 1・2
test("a push to main does not upload to TestFlight", () => {
  const when = condition(job(ci, "testflight"));
  assert.match(when, /github\.event_name == 'workflow_dispatch'/);
  assert.doesNotMatch(when, /push|refs\/heads\/main/);
});
