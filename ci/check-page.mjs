// SPDX-FileCopyrightText: 2026 4rtofl
//
// SPDX-License-Identifier: MPL-2.0

// Opens the page the app bundles (web/dist) in Chromium at the size of an iPhone, with a stand-in for the Swift shell
// behind the message handler `gashoHost` (web/host.mjs lists its messages) and one for gasho-hub, and checks what
// 4rtofl/Gasho.iOS#14 says of it: the registration screen, the list of sessions, and the screen for when the app
// stopped. What each check showed is kept as a picture.
//
//   node ci/check-page.mjs [--dist web/dist] [--gpui target/gasho-gpui] [--out web/shots] [--only pair,sessions]
//
// The stand-in for gasho-hub and the HTTP and the WebSocket the shell sends are Gasho.GPUI's (scripts/web-host.ts), of
// the commit the page was built from (ci/fetch-gpui.sh). It needs Node 24, and playwright-core and a Chromium, which
// PLAYWRIGHT_CORE (the package's folder; else node_modules') and CHROMIUM (the program; else Playwright's own) name.

import assert from "node:assert/strict";
import { createReadStream, existsSync, mkdirSync } from "node:fs";
import { createServer } from "node:http";
import { createRequire } from "node:module";
import path from "node:path";
import { pathToFileURL } from "node:url";
import { parseArgs } from "node:util";

const ROOT = path.resolve(import.meta.dirname, "..");
const { values: args } = parseArgs({
  options: {
    dist: { type: "string", default: path.join(ROOT, "web", "dist") },
    gpui: { type: "string", default: path.join(ROOT, "target", "gasho-gpui") },
    out: { type: "string", default: path.join(ROOT, "web", "shots") },
    only: { type: "string" },
  },
});
const { hostHttp, hostSocket, startWebHub } = await import(
  pathToFileURL(path.resolve(args.gpui, "scripts", "web-host.ts")).href
);
const { chromium } = createRequire(import.meta.url)(process.env.PLAYWRIGHT_CORE ?? "playwright-core");

/** An iPhone 17's, in CSS pixels. */
const VIEWPORT = { width: 402, height: 874 };
/** What its status bar and its home indicator take of the screen (env(safe-area-inset-*)). */
const INSETS = { top: 62, topMax: 62, bottom: 34, bottomMax: 34 };
/** The software renderer: a runner has no GPU. */
const CHROMIUM_ARGS = ["--use-angle=swiftshader", "--enable-unsafe-swiftshader", "--ignore-gpu-blocklist"];
/** The app's own ground (Gasho.GPUI, src/ui/theme/palette.rs: `--background`). */
const GROUND = "rgb(10, 10, 10)";
const CODE = "ABCD-2345";
/** After a key or a tap, for the screen to be drawn again: one that comes before is lost. */
const DRAWN_MS = 400;
/** Where a finger goes, in the app's screens of the Gasho.GPUI the page was built from: see the pictures when they moved. */
const CODE_BOX = [60, 348];
const SERVER_URL = [200, 513];
const REGISTER = [200, 570];
const FIRST_SESSION = [200, 648];
const NOW = Date.now();

const session = (id, title, status, minutes) => ({
  sessionId: id,
  cwd: "/home/a/web",
  title,
  status,
  // Launched from Gasho: the home screen lists no other.
  managed: true,
  gitBranch: "main",
  rcMode: "none",
  prLinks: [],
  lastActivityAt: NOW - minutes * 60_000,
  startedAt: NOW - 3_600_000,
});
const SNAPSHOT = {
  type: "snapshot",
  machines: [
    {
      id: "m1",
      name: "desk",
      connected: true,
      lastSeen: NOW,
      daemonVersion: "0.9.0",
      sessions: [
        session("s1", "ビルドを直す", "busy", 1),
        session("s2", "一覧を並べ替える", "idle", 20),
        session("s3", "試験を足す", "idle", 90),
      ],
    },
  ],
  notifications: [],
  events: [],
  heartbeat: true,
};
const entry = (uuid, role, minutes, text) => ({
  uuid,
  ts: new Date(NOW - minutes * 60_000).toISOString(),
  role,
  blocks: [{ type: "text", text }],
});
const ENTRIES = [
  entry("u1", "user", 2, "ビルドが落ちています。直してください。"),
  entry("a1", "assistant", 1, "`Cargo.lock` のバージョンが合っていませんでした。\n\n- バージョンを合わせました\n- CI を流し直しています"),
];

// As SchemeHandler.swift serves it.
const TYPES = {
  ".html": "text/html; charset=utf-8",
  ".js": "text/javascript; charset=utf-8",
  ".mjs": "text/javascript; charset=utf-8",
  ".wasm": "application/wasm",
  ".txt": "text/plain; charset=utf-8",
};
const files = createServer((request, response) => {
  const name = path.normalize(decodeURIComponent(new URL(request.url, "http://x").pathname)).slice(1) || "index.html";
  const file = path.join(path.resolve(args.dist), name);
  if (!existsSync(file)) {
    response.writeHead(404).end();
    return;
  }
  response.writeHead(200, {
    "content-type": TYPES[path.extname(file)] ?? "application/octet-stream",
    "cross-origin-opener-policy": "same-origin",
    "cross-origin-embedder-policy": "require-corp",
  });
  createReadStream(file).pipe(response);
});
await new Promise((resolve) => files.listen(0, "127.0.0.1", resolve));
const pageUrl = `http://127.0.0.1:${files.address().port}/index.html`;
const browser = await chromium.launch({ executablePath: process.env.CHROMIUM, args: CHROMIUM_ARGS });
mkdirSync(args.out, { recursive: true });

async function until(what, holds, ms = 15_000) {
  const end = Date.now() + ms;
  while (!(await holds())) {
    assert.ok(Date.now() < end, `not in ${ms / 1000} s: ${what}`);
    await new Promise((resolve) => setTimeout(resolve, 50));
  }
}

const toBase64 = (bytes) => Buffer.from(bytes).toString("base64");

/**
 * The Swift side (app/Sources/Host), in Node.js: keeps what the page posts, and `config` as the Keychain does.
 * `refuse(message)` gives the reason not to do what a message asks, if any.
 */
function shell(config, refuse = () => undefined) {
  const posted = [];
  const sockets = new Map();
  let telling = Promise.resolve();
  const self = {
    page: undefined,
    config,
    posted,
    count: (type) => posted.filter((message) => message.type === type).length,
    of: (type) => posted.filter((message) => message.type === type),
    async take(message) {
      posted.push(message);
      const reason = refuse(message);
      if (reason) {
        throw new Error(reason);
      }
      switch (message.type) {
        case "start":
          for (const socket of sockets.values()) socket.close();
          sockets.clear();
          return { deviceName: "iPhone", config: self.config };
        case "saveConfig":
          self.config = message.json;
          return null;
        case "http": {
          const { type, body, ...request } = message;
          const answer = await hostHttp({ ...request, body: body && Buffer.from(body, "base64") });
          return { ...answer, body: toBase64(answer.body) };
        }
        case "socketOpen": {
          const { id, url, headers, connectTimeoutMs } = message;
          sockets.set(
            id,
            hostSocket({ url, headers, connectTimeoutMs }, (event) => {
              const told = JSON.stringify({ type: "socket", id, event });
              telling = telling.then(() => self.page.evaluate(`gashoHostEvent(${told})`)).catch(() => {});
            }),
          );
          return null;
        }
        case "socketSend":
          sockets.get(message.id)?.send(message.text);
          return null;
        case "socketClose":
          sockets.get(message.id)?.close();
          return null;
        case "pickFiles":
        case "clipboardRead":
          return [];
        case "shareFile":
          return false;
        default:
          return null;
      }
    },
  };
  return self;
}

/** Opens the page over `swift` (shell()), and gives it with what its console said. */
async function open(of, swift) {
  const context = await browser.newContext({
    viewport: VIEWPORT,
    deviceScaleFactor: 1,
    isMobile: true,
    hasTouch: true,
    locale: "ja-JP",
  });
  const page = await context.newPage();
  await (await context.newCDPSession(page)).send("Emulation.setSafeAreaInsetsOverride", { insets: INSETS });
  const said = [];
  swift.page = page;
  of({ page, said });
  page.on("console", (message) => said.push(`[${message.type()}] ${message.text().slice(0, 400)}`));
  page.on("pageerror", (error) => said.push(`[thrown] ${error.message.slice(0, 400)}`));
  await page.exposeFunction("gashoShellTakes", swift.take);
  await page.addInitScript(
    "globalThis.webkit = { messageHandlers: { gashoHost: { postMessage: (message) => gashoShellTakes(message) } } };",
  );
  await page.goto(pageUrl);
  assert.equal(await page.evaluate("getComputedStyle(document.body).backgroundColor"), GROUND, "the ground is the app's");
  return page;
}

/** Chromium at times says it cannot take one while the others' pages start: asked again then. */
async function shot(page, name, tries = 3) {
  try {
    await page.screenshot({ path: path.join(args.out, `${name}.png`) });
  } catch (error) {
    if (tries === 1) throw error;
    await page.waitForTimeout(1000);
    await shot(page, name, tries - 1);
  }
}

/** Waits for the app's first screen, for the `times`th time. */
async function ready(page, swift, times = 1) {
  const from = Date.now();
  await until("the first screen is drawn", () => swift.count("ready") >= times || swift.count("failed") > 0, 60_000);
  assert.equal(swift.count("failed"), 0, "the app stopped");
  assert.ok(swift.count("running") >= times, "the page tells that the wasm module started");
  console.log(`the first screen ${Date.now() - from} ms after the page was opened`);
  await page.waitForTimeout(1000);
}

const device = () => ({ deviceId: "phone", token: `gasho-secret-${Math.random().toString(36).slice(2)}`, name: "iPhone" });
const asked = (hub, route) => hub.asked.filter((one) => one.route === route).length;
const hubOf = (known, snapshot = SNAPSHOT) =>
  startWebHub({
    device: { ...known },
    code: CODE,
    snapshot,
    answer: (message) =>
      message.type === "transcript.get"
        ? { type: "transcript.page", machine: message.machine, sessionId: message.sessionId, entries: ENTRIES, start: 0, total: ENTRIES.length }
        : undefined,
  });

/** What is drawn there is a canvas's, so that it is the registration screen shows by what it does: the code,
 * the server's URL, then 「登録する」 registers the device with the hub. Each field is tapped first: on a device used by
 * touch, the app hears the keys only while a field has them. */
async function registers(page, swift, name) {
  const phone = device();
  const hub = await hubOf(phone);
  await shot(page, name);
  const type = async (at, text) => {
    await page.touchscreen.tap(...at);
    await page.waitForTimeout(DRAWN_MS);
    await page.keyboard.type(text, { delay: 40 });
    await page.waitForTimeout(DRAWN_MS);
  };
  await type(CODE_BOX, CODE.replace("-", ""));
  await type(SERVER_URL, hub.url);
  await shot(page, `${name}-filled`);
  await page.touchscreen.tap(...REGISTER);
  await until("the hub is asked to register it", () => asked(hub, "POST /api/pair") > 0);
  await until("the token is saved", () => swift.config?.includes(phone.token));
  assert.equal(JSON.parse(swift.config).server, hub.url);
  await until("it connects", () => hub.connections.length > 0);
  await hub.close();
}

/** The screen for when the app stopped: the reason, and a button that loads the page again. */
async function stoppedThenAgain(page, swift, reason, name) {
  const button = page.getByRole("button", { name: "読み込み直す" });
  await button.waitFor({ timeout: 60_000 });
  assert.ok(await page.getByText(reason).isVisible(), `the reason is shown: ${reason}`);
  assert.equal(await page.locator("canvas").count(), 0, "nothing of the app's is left over it");
  await shot(page, name);
  const starts = swift.count("start");
  await button.tap();
  await until("the page is loaded again", () => swift.count("start") > starts);
}

const checks = {
  // 完了の条件 1
  async pair(of) {
    const swift = shell(null);
    const page = await open(of, swift);
    await ready(page, swift);
    assert.equal(swift.count("saveConfig"), 0);
    await registers(page, swift, "pair");
  },

  // 完了の条件 1。見本の画面（ビルド 251 より後）は、同じ Keychain の項目に、この形の設定を残している
  async "pair-after-the-sample"(of) {
    const sample = { value: "見本", launches: 3, token: "gasho-secret-sample" };
    const swift = shell(JSON.stringify({ server: "", sample }));
    const page = await open(of, swift);
    await ready(page, swift);
    await registers(page, swift, "pair-after-the-sample");
  },

  // 完了の条件 2
  async sessions(of) {
    const phone = device();
    const hub = await hubOf(phone);
    const swift = shell(JSON.stringify({ server: hub.url, ...phone }));
    const page = await open(of, swift);
    await ready(page, swift);
    await until("it connects", () => hub.connections.length > 0);
    await page.waitForTimeout(2000);
    await shot(page, "sessions");
    // The first of the list opens its conversation.
    await page.touchscreen.tap(...FIRST_SESSION);
    const opened = () => hub.connections.flat().find((message) => message.type === "transcript.get");
    await until("the session is opened", opened);
    assert.equal(opened().sessionId, "s1");
    await page.waitForTimeout(1000);
    await shot(page, "session");
    await hub.close();
  },

  // 完了の条件 4
  async stopped(of) {
    const swift = shell(null);
    const page = await open(of, swift);
    await ready(page, swift);
    const reason = "アプリが止まりました: panicked at src/main.rs:1:1:\n試験の理由 <b>&amp;</b>";
    // As the app does, in the middle of its own work.
    await page.evaluate(`gashoHost.failed(${JSON.stringify(reason)}); gashoHost.failed("2 つめ")`);
    await stoppedThenAgain(page, swift, "試験の理由 <b>&amp;</b>", "stopped");
    assert.equal(await page.getByText("2 つめ").count(), 0, "the first reason stays");
    await until("the app's first screen is back", () => swift.count("ready") === 2, 60_000);
    assert.equal(await page.getByRole("button").count(), 0);
  },

  // 完了の条件 4：アプリを始める前に止まったとき
  async "stopped-before-the-app"(of) {
    const unread = "Keychain から設定を読めません：OSStatus -25308";
    let broken = true;
    const swift = shell(null, ({ type }) => (type === "start" && broken ? unread : undefined));
    const page = await open(of, swift);
    // The next load reads the settings, and does not get the wasm module.
    await page.route("**/gasho-gpui_bg.wasm", (route) => route.fulfill({ status: 404, body: "" }));
    await until("the stop's screen", async () => (await page.getByRole("button").count()) === 1);
    assert.equal(swift.count("running"), 0);
    broken = false;
    await stoppedThenAgain(page, swift, unread, "stopped-settings");
    await until("the page tells the shell", () => swift.count("failed") === 1);
    assert.equal(swift.count("running"), 0);
    await page.unroute("**/gasho-gpui_bg.wasm");
    await stoppedThenAgain(page, swift, "アプリを読み込めません", "stopped-wasm");
    await until("the app's first screen", () => swift.count("ready") === 1, 60_000);
  },
};

const wanted = args.only?.split(",") ?? Object.keys(checks);
for (const name of wanted) assert.ok(checks[name], `--only knows ${Object.keys(checks).join(", ")}, not ${name}`);
async function run(name) {
  let shown;
  let why;
  try {
    await checks[name]((opened) => (shown = opened));
    assert.deepEqual(shown.said.filter((line) => line.includes("panicked")), []);
  } catch (error) {
    why = error.message;
    if (shown) await shot(shown.page, `${name}-failed`).catch(() => {});
    // Of the page's own screen, when the app stopped.
    const reason = await shown?.page.locator("#stopped p").textContent({ timeout: 100 }).catch(() => undefined);
    if (reason) why += `\n  the page: ${reason}`;
  }
  // What the browser and GPUI say of the renderer is the same each time: only when the check failed.
  const lines = why === undefined ? [] : (shown?.said ?? []).slice(0, 40).map((line) => `  ${line}`);
  console.log([why === undefined ? `✓ ${name}` : `✗ ${name}: ${why}`, ...lines].join("\n"));
  await shown?.page.close().catch(() => {});
  return why === undefined;
}

// Each has a page and a hub of its own, and mostly waits: three at a time, as the software renderer takes the CPU.
const left = [...wanted];
const results = [];
const next = async () => {
  for (let name = left.shift(); name; name = left.shift()) results.push(await run(name));
};
await Promise.all([next(), next(), next()]);
await browser.close();
files.close();
process.exit(results.every(Boolean) ? 0 : 1);
