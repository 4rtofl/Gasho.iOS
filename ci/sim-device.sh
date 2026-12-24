#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026 4rtofl
#
# SPDX-License-Identifier: MPL-2.0

# Boots the simulator CI uses, the newest iOS runtime's first iPhone, and prints its UDID (ci/sim-test.sh and
# ci/sim-smoke.sh). It stays booted between them.
set -euo pipefail
udid=$(xcrun simctl list devices available -j | python3 -I -c '
import json, sys
devices = json.load(sys.stdin)["devices"]
for runtime in sorted(devices, reverse=True):
    if ".iOS-" not in runtime:
        continue
    for device in devices[runtime]:
        if device["name"].startswith("iPhone"):
            print(device["udid"])
            sys.exit(0)
sys.exit(1)
') || { echo "::error::No iPhone simulator is available" >&2; exit 1; }
xcrun simctl boot "$udid" 2>/dev/null || true
xcrun simctl bootstatus "$udid" -b >&2
echo "$udid"
