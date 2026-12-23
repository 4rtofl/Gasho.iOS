// SPDX-FileCopyrightText: 2026 4rtofl
//
// SPDX-License-Identifier: MPL-2.0

//! The part of the page that does not need the browser: how its screen is laid out and scrolls, and how smoothly it did
//! (`scroll_stats`). `main.rs` builds only for wasm32; this builds on Linux too, so that CI can move a finger over it
//! and bring up a keyboard in GPUI's test window (the `web` job).

mod scroll_stats;

use std::cell::Cell;
use std::rc::Rc;

use gpui::{
    Bounds, Div, Hsla, Pixels, ScrollHandle, SharedString, Stateful, Window, WindowOptions, div, point, prelude::*, px,
};

pub use scroll_stats::{Frame, SCROLL_STOP_MS, ScrollStats, scroll_rows};

/// How the page opens its window.
///
/// `inactive_frame_interval`: GPUI draws a window in the background at 30 fps at most, and on the web takes it for one
/// while `document.hasFocus()` is false. WKWebView says so until the page is touched
/// (<https://bugs.webkit.org/show_bug.cgi?id=226025>), so the first scroll was not smooth (4rtofl/Gasho.Epic#1572).
pub fn window_options() -> WindowOptions {
    WindowOptions {
        inactive_frame_interval: None,
        ..WindowOptions::default()
    }
}

/// The whole window, with `content` in the part of it that nothing covers: neither the notch and the home indicator,
/// nor the keyboard, which GPUI's web platform leaves out of `window.insets()` (it only shrinks the visual viewport).
pub fn screen(content: impl IntoElement, window: &Window) -> Div {
    let visible = window.fully_visible_bounds();
    let whole = window.viewport_size();
    div()
        .size_full()
        .pt(visible.top())
        .pb((whole.height - visible.bottom()).max(px(0.)))
        .pl(visible.left())
        .pr((whole.width - visible.right()).max(px(0.)))
        .child(content)
}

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

/// Brings a text input of a [`screen_scroll`] into view when it takes the focus, and when something (the keyboard) then
/// covers more of the screen. Only then: a finger can still scroll away from it.
#[derive(Clone)]
pub struct KeepInView {
    scroll: ScrollHandle,
    /// As of the last frame.
    seen: Rc<Cell<Seen>>,
}

#[derive(Clone, Copy, Default)]
struct Seen {
    visible: Bounds<Pixels>,
    focused: bool,
}

impl KeepInView {
    /// For an input in the area that tracks `scroll`.
    pub fn new(scroll: &ScrollHandle) -> Self {
        Self {
            scroll: scroll.clone(),
            seen: Rc::default(),
        }
    }

    /// `input`, as wide as its parent. `focused`: whether it has the focus.
    pub fn wrap(&self, input: impl IntoElement, focused: bool) -> Div {
        let Self { scroll, seen } = self.clone();
        div()
            .flex()
            .flex_col()
            .on_children_prepainted(move |children, window, _| {
                let visible = window.fully_visible_bounds();
                let before = seen.replace(Seen { visible, focused });
                let covered = visible.top() > before.visible.top() || visible.bottom() < before.visible.bottom();
                let Some(input) = children.first() else {
                    return;
                };
                if !focused || (before.focused && !covered) {
                    return;
                }
                let offset = scroll.offset();
                let y = (offset.y + way_into_view(*input, visible)).clamp(-scroll.max_offset().y, px(0.));
                if y != offset.y {
                    scroll.set_offset(point(offset.x, y));
                    // This frame is laid out at the old offset, and set_offset does not ask for another.
                    window.on_next_frame(|window, _| window.refresh());
                }
            })
            .child(input)
    }
}

/// How far down `input` has to move to be within `visible`, with some room around it.
fn way_into_view(input: Bounds<Pixels>, visible: Bounds<Pixels>) -> Pixels {
    let room = px(12.).min((visible.size.height - input.size.height) / 2.).max(px(0.));
    let above = visible.top() + room - input.top();
    let below = input.bottom() + room - visible.bottom();
    if above > px(0.) {
        above
    } else if below > px(0.) {
        -below
    } else {
        px(0.)
    }
}

/// A value the screen shows, after its label. `min_w_0`: without it, the value is at least as wide as its text on one
/// line, and goes on past the right edge of the screen instead of wrapping.
pub fn value_row(label: &'static str, value: impl Into<SharedString>, label_color: Hsla) -> Div {
    div()
        .flex()
        .flex_row()
        .gap_3()
        .child(div().w(px(132.)).flex_none().text_color(label_color).child(label))
        .child(
            div()
                .debug_selector(|| "value".into())
                .flex_1()
                .min_w_0()
                .child(value.into()),
        )
}

#[cfg(test)]
mod tests {
    use std::thread::sleep;
    use std::time::Duration;

    use gpui::{
        Bounds, Context, FocusHandle, Pixels, Point, ScrollHandle, Size, TestAppContext, TouchEvent, TouchId,
        TouchPhase, VisualTestContext, Window, point, px, size,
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

        finger(cx, point(px(500.), px(500.)), direction);
        let released = scroll.offset();

        for _ in 0..10 {
            sleep(TICK);
            assert!(next_frame(cx) > 0, "the finger left at speed, so GPUI flings");
        }
        Swiped {
            released,
            flung: scroll.offset(),
        }
    }

    /// Puts a finger at `position`, moves it along `direction` and lifts it while it still moves.
    fn finger(cx: &mut VisualTestContext, mut position: Point<Pixels>, direction: Point<f32>) {
        let touch = |cx: &mut VisualTestContext, phase, position| {
            cx.simulate_event(TouchEvent {
                id: TouchId(1),
                phase,
                position,
                predicted_position: None,
                force: None,
            });
        };
        touch(cx, TouchPhase::Started, position);
        for step in STEPS {
            sleep(TICK);
            position += point(px(direction.x * step), px(direction.y * step));
            touch(cx, TouchPhase::Moved, position);
        }
        touch(cx, TouchPhase::Ended, position);
    }

    /// Runs what waits for the next frame, and draws if anything changed. Gives how much waited.
    fn next_frame(cx: &mut VisualTestContext) -> usize {
        let callbacks = cx.update(|window, cx| window.simulate_next_frame(cx));
        cx.run_until_parked();
        callbacks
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

    /// A phone's screen, its part between the notch and the home indicator, and that part above a keyboard.
    const PHONE: Size<Pixels> = size(px(390.), px(844.));
    const OPEN: Bounds<Pixels> = Bounds {
        origin: point(px(0.), px(59.)),
        size: size(px(390.), px(751.)),
    };
    const WITH_KEYBOARD: Bounds<Pixels> = Bounds {
        origin: point(px(0.), px(59.)),
        size: size(px(390.), px(449.)),
    };

    /// A screen with a text input in the middle of its content. A plain focusable box stands for the input: egpui does
    /// not build here (web/Cargo.toml).
    struct Form {
        scroll: ScrollHandle,
        in_view: KeepInView,
        focus: FocusHandle,
    }

    impl Render for Form {
        fn render(&mut self, window: &mut Window, _: &mut Context<Self>) -> impl IntoElement {
            let filler = || div().flex_none().h(px(1500.));
            let input = div()
                .debug_selector(|| "input".into())
                .track_focus(&self.focus)
                .flex_none()
                .h(px(44.));
            let content = div()
                .w_full()
                .flex()
                .flex_col()
                .child(filler())
                .child(self.in_view.wrap(input, self.focus.is_focused(window)))
                .child(filler());
            screen(screen_scroll(content).track_scroll(&self.scroll), window)
        }
    }

    /// Opens a [`Form`] on a phone without a keyboard, its input `top` below the top of the screen.
    fn open_form(app: &mut TestAppContext, top: f32) -> (ScrollHandle, FocusHandle, &mut VisualTestContext) {
        let scroll = ScrollHandle::new();
        let (form, cx) = app.add_window_view(|_, cx| Form {
            scroll: scroll.clone(),
            in_view: KeepInView::new(&scroll),
            focus: cx.focus_handle(),
        });
        let focus = form.read_with(cx, |form, _| form.focus.clone());
        cx.simulate_resize(PHONE);
        show(cx, OPEN);
        let input = input(cx);
        scroll.set_offset(scroll.offset() + point(px(0.), px(top) - input.top()));
        redraw(cx);
        (scroll, focus, cx)
    }

    /// Leaves `visible` of the screen in view, as a keyboard that opens or closes does.
    fn show(cx: &mut VisualTestContext, visible: Bounds<Pixels>) {
        let window = cx.update(|window, _| window.window_handle());
        cx.simulate_window_visual_viewport_change(window, visible);
        redraw(cx);
    }

    /// Draws the screen again, and the frames it asks for by that.
    fn redraw(cx: &mut VisualTestContext) {
        cx.update(|window, _| window.refresh());
        for _ in 0..3 {
            next_frame(cx);
        }
    }

    fn input(cx: &mut VisualTestContext) -> Bounds<Pixels> {
        cx.debug_bounds("input").expect("the input is drawn")
    }

    #[track_caller]
    fn assert_in_view(input: Bounds<Pixels>, visible: Bounds<Pixels>) {
        assert!(
            input.top() >= visible.top() && input.bottom() <= visible.bottom(),
            "the input ({:?} to {:?}) is within {:?} to {:?}",
            input.top(),
            input.bottom(),
            visible.top(),
            visible.bottom(),
        );
    }

    // 4rtofl/Gasho.Epic#1572: the keyboard covered the input it was for.
    #[test]
    fn the_keyboard_does_not_cover_the_input_with_the_focus() {
        let mut app = TestAppContext::single();
        let (_, focus, cx) = open_form(&mut app, 700.);
        cx.update(|window, cx| window.focus(&focus, cx));
        redraw(cx);
        assert_eq!(input(cx).top(), px(700.), "in view already, so the screen stays");

        show(cx, WITH_KEYBOARD);
        assert_in_view(input(cx), WITH_KEYBOARD);
    }

    #[test]
    fn an_input_that_takes_the_focus_comes_into_view() {
        // Under the keyboard, and half above the top.
        for top in [700., 40.] {
            let mut app = TestAppContext::single();
            let (_, focus, cx) = open_form(&mut app, top);
            show(cx, WITH_KEYBOARD);
            assert_eq!(input(cx).top(), px(top), "without the focus, the screen stays");

            cx.update(|window, cx| window.focus(&focus, cx));
            redraw(cx);
            assert_in_view(input(cx), WITH_KEYBOARD);
        }
    }

    #[test]
    fn the_screen_gets_its_room_back_when_the_keyboard_closes() {
        let mut app = TestAppContext::single();
        let (scroll, focus, cx) = open_form(&mut app, 700.);
        cx.update(|window, cx| window.focus(&focus, cx));
        redraw(cx);
        assert_eq!(scroll.bounds(), OPEN);

        show(cx, WITH_KEYBOARD);
        assert_eq!(scroll.bounds(), WITH_KEYBOARD);

        show(cx, OPEN);
        assert_eq!(scroll.bounds(), OPEN);
    }

    #[test]
    fn a_finger_can_scroll_away_from_the_input_above_the_keyboard() {
        let mut app = TestAppContext::single();
        let (scroll, focus, cx) = open_form(&mut app, 700.);
        cx.update(|window, cx| window.focus(&focus, cx));
        show(cx, WITH_KEYBOARD);
        assert_in_view(input(cx), WITH_KEYBOARD);

        // Down, which takes the input under the keyboard.
        let before = scroll.offset().y;
        finger(cx, point(px(195.), px(300.)), point(0.1, 1.));
        let moved = before + px(STEPS.iter().sum());
        assert_eq!(scroll.offset().y, moved, "with the finger");
        for _ in 0..3 {
            sleep(TICK);
            redraw(cx);
        }
        assert!(scroll.offset().y >= moved, "the screen was pulled back to the input");
        assert!(input(cx).bottom() > WITH_KEYBOARD.bottom());
    }

    // 4rtofl/Gasho.Epic#1572: WKWebView says the page has no focus until it is touched, which GPUI takes for a window in
    // the background and draws at 30 fps.
    #[test]
    fn a_window_that_is_not_active_draws_as_often() {
        assert_eq!(window_options().inactive_frame_interval, None);
    }

    /// A value in the screen's content, with the content's margins.
    struct Value(&'static str);

    impl Render for Value {
        fn render(&mut self, window: &mut Window, _: &mut Context<Self>) -> impl IntoElement {
            let section = div().flex().flex_col().child(value_row("label", self.0, gpui::black()));
            let content = div().w_full().flex().flex_col().px_5().child(section);
            screen(screen_scroll(content), window)
        }
    }

    // 4rtofl/Gasho.Epic#1572: long values went on past the right edge of the screen.
    #[test]
    fn a_long_value_wraps_within_the_screen() {
        let mut app = TestAppContext::single();
        let mut value = |text| {
            let (_, cx) = app.add_window_view(|_, _| Value(text));
            cx.simulate_resize(PHONE);
            cx.run_until_parked();
            cx.debug_bounds("value").expect("the value is drawn")
        };
        let line = value("short").size.height;
        for text in [
            "はい（navigator.gpu：あり、crossOriginIsolated：いいえ）",
            "a value with spaces that is much wider than the screen of a phone",
            "gasho-canary-1766448000000-without-any-place-to-break-the-line",
        ] {
            let value = value(text);
            // The content's margin is 20 px.
            assert!(
                value.right() <= PHONE.width - px(20.),
                "{text}: up to {:?}",
                value.right()
            );
            assert!(value.size.height >= line * 2., "{text}: {:?} high", value.size.height);
        }
    }
}
