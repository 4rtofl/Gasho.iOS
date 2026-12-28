#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026 4rtofl
#
# SPDX-License-Identifier: MPL-2.0

# Gathers what ci/release-plan.mjs decides from, as JSON on stdout (the fields are described there, at `decide`):
#
#   - the tags of the published releases of 4rtofl/Gasho.GPUI
#   - the commit of this repository that 4rtofl/Gasho.Epic's main points to (its gitlink of the submodule Gasho.iOS),
#     and whether it has release.yml
#   - this repository's tags of uploads (ios-v*), the newest 50, with their commits
#   - the names of the jobs of the runs of release.yml on main that failed, the newest 10
#
#   release-inputs.sh
#
# Run in a clone with every tag (fetch-depth: 0). It asks GitHub with gh (GH_TOKEN) and needs jq. RETRY=true is passed
# on as it is. GITHUB_REPOSITORY is this repository (4rtofl/Gasho.iOS when not set).
set -euo pipefail
cd "$(dirname "$0")/.."
repo="${GITHUB_REPOSITORY:-4rtofl/Gasho.iOS}"

gpui="$(gh release list -R 4rtofl/Gasho.GPUI --limit 100 --exclude-drafts --json tagName --jq '[.[].tagName]')"

ios="$(gh api repos/4rtofl/Gasho.Epic/contents/Gasho.iOS --jq .sha)"
if ! [[ "$ios" =~ ^[0-9a-f]{40}$ ]]; then
  echo "::error::cannot read the gitlink of Gasho.iOS in 4rtofl/Gasho.Epic's main: $ios" >&2
  exit 1
fi
git cat-file -e "$ios^{commit}" 2>/dev/null || git fetch --quiet origin "$ios"
ready=false
if git cat-file -e "$ios:.github/workflows/release.yml" 2>/dev/null; then ready=true; fi

uploads='[]'
while read -r tag; do
  [ -n "$tag" ] || continue
  commit="$(git rev-parse "refs/tags/$tag^{commit}")"
  ancestor=false
  if git merge-base --is-ancestor "$commit" "$ios"; then ancestor=true; fi
  uploads="$(jq -c --arg tag "$tag" --arg commit "$commit" --argjson ancestor "$ancestor" \
    '. + [{tag: $tag, commit: $commit, ancestor: $ancestor}]' <<<"$uploads")"
done < <(git for-each-ref --sort=-creatordate --count=50 --format='%(refname:short)' 'refs/tags/ios-v*')

# The runs that failed, each as the names of its jobs. Before release.yml is on main, GitHub has no such workflow (404).
failures='[]'
if runs="$(gh api "repos/$repo/actions/workflows/release.yml/runs?branch=main&status=failure&per_page=10" \
  --jq '.workflow_runs[].id' 2>"${TMPDIR:-/tmp}/release-inputs.err")"; then
  for run in $runs; do
    jobs="$(gh api "repos/$repo/actions/runs/$run/jobs?per_page=100" --jq '[.jobs[].name]')"
    failures="$(jq -c --argjson jobs "$jobs" '. + [$jobs]' <<<"$failures")"
  done
elif grep -q 'HTTP 404' "${TMPDIR:-/tmp}/release-inputs.err"; then
  echo "::notice::release.yml has no runs to read yet (it is not on main)" >&2
else
  cat "${TMPDIR:-/tmp}/release-inputs.err" >&2
  exit 1
fi

jq -n --argjson gpui "$gpui" --arg ios "$ios" --argjson ready "$ready" --argjson uploads "$uploads" \
  --argjson failures "$failures" --argjson retry "$([ "${RETRY:-}" = true ] && echo true || echo false)" \
  '{gpui: $gpui, ios: $ios, ready: $ready, uploads: $uploads, failures: $failures, retry: $retry}'
