# SPDX-FileCopyrightText: 2026 4rtofl
#
# SPDX-License-Identifier: MPL-2.0

"""Gives egpui GPUI's clock on the web, in an unpacked copy of its crate (ci/patch-egpui.sh).

egpui 0.3.5 keeps `std::time::Instant` and compares it with GPUI's clock (`cx.background_executor().now()`), which on
the web is `web_time::Instant`: it does not compile for wasm32-unknown-unknown, and `std::time::Instant::now()` panics
there at run time. This takes `Instant` out of every `use std::...` and `std::time::...` and uses web_time's (std's own
on other targets); `Duration` and the rest stay std's. It fails if `std::time::Instant` is left anywhere. It also gives
the crate web-time as a dependency, at the version gpui_scheduler asks for, so that both name the same type.

A stopgap for the prototype (4rtofl/Gasho.iOS#2) until egpui does this itself (CONTRIBUTING.md, "egpui の時計").

  patch-egpui.py <unpacked egpui crate> <web-time version>
"""

import pathlib
import re
import sys


def split_items(text):
    """The items of a `use` group, split at the commas outside braces."""
    items, depth, start = [], 0, 0
    for at, char in enumerate(text):
        if char == "{":
            depth += 1
        elif char == "}":
            depth -= 1
        elif char == "," and depth == 0:
            items.append(text[start:at].strip())
            start = at + 1
    items.append(text[start:].strip())
    return [item for item in items if item]


def rewrite_group(match):
    """`use std::time::{.., Instant, ..};` and `use std::{.., time::Instant, time::{.., Instant}, ..};`."""
    indent, path, group = match.group(1), match.group(2), match.group(3)
    items = split_items(group)
    kept, took = [], False
    for item in items:
        if path == "std::time":
            if item == "Instant":
                took = True
                continue
        elif item == "time::Instant":
            took = True
            continue
        elif item.startswith("time::{"):
            inner = split_items(item[len("time::{") : -1])
            if "Instant" in inner:
                took = True
                inner.remove("Instant")
                if inner:
                    kept.append(f"time::{{{', '.join(inner)}}}")
                continue
        kept.append(item)
    if not took:
        return match.group(0)
    lines = [f"{indent}use {path}::{{{', '.join(kept)}}};"] if kept else []
    lines.append(f"{indent}use web_time::Instant;")
    return "\n".join(lines)


def patch_source(text):
    text = re.sub(r"(?m)^([ \t]*)use (std::time|std)::\{([^;]*)\};", rewrite_group, text)
    text = re.sub(r"(?m)^([ \t]*)use std::time::Instant;", r"\1use web_time::Instant;", text)
    return re.sub(r"\bstd::time::Instant\b", "web_time::Instant", text)


# `std::time::Instant` in any spelling: the full path, or `Instant` inside a std `time` group.
LEFT = re.compile(r"std::time::Instant\b|use std::[^;]*(?<!web_)time::\{[^}]*\bInstant\b|use std::[^;]*\btime::Instant\b")


def main():
    root, web_time = pathlib.Path(sys.argv[1]), sys.argv[2]
    changed = 0
    for path in sorted((root / "src").rglob("*.rs")):
        text = path.read_text(encoding="utf-8")
        patched = patch_source(text)
        if patched != text:
            path.write_text(patched, encoding="utf-8")
            changed += 1
    left = [str(path) for path in (root / "src").rglob("*.rs") if LEFT.search(path.read_text(encoding="utf-8"))]
    if left:
        print(f"std::time::Instant is still used in: {', '.join(left)}", file=sys.stderr)
        return 1
    manifest = root / "Cargo.toml"
    manifest.write_text(
        manifest.read_text(encoding="utf-8") + f'\n[dependencies.web-time]\nversion = "{web_time}"\n', encoding="utf-8"
    )
    print(f"egpui: GPUI's clock in {changed} files, web-time {web_time}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
