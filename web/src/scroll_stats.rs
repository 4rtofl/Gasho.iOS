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
    pub fn of_last_scroll(frames: &[Frame]) -> Option<Self> {
        let mut end = frames.len();
        loop {
            let last = frames[..end].iter().rposition(|frame| frame.moved)?;
            let mut first = last;
            for (index, frame) in frames[..last].iter().enumerate().rev() {
                if !frame.moved {
                    continue;
                }
                // From the end of its drawing: a frame slow to draw is part of the scroll.
                if frames[first].start - (frame.start + frame.draw) > SCROLL_STOP_MS {
                    break;
                }
                first = index;
            }
            if first < last {
                return Some(Self::of(&frames[first..=last]));
            }
            end = first;
        }
    }

    /// Of `frames`, two or more.
    fn of(frames: &[Frame]) -> Self {
        let intervals = || frames.windows(2).map(|pair| pair[1].start - pair[0].start);
        let draws = || frames.iter().map(|frame| frame.draw);
        // The clock's step is 1 ms.
        let duration = intervals().sum::<f64>().max(1.);
        Self {
            frames: frames.len(),
            fps: (frames.len() - 1) as f64 * 1000. / duration,
            longest_interval: intervals().fold(0., f64::max),
            draw_mean: draws().sum::<f64>() / frames.len() as f64,
            draw_max: draws().fold(0., f64::max),
        }
    }
}

/// The rows of the screen's 「スクロール」: `stats` of the last scroll, whether the phone is in Low Power Mode as far as
/// the shell told, and the part of the screen that nothing covers.
pub fn scroll_rows(
    stats: Option<&ScrollStats>,
    low_power: Option<bool>,
    visible: Bounds<Pixels>,
    screen_height: Pixels,
) -> [(&'static str, String); 5] {
    let of_stats = |text: fn(&ScrollStats) -> String| stats.map_or_else(|| "まだ".to_string(), text);
    [
        (
            "fps",
            of_stats(|stats| format!("{:.1} fps（{} フレーム）", stats.fps, stats.frames)),
        ),
        (
            "いちばん長い間隔",
            of_stats(|stats| format!("{:.0} ms", stats.longest_interval)),
        ),
        (
            "描画の時間",
            of_stats(|stats| {
                format!(
                    "平均 {:.1} ms・最大 {:.0} ms（CPU の分だけ。GPU の分は入らない）",
                    stats.draw_mean, stats.draw_max
                )
            }),
        ),
        (
            "低電力モード",
            match low_power {
                Some(true) => "オン（WebKit の上限は約 30 fps）",
                Some(false) => "オフ（WebKit の上限は約 60 fps）",
                None => "まだ",
            }
            .to_string(),
        ),
        (
            "見えている範囲",
            format!(
                "高さ {:.0} px（上 {:.0}〜下 {:.0}、画面の高さ {:.0}）",
                f32::from(visible.size.height),
                f32::from(visible.top()),
                f32::from(visible.bottom()),
                f32::from(screen_height)
            ),
        ),
    ]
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
