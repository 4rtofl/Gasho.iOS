// SPDX-FileCopyrightText: 2026 4rtofl
//
// SPDX-License-Identifier: MPL-2.0

//! The part of the page that does not need the browser: how its screen scrolls. `main.rs` builds only for wasm32; this
//! builds on Linux too, so that CI can move a finger over it in GPUI's test window (the `web` job).

use gpui::{Div, Stateful, div, prelude::*};

/// The screen's scroll area: `content`, taller than the screen, moves up and down under a finger.
///
/// `restrict_scroll_to_axis`: without it, GPUI takes a movement sideways for one down in an area that only scrolls down
/// (made for a mouse's wheel), so a sideways swipe moved the screen (4rtofl/Gasho.Epic#1562).
pub fn screen_scroll(content: impl IntoElement) -> Stateful<Div> {
    div()
        .id("scroll")
        .size_full()
        .overflow_y_scroll()
        .restrict_scroll_to_axis()
        .child(content)
}

#[cfg(test)]
mod tests {
    use std::thread::sleep;
    use std::time::Duration;

    use gpui::{
        Context, Pixels, Point, ScrollHandle, TestAppContext, TouchEvent, TouchId, TouchPhase, VisualTestContext,
        Window, point, px,
    };

    use super::*;

    /// Between two touch events, and between two frames. GPUI reads a finger's speed off the real clock.
    const TICK: Duration = Duration::from_millis(8);
    /// How far the finger goes at each of its moves: 100 px in all, faster and faster, as a flick.
    const STEPS: [f32; 5] = [10., 15., 20., 25., 30.];
    /// Where the screen is before the swipe: far from both ends, so that it can move either way.
    const START: f32 = -3000.;

    struct Screen {
        scroll: ScrollHandle,
    }

    impl Render for Screen {
        fn render(&mut self, _: &mut Window, _: &mut Context<Self>) -> impl IntoElement {
            div()
                .size_full()
                .child(screen_scroll(div().w_full().h(px(10_000.))).track_scroll(&self.scroll))
        }
    }

    /// The screen's offset when the finger left it, and once the fling after that has run for some frames.
    #[derive(Debug)]
    struct Swiped {
        released: Point<Pixels>,
        flung: Point<Pixels>,
    }

    /// Puts a finger on a new screen, moves it along `direction` and lifts it while it still moves.
    fn swipe(direction: Point<f32>) -> Swiped {
        let mut app = TestAppContext::single();
        let scroll = ScrollHandle::new();
        let (_, cx) = app.add_window_view(|_, _| Screen { scroll: scroll.clone() });
        scroll.set_offset(point(px(0.), px(START)));

        let touch = |cx: &mut VisualTestContext, phase, position| {
            cx.simulate_event(TouchEvent {
                id: TouchId(1),
                phase,
                position,
                predicted_position: None,
                force: None,
            });
        };
        let mut position = point(px(500.), px(500.));
        touch(cx, TouchPhase::Started, position);
        for step in STEPS {
            sleep(TICK);
            position += point(px(direction.x * step), px(direction.y * step));
            touch(cx, TouchPhase::Moved, position);
        }
        touch(cx, TouchPhase::Ended, position);
        let released = scroll.offset();

        for _ in 0..10 {
            sleep(TICK);
            let callbacks = cx.update(|window, cx| window.simulate_next_frame(cx));
            assert!(callbacks > 0, "the finger left at speed, so GPUI flings");
            cx.run_until_parked();
        }
        Swiped {
            released,
            flung: scroll.offset(),
        }
    }

    // 4rtofl/Gasho.Epic#1562: the screen went up and down under a finger that moved sideways.
    #[test]
    fn a_finger_moving_sideways_does_not_move_the_screen() {
        // A real finger does not move quite level.
        for direction in [point(-1., 0.1), point(1., 0.1)] {
            let swiped = swipe(direction);
            let start = point(px(0.), px(START));
            assert_eq!(swiped.released, start, "under the finger, toward {direction:?}");
            assert_eq!(swiped.flung, start, "after the finger left, toward {direction:?}");
        }
    }

    #[test]
    fn a_finger_moving_up_or_down_scrolls_the_screen() {
        for (direction, sign) in [(point(0.1, -1.), -1.), (point(0.1, 1.), 1.)] {
            let swiped = swipe(direction);
            let moved = STEPS.iter().sum::<f32>() * sign;
            assert_eq!(swiped.released, point(px(0.), px(START + moved)), "with the finger");
            let flung = f32::from(swiped.flung.y - swiped.released.y) * sign;
            assert!(flung > 0., "on after the finger left: {swiped:?}");
        }
    }
}
