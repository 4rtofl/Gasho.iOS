#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2027 4rtofl
#
# SPDX-License-Identifier: MPL-2.0

# Checks that app/Tests/Resources/redact.json, the examples of what a run log hides, is the same as Gasho.Daemon's
# log/testdata/redact.json at the commit in redact.rev beside it (4rtofl/Gasho.iOS#46). To take a newer one:
#
#   ci/redact-copy.sh --update <commit>
#
# It asks GitHub with gh (GH_TOKEN).
set -euo pipefail
cd "$(dirname "$0")/../app/Tests/Resources"
if [ "${1:-}" = --update ]; then
  echo "${2:?the commit of Gasho.Daemon}" > redact.rev
fi
rev="$(cat redact.rev)"
if ! [[ "$rev" =~ ^[0-9a-f]{40}$ ]]; then
  echo "::error file=app/Tests/Resources/redact.rev::not a full commit hash: $rev" >&2
  exit 1
fi
theirs="$(mktemp)"
trap 'rm -f "$theirs"' EXIT
gh api -H 'Accept: application/vnd.github.raw+json' \
  "repos/4rtofl/Gasho.Daemon/contents/log/testdata/redact.json?ref=$rev" > "$theirs"
if [ "${1:-}" = --update ]; then
  cp "$theirs" redact.json
fi
if ! cmp "$theirs" redact.json; then
  echo "::error file=app/Tests/Resources/redact.json::not the same as Gasho.Daemon's at $rev (ci/redact-copy.sh --update)" >&2
  exit 1
fi
echo "redact.json is Gasho.Daemon's at $rev"
