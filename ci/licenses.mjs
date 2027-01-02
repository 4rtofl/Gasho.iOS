// SPDX-FileCopyrightText: 2026 4rtofl
//
// SPDX-License-Identifier: MPL-2.0

// Writes the licenses of what others made and the page's app carries, out of Gasho.GPUI's checkout, for them to go into
// the app with it (ci/build-web.sh):
//
//   <font>-….txt       of the fonts and of the icon, as Gasho.GPUI's assets/licenses has them
//   gasho-gpui.txt     of Gasho.GPUI's own source and of what is copied into it (icons, parts, names), from the
//                      copyright and license each of its files says (REUSE)
//   rust-crates.txt    of the Rust crates linked into the wasm module, from each crate's own files
//
//   node ci/licenses.mjs <Gasho.GPUI's checkout> <folder>
//
// Needs cargo, and reuse (REUSE, the command to run it; `pipx run reuse==6.3.0` by default).

import { execFileSync } from "node:child_process";
import { cpSync, mkdirSync, readdirSync, readFileSync, writeFileSync } from "node:fs";
import path from "node:path";
import { pathToFileURL } from "node:url";

const gpui = path.resolve(process.argv[2]);
const out = path.resolve(process.argv[3]);
const run = (command, args, cwd) => execFileSync(command, args, { cwd, encoding: "utf8", maxBuffer: 1 << 30 });
const RULE = "=".repeat(80);

/** One text for each license, under what it is of. `parts`: [what it is of, the license's text]. */
function bySameText(parts) {
  const of = new Map();
  for (const [what, text] of parts) {
    const key = text.replaceAll("\r\n", "\n").trim();
    of.set(key, [...(of.get(key) ?? []), what]);
  }
  return [...of].map(([text, whats]) => `${RULE}\n${whats.join("\n")}\n${RULE}\n\n${text}\n`).join("\n");
}

/** Gasho.GPUI's files that go into the app, by who made them and under which licenses. */
function source() {
  const [reuse, ...args] = (process.env.REUSE ?? "pipx run reuse==6.3.0").split(" ");
  const bill = run(reuse, [...args, "spdx"], gpui);
  const made = new Map();
  const licenses = new Set();
  for (const entry of bill.split(/^(?=FileName: )/m).slice(1)) {
    const file = /^FileName: \.\/(.*)$/m.exec(entry)[1];
    // The folders its script builds from (scripts/web.ts, LINKED), without the tests in them.
    if (!/^(src|crates|vendor|assets|locales)\//.test(file) || /^(assets\/licenses|crates\/test-support|crates\/[^/]+\/tests)\//.test(file)) continue;
    // Only what a file says with REUSE's own tag: reuse also takes any line with a ©.
    const holders = [...entry.matchAll(/^(?:FileCopyrightText: <text>)?SPDX-FileCopyrightText: (.*?)(?:<\/text>)?$/gm)].map(([, holder]) => holder);
    const ids = [...entry.matchAll(/^LicenseInfoInFile: (.*)$/gm)].map(([, id]) => id);
    ids.forEach((id) => licenses.add(id));
    if (holders.every((holder) => /^\d{4} 4rtofl$/.test(holder))) continue;
    const key = `Copyright ${holders.join("\nCopyright ")}\n(${ids.join(", ")})`;
    made.set(key, [...(made.get(key) ?? []), file]);
  }
  if (made.size === 0) throw new Error("reuse named no file that others made: its output changed?");
  const commit = run("git", ["rev-parse", "HEAD"], gpui).trim();
  return [
    `Gasho.GPUI, Copyright 2026-2027 4rtofl (MPL-2.0)\nhttps://github.com/4rtofl/Gasho.GPUI/tree/${commit}\n`,
    "What others made, by the file it is in:\n",
    ...[...made].map(([who, files]) => `${files.join("\n")}\n${who}\n`),
    bySameText([...licenses].sort().map((id) => [id, readFileSync(path.join(gpui, "LICENSES", `${id}.txt`), "utf8")])),
  ].join("\n");
}

/** The crates linked into the wasm module: not those that only build it (build scripts, macros). */
async function crates() {
  // The folder Gasho.GPUI's script builds in.
  const { workspace } = await import(pathToFileURL(path.join(gpui, "scripts", "web.ts")).href);
  const { packages, resolve, workspace_members: own } = JSON.parse(
    run("cargo", ["metadata", "--locked", "--format-version", "1", "--features", "canary", "--filter-platform", "wasm32-unknown-unknown"], workspace()),
  );
  const byId = new Map(packages.map((one) => [one.id, one]));
  const nodes = new Map(resolve.nodes.map((node) => [node.id, node]));
  const isMacro = (id) => byId.get(id).targets.some(({ kind }) => kind.includes("proc-macro"));
  const linked = new Set();
  const visit = (id) => {
    if (linked.has(id) || isMacro(id)) return;
    linked.add(id);
    for (const { pkg, dep_kinds: kinds } of nodes.get(id).deps) {
      if (kinds.some(({ kind }) => kind === null)) visit(pkg);
    }
  };
  visit(resolve.root);
  // Gasho.GPUI's own crates: gasho-gpui.txt's.
  own.forEach((id) => linked.delete(id));

  const texts = [];
  const none = [];
  for (const { name, version, license, repository, manifest_path: manifest } of [...linked].map((id) => byId.get(id)).sort((a, b) => (a.name < b.name ? -1 : 1))) {
    const title = `${name} ${version}${license ? ` (${license})` : ""}`;
    const folder = path.dirname(manifest);
    const files = readdirSync(folder, { withFileTypes: true }).filter((e) => e.isFile() && /^(licen[cs]e|copying|copyright|notice|unlicense)/i.test(e.name));
    if (files.length === 0) none.push(`${title}${repository ? ` ${repository}` : ""}`);
    for (const { name: file } of files) texts.push([title, readFileSync(path.join(folder, file), "utf8")]);
  }
  return [
    `The Rust crates in Gasho Canary (${linked.size})\n`,
    bySameText(texts),
    `${RULE}\nWith no license text of their own in the crate\n${RULE}\n\n${none.join("\n")}\n`,
  ].join("\n");
}

mkdirSync(out, { recursive: true });
cpSync(path.join(gpui, "assets", "licenses"), out, { recursive: true });
writeFileSync(path.join(out, "gasho-gpui.txt"), source());
writeFileSync(path.join(out, "rust-crates.txt"), await crates());
