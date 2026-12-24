#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026 4rtofl
#
# SPDX-License-Identifier: MPL-2.0

# Gets Gasho.GPUI at the commit in gasho-gpui.commit into target/gasho-gpui: what the page's app is built from
# (ci/build-web.sh) and the stand-ins the page is checked with (ci/check-page.mjs). Not a submodule: this repository is
# one of Gasho.Epic's, which would then have a submodule in a submodule.
set -euo pipefail
cd "$(dirname "$0")/.."
commit="$(cat gasho-gpui.commit)"
dir=target/gasho-gpui

git init -q "$dir"
git -C "$dir" fetch -q --depth 1 https://github.com/4rtofl/Gasho.GPUI "$commit"
git -C "$dir" checkout -q --detach FETCH_HEAD
echo "Gasho.GPUI $commit: $(git -C "$dir" log -1 --format=%s)"
