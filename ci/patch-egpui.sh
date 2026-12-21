#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026 4rtofl
#
# SPDX-License-Identifier: MPL-2.0

# Puts egpui with GPUI's clock in vendor/egpui, which Cargo.toml's `[patch.crates-io]` uses (CONTRIBUTING.md,
# "egpui の時計"): egpui 0.3.5's crate from crates.io, checked against its SHA-256 (the checksum in Cargo.lock), with
# `std::time::Instant` made `web_time::Instant` by ci/patch-egpui.py. The copy stays out of git; run this before any
# cargo command (CI does in every job that runs cargo).
#
#   patch-egpui.sh
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
dest="$root/vendor/egpui"
version=0.3.5
sha256=288355df506bb5cbdd1390be46f90dd51f04283dd5e5c98079ca41ac7ffb00bc
# The version gpui_scheduler 0.3.0 asks for, so that egpui's Instant and GPUI's are one type. Cargo.lock must hold
# only this web-time.
web_time=1.1.0

locked=$(grep -A1 '^name = "web-time"$' "$root/Cargo.lock" | sed -n 's/^version = "\(.*\)"$/\1/p' | sort -u)
if [ "$locked" != "$web_time" ]; then
  echo "::error::Cargo.lock holds web-time ${locked//$'\n'/, }; egpui's patch gives it $web_time" >&2
  exit 1
fi

stamp="$dest/.patched-$version-$sha256"
if [ -f "$stamp" ]; then
  exit 0
fi

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
curl -fsSL --retry 3 -o "$work/egpui.crate" "https://static.crates.io/crates/egpui/egpui-$version.crate"
echo "$sha256  $work/egpui.crate" | sha256sum -c - 2> /dev/null || echo "$sha256  $work/egpui.crate" | shasum -a 256 -c -
tar xzf "$work/egpui.crate" -C "$work"
python3 -I "$root/ci/patch-egpui.py" "$work/egpui-$version" "$web_time"
rm -rf "$dest"
mkdir -p "$(dirname "$dest")"
mv "$work/egpui-$version" "$dest"
touch "$stamp"
