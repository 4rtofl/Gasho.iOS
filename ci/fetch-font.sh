#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026 4rtofl
#
# SPDX-License-Identifier: MPL-2.0

# Fetches the Japanese font the app bundles, and its license, into <folder> (web/fonts): Noto Sans JP Regular from
# notofonts/noto-cjk at the commit of its tag Sans2.004, checked against the SHA-256 below. The font is not kept in
# git, so that the repository does not grow by 4.5 MB with each version (CONTRIBUTING.md, "字体").
#
#   fetch-font.sh <folder>
set -euo pipefail
dest="$1"
mkdir -p "$dest"

# notofonts/noto-cjk, tag Sans2.004 (2022-01-27).
commit=523d033d6cb47f4a80c58a35753646f5c3608a78
base="https://raw.githubusercontent.com/notofonts/noto-cjk/$commit"

fetch() {
  local path="$1" name="$2" sha256="$3"
  curl -fsSL --retry 3 -o "$dest/$name" "$base/$path"
  echo "$sha256  $dest/$name" | sha256sum -c -
}

# The subset for Japanese (CFF outlines, 4.5 MB): the same glyphs as the full font for Japanese text.
fetch Sans/SubsetOTF/JP/NotoSansJP-Regular.otf NotoSansJP-Regular.otf \
  dff723ba59d57d136764a04b9b2d03205544f7cd785a711442d6d2d085ac5073
# SIL Open Font License 1.1, which the font asks to go with it.
fetch LICENSE NotoSansJP-OFL.txt \
  6a73f9541c2de74158c0e7cf6b0a58ef774f5a780bf191f2d7ec9cc53efe2bf2
