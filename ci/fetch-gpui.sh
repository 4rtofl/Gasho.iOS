#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026 4rtofl
#
# SPDX-License-Identifier: MPL-2.0

# Gets Gasho.GPUI into target/gasho-gpui: what the page's app is built from (ci/build-web.sh) and the stand-ins the page
# is checked with (ci/check-page.mjs). Not a submodule: this repository is one of Gasho.Epic's, which would then have a
# submodule in a submodule.
#
#   fetch-gpui.sh [<tag gpui-v<x.y.z> | full commit hash>]
#
# Without an argument, it gets the newest tag gpui-v<x.y.z>, a release of Gasho Canary: ordinary CI passes its pinned commit
# (4rtofl/Gasho.iOS#26). The app's version is the tag's, or the newest tag's for a commit (ci/release-plan.mjs embed).
# That version is written into Gasho.GPUI's source as its own release does (its scripts/release.ts apply: the source of
# a tag says an older one), so that the page says the version of the desktop's app.
#
# In GitHub Actions, it writes ref (the tag or commit), version and commit (the commit's hash) to $GITHUB_OUTPUT.
# Needs Node 24.
set -euo pipefail
cd "$(dirname "$0")/.."
url=https://github.com/4rtofl/Gasho.GPUI
dir=target/gasho-gpui

read -r ref version < <(
  git ls-remote --tags --refs "$url" 'refs/tags/gpui-v*' | sed 's#.*refs/tags/##' |
    GITHUB_OUTPUT='' node ci/release-plan.mjs embed "${1:-}"
)
[ -n "$ref" ] && [ -n "$version" ]

git init -q "$dir"
case "$ref" in
  gpui-v*) git -C "$dir" fetch -q --depth 1 "$url" "refs/tags/$ref" ;;
  *) git -C "$dir" fetch -q --depth 1 "$url" "$ref" ;;
esac
git -C "$dir" checkout -q --force --detach FETCH_HEAD
commit="$(git -C "$dir" rev-parse HEAD)"
echo "Gasho.GPUI $ref ($commit): $(git -C "$dir" log -1 --format=%s)"

(cd "$dir" && PLAN="{\"pending\":\"gpui-v$version\"}" node scripts/release.ts apply)

if [ -n "${GITHUB_OUTPUT:-}" ]; then
  printf 'ref=%s\nversion=%s\ncommit=%s\n' "$ref" "$version" "$commit" >> "$GITHUB_OUTPUT"
fi
