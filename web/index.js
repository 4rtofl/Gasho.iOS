// SPDX-FileCopyrightText: 2026 4rtofl
//
// SPDX-License-Identifier: MPL-2.0

// Starts Gasho.GPUI's app (gasho-gpui.js and gasho-gpui_bg.wasm, from ci/build-web.sh), which draws the whole page and
// asks the iPhone for what it needs through `globalThis.gashoHost` (host.mjs). When it cannot start, or stopped, the
// page shows why and a button that loads it again.

import { connectHost } from "./host.mjs";

let stopping = false;

/** Puts the reason in the app's place. Only the first: a panic is told before what it brings about. */
function stopped(message) {
  if (stopping) {
    return;
  }
  stopping = true;
  // Later, as the app may be telling it in the middle of its own work: taking its canvas and its focused text field away
  // calls back into it.
  setTimeout(() => {
    const screen = document.createElement("main");
    screen.id = "stopped";
    const title = document.createElement("h1");
    title.textContent = "Gasho を表示できません";
    const reason = document.createElement("p");
    reason.textContent = message;
    const again = document.createElement("button");
    again.type = "button";
    again.textContent = "読み込み直す";
    again.addEventListener("click", () => location.reload());
    screen.append(title, reason, again);
    document.body.replaceChildren(screen);
  });
}

const text = (error) => `${error?.message ?? error}`;

try {
  globalThis.gashoHost = await connectHost({ onFailed: stopped });
  try {
    const { default: init } = await import("./gasho-gpui.js");
    await init({ module_or_path: "./gasho-gpui_bg.wasm" });
    // Only noted, for CI: on the simulator, what comes after may fail to draw (ci/check-events.py).
    globalThis.webkit.messageHandlers.gashoHost.postMessage({ type: "running" }).catch(() => {});
  } catch (error) {
    // The app, which would tell it itself, may not have started.
    globalThis.gashoHost.log({ level: "error", from: "page", text: `the app could not be started: ${text(error)}` });
    globalThis.gashoHost.failed(`アプリを読み込めません：${text(error)}`);
  }
} catch (error) {
  // The settings could not be read: the app is not started without them (host.mjs, `connectHost`).
  stopped(text(error));
}
