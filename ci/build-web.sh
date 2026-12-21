#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026 4rtofl
#
# SPDX-License-Identifier: MPL-2.0

# Builds the page the shell bundles into web/dist: the plugin's component (plugin/, a core module for
# wasm32-unknown-unknown wrapped by `jco new` and turned into JavaScript by `jco transpile`), the Japanese font
# (ci/fetch-font.sh), and the GPUI module with Trunk. Needs Rust (rust-toolchain.toml), trunk and jco (JCO, the command
# to run it; `npx --yes @bytecodealliance/jco@<version>` by default).
#
#   build-web.sh
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$root"
jco="${JCO:-npx --yes @bytecodealliance/jco@1.44.0}"

# egpui with GPUI's clock, which Cargo.toml's [patch.crates-io] names (ci/patch-egpui.sh). Cargo.lock already records
# it, so the builds below stay --locked.
"$root/ci/patch-egpui.sh"

# The plugin: no WASI, so `jco new` gets a module whose only imports are the world's (plugin/wit/plugin.wit).
cargo build --locked -p gasho-ios-plugin --target wasm32-unknown-unknown --release
core=target/wasm32-unknown-unknown/release/gasho_ios_plugin.wasm
mkdir -p target/plugin
$jco new "$core" -o target/plugin/plugin.wasm
$jco wit target/plugin/plugin.wasm
rm -rf web/plugin
# `--instantiation async`: index.js gives the imports and compiles the core module from the custom scheme itself.
$jco transpile target/plugin/plugin.wasm --name plugin --instantiation async --no-typescript -o web/plugin

"$root/ci/fetch-font.sh" web/fonts

cd web
trunk build --release --locked
ls -l dist dist/plugin dist/fonts
