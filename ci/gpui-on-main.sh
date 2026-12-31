#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026 4rtofl
#
# SPDX-License-Identifier: MPL-2.0

# Checks that the commit in gasho-gpui.commit is on Gasho.GPUI's main, as it must be for what goes into this
# repository's main (4rtofl/Gasho.iOS#14). A draft pull request may try another one: --draft only warns.
#
#   gpui-on-main.sh [--draft]
#
# It asks GitHub with gh (GH_TOKEN).
set -euo pipefail
cd "$(dirname "$0")/.."
commit="$(cat gasho-gpui.commit)"
if ! [[ "$commit" =~ ^[0-9a-f]{40}$ ]]; then
  echo "::error file=gasho-gpui.commit::not a full commit hash: $commit" >&2
  exit 1
fi
# From the commit to main: main is ahead of it, or it is main's newest. 404 for a commit GitHub does not have.
status="$(gh api "repos/4rtofl/Gasho.GPUI/compare/$commit...main" --jq .status || true)"
case "$status" in
  ahead | identical)
    echo "Gasho.GPUI $commit is on main"
    ;;
  *)
    message="Gasho.GPUI $commit is not on Gasho.GPUI's main (compared with main: ${status:-no answer})"
    if [ "${1:-}" = --draft ]; then
      echo "::warning file=gasho-gpui.commit::$message"
    else
      echo "::error file=gasho-gpui.commit::$message" >&2
      exit 1
    fi
    ;;
esac
