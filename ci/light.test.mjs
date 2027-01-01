// SPDX-FileCopyrightText: 2026 4rtofl
//
// SPDX-License-Identifier: MPL-2.0

// Tests of ci/light.mjs, which says whether a pull request changes nothing the app is made of: on what git says of two
// commits, and run as CI runs it, in a repository made for the test.
//
//   node --test ci/light.test.mjs

import assert from "node:assert/strict";
import { execFileSync, spawnSync } from "node:child_process";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { test } from "node:test";

import { isListed, judge } from "./light.mjs";

const root = path.join(import.meta.dirname, "..");
const SHA = "1".repeat(40);
const NONE = "0".repeat(40);

/** One file as `git diff-tree -r -z --raw` has it. */
const entry = (file, { status = "M", from = "100644", to = "100644" } = {}) =>
  `:${from} ${to} ${from === "000000" ? NONE : SHA} ${to === "000000" ? NONE : SHA} ${status}\0${file}\0`;
const added = (file) => entry(file, { status: "A", from: "000000" });
const deleted = (file) => entry(file, { status: "D", to: "000000" });

const LISTED = [
  "AGENTS.md",
  "CLAUDE.md",
  "CONTRIBUTING.md",
  "README.en.md",
  "README.md",
  "LICENSE",
  "LICENSES/MPL-2.0.txt",
  "REUSE.toml",
  "assets/readme/logo.svg",
  "docs/development.md",
  "docs/画像/a b.png",
  ".github/ISSUE_TEMPLATE/config.yml",
  ".github/chusai.json",
  ".github/workflows/chusai.yml",
  ".github/workflows/sub-pr-auto-merge.yml",
];

// 完了の条件 1
test("only listed files: light", () => {
  for (const file of LISTED) assert.equal(judge(entry(file)).light, true, file);
  const all = judge(LISTED.map((file) => entry(file)).join(""));
  assert.equal(all.light, true);
  assert.deepEqual(all.paths, LISTED);
  assert.equal(judge(added("docs/new.md") + deleted("docs/old.md")).light, true);
});

// 完了の条件 2
test("one file that is not listed: everything", () => {
  const others = [
    ".github/workflows/ci.yml",
    ".github/workflows/new.yml",
    ".gitignore",
    "app/README.md",
    "app/Sources/PageView.swift",
    "app/project.yml",
    "assets/readme.svg",
    "ci/light.mjs",
    "ci/workflows.test.mjs",
    "docs",
    "gasho-gpui.commit",
    "LICENSE.swift",
    "LICENSES",
    "README.md/x",
    "scripts/x.md",
    "web/docs/x.md",
    "web/index.html",
    "xREUSE.toml",
    "README.md\n",
  ];
  for (const file of others) {
    for (const change of [entry, added, deleted]) {
      const all = judge(entry("README.md") + change(file) + entry("docs/development.md"));
      assert.equal(all.light, false, file);
      assert.ok(all.reason.includes(JSON.stringify(file)), all.reason);
    }
  }
});

test("a listed name that is not a plain file: everything", () => {
  assert.equal(judge(entry("docs/x", { status: "A", from: "000000", to: "160000" })).light, false, "a submodule");
  assert.equal(judge(entry("docs/x", { status: "T", to: "120000" })).light, false, "a symbolic link");
});

// 完了の条件 3
test("what cannot be read: everything", () => {
  const cut = entry("README.md").slice(0, -1);
  for (const raw of ["", cut, `${entry("README.md")}:100644\0`, "README.md\0README.md\0", `${entry("README.md")}\0\0`]) {
    assert.equal(judge(raw).light, false, JSON.stringify(raw));
  }
});

test("every file the repository has that makes the app, or that CI runs, is not listed", () => {
  const files = execFileSync("git", ["ls-files", "-z"], { cwd: root, encoding: "utf8" }).split("\0").filter(Boolean);
  const heavy = files.filter((file) => /^(app|ci|web)\/|^gasho-gpui\.commit$|^\.github\/workflows\/ci\.yml$/.test(file));
  assert.ok(heavy.length > 40);
  assert.deepEqual(heavy.filter(isListed), []);
});

/** A repository with main and a pull request's branch off it, both changed by the callbacks, merged as GitHub does. */
function merged(t, change, { onMain = () => {} } = {}) {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), "light-"));
  t.after(() => fs.rmSync(dir, { recursive: true, force: true }));
  const repo = path.join(dir, "repo");
  fs.mkdirSync(repo);
  const env = { ...process.env, GIT_CONFIG_GLOBAL: os.devNull, GIT_CONFIG_NOSYSTEM: "1" };
  for (const name of ["GIT_DIR", "GIT_WORK_TREE", "GIT_INDEX_FILE"]) delete env[name];
  const git = (...args) =>
    execFileSync("git", ["-c", "user.name=t", "-c", "user.email=t@example.com", ...args], { cwd: repo, env, encoding: "utf8" }).trim();
  const write = (file, text) => {
    fs.mkdirSync(path.dirname(path.join(repo, file)), { recursive: true });
    fs.writeFileSync(path.join(repo, file), text);
  };
  const commit = (message) => {
    git("add", "-A");
    git("commit", "-q", "--allow-empty", "-m", message);
    return git("rev-parse", "HEAD");
  };
  git("init", "-q", "-b", "main");
  write("README.md", "a long enough text to be found again\n");
  write("docs/a.md", "a\n");
  write("app/Sources/A.swift", "let a = \"a long enough text to be found again\"\n");
  commit("main");
  git("switch", "-q", "-c", "pr");
  change({ write, git, repo });
  const head = commit("pr");
  git("switch", "-q", "main");
  onMain({ write, git });
  commit("main goes on");
  git("merge", "-q", "--no-ff", "-m", "merge", "pr");
  return { dir, repo, env, git, head };
}

/** Runs ci/light.mjs there, as a file outside the repository, and gives what it wrote for the next steps. */
function run({ dir, repo, env, head }, { headSha = head } = {}) {
  const script = path.join(dir, "light.mjs");
  const output = path.join(dir, "output");
  fs.copyFileSync(path.join(root, "ci", "light.mjs"), script);
  fs.writeFileSync(output, "");
  const result = spawnSync(process.execPath, [script], {
    cwd: repo,
    env: { ...env, HEAD_SHA: headSha, GITHUB_OUTPUT: output, GITHUB_STEP_SUMMARY: path.join(dir, "summary") },
    encoding: "utf8",
  });
  return { ...result, output: fs.readFileSync(output, "utf8") };
}

// 完了の条件 1
test("run on a pull request of listed files, also when main went on with others", (t) => {
  const pr = merged(t, ({ write }) => write("docs/a.md", "b\n"), { onMain: ({ write }) => write("app/Sources/B.swift", "\n") });
  const { status, output, stderr } = run(pr);
  assert.equal(status, 0, stderr);
  assert.equal(output, "light=true\n");
});

// 完了の条件 2
test("run on a pull request of another file: changed, deleted, renamed into the list or out of it", (t) => {
  const changes = {
    changed: ({ write }) => (write("docs/a.md", "b\n"), write("app/Sources/A.swift", "let a = 2\n")),
    deleted: ({ git }) => git("rm", "-q", "app/Sources/A.swift"),
    "renamed into the list": ({ git }) => git("mv", "app/Sources/A.swift", "docs/A.swift"),
    "renamed out of the list": ({ git }) => git("mv", "README.md", "app/README.md"),
  };
  for (const [name, change] of Object.entries(changes)) {
    const { status, output, stderr } = run(merged(t, change));
    assert.equal(status, 0, `${name}: ${stderr}`);
    assert.equal(output, "", name);
  }
});

// 完了の条件 3
test("run where there is no merge commit of the pull request, or no parent to read: everything", (t) => {
  const pr = merged(t, ({ write }) => write("docs/a.md", "b\n"));
  assert.equal(run(pr, { headSha: SHA }).output, "", "another head");
  assert.equal(run(pr, { headSha: "" }).output, "", "no head");

  // As actions/checkout leaves it without fetch-depth: 2.
  const shallow = path.join(pr.dir, "shallow");
  execFileSync("git", ["clone", "-q", "--depth", "1", `file://${pr.repo}`, shallow], { env: pr.env });
  assert.equal(run({ ...pr, repo: shallow }).output, "", "no parents");

  pr.git("checkout", "-q", pr.head);
  assert.equal(run(pr).output, "", "not a merge commit");

  const same = merged(t, () => {});
  assert.equal(run(same).output, "", "no change");
});
