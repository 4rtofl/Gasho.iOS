// SPDX-FileCopyrightText: 2026 4rtofl
//
// SPDX-License-Identifier: MPL-2.0

// Tests of what the workflows say (.github/workflows/ci.yml and release.yml), read as text: when TestFlight is uploaded
// to, and what a run by hand may choose. They do not run a workflow.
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

/** The lines of a top-level key of a workflow. */
function top(text, key) {
  const lines = text.split("\n");
  const start = lines.indexOf(`${key}:`);
  assert.notEqual(start, -1, `no ${key}`);
  const rest = lines.slice(start + 1);
  const end = rest.findIndex((line) => /^[\w-]+:/.test(line));
  return rest.slice(0, end === -1 ? rest.length : end).join("\n");
}

/** The `if:` of a job, on one line. */
function condition(body) {
  const m = /^ {4}if: (>-\n(?: {6}.*\n)+|.*\n)/m.exec(body);
  assert.ok(m, "the job has no if");
  return m[1].replace(/\s+/g, " ");
}

const ci = read(".github/workflows/ci.yml");
const release = read(".github/workflows/release.yml");

// 完了の条件 5
test("the upload to TestFlight needs the checks before it, and does not run when one failed", () => {
  const testflight = job(ci, "testflight");
  assert.match(testflight, /^ {4}needs: \[web, ios\]$/m);
  const when = condition(testflight);
  assert.match(when, /needs\.web\.result == 'success'/);
  assert.match(when, /needs\.ios\.result == 'success'/);
  assert.doesNotMatch(when, /always\(\)/);
});

test("release.yml uploads through ci.yml's jobs, and tags only after the upload", () => {
  const build = job(release, "build");
  assert.match(build, /^ {4}uses: \.\/\.github\/workflows\/ci\.yml$/m);
  assert.match(build, /^ {4}needs: plan$/m);
  const tag = job(release, "tag");
  assert.match(tag, /^ {4}needs: \[plan, build\]$/m);
  const when = condition(tag);
  assert.match(when, /needs\.build\.outputs\.uploaded == 'true'/);
  assert.doesNotMatch(when, /always\(\)|cancelled\(\)|failure\(\)/);
});

test("release.yml builds nothing when the plan says there is nothing to upload", () => {
  assert.match(condition(job(release, "build")), /needs\.plan\.outputs\.upload == 'true'/);
});

test("a release without the Apple secrets fails instead of passing without an upload", () => {
  assert.match(job(ci, "testflight"), /inputs\.release/);
});

// 完了の条件 6
test("the app is archived with the version of the Gasho.GPUI it has, and a build number of release-plan.mjs", () => {
  const testflight = job(ci, "testflight");
  assert.match(testflight, /node ci\/release-plan\.mjs build-number/);
  assert.match(testflight, /ci\/testflight\.sh "\$BUILD" "\$VERSION"/);
  assert.match(testflight, /VERSION: \$\{\{ needs\.web\.outputs\.version \}\}/);
  const script = read("ci/testflight.sh");
  assert.match(script, /MARKETING_VERSION="\$version"/);
  assert.match(script, /CURRENT_PROJECT_VERSION="\$build_number"/);
});

// 完了の条件 7
test("release.yml tags the commit of Gasho.iOS with the name release-plan.mjs gives, and pushes the tag alone", () => {
  const tag = job(release, "tag");
  assert.match(tag, /node ci\/release-plan\.mjs tag/);
  assert.match(tag, /git push origin "refs\/tags\/\$tag"/);
  assert.match(tag, /contents: write/);
});

// 完了の条件 8
test("only one run of release.yml goes at a time, and none is cut off", () => {
  const concurrency = top(release, "concurrency");
  assert.match(concurrency, /group: .*'release'/);
  assert.match(concurrency, /cancel-in-progress: \$\{\{ github\.event_name == 'pull_request' \}\}/);
});

test("release.yml is started by workflow_dispatch, and tried without an upload by a pull request", () => {
  const on = top(release, "on");
  assert.match(on, /^ {2}workflow_dispatch:$/m);
  assert.match(on, /^ {2}pull_request:$/m);
  assert.doesNotMatch(on, /^ {2}(push|schedule):/m);
  // A pull request never gets past the plan.
  assert.match(condition(job(release, "build")), /github\.event_name == 'workflow_dispatch'/);
});

// 完了の条件 9
test("a push to main does not upload to TestFlight", () => {
  const when = condition(job(ci, "testflight"));
  assert.match(when, /github\.event_name == 'workflow_dispatch'/);
  assert.doesNotMatch(when, /push|refs\/heads\/main/);
});

// 4rtofl/Gasho.iOS#34
test("sync runs twice daily and by hand, opening a PR only for the pin", () => {
  const sync = read(".github/workflows/sync-gpui.yml");
  assert.match(sync, /cron: "17 0,12 \* \* \*"/);
  assert.match(sync, /workflow_dispatch:/);
  assert.match(sync, /peter-evans\/create-pull-request@/);
  assert.match(sync, /add-paths: gasho-gpui\.commit/);
  assert.match(sync, /--exclude-drafts/);
});

test("sync skips identical commits and reuses a single PR branch", async () => {
  const { updatePin } = await import("./sync-gpui.mjs");
  const pin = "a".repeat(40);
  const next = "b".repeat(40);
  assert.equal(updatePin(pin, pin), false);
  assert.equal(updatePin(pin, next), true);
  assert.throws(() => updatePin(pin, ""));
  assert.throws(() => updatePin("bad", next));
  const sync = read(".github/workflows/sync-gpui.yml");
  assert.match(sync, /^        branch: sync\/gpui-canary$/m);
  assert.match(sync, /if: steps\.pin\.outputs\.changed == 'true'/);
});

test("ordinary CI uses the pin and release builds keep their explicit tag", () => {
  assert.match(read("gasho-gpui.commit"), /^[0-9a-f]{40}\n$/);
  const web = job(ci, "web");
  assert.match(web, /GPUI: \$\{\{ inputs\.gpui \}\}/);
  assert.match(web, /if \[ -z "\$GPUI" \] && \[ "\$EVENT" != workflow_dispatch \]/);
  assert.match(web, /GPUI=\$\(cat gasho-gpui\.commit\)/);
  assert.match(web, /ci\/fetch-gpui\.sh "\$GPUI"/);
  assert.match(read(".github/workflows/release.yml"), /gpui: \$\{\{ needs\.plan\.outputs\.gpui \}\}/);
});

// 完了の条件 11
test("a run of ci.yml by hand may name a tag or a commit of Gasho.GPUI, and uploads the branch", () => {
  const on = top(ci, "on");
  const dispatch = /^ {2}workflow_dispatch:\n((?: {4}.*\n| *\n)+)/m.exec(on);
  assert.ok(dispatch, "no workflow_dispatch");
  assert.match(dispatch[1], /^ {6}gpui:$/m);
  assert.match(dispatch[1], /^ {6}skip_ios:$/m);
});

// 完了の条件 14
test("the jobs of a release are named after the release of Gasho.GPUI and the commit of Gasho.iOS", () => {
  assert.match(job(release, "build"), /^ {4}name: \$\{\{ needs\.plan\.outputs\.name \}\}$/m);
  assert.match(job(release, "tag"), /^ {4}name: \$\{\{ needs\.plan\.outputs\.name \}\} \/ tag$/m);
});

// 完了の条件 15
test("a run by hand can try a pair again that failed three times", () => {
  assert.match(top(release, "on"), /^ {6}retry:$/m);
  assert.match(job(release, "plan"), /RETRY: \$\{\{ inputs\.retry \}\}/);
  assert.match(job(release, "plan"), /actions: read/);
});

// 完了の条件 12
test("CONTRIBUTING.md explains the new way", () => {
  const text = read("CONTRIBUTING.md");
  assert.match(text, /release\.yml/);
  assert.match(text, /ios-v/);
  assert.match(text, /-f gpui=/);
  assert.doesNotMatch(text, /gasho-gpui\.commit` に 40 桁|main に入るたびに（main への push のたびに）/);
});
