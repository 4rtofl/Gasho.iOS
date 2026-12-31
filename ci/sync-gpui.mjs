// SPDX-FileCopyrightText: 2027 4rtofl
//
// SPDX-License-Identifier: MPL-2.0

import { execFileSync } from "node:child_process";
import fs from "node:fs";
import { latestGpui } from "./release-plan.mjs";

export function updatePin(current, next) {
  for (const sha of [current, next]) {
    if (!/^[0-9a-f]{40}$/.test(sha)) throw new Error("Invalid Gasho.GPUI commit");
  }
  return current !== next;
}

if (import.meta.main) {
  const repo = "4rtofl/Gasho.GPUI";
  const tags = JSON.parse(fs.readFileSync(0, "utf8"));
  const tag = latestGpui(tags);
  if (!tag) throw new Error("No published Canary release");
  const sha = execFileSync("gh", ["api", `repos/${repo}/commits/${tag}`, "-q", ".sha"], {
    encoding: "utf8",
  }).trim();
  const file = "gasho-gpui.commit";
  const current = fs.readFileSync(file, "utf8").trim();
  const changed = updatePin(current, sha);
  if (changed) fs.writeFileSync(file, sha + "\n");
  console.log(`${tag}: ${current} -> ${sha}`);
  fs.appendFileSync(process.env.GITHUB_OUTPUT, `changed=${changed}\ntag=${tag}\nfrom=${current}\nto=${sha}\n`);
}
