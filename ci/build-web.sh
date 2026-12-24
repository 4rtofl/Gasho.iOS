#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026 4rtofl
#
# SPDX-License-Identifier: MPL-2.0

# Builds what the page shows, Gasho.GPUI's app for wasm32, with the licenses of what is in it, from target/gasho-gpui
# (ci/fetch-gpui.sh) into target/gasho-gpui-web, and puts it together with the page (web/) as web/dist, which goes into
# the app. Gasho.GPUI's own script builds it, with its Cargo.lock, so that the crates are the desktop app's.
#
#   build-web.sh
#
# What is in target/gasho-gpui-web is taken as it is: CI keeps it from one run to the next (.github/workflows/ci.yml).
# Remove it to build again. Needs Node 24, cargo and rustup, curl, tar and pipx.
set -euo pipefail
cd "$(dirname "$0")/.."
built=target/gasho-gpui-web

if [ ! -d "$built" ]; then
  # Under its own name only once it is whole.
  rm -rf "$built.part"
  node target/gasho-gpui/scripts/web.ts --out "$PWD/$built.part"
  node ci/licenses.mjs target/gasho-gpui "$built.part/licenses"
  mv "$built.part" "$built"
fi

rm -rf web/dist
mkdir -p web/dist
cp -R "$built/." web/index.html web/index.js web/host.mjs web/dist/
ls -lR web/dist
