// SPDX-FileCopyrightText: 2026 4rtofl
//
// SPDX-License-Identifier: MPL-2.0

// Tests of what release.yml decides (release-plan.mjs): whether to upload to TestFlight, from which release of
// Gasho.GPUI, and with which version and build number. Nothing here asks GitHub or Apple.
//
//   node --test ci/release-plan.test.mjs

import assert from "node:assert/strict";
import { test } from "node:test";

import { buildNumber, decide, embed, latestGpui, pairName, pairOf, parseUpload, uploadTag } from "./release-plan.mjs";

const IOS_A = "a".repeat(40);
const IOS_B = "b".repeat(40);
const GPUI = ["gpui-v1.141.0", "gpui-v1.141.1", "gpui-v1.142.0", "gpui-v1.142.1"];

/** What release.yml gathers, with the newest release uploaded from IOS_A unless told otherwise. */
function gathered(over = {}) {
  return {
    gpui: GPUI,
    uploads: [{ tag: "ios-v1.142.1-202612281300", commit: IOS_A, ancestor: true }],
    ios: IOS_A,
    ready: true,
    failures: [],
    retry: false,
    ...over,
  };
}

test("the newest release of Gasho.GPUI is told by its version, not by the order of the list", () => {
  assert.equal(latestGpui(["gpui-v1.99.0", "gpui-v1.142.1", "gpui-v1.100.2"]), "gpui-v1.142.1");
  assert.equal(latestGpui(["gpui-v1.9.0", "gpui-v1.10.0"]), "gpui-v1.10.0");
});

test("the tags of Gasho (Stable) and other tags are not releases of Gasho Canary", () => {
  assert.equal(latestGpui(["gpui-stable-v9.0.0", "gpui-v1.2.3", "gpui-v2.0.0-rc1", "v3.0.0"]), "gpui-v1.2.3");
  assert.equal(latestGpui(["gpui-stable-v9.0.0"]), undefined);
});

// 完了の条件 1
test("a release of Gasho.GPUI not uploaded yet is uploaded, from its tag", () => {
  const plan = decide(gathered({ uploads: [{ tag: "ios-v1.142.0-202612281200", commit: IOS_A, ancestor: true }] }));
  assert.equal(plan.upload, true);
  assert.equal(plan.gpui, "gpui-v1.142.1");
  assert.equal(plan.version, "1.142.1");
  assert.equal(plan.ios, IOS_A);
});

test("the first run, with no upload before it, uploads the newest release", () => {
  const plan = decide(gathered({ uploads: [] }));
  assert.equal(plan.upload, true);
  assert.equal(plan.gpui, "gpui-v1.142.1");
  assert.equal(plan.minBuild, 1);
});

// 完了の条件 2
test("nothing is uploaded when the newest release is uploaded already, from the same commit of Gasho.iOS", () => {
  const plan = decide(gathered());
  assert.equal(plan.upload, false);
  assert.match(plan.why, /gpui-v1\.142\.1/);
});

// 完了の条件 3
test("the same release is uploaded again when the commit of Gasho.iOS is another one", () => {
  const plan = decide(gathered({ ios: IOS_B }));
  assert.equal(plan.upload, true);
  assert.equal(plan.gpui, "gpui-v1.142.1");
  assert.equal(plan.version, "1.142.1");
  assert.equal(plan.ios, IOS_B);
});

test("nothing is uploaded from a commit of Gasho.iOS that is behind the one uploaded last", () => {
  const plan = decide(gathered({ ios: IOS_B, uploads: [{ tag: "ios-v1.142.1-202612281300", commit: IOS_A, ancestor: false }] }));
  assert.equal(plan.upload, false);
});

// 完了の条件 4
test("of several releases not uploaded yet, only the newest is uploaded", () => {
  const plan = decide(gathered({ uploads: [{ tag: "ios-v1.141.0-202612280700", commit: IOS_A, ancestor: true }] }));
  assert.equal(plan.upload, true);
  assert.equal(plan.gpui, "gpui-v1.142.1");
  assert.equal(plan.version, "1.142.1");
});

test("the upload before is the one with the largest build number, whatever the order of the tags", () => {
  const uploads = [
    { tag: "ios-v1.142.1-202612281300", commit: IOS_A, ancestor: true },
    { tag: "ios-v1.141.0-202612280700", commit: IOS_B, ancestor: true },
  ];
  assert.equal(decide(gathered({ uploads })).upload, false);
});

test("nothing is uploaded when the newest release is older than what was uploaded last", () => {
  const plan = decide(gathered({ gpui: ["gpui-v1.141.0"] }));
  assert.equal(plan.upload, false);
});

test("nothing is uploaded while Gasho.Epic points to a commit of Gasho.iOS from before release.yml", () => {
  const plan = decide(gathered({ ready: false, uploads: [] }));
  assert.equal(plan.upload, false);
});

test("without a release of Gasho.GPUI, the plan stops", () => {
  assert.throws(() => decide(gathered({ gpui: ["gpui-stable-v1.0.0"] })), /no release/);
});

// 完了の条件 6
test("the app's version is the version of the release of Gasho.GPUI it has", () => {
  const plan = decide(gathered({ ios: IOS_B }));
  assert.equal(`gpui-v${plan.version}`, plan.gpui);
});

test("the build number is larger than the one of the build before", () => {
  const plan = decide(gathered({ ios: IOS_B }));
  assert.equal(plan.minBuild, 202612281301);
  // The clock says a time before the last upload's: the build number goes up all the same.
  assert.equal(buildNumber(new Date("2026-12-28T12:00:00Z"), plan.minBuild), 202612281301);
  assert.ok(buildNumber(new Date("2026-12-29T15:30:00Z"), plan.minBuild) > 202612281300);
});

test("the build number is the minute of the upload in UTC", () => {
  assert.equal(buildNumber(new Date("2026-12-29T15:30:59Z")), 202612291530);
  assert.equal(buildNumber(new Date("2027-01-02T03:04:05Z"), 1), 202701020304);
});

// 完了の条件 7
test("the tag of an upload says the version of Gasho.GPUI and the build number, and reads back", () => {
  assert.equal(uploadTag("1.142.1", 202612291530), "ios-v1.142.1-202612291530");
  assert.deepEqual(parseUpload("ios-v1.142.1-202612291530"), { version: "1.142.1", build: 202612291530 });
  assert.equal(parseUpload("ios-v1.142.1"), undefined);
  assert.equal(parseUpload("gpui-v1.142.1"), undefined);
});

test("tags that are not of an upload are ignored", () => {
  const uploads = [
    { tag: "ios-vnext", commit: IOS_B, ancestor: true },
    { tag: "ios-v1.142.1-202612281300", commit: IOS_A, ancestor: true },
  ];
  assert.equal(decide(gathered({ uploads })).upload, false);
});

// 完了の条件 14
test("the job's name says the release of Gasho.GPUI and the commit of Gasho.iOS, and reads back", () => {
  const plan = decide(gathered({ ios: IOS_B }));
  assert.equal(plan.name, "release gpui-v1.142.1 @ bbbbbbb");
  assert.equal(pairName("gpui-v1.142.1", IOS_B), "release gpui-v1.142.1 @ bbbbbbb");
  assert.equal(pairOf("release gpui-v1.142.1 @ bbbbbbb / web"), "release gpui-v1.142.1 @ bbbbbbb");
  assert.equal(pairOf("release gpui-v1.142.1 @ bbbbbbb"), "release gpui-v1.142.1 @ bbbbbbb");
  assert.equal(pairOf("plan"), undefined);
  assert.equal(pairOf("${{ needs.plan.outputs.name }}"), undefined);
});

// 完了の条件 15
const FAILED = ["plan", "release gpui-v1.142.1 @ bbbbbbb / web", "release gpui-v1.142.1 @ bbbbbbb / ios"];

test("a pair that failed twice is tried again", () => {
  const plan = decide(gathered({ ios: IOS_B, failures: [FAILED, FAILED] }));
  assert.equal(plan.upload, true);
});

test("a pair that failed three times is not built again", () => {
  const plan = decide(gathered({ ios: IOS_B, failures: [FAILED, FAILED, FAILED] }));
  assert.equal(plan.upload, false);
  assert.match(plan.why, /3/);
});

test("the failures of another pair do not count", () => {
  const other = ["plan", "release gpui-v1.142.0 @ bbbbbbb / web"];
  const commit = ["plan", "release gpui-v1.142.1 @ aaaaaaa / ios"];
  const plan = decide(gathered({ ios: IOS_B, failures: [other, other, commit, FAILED, ["plan"]] }));
  assert.equal(plan.upload, true);
});

test("a run by hand with retry builds a pair that failed three times", () => {
  const plan = decide(gathered({ ios: IOS_B, failures: [FAILED, FAILED, FAILED], retry: true }));
  assert.equal(plan.upload, true);
});

// 完了の条件 10・11
test("without a tag or a commit given, the page is built from the newest tag of Gasho.GPUI", () => {
  assert.deepEqual(embed("", GPUI), { ref: "gpui-v1.142.1", version: "1.142.1" });
});

test("a tag of Gasho.GPUI given by hand is built, with its version", () => {
  assert.deepEqual(embed("gpui-v1.141.1", GPUI), { ref: "gpui-v1.141.1", version: "1.141.1" });
});

test("a commit of Gasho.GPUI given by hand is built, with the version of the newest tag", () => {
  const commit = "2fe33a365e6d3fe9751aad9f6450d2408bd7cdb8";
  assert.deepEqual(embed(commit, GPUI), { ref: commit, version: "1.142.1" });
});

test("what is neither a tag of Gasho.GPUI nor a full commit hash is refused", () => {
  assert.throws(() => embed("main", GPUI), /tag|commit/);
  assert.throws(() => embed("2fe33a3", GPUI), /tag|commit/);
  assert.throws(() => embed("gpui-v9.9.9", GPUI), /gpui-v9\.9\.9/);
  assert.throws(() => embed("", []), /no tag/);
});
