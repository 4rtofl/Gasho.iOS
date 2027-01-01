// SPDX-FileCopyrightText: 2026 4rtofl
//
// SPDX-License-Identifier: MPL-2.0

// The page's side of `globalThis.gashoHost`: what Gasho.GPUI's app (wasm32) asks of the iPhone. Its shape is agreed on
// in Gasho.GPUI's docs/web-host.md; the work is done in Swift (app/Sources/Host). A page connects before it starts the
// app:
//
//   globalThis.gashoHost = await connectHost({ onReady, onFailed });
//
// It talks to the shell through one message handler, `gashoHost`, which answers each message with a promise. What
// crosses is strings, numbers, arrays and plain objects, as WebKit passes no typed arrays; bytes go as base64 in `body`.
// The messages, and what they resolve to (each may reject, with the reason as its message):
//
//   { type: "start" }                          { deviceName, config: <string or null> }. Ends what an earlier page left
//                                              open: its requests, its WebSockets, its wait for pressed notifications
//   { type: "saveConfig", json }
//   { type: "http", ...HttpRequest, body }     { status, headers, body }
//   { type: "socketOpen", id, ...SocketRequest }   `id` is a number the page picks; events come with it (below)
//   { type: "socketSend", id, text }
//   { type: "socketClose", id }                no event of this id comes after it
//   { type: "pickFiles" }                      [{ name, mime, body }], empty when closed
//   { type: "shareFile", url, headers, name }  whether the person shared it
//   { type: "allowNotifications" }             rejects when the person does not allow them
//   { type: "notify", id, title, body }
//   { type: "notificationsOpened" }            from now on, `notificationOpened` events come, those pressed before first
//   { type: "setBadge", count }
//   { type: "clipboardWrite", text }
//   { type: "clipboardRead" }                  [{ mime: "text/plain", text } or { mime: "image/…", body }]
//   { type: "ready" }                          only noted; the page is told of it by onReady
//   { type: "failed", message }                only noted, without what may not be logged (StopReason.swift); the page
//                                              is told of it by onFailed
//   { type: "log", level, from, text }         a line of the app's log, which the shell keeps (RunLog.swift). `level` is
//                                              "error", "warn", "info" or "debug", `from` the part that says it
//   { type: "running" }                        only noted: the app's wasm module started. index.js posts it itself
//
// The shell calls `globalThis.gashoHostEvent(event)`:
//
//   { type: "socket", id, event: SocketEvent }
//   { type: "notificationOpened", id }
//
// In the background the page goes on for as long as its WebSockets are kept, some 25 s (HostSockets.swift).
//
// The settings and the headers hold the device's token: nothing here logs what it passes, but for the app's own lines
// (`log`), from which the app and the shell have hidden it.

const VERSION = 1;

/**
 * Asks the shell for the device's name and the saved settings, and gives the host the app is to find at
 * `globalThis.gashoHost`. Also has `navigator.clipboard` go through the shell, and `document.hasFocus()` say whether the
 * page is in sight. Rejects outside the app, and when the settings cannot be read: an app started without them would
 * have the person register again, over the ones there.
 *
 * `onReady()` and `onFailed(message)` are the page's own, for when the app says it drew its first screen or stopped.
 */
export async function connectHost({
  handler = globalThis.webkit?.messageHandlers?.gashoHost,
  onReady = () => {},
  onFailed = () => {},
} = {}) {
  if (!handler) {
    throw new Error("殻がありません（WKWebView の外で開いています）");
  }
  const post = (message) => handler.postMessage(message);
  // For what the app does not wait for.
  const tell = (message) => {
    post(message).catch(() => {});
  };

  // The WebSockets the app has not closed and that have not ended, by id.
  const sockets = new Map();
  let lastSocket = 0;
  let notificationOpened = () => {};

  function socketEvent(id, event) {
    const on = sockets.get(id);
    if (event.type === "close" || event.type === "failed") {
      sockets.delete(id);
    }
    on?.(event);
  }

  globalThis.gashoHostEvent = (event) => {
    if (event.type === "socket") {
      socketEvent(event.id, event.event);
    } else if (event.type === "notificationOpened") {
      notificationOpened(event.id);
    }
  };

  const started = await post({ type: "start" });
  let config = started.config ?? null;
  shareClipboard(post);
  focusWhileVisible();

  return {
    version: VERSION,
    deviceName: started.deviceName,

    config: () => config,
    async saveConfig(json) {
      await post({ type: "saveConfig", json });
      config = json;
    },

    async http({ method, url, headers, body, redirects, connectTimeoutMs, timeoutMs, maxBytes }) {
      const response = await post({
        type: "http",
        method,
        url,
        headers,
        // Before the first wait: the bytes may be a view of the app's memory.
        body: body ? body.toBase64() : null,
        redirects,
        connectTimeoutMs,
        timeoutMs,
        maxBytes,
      });
      return { status: response.status, headers: response.headers, body: Uint8Array.fromBase64(response.body) };
    },

    webSocket({ url, headers, connectTimeoutMs }, on) {
      lastSocket += 1;
      const id = lastSocket;
      sockets.set(id, on);
      post({ type: "socketOpen", id, url, headers, connectTimeoutMs }).catch((error) =>
        socketEvent(id, { type: "failed", status: null, message: `${error?.message ?? error}` }),
      );
      return {
        send(text) {
          if (sockets.has(id)) {
            tell({ type: "socketSend", id, text });
          }
        },
        close() {
          if (sockets.delete(id)) {
            tell({ type: "socketClose", id });
          }
        },
      };
    },

    async pickFiles() {
      const files = await post({ type: "pickFiles" });
      return files.map(({ name, mime, body }) => ({ name, mime, bytes: Uint8Array.fromBase64(body) }));
    },
    shareFile: ({ url, headers, name }) => post({ type: "shareFile", url, headers, name }),

    async allowNotifications() {
      await post({ type: "allowNotifications" });
    },
    async notify({ id, title, body }) {
      await post({ type: "notify", id, title, body });
    },
    onNotificationOpened(callback) {
      notificationOpened = callback;
      tell({ type: "notificationsOpened" });
    },
    setBadge: (count) => tell({ type: "setBadge", count }),

    ready() {
      tell({ type: "ready" });
      onReady();
    },
    log({ level, from, text }) {
      tell({ type: "log", level, from, text });
    },
    failed(message) {
      tell({ type: "failed", message: `${message}` });
      onFailed(message);
    },
  };
}

/**
 * Puts a `navigator.clipboard` over UIPasteboard in place of WebKit's, which refuses to write and to read
 * (NotAllowedError) but shortly after a finger's tap or a key (CONTRIBUTING.md, 「gashoHost」). Only what
 * gpui_platform_web calls: `writeText` and `read`, and `readText`.
 */
function shareClipboard(post) {
  const read = async () => {
    const items = await post({ type: "clipboardRead" });
    return items.map(({ mime, text, body }) => {
      const blob = new Blob([text ?? Uint8Array.fromBase64(body)], { type: mime });
      return {
        types: [mime],
        async getType(type) {
          if (type !== mime) {
            throw new DOMException(`${type} はクリップボードにありません`, "NotFoundError");
          }
          return blob;
        },
      };
    });
  };
  Object.defineProperty(navigator, "clipboard", {
    configurable: true,
    value: {
      async writeText(text) {
        await post({ type: "clipboardWrite", text: `${text}` });
      },
      read,
      async readText() {
        const item = (await read()).find(({ types }) => types.includes("text/plain"));
        return item ? (await item.getType("text/plain")).text() : "";
      },
    },
  });
}

/**
 * WebKit gives the page the focus only once a finger has touched it, and GPUI takes a page without it for a window that
 * is not in use. An iPhone's app has no other window: it is in use for as long as it is in sight.
 */
function focusWhileVisible() {
  Object.defineProperty(document, "hasFocus", {
    configurable: true,
    value: () => document.visibilityState === "visible",
  });
}
