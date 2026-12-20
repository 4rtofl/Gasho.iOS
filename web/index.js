// SPDX-FileCopyrightText: 2026 4rtofl
//
// SPDX-License-Identifier: MPL-2.0

// Starts the prototype's page (4rtofl/Gasho.iOS#2): sets up `globalThis.gashoPoc`, which the GPUI module calls
// (web/src/main.rs, `mod bridge`), loads the plugin's component (plugin/, turned into JavaScript by jco), then starts
// the GPUI module. The Japanese font, the plugin and the module are fetched together.
//
// The page talks to the shell (app/Sources/Adapter.swift) through one message handler, `gasho`, and sends only four
// kinds of message: `notify`, `keychain`, `firstFrame` and `report`. The shell gives the page `globalThis.gashoShell`
// (its launch time, and its memory once a second).

const status = document.getElementById("status");
const handler = globalThis.webkit?.messageHandlers?.gasho;

function post(message) {
  if (!handler) {
    return Promise.reject(new Error("殻がありません（WKWebView の外で開いています）"));
  }
  return handler.postMessage(message);
}

function showError(error) {
  const message = `${error?.message ?? error}`;
  console.error(error);
  if (status) {
    status.hidden = false;
    status.textContent = `動きませんでした：${message}`;
    status.setAttribute("role", "alert");
  }
  post({ type: "report", values: { pageError: message } }).catch(() => {});
}

addEventListener("error", (event) => showError(event.error ?? event.message));
addEventListener("unhandledrejection", (event) => showError(event.reason));

// Fetched from the start, alongside the module; main.rs awaits it before it opens the window.
const font = fetch("./fonts/NotoSansJP-Regular.otf").then(async (response) => {
  if (!response.ok) {
    throw new Error(`字体が読めません：HTTP ${response.status}`);
  }
  return new Uint8Array(await response.arrayBuffer());
});
// Not left unhandled before main.rs awaits it.
font.catch(() => {});

let ui = null;
let pluginError = null;

async function loadPlugin() {
  const { instantiate } = await import("./plugin/plugin.js");
  const instance = await instantiate(
    (path) => WebAssembly.compileStreaming(fetch(new URL(`./plugin/${path}`, import.meta.url))),
    {
      // The one host function of plugin/wit/plugin.wit.
      "gasho:poc/host": {
        greet: (name) => `${name}さん、こんにちは。これは WebView の host が返した文です`,
      },
    },
  );
  return instance.ui ?? instance["gasho:poc/ui"];
}

globalThis.gashoPoc = {
  now: () => performance.now(),
  fontData: () => font,

  environment() {
    // The canvas GPUI kept: getContext gives back the context it already has, and null for any other kind.
    const canvas = document.querySelector("canvas");
    let backend = "不明";
    if (canvas?.getContext("webgpu")) {
      backend = "WebGPU";
    } else if (canvas?.getContext("webgl2")) {
      backend = "WebGL2";
    }
    return JSON.stringify({
      backend,
      secureContext: globalThis.isSecureContext === true,
      webgpu: "gpu" in navigator,
      crossOriginIsolated: globalThis.crossOriginIsolated === true,
    });
  },

  firstFrame() {
    status?.remove();
    const launchedAt = globalThis.gashoShell?.launchedAtMs;
    const times = {
      sinceLaunchMs: typeof launchedAt === "number" ? Math.round(Date.now() - launchedAt) : null,
      sinceNavigationMs: Math.round(performance.now()),
    };
    post({ type: "firstFrame", ...times }).catch(() => {});
    return JSON.stringify(times);
  },

  pluginParts() {
    if (!ui) {
      throw pluginError ?? new Error("プラグインがありません");
    }
    return JSON.stringify(ui.render());
  },

  async keychainRoundTrip(value) {
    await post({ type: "keychain", op: "set", key: "poc", value });
    return await post({ type: "keychain", op: "get", key: "poc" });
  },

  notify: (title, body) => post({ type: "notify", title, body }),
  report: (json) => post({ type: "report", values: JSON.parse(json) }).catch(() => {}),
  shellMemory: () => globalThis.gashoShell?.memory ?? "",
};

try {
  const wasm = fetch("./gasho-ios-web_bg.wasm");
  const [bindings, loaded] = await Promise.all([
    import("./gasho-ios-web.js"),
    loadPlugin().catch((error) => {
      pluginError = error;
      return null;
    }),
  ]);
  ui = loaded;
  if (status) {
    status.textContent = "GPUI を起こしています…";
  }
  // Runs main.rs's `main`: GPUI picks WebGPU or WebGL2 and shows its own message if neither works.
  await bindings.default({ module_or_path: wasm });
} catch (error) {
  showError(error);
}
