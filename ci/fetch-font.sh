#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026 4rtofl
#
# SPDX-License-Identifier: MPL-2.0

# Fetches the fonts the app bundles, and their license, into <folder> (web/fonts): Gen Interface JP v0.8.0
# (yamatoiizuka/gen-interface-jp) in Regular, Medium and SemiBold, the files of Gasho's desktop app, from
# 4rtofl/Gasho.GPUI at the commit below (the font's own release is one zip of 59 MB), checked against the SHA-256 below.
# The fonts are not kept in git, so that the repository does not grow by 18 MB with each version (CONTRIBUTING.md,
# "フォント").
#
#   fetch-font.sh <folder>
set -euo pipefail
dest="$1"
mkdir -p "$dest"

commit=eb28ba8bb512405dc2b5cc6b28b87b33791edf2f
base="https://raw.githubusercontent.com/4rtofl/Gasho.GPUI/$commit/assets"

fetch() {
  local path="$1" name="$2" sha256="$3"
  curl -fsSL --retry 3 -o "$dest/$name" "$base/$path"
  echo "$sha256  $dest/$name" | sha256sum -c -
}

# Both the Latin letters and the Japanese, 6.2 MB each.
fetch fonts/GenInterfaceJP-Regular.ttf GenInterfaceJP-Regular.ttf \
  45fd1233db5c0030c65e09b84ee521fce6e828b3ccedcdc93709d291aabc5988
fetch fonts/GenInterfaceJP-Medium.ttf GenInterfaceJP-Medium.ttf \
  a4d51b49fa38764b9a71948639421f0f776b1b07deef4677b78caecb397cd8ff
fetch fonts/GenInterfaceJP-SemiBold.ttf GenInterfaceJP-SemiBold.ttf \
  44aac48314c57099ef821b5b63d6594b62e3295accefe7cdc70152509500aaec
# SIL Open Font License 1.1, which the font asks to go with it.
fetch licenses/gen-interface-jp-OFL.txt GenInterfaceJP-OFL.txt \
  01c53a388c44235eb340c6f548142fab1703fa44efcc85a098e54cf534c9f2ab
