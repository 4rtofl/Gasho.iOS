// SPDX-FileCopyrightText: 2026 4rtofl
//
// SPDX-License-Identifier: MPL-2.0

//! The prototype's page (4rtofl/Gasho.iOS#2): GPUI built for the web (wasm32, one thread on stable Rust), drawn with
//! WebGPU or WebGL2 inside the Swift shell's WKWebView.
//!
//! One screen of EGPUI's components, the same things as the native proof of concept (4rtofl/gpui-mobile, `poc/egpui`)
//! so the two can be compared on a phone: Japanese text, emoji, EGPUI's icons, typing Japanese into a `TextInput`, and
//! memory. It also shows what decides whether this shape can work on iOS: the graphics backend, whether the page is a
//! secure context, the wasm memory, the time from the app's launch to the first frame, and how smoothly the screen last
//! scrolled. Below them, it draws the tree of parts a plugin's WIT component returns (plugin/), and it writes a value
//! to the Keychain and reads it back through the shell.
//!
//! The page talks to the shell only through `web/index.js` (`globalThis.gashoPoc`): a notification and the Keychain go
//! through `globalThis.gashoHost` (`web/host.mjs`), and the first frame and the values shown here to the shell's log.

use std::borrow::Cow;
use std::cell::RefCell;
use std::rc::Rc;
use std::time::Duration;

use egpui::{ActiveTheme, Button, ButtonVariant, Icon, IconName, TextInput};
use gasho_ios_web::{
    Frame, KeepInView, SCROLL_STOP_MS, ScrollStats, screen, screen_scroll, scroll_rows, window_options,
};
use gpui::{
    App, Context, Entity, FocusHandle, FontWeight, Pixels, ScrollHandle, SharedString, Window, div, prelude::*, px,
    relative,
};
use serde::{Deserialize, Serialize};
use wasm_bindgen::{JsCast, JsValue};
use wasm_bindgen_futures::JsFuture;

/// What `web/index.js` puts on `globalThis.gashoPoc` before it starts this module.
mod bridge {
    use wasm_bindgen::prelude::*;

    #[wasm_bindgen]
    extern "C" {
        /// `performance.now()`: milliseconds since the page started loading.
        #[wasm_bindgen(js_namespace = gashoPoc)]
        pub fn now() -> f64;

        /// Notes the time of a step of the start, for the diagnostics.
        #[wasm_bindgen(js_namespace = gashoPoc)]
        pub fn mark(name: &str);

        /// The bytes of the fonts the app bundles (an array of `Uint8Array`), fetched from the app's custom scheme.
        /// Only once: the page does not keep them.
        #[wasm_bindgen(js_namespace = gashoPoc, js_name = fontData)]
        pub fn font_data() -> js_sys::Promise;

        /// The browser's side of the graphics as JSON: [`super::Environment`].
        #[wasm_bindgen(js_namespace = gashoPoc)]
        pub fn environment() -> String;

        /// Waits for the first frame drawn at the screen's size (the canvas starts at 1x1), tells the shell, and
        /// resolves to the times as JSON: [`super::FirstFrame`].
        #[wasm_bindgen(js_namespace = gashoPoc, js_name = firstFrame)]
        pub fn first_frame() -> js_sys::Promise;

        /// The parts the plugin's component returned, as JSON: a list of [`super::PluginPart`].
        #[wasm_bindgen(js_namespace = gashoPoc, js_name = pluginParts, catch)]
        pub fn plugin_parts() -> Result<String, JsValue>;

        /// Has the shell save `value` in the settings, in the Keychain, then read them back; resolves to the value read.
        #[wasm_bindgen(js_namespace = gashoPoc, js_name = keychainRoundTrip)]
        pub fn keychain_round_trip(value: &str) -> js_sys::Promise;

        /// Has the shell post a local notification (asking for permission first); resolves to what happened.
        #[wasm_bindgen(js_namespace = gashoPoc)]
        pub fn notify(title: &str, body: &str) -> js_sys::Promise;

        /// Tells the shell the values this screen shows (JSON), for CI to check.
        #[wasm_bindgen(js_namespace = gashoPoc)]
        pub fn report(json: &str);

        /// The shell's own memory, as it last pushed it to the page (empty until it has).
        #[wasm_bindgen(js_namespace = gashoPoc, js_name = shellMemory)]
        pub fn shell_memory() -> String;

        /// Whether the phone is in Low Power Mode, as the shell last pushed it (`None` until it has).
        #[wasm_bindgen(js_namespace = gashoPoc, js_name = lowPower)]
        pub fn low_power() -> Option<bool>;

        /// Tells the page that GPUI draws this animation frame, and whether the screen moved since the one before. The
        /// page times the frames of a scroll.
        #[wasm_bindgen(js_namespace = gashoPoc)]
        pub fn drew(moved: bool);

        /// The frames of the scrolls since the last call, once the screen has not moved for `stop_ms` (else none):
        /// three numbers each, as in [`gasho_ios_web::Frame`].
        #[wasm_bindgen(js_namespace = gashoPoc, js_name = takeScrollFrames)]
        pub fn take_scroll_frames(stop_ms: f64) -> js_sys::Float64Array;
    }
}

/// Lines that mix the scripts and marks a chat app shows, written for this prototype.
const JAPANESE: [&str; 4] = [
    "今日は雨なので、家でコードを書きます。",
    "ひらがな・カタカナ・漢字・ﾊﾝｶｸｶﾅ・ＺＥＮＫＡＫＵ",
    "記号：、。「」『』【】（）〜！？…",
    "混ぜて：Claude が src/main.rs の 12 行目を直した",
];

/// Emoji with a skin tone, a flag, ZWJ sequences and a variation selector.
const EMOJI: &str = "😀 🎉 👍🏾 🇯🇵 👩‍💻 ❤️ 🍙 🧑‍🤝‍🧑";

/// Icons served by `egpui::Assets`.
const ICONS: [IconName; 6] = [
    IconName::Search,
    IconName::Send,
    IconName::Bell,
    IconName::Lock,
    IconName::Cpu,
    IconName::Timer,
];

/// The font the app bundles in three weights (ci/fetch-font.sh), the one of Gasho's desktop app (4rtofl/Gasho.GPUI,
/// src/ui/fonts.rs). It has both the Latin letters and the Japanese.
const FONT: &str = "Gen Interface JP";

#[derive(Clone, Debug, Default, Deserialize, Serialize)]
#[serde(rename_all = "camelCase")]
struct Environment {
    /// `WebGPU` or `WebGL2`: the context of the canvas GPUI draws on.
    backend: String,
    secure_context: bool,
    /// Whether `navigator.gpu` exists.
    webgpu: bool,
    /// The adapter `navigator.gpu.requestAdapter()` gave, if any.
    webgpu_adapter: Option<String>,
    /// Why GPUI did not draw with WebGPU, when it did not.
    webgpu_error: Option<String>,
    cross_origin_isolated: bool,
}

#[derive(Clone, Debug, Default, Deserialize, Serialize)]
#[serde(rename_all = "camelCase")]
struct FirstFrame {
    /// From the app's process start, as the shell gave it; missing outside the shell.
    since_launch_ms: Option<f64>,
    since_navigation_ms: f64,
}

#[derive(Clone, Debug, Deserialize)]
struct PluginPart {
    id: u32,
    parent: Option<u32>,
    kind: String,
    text: String,
}

#[derive(Clone, Debug, Default, Serialize)]
struct Keychain {
    wrote: Option<String>,
    read: Option<String>,
    error: Option<String>,
}

#[derive(Clone, Debug, Default, Serialize)]
struct PluginReport {
    /// How many parts the component returned.
    returned: Option<usize>,
    /// How many of them the screen's model holds (the tree before it goes to GPUI).
    modeled: Option<usize>,
    error: Option<String>,
}

/// The screen's model of the plugin's parts: the tree the component returned, before it goes to GPUI. Parts of a kind
/// the page does not know are left out.
#[derive(Clone, Debug)]
enum PluginNode {
    Heading(String),
    Text(String),
    Row(Vec<PluginNode>),
    Chip(String),
}

fn plugin_model(parts: &[PluginPart]) -> Vec<PluginNode> {
    fn node(part: &PluginPart, parts: &[PluginPart]) -> Option<PluginNode> {
        Some(match part.kind.as_str() {
            "heading" => PluginNode::Heading(part.text.clone()),
            "text" => PluginNode::Text(part.text.clone()),
            "row" => PluginNode::Row(
                parts
                    .iter()
                    .filter(|child| child.parent == Some(part.id))
                    .filter_map(|child| node(child, parts))
                    .collect(),
            ),
            "chip" => PluginNode::Chip(part.text.clone()),
            _ => return None,
        })
    }
    parts
        .iter()
        .filter(|part| part.parent.is_none())
        .filter_map(|part| node(part, parts))
        .collect()
}

fn model_count(nodes: &[PluginNode]) -> usize {
    nodes
        .iter()
        .map(|node| {
            1 + match node {
                PluginNode::Row(children) => model_count(children),
                _ => 0,
            }
        })
        .sum()
}

/// What the page does as it loads, before GPUI starts: the plugin's parts into the screen's model, and the Keychain
/// round trip; then the early report (4rtofl/Gasho.iOS#2, conditions 2 and 3). It waits for nothing drawn: on GitHub's
/// runners the simulator's Metal host crashes on WebGL's draws, at a different moment each run (ci/check-events.py).
struct Early {
    returned: Option<usize>,
    model: Result<Vec<PluginNode>, String>,
    keychain: RefCell<Keychain>,
}

/// The early report (ci/check-events.py reads it).
#[derive(Serialize)]
struct EarlyReport<'a> {
    early: bool,
    plugin: PluginReport,
    keychain: &'a Keychain,
}

impl Early {
    /// Builds the model, does the Keychain round trip and sends the early report; resolves once it is sent.
    async fn start() -> Rc<Self> {
        let parts = bridge::plugin_parts()
            .map_err(|error| format!("{error:?}"))
            .and_then(|json| serde_json::from_str::<Vec<PluginPart>>(&json).map_err(|error| error.to_string()));
        if let Err(error) = &parts {
            log::error!("gasho-poc: the plugin failed: {error}");
        }
        let early = Rc::new(Self {
            returned: parts.as_ref().ok().map(Vec::len),
            model: parts.map(|parts| plugin_model(&parts)),
            keychain: RefCell::default(),
        });

        let value = format!("gasho-canary-{}", js_sys::Date::now() as u64);
        early.keychain.borrow_mut().wrote = Some(value.clone());
        let result = JsFuture::from(bridge::keychain_round_trip(&value)).await;
        match result {
            Ok(read) => early.keychain.borrow_mut().read = read.as_string(),
            Err(error) => early.keychain.borrow_mut().error = Some(js_error(&error)),
        }
        {
            let keychain = early.keychain.borrow();
            let report = EarlyReport {
                early: true,
                plugin: early.plugin_report(),
                keychain: &keychain,
            };
            match serde_json::to_string(&report) {
                Ok(json) => bridge::report(&json),
                Err(error) => log::error!("gasho-poc: the report did not serialize: {error}"),
            }
        }
        early
    }

    fn plugin_report(&self) -> PluginReport {
        match &self.model {
            Ok(model) => PluginReport {
                returned: self.returned,
                modeled: Some(model_count(model)),
                error: None,
            },
            Err(error) => PluginReport {
                returned: None,
                modeled: None,
                error: Some(error.clone()),
            },
        }
    }
}

/// What the page tells the shell after GPUI's first frame (`shown`): the values the screen shows.
#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct Report<'a> {
    shown: bool,
    #[serde(flatten)]
    environment: &'a Environment,
    first_frame: &'a Option<FirstFrame>,
    wasm_memory_bytes: f64,
    font_load_ms: f64,
    font_error: &'a Option<String>,
    plugin: PluginReport,
    keychain: &'a Keychain,
}

struct Poc {
    focus: FocusHandle,
    scroll: ScrollHandle,
    in_view: KeepInView,
    /// Where the screen was scrolled to in the last frame.
    drawn_at: Pixels,
    scroll_stats: Option<ScrollStats>,
    low_power: Option<bool>,
    input: Entity<TextInput>,
    sent: Vec<SharedString>,
    environment: Environment,
    font_load_ms: f64,
    font_error: Option<String>,
    first_frame: Option<FirstFrame>,
    asked_first_frame: bool,
    /// GPUI ran its first frame (`on_next_frame`).
    gpui_frame: bool,
    rendered: bool,
    early: Rc<Early>,
    notification: Option<SharedString>,
    wasm_memory_bytes: f64,
    shell_memory: SharedString,
}

impl Poc {
    fn new(
        early: Rc<Early>,
        font_load_ms: f64,
        font_error: Option<String>,
        window: &mut Window,
        cx: &mut Context<Self>,
    ) -> Self {
        bridge::mark("window-opened");
        let focus = cx.focus_handle();
        window.focus(&focus, cx);
        let input = cx.new(|cx| TextInput::new(window, cx).placeholder("日本語で入力して「送信」"));
        let scroll = ScrollHandle::new();

        // The memory lines, and the last scroll's once it has stopped, every second.
        cx.spawn(async move |this, cx| {
            loop {
                cx.background_executor().timer(Duration::from_secs(1)).await;
                let updated = this.update(cx, |this, cx| {
                    this.wasm_memory_bytes = wasm_memory_bytes();
                    this.shell_memory = bridge::shell_memory().into();
                    this.low_power = bridge::low_power();
                    if let Some(stats) = ScrollStats::of_last_scroll(&take_scroll_frames()) {
                        this.scroll_stats = Some(stats);
                    }
                    cx.notify();
                });
                if updated.is_err() {
                    break;
                }
            }
        })
        .detach();

        Self {
            focus,
            in_view: KeepInView::new(&scroll),
            scroll,
            drawn_at: px(0.),
            scroll_stats: None,
            low_power: None,
            input,
            sent: Vec::new(),
            environment: Environment::default(),
            font_load_ms,
            font_error,
            first_frame: None,
            asked_first_frame: false,
            gpui_frame: false,
            rendered: false,
            early,
            notification: None,
            wasm_memory_bytes: wasm_memory_bytes(),
            shell_memory: SharedString::default(),
        }
    }

    /// After GPUI's first frame (drawn on a 1x1 canvas, before the screen's size is known): what the browser chose to
    /// draw with and the Keychain round trip, and, apart from them, the wait for a frame drawn at the screen's size.
    fn after_first_frame(&mut self, cx: &mut Context<Self>) {
        self.gpui_frame = true;
        self.environment = serde_json::from_str(&bridge::environment()).unwrap_or_default();
        log::info!("gasho-poc: GPUI's first frame, {:?}", self.environment);

        let promise = bridge::first_frame();
        cx.spawn(async move |this, cx| {
            let result = JsFuture::from(promise).await;
            this.update(cx, |this, cx| match result {
                Ok(times) => {
                    this.first_frame = serde_json::from_str(&times.as_string().unwrap_or_default()).ok();
                    // WebGPU's reason and the adapter come in while the page waits.
                    this.environment = serde_json::from_str(&bridge::environment()).unwrap_or_default();
                    log::info!("gasho-poc: first frame at the screen's size {:?}", this.first_frame);
                    cx.notify();
                }
                Err(error) => log::error!("gasho-poc: no frame at the screen's size: {}", js_error(&error)),
            })
            .ok();
        })
        .detach();

        self.report_shown();
        // Keeps frames coming while the page waits for one at the screen's size.
        cx.notify();
    }

    /// Tells the shell the values the screen shows, after GPUI's first frame (`shown`). CI checks the early report
    /// (Early), not this one.
    fn report_shown(&self) {
        let keychain = self.early.keychain.borrow();
        let report = Report {
            shown: true,
            environment: &self.environment,
            first_frame: &self.first_frame,
            wasm_memory_bytes: self.wasm_memory_bytes,
            font_load_ms: self.font_load_ms,
            font_error: &self.font_error,
            plugin: self.early.plugin_report(),
            keychain: &keychain,
        };
        match serde_json::to_string(&report) {
            Ok(json) => bridge::report(&json),
            Err(error) => log::error!("gasho-poc: the report did not serialize: {error}"),
        }
    }

    fn send(&mut self, cx: &mut Context<Self>) {
        let value = self.input.read(cx).value().trim().to_string();
        if value.is_empty() {
            return;
        }
        self.sent.push(value.into());
        self.input.update(cx, |input, cx| input.clear(cx));
        cx.notify();
    }

    fn notify(&mut self, cx: &mut Context<Self>) {
        self.notification = Some("通知を頼みました…".into());
        let promise = bridge::notify("Gasho Canary", "WKWebView の GPUI から出した通知です 🔔");
        cx.spawn(async move |this, cx| {
            let result = JsFuture::from(promise).await;
            this.update(cx, |this, cx| {
                this.notification = Some(match result {
                    Ok(status) => status.as_string().unwrap_or_default().into(),
                    Err(error) => format!("失敗：{}", js_error(&error)).into(),
                });
                cx.notify();
            })
            .ok();
        })
        .detach();
        cx.notify();
    }

    /// The plugin's parts as elements, from the screen's model.
    fn plugin_elements(&self, cx: &App) -> Vec<gpui::AnyElement> {
        let Ok(model) = &self.early.model else {
            return Vec::new();
        };
        model.iter().map(|node| plugin_element(node, cx)).collect()
    }
}

fn plugin_element(node: &PluginNode, cx: &App) -> gpui::AnyElement {
    let theme = cx.theme();
    match node {
        PluginNode::Heading(text) => div()
            .text_size(px(17.))
            .font_weight(FontWeight::SEMIBOLD)
            .child(text.clone())
            .into_any_element(),
        PluginNode::Text(text) => div().child(text.clone()).into_any_element(),
        PluginNode::Row(children) => div()
            .flex()
            .flex_row()
            .flex_wrap()
            .gap_2()
            .children(children.iter().map(|child| plugin_element(child, cx)))
            .into_any_element(),
        PluginNode::Chip(text) => div()
            .px_2()
            .py_0p5()
            .rounded_md()
            .border_1()
            .border_color(theme.border)
            .bg(theme.surface)
            .text_size(px(13.))
            .child(text.clone())
            .into_any_element(),
    }
}

fn section(title: &'static str, cx: &App) -> gpui::Div {
    div()
        .flex()
        .flex_col()
        .gap_2()
        .child(div().text_size(px(13.)).text_color(cx.theme().text_muted).child(title))
}

fn value_row(label: &'static str, value: impl Into<SharedString>, cx: &App) -> gpui::Div {
    gasho_ios_web::value_row(label, value, cx.theme().text_secondary)
}

impl Render for Poc {
    fn render(&mut self, window: &mut Window, cx: &mut Context<Self>) -> impl IntoElement {
        if !self.rendered {
            self.rendered = true;
            bridge::mark("first-render");
        }
        if !self.asked_first_frame {
            self.asked_first_frame = true;
            let this = cx.entity();
            // Runs once this frame is drawn: the first frame.
            window.on_next_frame(move |_, cx| this.update(cx, |this, cx| this.after_first_frame(cx)));
        }

        // At the ends of the content, a fling leaves the offset past them until the layout.
        let at = self.scroll.offset().y.clamp(-self.scroll.max_offset().y, px(0.));
        bridge::drew(at != self.drawn_at);
        self.drawn_at = at;

        let theme = cx.theme().clone();
        let plugin_elements = self.plugin_elements(cx);

        let japanese = JAPANESE
            .iter()
            .fold(section("日本語", cx), |el, line| el.child(div().child(*line)));

        let emoji = section("絵文字", cx).child(div().text_size(px(28.)).child(EMOJI));

        let icons = section("アイコン（egpui::Assets）", cx).child(
            div().flex().flex_row().gap_4().children(
                ICONS
                    .iter()
                    .map(|name| Icon::new(*name).size(px(24.)).color(theme.text_primary)),
            ),
        );

        let input = section("入力（「送信」で下に足す）", cx)
            .child(self.in_view.wrap(
                egpui::form::Input::new(&self.input).left_icon(Icon::new(IconName::Search)),
                self.input.read(cx).is_focused(window),
            ))
            .child(
                div().flex().flex_row().gap_2().child(
                    Button::new("send")
                        .label("送信")
                        .left_icon(Icon::new(IconName::Send).size(px(16.)).color(gpui::white()))
                        .on_click(cx.listener(|this, _, _, cx| this.send(cx))),
                ),
            )
            .children(
                self.sent
                    .iter()
                    .enumerate()
                    .map(|(i, text)| div().child(format!("{}. {text}", i + 1))),
            );

        let scrolling = scroll_rows(
            self.scroll_stats.as_ref(),
            self.low_power,
            window.fully_visible_bounds(),
            window.viewport_size().height,
        )
        .into_iter()
        .fold(
            section("スクロール（止めると、そのあいだの値が出る）", cx),
            |el, (label, value)| el.child(value_row(label, value, cx)),
        );

        let environment = &self.environment;
        let first_frame = match &self.first_frame {
            Some(frame) => match frame.since_launch_ms {
                Some(launch) => format!(
                    "アプリの起動から {launch:.0} ms（ページの読み込みから {:.0} ms）",
                    frame.since_navigation_ms
                ),
                None => format!("ページの読み込みから {:.0} ms", frame.since_navigation_ms),
            },
            None => "まだ".into(),
        };
        let yes_no = |value: bool| if value { "はい" } else { "いいえ" };
        let graphics = section("この WebView", cx)
            .child(value_row(
                "描画の方式",
                if environment.backend.is_empty() {
                    "まだ".to_string()
                } else {
                    environment.backend.clone()
                },
                cx,
            ))
            .child(value_row(
                "secure context",
                format!(
                    "{}（navigator.gpu：{}、crossOriginIsolated：{}）",
                    yes_no(environment.secure_context),
                    if environment.webgpu { "あり" } else { "なし" },
                    yes_no(environment.cross_origin_isolated)
                ),
                cx,
            ))
            .child(value_row(
                "WebGPU",
                match (&environment.webgpu_adapter, &environment.webgpu_error) {
                    (_, Some(error)) => format!("使わなかった：{error}"),
                    (Some(adapter), None) => format!("adapter：{adapter}"),
                    (None, None) if environment.backend.is_empty() => "まだ".into(),
                    (None, None) => "adapter なし".into(),
                },
                cx,
            ))
            .child(value_row("最初の絵", first_frame, cx))
            .child(value_row(
                "フォントの読み込み",
                match &self.font_error {
                    Some(error) => format!("失敗：{error}"),
                    None => format!("{FONT} の 3 つの太さ・{:.0} ms", self.font_load_ms),
                },
                cx,
            ));

        let memory = section("メモリー（1 秒ごと）", cx)
            .child(value_row(
                "wasm",
                format!("{:.1} MB", self.wasm_memory_bytes / 1_048_576.),
                cx,
            ))
            .child(value_row(
                "アプリ（殻）",
                if self.shell_memory.is_empty() {
                    SharedString::from("まだ")
                } else {
                    self.shell_memory.clone()
                },
                cx,
            ));

        let plugin = section("プラグイン（WIT の component・jco）", cx)
            .child(
                div()
                    .flex()
                    .flex_col()
                    .gap_2()
                    .p_3()
                    .rounded_lg()
                    .border_1()
                    .border_color(theme.border)
                    .children(plugin_elements),
            )
            .child(
                div()
                    .text_size(px(13.))
                    .text_color(theme.text_secondary)
                    .child(match &self.early.model {
                        Ok(model) => format!(
                            "component が返した部品 {}・画面のモデルに組んだ部品 {}",
                            self.early.returned.unwrap_or_default(),
                            model_count(model)
                        ),
                        Err(error) => format!("プラグインが動かない：{error}"),
                    }),
            );

        let keychain = self.early.keychain.borrow().clone();
        let adapters = section("アダプター", cx)
            .child(value_row(
                "Keychain",
                match (&keychain.wrote, &keychain.read, &keychain.error) {
                    (_, _, Some(error)) => format!("失敗：{error}"),
                    (Some(wrote), Some(read), _) if wrote == read => format!("書いて読み返した：{read} ✅"),
                    (Some(wrote), Some(read), _) => format!("違う：書いた {wrote}・読んだ {read}"),
                    (Some(_), None, _) => "書いています…".into(),
                    _ => "まだ".into(),
                },
                cx,
            ))
            .child(
                div()
                    .flex()
                    .flex_row()
                    .items_center()
                    .gap_3()
                    .child(
                        Button::new("notify")
                            .label("通知を出す")
                            .variant(ButtonVariant::Secondary)
                            .left_icon(Icon::new(IconName::Bell).size(px(16.)))
                            .on_click(cx.listener(|this, _, _, cx| this.notify(cx))),
                    )
                    .children(
                        self.notification
                            .clone()
                            .map(|text| div().flex_1().min_w_0().child(text)),
                    ),
            );

        let about = div()
            .text_size(px(12.))
            .text_color(theme.text_muted)
            .child("gpui 0.3.0（Web・1 スレッド）・egpui 0.3.5・Gasho.iOS の試作（4rtofl/Gasho.iOS#2）");

        let content = div()
            .w_full()
            .flex()
            .flex_col()
            .gap_6()
            .pt_2()
            .px_5()
            .pb_10()
            .child(
                div()
                    .text_size(px(22.))
                    .font_weight(FontWeight::SEMIBOLD)
                    .child("Gasho Canary：WKWebView の GPUI"),
            )
            .child(scrolling)
            .child(graphics)
            .child(memory)
            .child(japanese)
            .child(emoji)
            .child(icons)
            .child(input)
            .child(plugin)
            .child(adapters)
            .child(about);
        let root = screen(screen_scroll(content).track_scroll(&self.scroll), window)
            .bg(theme.bg)
            .text_color(theme.text_primary)
            .font_family(theme.font_sans.clone())
            .line_height(relative(1.5));
        egpui::focus::root(root, &self.focus, cx)
    }
}

/// The frames of the scrolls since the last call, once the screen has stopped.
fn take_scroll_frames() -> Vec<Frame> {
    let numbers = bridge::take_scroll_frames(SCROLL_STOP_MS).to_vec();
    numbers
        .chunks_exact(3)
        .map(|frame| Frame {
            start: frame[0],
            draw: frame[1],
            moved: frame[2] != 0.,
        })
        .collect()
}

/// The size of this module's linear memory.
fn wasm_memory_bytes() -> f64 {
    wasm_bindgen::memory()
        .unchecked_into::<js_sys::WebAssembly::Memory>()
        .buffer()
        .unchecked_into::<js_sys::ArrayBuffer>()
        .byte_length() as f64
}

fn js_error(error: &JsValue) -> String {
    error
        .dyn_ref::<js_sys::Error>()
        .map(|error| String::from(error.message()))
        .or_else(|| error.as_string())
        .unwrap_or_else(|| format!("{error:?}"))
}

fn main() {
    bridge::mark("main");
    gpui_platform::web_init();
    // Before GPUI starts, and whatever becomes of it: the plugin's parts into the screen's model, the Keychain round
    // trip and the early report. GPUI starts only once the report is out: starting it holds the page's one thread for
    // seconds (run 50640639849: 4.5 s), and a crash then would keep the report from going.
    wasm_bindgen_futures::spawn_local(async {
        let early = Early::start().await;
        start_gpui(early);
    });
}

/// Starts GPUI and opens the prototype's window.
fn start_gpui(early: Rc<Early>) {
    gpui_platform::single_threaded_web()
        .with_assets(egpui::Assets)
        .run(|cx: &mut App| {
            // GPUI calls this once the browser's graphics (WebGPU or WebGL2) are ready.
            bridge::mark("graphics-ready");
            egpui::init(cx);
            cx.set_global(egpui::Theme::light());
            // The fonts come from the app's custom scheme; index.js started fetching them with the page.
            let started = bridge::now();
            let fonts = JsFuture::from(bridge::font_data());
            cx.spawn(async move |cx| {
                let fonts = fonts.await;
                let font_load_ms = bridge::now() - started;
                bridge::mark("font-loaded");
                cx.update(|cx| {
                    let font_error = match fonts {
                        Ok(files) => {
                            let files: Vec<Cow<'static, [u8]>> = js_sys::Array::from(&files)
                                .iter()
                                .map(|bytes| Cow::Owned(js_sys::Uint8Array::new(&bytes).to_vec()))
                                .collect();
                            cx.text_system()
                                .add_fonts(files)
                                .err()
                                .map(|error| format!("{error:#}"))
                        }
                        Err(error) => Some(js_error(&error)),
                    };
                    match &font_error {
                        // Without them, the text stays in egpui's Geist.
                        Some(error) => log::error!("gasho-poc: the fonts did not load: {error}"),
                        None => {
                            // Both the page's text and egpui's components.
                            let mut theme = egpui::Theme::light();
                            theme.font_sans = FONT.into();
                            cx.set_global(theme);
                        }
                    }
                    bridge::mark("font-added");
                    cx.open_window(window_options(), move |window, cx| {
                        cx.new(|cx| Poc::new(early, font_load_ms, font_error, window, cx))
                    })
                    .detach_and_log_err(cx);
                    cx.activate(true);
                });
            })
            .detach();
        });
}
