// SPDX-FileCopyrightText: 2026 4rtofl
//
// SPDX-License-Identifier: MPL-2.0

// Decides what .github/workflows/release.yml uploads to TestFlight (4rtofl/Gasho.iOS#26): the app follows the releases
// of Gasho Canary of 4rtofl/Gasho.GPUI (its tags gpui-v<x.y.z>). It only computes: what it reads of GitHub is gathered
// before it (ci/release-inputs.sh) and given to it, and nothing here asks GitHub or Apple.
//
// An upload is made from a pair: the newest published release of Gasho.GPUI, and the commit of this repository that
// 4rtofl/Gasho.Epic's main points to (its gitlink of the submodule Gasho.iOS; 4rtofl/Gasho.Epic#232, as the releases of
// the other repositories). The upload before is told by this repository's tags ios-v<x.y.z>-<build>: <x.y.z> is the
// version of the release of Gasho.GPUI (and of the app), <build> the app's build number, and the tag is on the commit
// of this repository the app was built from. Of those tags, the one with the largest build number is the last upload.
//
//   - no upload yet, or the newest release is newer than the last upload's: it is uploaded (releases between them are
//     skipped)
//   - the same release, and the gitlink is another commit that has the last upload's behind it: uploaded again
//   - the same release and the same commit: nothing
//   - the newest release is older than the last upload's, the gitlink is behind the last upload's commit, or the
//     gitlink is a commit from before release.yml (whose scripts the jobs would run): nothing
//   - the pair failed in three runs already: nothing, until the pair changes or a run by hand says retry
//
// The build number is the minute of the upload in UTC, as yyyymmddhhmm, or one more than the last upload's when the
// clock says less: it goes up from one upload to the next, whichever workflow made it (ci.yml by hand uses it too).
//
//   node ci/release-plan.mjs decide              the plan, from the JSON of ci/release-inputs.sh on stdin
//   node ci/release-plan.mjs embed [<ref>]       the tag or commit of Gasho.GPUI to build the page from, and the app's
//                                                version, from the tags of Gasho.GPUI on stdin (one a line)
//   node ci/release-plan.mjs build-number [min]  the build number of an upload made now
//   node ci/release-plan.mjs tag <version> <build>
//
// In GitHub Actions, decide, embed and build-number write their results to $GITHUB_OUTPUT.
import fs from "node:fs";

/** The tags of the releases of Gasho Canary in 4rtofl/Gasho.GPUI. */
export const GPUI_PREFIX = "gpui-v";
/** The tags of the uploads to TestFlight in this repository. */
export const UPLOAD_PREFIX = "ios-v";
/** How many runs of a pair may fail before it is left alone. */
export const TRIES = 3;

const VERSION = /^(\d+)\.(\d+)\.(\d+)$/;

function parseVersion(version) {
  const m = VERSION.exec(version);
  if (!m) throw new Error(`not a version of the form x.y.z: ${version}`);
  return [Number(m[1]), Number(m[2]), Number(m[3])];
}

function compareVersions(a, b) {
  const va = parseVersion(a);
  const vb = parseVersion(b);
  return va[0] - vb[0] || va[1] - vb[1] || va[2] - vb[2];
}

/** The newest of the tags gpui-v<x.y.z>; Gasho's (Stable, gpui-stable-v…) and other tags are ignored. */
export function latestGpui(tags) {
  const versions = tags
    .filter((t) => t.startsWith(GPUI_PREFIX))
    .map((t) => t.slice(GPUI_PREFIX.length))
    .filter((v) => VERSION.test(v));
  versions.sort(compareVersions);
  const last = versions.at(-1);
  return last === undefined ? undefined : GPUI_PREFIX + last;
}

/** The tag of the upload of the build `build` of the app with the version `version`. */
export function uploadTag(version, build) {
  parseVersion(version);
  if (!Number.isSafeInteger(build) || build <= 0) throw new Error(`not a build number: ${build}`);
  return `${UPLOAD_PREFIX}${version}-${build}`;
}

/** The version and the build number a tag of an upload says; nothing for another tag. */
export function parseUpload(tag) {
  const m = /^ios-v(\d+\.\d+\.\d+)-(\d+)$/.exec(tag);
  return m ? { version: m[1], build: Number(m[2]) } : undefined;
}

/**
 * The name of the jobs of a run that builds from the release `gpui` and the commit `ios`. What watches the runs from
 * outside reads the pair from it (4rtofl/Gasho.Epic#1954), and so does `decide`, to count the runs that failed.
 */
export function pairName(gpui, ios) {
  return `release ${gpui} @ ${ios.slice(0, 7)}`;
}

/** The pair in the name of a job (`<pair>`, or `<pair> / web` of a job of ci.yml); nothing for another job. */
export function pairOf(jobName) {
  return /^release gpui-v\d+\.\d+\.\d+ @ [0-9a-f]{7}(?= \/ |$)/.exec(jobName)?.[0];
}

/**
 * The build number of an upload made at `now`: its minute in UTC as yyyymmddhhmm, or `min` when that is larger (the
 * build number after the last upload's).
 */
export function buildNumber(now, min = 0) {
  const stamp = Number(now.toISOString().replace(/\D/g, "").slice(0, 12));
  return Math.max(stamp, min);
}

/**
 * What a run of release.yml does. `input` is what ci/release-inputs.sh gathered:
 *   gpui      the tags of the published releases of 4rtofl/Gasho.GPUI
 *   uploads   this repository's tags of uploads: { tag, commit, ancestor: whether `ios` has the commit behind it }
 *   ios       the commit of this repository that Gasho.Epic's main points to
 *   ready     whether that commit has release.yml
 *   failures  the names of the jobs of each run of release.yml that failed, newest first
 *   retry     a run by hand that tries a pair again whatever failed before
 * It answers { upload: false, why }, or { upload: true, gpui, version, ios, minBuild, name, why }.
 */
export function decide(input) {
  const { gpui, uploads, ios, ready, failures = [], retry = false } = input;
  if (!/^[0-9a-f]{40}$/.test(ios)) throw new Error(`not a commit of Gasho.iOS: ${ios}`);
  const latest = latestGpui(gpui);
  if (!latest) throw new Error("4rtofl/Gasho.GPUI has no release gpui-v<x.y.z>: nothing can be uploaded");
  const version = latest.slice(GPUI_PREFIX.length);
  const short = ios.slice(0, 7);
  if (!ready) {
    return { upload: false, why: `Gasho.Epic's main points to ${short} of Gasho.iOS, a commit from before release.yml: nothing is uploaded until it moves on` };
  }
  const last = uploads
    .map((u) => ({ ...u, ...parseUpload(u.tag) }))
    .filter((u) => u.build !== undefined)
    .sort((a, b) => a.build - b.build)
    .at(-1);
  let why;
  if (!last) {
    why = `no upload yet: ${latest} from ${short}`;
  } else {
    const order = compareVersions(version, last.version);
    if (order < 0) {
      return { upload: false, why: `the newest release ${latest} is older than the last upload ${last.tag}` };
    }
    if (order === 0 && last.commit === ios) {
      return { upload: false, why: `${latest} from ${short} is uploaded already (${last.tag})` };
    }
    if (order === 0 && !last.ancestor) {
      return { upload: false, why: `Gasho.Epic's main points to ${short} of Gasho.iOS, which is behind the last upload ${last.tag}: nothing is uploaded until it passes it` };
    }
    why = order > 0 ? `${latest} is newer than the last upload ${last.tag}` : `${latest} again: Gasho.iOS moved to ${short} since the last upload ${last.tag}`;
  }
  const name = pairName(latest, ios);
  const failed = failures.filter((jobs) => jobs.some((job) => pairOf(job) === name)).length;
  if (failed >= TRIES && !retry) {
    return { upload: false, why: `${latest} from ${short} failed in ${failed} runs: it is not built again until a newer release, another commit of Gasho.iOS, or a run by hand with retry` };
  }
  return { upload: true, gpui: latest, version, ios, minBuild: last ? last.build + 1 : 1, name, why };
}

/**
 * What the page is built from, and the app's version, for `ref` given by hand: a tag gpui-v<x.y.z> of `tags` (its
 * version), a full commit hash (the version of the newest tag), or nothing (the newest tag).
 */
export function embed(ref, tags) {
  const latest = latestGpui(tags);
  if (!latest) throw new Error("4rtofl/Gasho.GPUI has no tag gpui-v<x.y.z>");
  if (!ref) return { ref: latest, version: latest.slice(GPUI_PREFIX.length) };
  if (/^[0-9a-f]{40}$/.test(ref)) return { ref, version: latest.slice(GPUI_PREFIX.length) };
  if (ref.startsWith(GPUI_PREFIX) && VERSION.test(ref.slice(GPUI_PREFIX.length))) {
    if (!tags.includes(ref)) throw new Error(`4rtofl/Gasho.GPUI has no tag ${ref}`);
    return { ref, version: ref.slice(GPUI_PREFIX.length) };
  }
  throw new Error(`neither a tag gpui-v<x.y.z> nor a full commit hash of 4rtofl/Gasho.GPUI: ${ref}`);
}

function output(values) {
  const file = process.env.GITHUB_OUTPUT;
  if (!file) return;
  fs.appendFileSync(file, Object.entries(values).map(([k, v]) => `${k}=${v}\n`).join(""));
}

if (import.meta.main) {
  const [step, ...args] = process.argv.slice(2);
  if (step === "decide") {
    const plan = decide(JSON.parse(fs.readFileSync(0, "utf8")));
    console.log(JSON.stringify(plan, null, 2));
    console.log(`::notice::${plan.upload ? "TestFlight に上げる" : "何も上げない"}: ${plan.why}`);
    output({
      upload: String(plan.upload),
      gpui: plan.gpui ?? "",
      version: plan.version ?? "",
      ios: plan.ios ?? "",
      min_build: String(plan.minBuild ?? ""),
      name: plan.name ?? "",
    });
  } else if (step === "embed") {
    const tags = fs.readFileSync(0, "utf8").split("\n").filter(Boolean);
    const built = embed(args[0] ?? "", tags);
    console.log(`${built.ref} ${built.version}`);
    output(built);
  } else if (step === "build-number") {
    const build = buildNumber(new Date(), Number(args[0] || 0));
    console.log(build);
    output({ build: String(build) });
  } else if (step === "tag" && args.length === 2) {
    console.log(uploadTag(args[0], Number(args[1])));
  } else {
    console.error("usage: node ci/release-plan.mjs decide | embed [<ref>] | build-number [<min>] | tag <version> <build>");
    process.exit(2);
  }
}
