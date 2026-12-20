// SPDX-FileCopyrightText: 2026 4rtofl
//
// SPDX-License-Identifier: MPL-2.0

// Starts the prototype's page (4rtofl/Gasho.iOS#2): sets up `globalThis.gashoPoc`, which the GPUI module calls
// (web/src/main.rs, `mod bridge`), loads the plugin's component (plugin/, turned into JavaScript by jco), then starts
// the GPUI module. The Japanese font, the plugin and the module are fetched together.
//
// The page talks to the shell (app/Sources/Adapter.swift) through one message handler, `gasho`, and sends only four
// kinds of message: `notify`, `keychain`, `firstFrame` and `report`. The shell gives the page `globalThis.gashoShell`
// (its launch time, and its memory once a second). Besides the values it shows, `report` carries what helps find why a
// screen stays blank or slow (`diagnostics`): the time each step of the start took, the canvas, what WebGPU gave,
// pixels read back right after GPUI drew, and the console's warnings and errors.

// Under CI, the shell can make the page see a smaller screen scale (-GashoDevicePixelRatio): GPUI sizes its canvas by
// it, so a blank screen at 3 and a drawn one at 1 points at the GPU memory the simulator gives.
const forcedRatio = globalThis.gashoShell?.devicePixelRatio;
if (typeof forcedRatio === "number" && forcedRatio > 0) {
  Object.defineProperty(globalThis, "devicePixelRatio", { get: () => forcedRatio, configurable: true });
}

// Under CI in Safari (ci/safari-smoke.py): ?preserve keeps the canvas's drawing buffer after each frame, so it can be
// read at any time; ?snapshot keeps an image of the canvas at the first frame (gashoPage.canvasImage).
const query = new URLSearchParams(location.search);
const snapshot = query.has("snapshot");
if (query.has("preserve")) {
  const getContext = HTMLCanvasElement.prototype.getContext;
  HTMLCanvasElement.prototype.getContext = function (kind, attributes) {
    return getContext.call(this, kind, kind === "webgl2" ? { ...attributes, preserveDrawingBuffer: true } : attributes);
  };
}

const status = document.getElementById("status");
const handler = globalThis.webkit?.messageHandlers?.gasho;

// Milliseconds since the page started loading, at each step of the start (here and in main.rs: `gashoPoc.mark`).
const marks = { script: Math.round(performance.now()) };
const mark = (name) => {
  marks[name] ??= Math.round(performance.now());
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

// Callbacks to run right after the next animation frame GPUI draws in, before the browser shows (and clears) it.
let afterFrame = [];
const requestAnimationFrame = globalThis.requestAnimationFrame.bind(globalThis);
globalThis.requestAnimationFrame = (callback) =>
  requestAnimationFrame((time) => {
    callback(time);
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
// and the pixel in the middle. Sent once at the end (`timeline`).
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

// Every message the page meant for the shell, also kept here: in Safari, without the shell, CI reads them through
// WebDriver (ci/safari-smoke.py).
globalThis.gashoPage = { messages: [] };

function post(message) {
  globalThis.gashoPage.messages.push({ at: Math.round(performance.now()), ...message });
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

// Fetched from the start, alongside the module; main.rs awaits it before it opens the window.
const font = fetch("./fonts/NotoSansJP-Regular.otf").then(async (response) => {
  if (!response.ok) {
    throw new Error(`字体が読めません：HTTP ${response.status}`);
  }
  const bytes = new Uint8Array(await response.arrayBuffer());
  mark("font-fetched");
  return bytes;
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
  mark,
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
        if (snapshot) {
          // For CI in Safari (ci/safari-smoke.py): the canvas itself, to compare with the screenshot.
          globalThis.gashoPage.canvasImage = document.querySelector("canvas")?.toDataURL("image/png") ?? null;
        }
        document.querySelector("canvas")?.addEventListener("webglcontextlost", () => {
          showError(new Error("WebGL のコンテキストを失いました"));
        });
        post({ type: "report", values: { diagnostics: diagnostics("first-frame") } }).catch(() => {});
        sampleTimeline();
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

  async keychainRoundTrip(value) {
    await post({ type: "keychain", op: "set", key: "poc", value });
    return await post({ type: "keychain", op: "get", key: "poc" });
  },

  notify: (title, body) => post({ type: "notify", title, body }),
  report(json) {
    post({ type: "report", values: { ...JSON.parse(json), marks, console: [...consoleLines] } }).catch(() => {});
    if (globalThis.gashoShell?.exercise) {
      // After CI's first screenshot (ci/sim-smoke.sh).
      setTimeout(() => exercise().catch(showError), 4000);
    }
  },
  shellMemory: () => globalThis.gashoShell?.memory ?? "",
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
