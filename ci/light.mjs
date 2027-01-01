// SPDX-FileCopyrightText: 2026 4rtofl
//
// SPDX-License-Identifier: MPL-2.0

// Whether a pull request changes only files that neither the app nor its tests are made of (LISTED), so that CI can
// leave out the builds and the simulator (4rtofl/Gasho.Epic#2221; CONTRIBUTING.md, 「重い手順を省く PR」).
//
// The job `web` (.github/workflows/ci.yml) runs it on a pull request to main, at the merge commit actions/checkout
// leaves, with that commit's parents there (fetch-depth: 2). It compares the merge commit with its first parent, main's
// side. It writes `light=true` to GITHUB_OUTPUT only when it is sure; anything else, a failure too, leaves the output
// empty, and everything runs.
//
// CI runs main's copy (`git show HEAD^1:ci/light.mjs`), so that a pull request that rewrites it is judged by the one
// before. So it stays in one file, and imports nothing but Node's own modules.
//
// Environment: HEAD_SHA (the pull request's head, the merge commit's second parent), GITHUB_OUTPUT, GITHUB_STEP_SUMMARY.

import { execFileSync } from "node:child_process";
import { appendFileSync } from "node:fs";

/**
 * What may change without a build. Only what was looked up to be read by none of ci.yml's steps that are left out, nor
 * by what they run (ci/, app/, web/): before adding one, look it up, and when in doubt, leave it. Never ci/ or ci.yml.
 */
const LISTED = [
  // The documents, at the root and in docs/, and the READMEs' logo.
  /^[^/]+\.md$/,
  /^docs\/./,
  /^assets\/readme\/./,
  // The licenses of this repository's own files, which `reuse lint` (fmt) reads. Those in the app are Gasho.GPUI's
  // (ci/licenses.mjs).
  /^LICENSE$/,
  /^LICENSES\/./,
  /^REUSE\.toml$/,
  // GitHub's, and the workflows that are not a pull request's CI.
  /^\.github\/ISSUE_TEMPLATE\/./,
  /^\.github\/chusai\.json$/,
  /^\.github\/workflows\/(chusai|sub-pr-auto-merge)\.yml$/,
];

export const isListed = (file) => LISTED.some((pattern) => pattern.test(file));

/** A file that is not there (added, deleted), or a plain one: no symbolic link, no submodule. */
const PLAIN = ["000000", "100644", "100755"];

/**
 * `raw`: what `git diff-tree -r -z --raw --no-renames` says of the two commits; a renamed file is a deleted one and an
 * added one. Gives whether all of it is listed, why in a line for the log, and the files when it is.
 */
export function judge(raw) {
  const full = (reason) => ({ light: false, reason, paths: [] });
  if (!raw.endsWith("\0")) return full("変えたファイルの一覧が空か、途中で切れている");
  const fields = raw.slice(0, -1).split("\0");
  if (fields.length % 2) return full("変えたファイルの一覧を読めない");
  const paths = [];
  for (let i = 0; i < fields.length; i += 2) {
    const file = fields[i + 1];
    const m = /^:(\d{6}) (\d{6}) [0-9a-f]{40,64} [0-9a-f]{40,64} [A-Z]\d*$/.exec(fields[i]);
    if (!m || !file) return full("変えたファイルの一覧を読めない");
    if (!PLAIN.includes(m[1]) || !PLAIN.includes(m[2])) return full(`ふつうのファイルではない：${JSON.stringify(file)}`);
    if (!isListed(file)) return full(`一覧に無いファイルを変えている：${JSON.stringify(file)}`);
    paths.push(file);
  }
  return { light: true, reason: "変えたのは、製品のビルドにも試験にも使わないファイルだけ", paths };
}

function main() {
  const git = (...args) => execFileSync("git", args, { encoding: "utf8", maxBuffer: 64 * 1024 * 1024 });
  const [, ...parents] = git("rev-list", "--parents", "-n", "1", "HEAD").trim().split(" ");
  const { light, reason, paths } =
    parents.length === 2 && parents[1] === process.env.HEAD_SHA
      ? judge(git("diff-tree", "-r", "-z", "--raw", "--no-renames", "--no-abbrev", "--ignore-submodules=none", parents[0], "HEAD"))
      : { light: false, reason: "main と PR の head のマージのコミットではない", paths: [] };
  if (!light) {
    console.log(`すべての手順を流す：${reason}`);
    return;
  }
  const text = `アプリのビルドと試験を省く：${reason}（4rtofl/Gasho.Epic#2221）`;
  console.log([text, ...paths].join("\n"));
  const { GITHUB_STEP_SUMMARY: summary, GITHUB_OUTPUT: output } = process.env;
  if (summary) appendFileSync(summary, `${text}\n\n${paths.map((file) => `- \`${file}\``).join("\n")}\n`);
  if (output) appendFileSync(output, "light=true\n");
}

if (import.meta.main) main();
