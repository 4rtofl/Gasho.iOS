// SPDX-FileCopyrightText: 2026 4rtofl
//
// SPDX-License-Identifier: MPL-2.0

//! How smoothly the screen scrolled, from the frames GPUI drew meanwhile, and the values the screen shows of it. They
//! are there to tell from a screenshot whether a scroll that is not smooth is due to the page's own work (a long
//! `draw`) or to WebKit and the GPU (short `draw`s far apart).

use gpui::{Bounds, Pixels};

/// How long the screen stands still, in ms, before the next movement counts as another scroll.
pub const SCROLL_STOP_MS: f64 = 250.;

/// A frame GPUI drew. Times are in ms.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Frame {
    /// When its animation frame started.
    pub start: f64,
    /// How long the page took to draw it: the CPU's part (wasm), not the GPU's.
    pub draw: f64,
    /// Whether the screen had moved since the frame before it.
    pub moved: bool,
}

/// How the frames of one scroll came. Times are in ms.
#[derive(Clone, Debug, PartialEq)]
pub struct ScrollStats {
    pub frames: usize,
    pub fps: f64,
    /// The longest time from the start of a frame to the start of the next.
    pub longest_interval: f64,
    pub draw_mean: f64,
    pub draw_max: f64,
}

impl ScrollStats {
    /// The last scroll in `frames` (in the order they were drawn) that has two frames or more.
    pub fn of_last_scroll(_frames: &[Frame]) -> Option<Self> {
        None
    }
}

/// The rows of the screen's 「スクロール」: `stats` of the last scroll, whether the phone is in Low Power Mode as far as
/// the shell told, and the part of the screen that nothing covers.
pub fn scroll_rows(
    _stats: Option<&ScrollStats>,
    _low_power: Option<bool>,
    _visible: Bounds<Pixels>,
    _screen_height: Pixels,
) -> [(&'static str, String); 5] {
    [
        "fps",
        "いちばん長い間隔",
        "描画の時間",
        "低電力モード",
        "見えている範囲",
    ]
    .map(|label| (label, "まだ".to_string()))
}

#[cfg(test)]
mod tests {
    use gpui::{point, px, size};

    use super::*;

    fn moved(start: f64, draw: f64) -> Frame {
        Frame {
            start,
            draw,
            moved: true,
        }
    }

    fn still(start: f64, draw: f64) -> Frame {
        Frame {
            start,
            draw,
            moved: false,
        }
    }

    #[test]
    fn the_frames_of_a_scroll_give_its_fps_longest_interval_and_drawing_time() {
        // Once, a frame came 100 ms after the one before it.
        let frames = [
            moved(1000., 4.),
            moved(1016., 5.),
            moved(1033., 6.),
            moved(1050., 20.),
            moved(1150., 5.),
            moved(1166., 5.),
        ];
        let stats = ScrollStats::of_last_scroll(&frames).expect("six frames");
        assert_eq!(stats.frames, 6);
        // Five intervals in 166 ms.
        assert!((stats.fps - 30.12).abs() < 0.01, "{stats:?}");
        assert_eq!(stats.longest_interval, 100.);
        assert_eq!(stats.draw_mean, 7.5);
        assert_eq!(stats.draw_max, 20.);
    }

    #[test]
    fn a_frame_or_none_gives_nothing() {
        assert_eq!(ScrollStats::of_last_scroll(&[]), None);
        assert_eq!(ScrollStats::of_last_scroll(&[moved(1000., 4.)]), None);
        assert_eq!(ScrollStats::of_last_scroll(&[still(1000., 4.), still(1016., 4.)]), None);
    }

    #[test]
    fn only_the_last_scroll_counts() {
        let frames = [
            moved(0., 30.),
            moved(100., 30.),
            // The screen stood still for more than SCROLL_STOP_MS, drawn once a second meanwhile.
            still(1000., 9.),
            moved(2000., 4.),
            // Drawn during the scroll, though the screen had not moved since the frame before: a frame like the others.
            still(2020., 4.),
            moved(2040., 4.),
            // After the scroll.
            still(3000., 50.),
        ];
        assert_eq!(
            ScrollStats::of_last_scroll(&frames),
            Some(ScrollStats {
                frames: 3,
                fps: 50.,
                longest_interval: 20.,
                draw_mean: 4.,
                draw_max: 4.,
            })
        );
        // A jump of one frame (the screen brought the input into view) does not hide the scroll before it.
        let mut frames = frames.to_vec();
        frames.push(moved(4000., 4.));
        assert_eq!(ScrollStats::of_last_scroll(&frames).map(|stats| stats.frames), Some(3));
    }

    #[test]
    fn a_frame_slow_to_draw_does_not_end_the_scroll() {
        let slow = SCROLL_STOP_MS + 150.;
        let frames = [moved(0., 5.), moved(16., slow), moved(20. + slow, 5.)];
        let stats = ScrollStats::of_last_scroll(&frames).expect("three frames");
        assert_eq!(stats.frames, 3);
        assert_eq!(stats.longest_interval, 4. + slow);
        assert_eq!(stats.draw_max, slow);
    }

    #[test]
    fn the_rows_say_the_values() {
        let visible = Bounds::new(point(px(0.), px(59.)), size(px(390.), px(449.)));
        let stats = ScrollStats {
            frames: 6,
            fps: 30.12,
            longest_interval: 100.,
            draw_mean: 7.52,
            draw_max: 20.,
        };
        let rows = |stats, low_power| scroll_rows(stats, low_power, visible, px(844.)).map(|(_, value)| value);
        assert_eq!(
            rows(Some(&stats), Some(true)),
            [
                "30.1 fps（6 フレーム）",
                "100 ms",
                "平均 7.5 ms・最大 20 ms（CPU の分だけ。GPU の分は入らない）",
                "オン（WebKit の上限は約 30 fps）",
                "高さ 449 px（上 59〜下 508、画面の高さ 844）",
            ]
        );
        let before = rows(None, None);
        assert_eq!(before[..4], ["まだ"; 4]);
        assert_eq!(rows(None, Some(false))[3], "オフ（WebKit の上限は約 60 fps）");
    }
}
