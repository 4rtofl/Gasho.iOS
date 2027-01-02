// SPDX-FileCopyrightText: 2026 4rtofl
//
// SPDX-License-Identifier: MPL-2.0

// Tests of the page's side of `globalThis.gashoHost` (host.mjs), with a stand-in for WebKit's message handler:
//
//   node --test web/host.test.mjs
//
// The Swift side has its own (app/Tests), which also run host.mjs in a WKWebView.

import assert from "node:assert/strict";
import { afterEach, test } from "node:test";

import { connectHost } from "./host.mjs";

// WebKit has these (iOS 18.2 and later); Node 22 does not.
Uint8Array.prototype.toBase64 ??= function toBase64() {
  return Buffer.from(this).toString("base64");
};
Uint8Array.fromBase64 ??= (text) => new Uint8Array(Buffer.from(text, "base64"));

// What the host sets on the page, Node has none of.
globalThis.document = { visibilityState: "visible", hasFocus: () => false };

const bytes = (...values) => new Uint8Array(values);
const START = { deviceName: "iPhone", config: null };

/** A message handler that keeps what the page posts, and answers it by type: a value, or a function of the message. */
function shell(answers = {}) {
  const posted = [];
  return {
    posted,
    of: (type) => posted.filter((message) => message.type === type),
    async postMessage(message) {
      posted.push(structuredClone(message));
      const answer = message.type in answers ? answers[message.type] : message.type === "start" ? START : undefined;
      return typeof answer === "function" ? answer(message) : answer;
    },
  };
}

const connect = (handler, options = {}) => connectHost({ handler, ...options });
const tick = () => new Promise((resolve) => setImmediate(resolve));

afterEach(() => {
  delete globalThis.gashoHostEvent;
});

test("the page gets the device's name and the saved settings before the host is there", async () => {
  const handler = shell({ start: { deviceName: "iPhone", config: '{"server":"x"}' } });
  const host = await connect(handler);
  assert.equal(host.version, 1);
  assert.equal(host.deviceName, "iPhone");
  assert.equal(host.config(), '{"server":"x"}');
  assert.deepEqual(handler.posted, [{ type: "start" }]);
});

test("no settings saved yet is null", async () => {
  const host = await connect(shell());
  assert.equal(host.config(), null);
});

test("outside the app, and when the shell cannot read the settings, there is no host", async () => {
  await assert.rejects(connectHost({ handler: undefined }), /WKWebView/);
  const handler = shell({ start: () => Promise.reject(new Error("Keychain から読めません")) });
  await assert.rejects(connect(handler), /Keychain/);
});

test("settings go out in the order of the calls, and the last ones saved are given back", async () => {
  const handler = shell();
  const host = await connect(handler);
  await Promise.all(["1", "2", "3"].map((json) => host.saveConfig(json)));
  assert.deepEqual(
    handler.of("saveConfig").map((message) => message.json),
    ["1", "2", "3"],
  );
  assert.equal(host.config(), "3");
});

test("settings that could not be saved reject, and the ones before stay", async () => {
  const handler = shell({
    saveConfig: ({ json }) => (json === "bad" ? Promise.reject(new Error("OSStatus -34018")) : undefined),
  });
  const host = await connect(handler);
  await host.saveConfig("good");
  await assert.rejects(host.saveConfig("bad"), /-34018/);
  assert.equal(host.config(), "good");
});

test("an HTTP request crosses as strings and numbers, and its answer comes back as bytes", async () => {
  const handler = shell({
    http: {
      status: 404,
      headers: [
        ["set-cookie", "a=1"],
        ["set-cookie", "b=2"],
      ],
      body: bytes(0, 255, 10).toBase64(),
    },
  });
  const host = await connect(handler);
  const request = {
    method: "POST",
    url: "http://hub/api/pair",
    headers: [["cookie", "gasho_device=x"]],
    body: bytes(1, 2, 250),
    redirects: "manual",
    connectTimeoutMs: 5000,
    timeoutMs: null,
    maxBytes: 100,
  };
  const response = await host.http(request);
  assert.deepEqual(handler.of("http"), [{ type: "http", ...request, body: bytes(1, 2, 250).toBase64() }]);
  assert.equal(response.status, 404);
  assert.deepEqual(response.headers, [
    ["set-cookie", "a=1"],
    ["set-cookie", "b=2"],
  ]);
  assert.deepEqual([...response.body], [0, 255, 10]);
});

test("an HTTP request takes its body at the call, as the app's memory may change after it", async () => {
  const handler = shell({ http: { status: 200, headers: [], body: "" } });
  const host = await connect(handler);
  const body = bytes(1, 2, 3);
  const sent = host.http({ method: "POST", url: "http://hub/", headers: [], body });
  body.fill(9);
  await sent;
  assert.equal(handler.of("http")[0].body, bytes(1, 2, 3).toBase64());
});

test("an HTTP request that failed rejects with the reason", async () => {
  const handler = shell({ http: () => Promise.reject(new Error("つながりません")) });
  const host = await connect(handler);
  await assert.rejects(host.http({ method: "GET", url: "http://hub/", headers: [], body: null }), /つながりません/);
});

test("a WebSocket opens, sends, and hears only its own events", async () => {
  const handler = shell();
  const host = await connect(handler);
  const heard = { one: [], two: [] };
  const request = { url: "ws://hub/ws/client", headers: [["cookie", "c"]], connectTimeoutMs: 10000 };
  const one = host.webSocket(request, (event) => heard.one.push(event));
  host.webSocket(request, (event) => heard.two.push(event));
  const [first, second] = handler.of("socketOpen");
  assert.deepEqual(first, { type: "socketOpen", id: first.id, ...request });
  assert.notEqual(first.id, second.id);

  globalThis.gashoHostEvent({ type: "socket", id: first.id, event: { type: "open" } });
  globalThis.gashoHostEvent({ type: "socket", id: first.id, event: { type: "text", data: "hello" } });
  one.send("ping");
  assert.deepEqual(heard, { one: [{ type: "open" }, { type: "text", data: "hello" }], two: [] });
  assert.deepEqual(handler.of("socketSend"), [{ type: "socketSend", id: first.id, text: "ping" }]);
});

test("nothing is heard after close(), and nothing sent", async () => {
  const handler = shell();
  const host = await connect(handler);
  const heard = [];
  const socket = host.webSocket({ url: "ws://hub", headers: [], connectTimeoutMs: 1 }, (event) => heard.push(event));
  const { id } = handler.of("socketOpen")[0];
  socket.close();
  socket.close();
  socket.send("late");
  globalThis.gashoHostEvent({ type: "socket", id, event: { type: "text", data: "late" } });
  globalThis.gashoHostEvent({ type: "socket", id, event: { type: "close", code: 1000, reason: "" } });
  assert.deepEqual(heard, []);
  assert.equal(handler.of("socketClose").length, 1);
  assert.equal(handler.of("socketSend").length, 0);
});

for (const last of [
  { type: "close", code: 4401, reason: "unauthorized" },
  { type: "failed", status: 401, message: "HTTP 401" },
]) {
  test(`a WebSocket's ${last.type} is its last event`, async () => {
    const handler = shell();
    const host = await connect(handler);
    const heard = [];
    const socket = host.webSocket({ url: "ws://hub", headers: [], connectTimeoutMs: 1 }, (event) => heard.push(event));
    const { id } = handler.of("socketOpen")[0];
    globalThis.gashoHostEvent({ type: "socket", id, event: last });
    globalThis.gashoHostEvent({ type: "socket", id, event: { type: "close", code: 1006, reason: "" } });
    socket.send("late");
    socket.close();
    assert.deepEqual(heard, [last]);
    assert.equal(handler.of("socketSend").length + handler.of("socketClose").length, 0);
  });
}

test("a WebSocket the shell refuses to open fails, after webSocket() returned", async () => {
  const handler = shell({ socketOpen: () => Promise.reject(new Error("URL が違います")) });
  const host = await connect(handler);
  const heard = [];
  host.webSocket({ url: "x", headers: [], connectTimeoutMs: 1 }, (event) => heard.push(event));
  assert.deepEqual(heard, []);
  await tick();
  assert.deepEqual(heard, [{ type: "failed", status: null, message: "URL が違います" }]);
});

test("picked files come as bytes, and none when closed", async () => {
  let picked = [{ name: "写真.jpg", mime: "image/jpeg", body: bytes(255, 216).toBase64() }];
  const host = await connect(shell({ pickFiles: () => picked }));
  const [file] = await host.pickFiles();
  assert.equal(file.name, "写真.jpg");
  assert.equal(file.mime, "image/jpeg");
  assert.deepEqual([...file.bytes], [255, 216]);
  picked = [];
  assert.deepEqual(await host.pickFiles(), []);
});

test("sharing says whether the person did", async () => {
  const handler = shell({ shareFile: false });
  const host = await connect(handler);
  const request = { url: "http://hub/f", headers: [["cookie", "c"]], name: "a.txt" };
  assert.equal(await host.shareFile(request), false);
  assert.deepEqual(handler.of("shareFile"), [{ type: "shareFile", ...request }]);
});

test("notifications go out, and a pressed one's id comes to the callback", async () => {
  const handler = shell();
  const host = await connect(handler);
  await host.notify({ id: "s1", title: "題", body: "文" });
  assert.deepEqual(handler.of("notify"), [{ type: "notify", id: "s1", title: "題", body: "文" }]);

  const pressed = [];
  host.onNotificationOpened((id) => pressed.push(id));
  // The shell holds those pressed before until it hears this.
  assert.equal(handler.of("notificationsOpened").length, 1);
  globalThis.gashoHostEvent({ type: "notificationOpened", id: "s1" });
  assert.deepEqual(pressed, ["s1"]);
});

test("notifications are allowed by the person, or it rejects with the reason", async () => {
  let refused = false;
  const handler = shell({
    allowNotifications: () => (refused ? Promise.reject(new Error("通知が許されていません")) : null),
  });
  const host = await connect(handler);
  assert.equal(await host.allowNotifications(), undefined);
  assert.deepEqual(handler.of("allowNotifications"), [{ type: "allowNotifications" }]);
  refused = true;
  await assert.rejects(host.allowNotifications(), /許されていません/);
});

test("a notification that could not be shown rejects with the reason", async () => {
  const host = await connect(shell({ notify: () => Promise.reject(new Error("通知が許されていません")) }));
  await assert.rejects(host.notify({ id: "1", title: "", body: "" }), /許されていません/);
});

test("the badge, ready and failed go out, and the page hears the last two", async () => {
  const handler = shell();
  const heard = [];
  const host = await connect(handler, {
    onReady: () => heard.push("ready"),
    onFailed: (message) => heard.push(message),
  });
  host.setBadge(3);
  host.ready();
  host.failed("原因");
  assert.deepEqual(handler.posted.slice(1), [
    { type: "setBadge", count: 3 },
    { type: "ready" },
    // The shell logs of it only what may be logged (app/Sources/Host/StopReason.swift).
    { type: "failed", message: "原因" },
  ]);
  assert.deepEqual(heard, ["ready", "原因"]);
});

// 4rtofl/Gasho.iOS#46, condition 6
test("a line of the app's log goes out before it stops, and the shell's refusal stays here", async () => {
  const handler = shell({ log: () => Promise.reject(new Error("受け付けません")) });
  const host = await connect(handler);
  const line = { level: "error", from: "panic", text: "panicked at src/app.rs:1:2: why" };
  assert.equal(host.log(line), undefined);
  host.failed("原因");
  await tick();
  assert.deepEqual(handler.posted.slice(1), [{ type: "log", ...line }, { type: "failed", message: "原因" }]);
});

test("a line of the log is not another message, whatever it holds", async () => {
  const handler = shell();
  const host = await connect(handler);
  host.log({ type: "saveConfig", json: "{}", level: "info", from: "x", text: "y" });
  assert.deepEqual(handler.posted.slice(1), [{ type: "log", level: "info", from: "x", text: "y" }]);
});

test("the clipboard goes through the shell", async () => {
  const handler = shell({
    clipboardRead: [
      { mime: "text/plain", text: "こんにちは" },
      { mime: "image/png", body: bytes(137, 80).toBase64() },
    ],
  });
  await connect(handler);
  await navigator.clipboard.writeText("写す");
  assert.deepEqual(handler.of("clipboardWrite"), [{ type: "clipboardWrite", text: "写す" }]);

  const [text, image] = await navigator.clipboard.read();
  assert.deepEqual(text.types, ["text/plain"]);
  assert.equal(await (await text.getType("text/plain")).text(), "こんにちは");
  assert.deepEqual(image.types, ["image/png"]);
  const blob = await image.getType("image/png");
  assert.equal(blob.type, "image/png");
  assert.deepEqual([...new Uint8Array(await blob.arrayBuffer())], [137, 80]);
  await assert.rejects(text.getType("text/html"), { name: "NotFoundError" });
  assert.equal(await navigator.clipboard.readText(), "こんにちは");
});

test("the page has the focus for as long as it is in sight", async () => {
  await connect(shell());
  assert.equal(document.hasFocus(), true);
  document.visibilityState = "hidden";
  assert.equal(document.hasFocus(), false);
  document.visibilityState = "visible";
  assert.equal(document.hasFocus(), true);
});
