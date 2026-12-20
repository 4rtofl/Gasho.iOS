// SPDX-FileCopyrightText: 2026 4rtofl
//
// SPDX-License-Identifier: MPL-2.0

//! The prototype's plugin (4rtofl/Gasho.iOS#2). It calls the host's one function and returns a flat tree of parts,
//! which the GPUI page draws. ci/check-events.py expects the 7 parts built here (`EXPECTED_PLUGIN_PARTS`).

wit_bindgen::generate!({
    world: "plugin",
    path: "wit",
});

use exports::gasho::poc::ui::{Guest, Kind, Part};
use gasho::poc::host;

struct Plugin;

impl Guest for Plugin {
    fn render() -> Vec<Part> {
        let part = |id, parent, kind, text: &str| Part {
            id,
            parent,
            kind,
            text: text.to_string(),
        };
        vec![
            part(0, None, Kind::Heading, "プラグインの component から"),
            part(1, None, Kind::Text, &host::greet("Gasho")),
            part(
                2,
                None,
                Kind::Text,
                "この部品の木は WIT の component が返し、GPUI が描いています 🧩",
            ),
            part(3, None, Kind::Row, ""),
            part(4, Some(3), Kind::Chip, "WIT"),
            part(5, Some(3), Kind::Chip, "jco"),
            part(6, Some(3), Kind::Chip, "同期の関数だけ"),
        ]
    }
}

export!(Plugin);
