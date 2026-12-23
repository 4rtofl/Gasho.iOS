// SPDX-FileCopyrightText: 2026 4rtofl
//
// SPDX-License-Identifier: MPL-2.0

// Starts the prototype's page (4rtofl/Gasho.iOS#2): sets up `globalThis.gashoPoc`, which the GPUI module calls
// (web/src/main.rs, `mod bridge`), loads the plugin's component (plugin/, turned into JavaScript by jco), then starts
// the GPUI module. The fonts, the plugin and the module are fetched together.
//
// Notifications and the Keychain go through `globalThis.gashoHost` (host.mjs), as Gasho.GPUI's app will. For CI, the page
// tells the shell (app/Sources/Adapter.swift) two kinds of message through the message handler `gasho`: `firstFrame` and
// `report`. The shell gives the page `globalThis.gashoShell`
// (its launch time, and once a second its memory and whether the phone is in Low Power Mode). Besides the values it
// shows, `report` carries what helps find why a screen stays blank or slow (`diagnostics`): the time each step of the
// start took, the canvas, what WebGPU gave, pixels read back right after GPUI drew, and the console's warnings and
// errors.

import { connectHost } from "./host.mjs";

const status = document.getElementById("status");
const handler = globalThis.webkit?.messageHandlers?.gasho;

// Milliseconds since the page started loading, at each step of the start (here and in main.rs: `gashoPoc.mark`).
const marks = { script: Math.round(performance.now()) };
const mark = (name) => {
  marks[name] ??= Math.round(performance.now());
  if (name === "main") {
    // The wasm module started (main.rs, `main`): the first thing CI waits for (ci/sim-smoke.sh).
    const launchedAt = globalThis.gashoShell?.launchedAtMs;
    post({
      type: "report",
      values: {
        main: {
          sinceLaunchMs: typeof launchedAt === "number" ? Math.round(Date.now() - launchedAt) : null,
          sinceNavigationMs: marks.main,
        },
      },
    }).catch(() => {});
  }
};

// The console's warnings and errors (GPUI's logger writes there, for one why WebGPU was not used), the last 40.
const consoleLines = [];
for (const level of ["warn", "error"]) {
  const original = console[level].bind(console);
  console[level] = (...args) => {
    const line = args.map((arg) => (arg instanceof Error ? `${arg.name}: ${arg.message}` : `${arg}`)).join(" ");
    consoleLines.push(`${level}: ${line}`.slice(0, 600));
    consoleLines.splice(0, Math.max(0, consoleLines.length - 40));
    original(...args);
  };
}

// What WebGPU gives this page, asked once alongside GPUI's own start.
const webgpuProbe = (async () => {
  if (!navigator.gpu) {
    return { navigatorGpu: false };
  }
  try {
    const adapter = await navigator.gpu.requestAdapter();
    if (!adapter) {
      return { navigatorGpu: true, adapter: null };
    }
    const info = adapter.info ?? {};
    return {
      navigatorGpu: true,
      adapter: {
        vendor: info.vendor,
        architecture: info.architecture,
        device: info.device,
        description: info.description,
        isFallbackAdapter: adapter.isFallbackAdapter ?? info.isFallbackAdapter,
        maxTextureDimension2D: adapter.limits?.maxTextureDimension2D,
        features: [...(adapter.features ?? [])].length,
      },
    };
  } catch (error) {
    return { navigatorGpu: true, error: `${error?.message ?? error}` };
  }
})();
let webgpu = null;
webgpuProbe.then((result) => {
  webgpu = result;
  mark("webgpu-probed");
});

// The frames GPUI drew from the first movement of a scroll on, three numbers each: when the animation frame started, how
// long its callback took (the page's own work, not the GPU's), and whether the screen had moved (1 or 0). main.rs says
// what it drew (`drew`), takes them once the screen has stopped (`takeScrollFrames`) and only then works them out, so
// that timing a scroll does not slow it down.
let scrollFrames = [];
let scrolledAt = 0;
// Within an animation frame: whether the screen moved, or null while GPUI has not drawn.
let drew = null;

// Callbacks to run right after the next animation frame GPUI draws in, before the browser shows (and clears) it.
let afterFrame = [];
const requestAnimationFrame = globalThis.requestAnimationFrame.bind(globalThis);
globalThis.requestAnimationFrame = (callback) =>
  requestAnimationFrame((time) => {
    drew = null;
    const started = performance.now();
    callback(time);
    const ended = performance.now();
    if (drew || (drew !== null && scrollFrames.length > 0)) {
      scrollFrames.push(started, ended - started, drew ? 1 : 0);
      scrolledAt = drew ? ended : scrolledAt;
    }
    const callbacks = afterFrame;
    afterFrame = [];
    for (const run of callbacks) {
      try {
        run();
      } catch (error) {
        consoleLines.push(`error: afterFrame: ${error?.message ?? error}`);
      }
    }
  });

// How much of the canvas GPUI just drew differs from its ground (its most common color), read back through a 2D canvas
// at half the size: works for WebGL2 and WebGPU alike, right after the frame, before the browser clears it. The box is
// where those pixels are, in fractions of the canvas.
function drawnPart(canvas) {
  if (canvas.width < 2 || canvas.height < 2) {
    return { share: 0 };
  }
  try {
    const width = Math.max(1, Math.floor(canvas.width / 2));
    const height = Math.max(1, Math.floor(canvas.height / 2));
    const copy = new OffscreenCanvas(width, height);
    const context = copy.getContext("2d", { willReadFrequently: true });
    context.drawImage(canvas, 0, 0, width, height);
    const data = context.getImageData(0, 0, width, height).data;
    const counts = new Map();
    for (let index = 0; index < data.length; index += 4 * 7) {
      const key = (data[index] << 16) | (data[index + 1] << 8) | data[index + 2];
      counts.set(key, (counts.get(key) ?? 0) + 1);
    }
    let ground = 0;
    let most = -1;
    for (const [key, count] of counts) {
      if (count > most) {
        most = count;
        ground = key;
      }
    }
    const [r, g, b] = [(ground >> 16) & 255, (ground >> 8) & 255, ground & 255];
    let drawn = 0;
    let left = width;
    let top = height;
    let right = -1;
    let bottom = -1;
    for (let y = 0; y < height; y += 1) {
      for (let x = 0; x < width; x += 1) {
        const index = (y * width + x) * 4;
        if (Math.max(Math.abs(data[index] - r), Math.abs(data[index + 1] - g), Math.abs(data[index + 2] - b)) > 24) {
          drawn += 1;
          left = Math.min(left, x);
          right = Math.max(right, x);
          top = Math.min(top, y);
          bottom = Math.max(bottom, y);
        }
      }
    }
    const round = (value) => Math.round(value * 1000) / 1000;
    return {
      share: round(drawn / (width * height)),
      pixels: drawn,
      ground: [r, g, b, data[3]],
      box: drawn ? [round(left / width), round(top / height), round((right + 1) / width), round((bottom + 1) / height)] : null,
    };
  } catch (error) {
    return { share: 0, error: `${error?.message ?? error}` };
  }
}

function canvasState() {
  const canvas = document.querySelector("canvas");
  if (!canvas) {
    return { canvas: null };
  }
  const rect = canvas.getBoundingClientRect();
  const state = {
    css: [Math.round(rect.width), Math.round(rect.height)],
    backing: [canvas.width, canvas.height],
    devicePixelRatio: globalThis.devicePixelRatio,
    viewport: [globalThis.innerWidth, globalThis.innerHeight],
    drawn: drawnPart(canvas),
  };
  const gl = canvas.getContext("webgl2");
  if (gl) {
    // The default framebuffer, which GPUI's frame was just drawn into: a few pixels read back.
    const error = gl.getError();
    const bound = gl.getParameter(gl.READ_FRAMEBUFFER_BINDING);
    gl.bindFramebuffer(gl.READ_FRAMEBUFFER, null);
    const pixel = new Uint8Array(4);
    const samples = [
      [0.5, 0.5],
      [0.1, 0.9],
      [0.5, 0.85],
      [0.3, 0.7],
      [0.9, 0.1],
    ].map(([across, up]) => {
      const x = Math.floor(gl.drawingBufferWidth * across);
      const y = Math.floor(gl.drawingBufferHeight * up);
      gl.readPixels(x, y, 1, 1, gl.RGBA, gl.UNSIGNED_BYTE, pixel);
      return { x, y, rgba: [...pixel] };
    });
    gl.bindFramebuffer(gl.READ_FRAMEBUFFER, bound);
    Object.assign(state, {
      glErrorAfterDraw: error,
      glErrorAfterRead: gl.getError(),
      contextLost: gl.isContextLost(),
      drawingBuffer: [gl.drawingBufferWidth, gl.drawingBufferHeight],
      attributes: gl.getContextAttributes(),
      renderer: gl.getParameter(gl.RENDERER),
      samples,
    });
  }
  return state;
}

// For 12 s after the first frame, every 500 ms, right after a frame: the canvas's size, whether the context is lost,
// and the pixel in the middle. Sent once at the end (`timeline`). Only under CI (the shell's `exercise`): it reads the
// whole canvas back each time, which would hold up a scroll.
function sampleTimeline() {
  const started = performance.now();
  const timeline = [];
  const timer = setInterval(() => {
    afterFrame.push(() => {
      const state = canvasState();
      timeline.push({
        ms: Math.round(performance.now() - started),
        backing: state.backing,
        drawingBuffer: state.drawingBuffer,
        lost: state.contextLost,
        middle: state.samples?.[0]?.rgba,
        drawn: state.drawn?.share,
      });
    });
    if (performance.now() - started >= 12000) {
      clearInterval(timer);
      post({ type: "report", values: { timeline, console: [...consoleLines] } }).catch(() => {});
    }
  }, 500);
}

function diagnostics(when) {
  return {
    when,
    marks,
    webgpu,
    canvas: canvasState(),
    console: [...consoleLines],
  };
}

// Why GPUI did not draw with WebGPU, from its warning (gpui_platform_web, initialize_graphics).
function webgpuError() {
  const line = consoleLines.find((entry) => entry.includes("WebGPU initialization failed"));
  if (line) {
    return line.replace(/^warn: /, "");
  }
  if (webgpu && !webgpu.navigatorGpu) {
    return "navigator.gpu がない";
  }
  if (webgpu && webgpu.adapter === null) {
    return "requestAdapter() が null を返した";
  }
  return webgpu?.error ?? null;
}

function post(message) {
  if (!handler) {
    return Promise.reject(new Error("殻がありません（WKWebView の外で開いています）"));
  }
  return handler.postMessage(message);
}

function showError(error) {
  const message = `${error?.message ?? error}`;
  console.error(message);
  if (status) {
    status.hidden = false;
    status.textContent = `動きませんでした：${message}`;
    status.setAttribute("role", "alert");
  }
  post({ type: "report", values: { pageError: message, diagnostics: diagnostics("error") } }).catch(() => {});
}

addEventListener("error", (event) => showError(event.error ?? event.message));
addEventListener("unhandledrejection", (event) => showError(event.reason));

// Fetched from the start, alongside the module; main.rs awaits them before it opens the window.
let fonts = Promise.all(
  ["Regular", "Medium", "SemiBold"].map(async (weight) => {
    const file = `GenInterfaceJP-${weight}.ttf`;
    const response = await fetch(`./fonts/${file}`);
    if (!response.ok) {
      throw new Error(`フォントが読めません：${file}：HTTP ${response.status}`);
    }
    return new Uint8Array(await response.arrayBuffer());
  }),
).then((files) => {
  mark("font-fetched");
  return files;
});
// Not left unhandled before main.rs awaits them.
fonts.catch(() => {});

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

// The settings the prototype keeps through `gashoHost`. The app that takes this page's place reads the same ones: with an
// empty `server` and no device, they are those of an app not registered yet (Gasho.GPUI, src/config.rs). `sample.token`
// stands for the device's token, which CI looks for in everything logged (ci/check-events.py, SECRET).
const sampleConfig = (value, launches) =>
  JSON.stringify({ server: "", sample: { value, launches, token: `gasho-secret-${Math.random().toString(36).slice(2)}` } });
const sampleOf = (config) => {
  try {
    return JSON.parse(config)?.sample ?? null;
  } catch {
    return null;
  }
};
// How many launches before this one saved settings that were still there when it started, and whether what this one saved
// came back.
let earlierLaunches = null;
let keychainMatched = null;

globalThis.gashoPoc = {
  now: () => performance.now(),
  mark,
  // Handed over once: 18 MB that the page need not keep.
  fontData() {
    const files = fonts;
    fonts = null;
    return files;
  },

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
      webgpuAdapter: webgpu?.adapter
        ? [webgpu.adapter.vendor, webgpu.adapter.architecture, webgpu.adapter.description].filter(Boolean).join(" ") ||
          "あり（名前なし）"
        : null,
      webgpuError: backend === "WebGPU" ? null : webgpuError(),
      crossOriginIsolated: globalThis.crossOriginIsolated === true,
    });
  },

  // Called after GPUI's first frame, which it draws on a 1x1 canvas before it has the screen's size. Resolves once a
  // frame is drawn at the screen's size: the canvas's backing is its CSS size times the device pixel ratio, and more
  // than 0.5 % of it, read back right after GPUI's animation frame, differs from its ground.
  firstFrame() {
    const launchedAt = globalThis.gashoShell?.launchedAtMs;
    mark("gpui-first-frame");
    if (globalThis.gashoShell?.exercise) {
      // After CI's first screenshot (ci/sim-smoke.sh).
      setTimeout(() => exercise().catch(showError), 4000);
    }
    // GPUI opened its window and asked for its first frame: what CI waits for before its screenshot.
    post({
      type: "report",
      values: {
        gpuiFrame: {
          sinceLaunchMs: typeof launchedAt === "number" ? Math.round(Date.now() - launchedAt) : null,
          sinceNavigationMs: Math.round(performance.now()),
        },
        marks,
      },
    }).catch(() => {});
    // Losing the context leaves the screen blank while the page goes on: told as a clue (ci/check-events.py counts it
    // with what is drawn).
    document.querySelector("canvas")?.addEventListener("webglcontextlost", () => {
      console.error("WebGL のコンテキストを失いました");
      post({ type: "report", values: { diagnostics: diagnostics("context-lost") } }).catch(() => {});
    });
    return new Promise((resolve) => {
      const check = () => {
        const canvas = canvasState();
        const css = canvas.css ?? [0, 0];
        const ratio = canvas.devicePixelRatio ?? 1;
        const sized =
          canvas.backing?.[0] > 1 &&
          canvas.backing.every((side, index) => Math.abs(side - Math.round(css[index] * ratio)) <= 2);
        // GPUI's screen, not its ground alone (ci/check-events.py, MIN_CANVAS_DRAWN).
        const drawn = (canvas.drawn?.share ?? 0) >= 0.005;
        if (!sized || !drawn || canvas.contextLost) {
          afterFrame.push(check);
          return;
        }
        status?.remove();
        mark("first-frame");
        const times = {
          sinceLaunchMs: typeof launchedAt === "number" ? Math.round(Date.now() - launchedAt) : null,
          sinceNavigationMs: Math.round(performance.now()),
        };
        post({ type: "firstFrame", ...times, marks, canvas }).catch(() => {});
        post({ type: "report", values: { diagnostics: diagnostics("first-frame") } }).catch(() => {});
        if (globalThis.gashoShell?.exercise) {
          sampleTimeline();
        }
        resolve(JSON.stringify(times));
      };
      afterFrame.push(check);
    });
  },

  pluginParts() {
    if (!ui) {
      throw pluginError ?? new Error("プラグインがありません");
    }
    return JSON.stringify(ui.render());
  },

  // Saves `value` with the settings, then connects again, as a page loaded anew does: that reads the Keychain.
  async keychainRoundTrip(value) {
    if (!globalThis.gashoHost) {
      throw new Error("gashoHost がありません");
    }
    earlierLaunches = sampleOf(globalThis.gashoHost.config())?.launches ?? 0;
    const config = sampleConfig(value, earlierLaunches + 1);
    await globalThis.gashoHost.saveConfig(config);
    globalThis.gashoHost = await connectHost();
    keychainMatched = globalThis.gashoHost.config() === config;
    return sampleOf(globalThis.gashoHost.config())?.value;
  },

  async notify(title, body) {
    if (!globalThis.gashoHost) {
      throw new Error("gashoHost がありません");
    }
    await globalThis.gashoHost.notify({ id: "sample", title, body });
    return "出しました";
  },
  report(json) {
    const values = JSON.parse(json);
    // The settings are not logged: only whether they came back.
    const keychain = { matched: keychainMatched, earlierLaunches, error: values.keychain?.error ?? null };
    post({ type: "report", values: { ...values, keychain, marks, console: [...consoleLines] } }).catch(() => {});
  },
  shellMemory: () => globalThis.gashoShell?.memory ?? "",
  lowPower: () => globalThis.gashoShell?.lowPower,

  drew(moved) {
    drew = moved;
  },
  takeScrollFrames(stopMs) {
    if (performance.now() - scrolledAt < stopMs) {
      return new Float64Array();
    }
    const frames = Float64Array.from(scrollFrames);
    scrollFrames = [];
    return frames;
  },
};

const sleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms));

// Under CI (the shell's `exercise`), touches the screen with synthetic events, as a finger and a hardware keyboard
// would: the pointer over the whole screen (hover), Tab through the focusable parts (focus rings), and the wheel down
// and back up (scrolling). These run the parts of egpui that read the clock. A panic in the module comes back as an
// error (showError), which the shell logs as `page-error`.
async function exercise() {
  const started = performance.now();
  const canvas = document.querySelector("canvas");
  const keys = document.querySelector("textarea");
  if (!canvas || !keys) {
    throw new Error("触る相手（canvas と textarea）がありません");
  }
  const rect = canvas.getBoundingClientRect();
  const steps = [];

  for (let row = 0; row <= 24; row += 1) {
    for (const across of [0.25, 0.5, 0.75]) {
      canvas.dispatchEvent(
        new PointerEvent("pointermove", {
          clientX: rect.left + rect.width * across,
          clientY: rect.top + (rect.height * row) / 24,
          pointerId: 1,
          pointerType: "mouse",
          isPrimary: true,
          bubbles: true,
          cancelable: true,
        }),
      );
    }
    await sleep(40);
  }
  steps.push("hover");

  for (let press = 0; press < 8; press += 1) {
    for (const type of ["keydown", "keyup"]) {
      keys.dispatchEvent(
        new KeyboardEvent(type, { key: "Tab", code: "Tab", keyCode: 9, bubbles: true, cancelable: true }),
      );
    }
    await sleep(200);
  }
  steps.push("focus");

  for (const deltaY of [600, 600, -600, -600]) {
    canvas.dispatchEvent(
      new WheelEvent("wheel", {
        clientX: rect.left + rect.width / 2,
        clientY: rect.top + rect.height / 2,
        deltaY,
        deltaMode: 0,
        bubbles: true,
        cancelable: true,
      }),
    );
    await sleep(400);
  }
  steps.push("scroll");

  // Frames keep running the focus rings' and the hover's animations for a while.
  await sleep(1500);
  await post({ type: "report", values: { exercise: { steps, ms: Math.round(performance.now() - started) } } });
}

try {
  // Before the module, which finds it there. Outside the shell there is none, and the page goes on without it.
  globalThis.gashoHost = handler ? await connectHost() : undefined;
  mark("host-connected");
  // Fetched and compiled apart from the start of the module, to see what each takes.
  const wasm = fetch("./gasho-ios-web_bg.wasm").then((response) => {
    mark("wasm-response");
    return WebAssembly.compileStreaming(response);
  });
  const [bindings, module, loaded] = await Promise.all([
    import("./gasho-ios-web.js").then((bindings) => {
      mark("module-imported");
      return bindings;
    }),
    wasm.then((module) => {
      mark("wasm-compiled");
      return module;
    }),
    loadPlugin()
      .catch((error) => {
        pluginError = error;
        return null;
      })
      .finally(() => mark("plugin-loaded")),
  ]);
  ui = loaded;
  if (status) {
    status.textContent = "GPUI を起こしています…";
  }
  // Runs main.rs's `main`: GPUI picks WebGPU or WebGL2 and shows its own message if neither works.
  await bindings.default({ module_or_path: module });
  mark("wasm-started");
} catch (error) {
  showError(error);
}
