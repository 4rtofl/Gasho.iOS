// SPDX-FileCopyrightText: 2026 4rtofl
//
// SPDX-License-Identifier: MPL-2.0

// What the Swift tests of `gashoHost` talk to (app/Tests, run by ci/sim-test.sh): an HTTP and WebSocket server on the
// Mac, which the simulator reaches at 127.0.0.1 and, as another host name, at localhost. It needs nothing but Node.
//
//   node ci/test-server.mjs [port]
//
// HTTP:
//   /echo             what was asked, as JSON: { method, headers: [[name, value]], body: <base64> }
//   /set-cookie       two Set-Cookie headers, one with a comma in its Expires
//   /status/<n>       that status, with a body
//   /redirect?to=<url>&status=<n>
//   /hops/<n>         redirects n times (302), then as /echo
//   /slow?ms=<n>      answers after that long
//   /stall            sends its headers and the start of the body, then nothing more
//   /bytes/<n>        n bytes, without a Content-Length
//   /sockets          how many WebSockets are open now, as JSON: { open }
//   /api/health       as gasho-hub, for Gasho.GPUI's app itself (app/Tests/AppLogTests.swift)
//   /api/me           the same: whichever device asks is known
//
// WebSocket:
//   /ws/echo          first the headers of the handshake as JSON ([[name, value]]), then each text back
//   /ws/burst         three texts and a close (4000) at once
//   /ws/close/<code>  closes with that code and the reason "test"
//   /ws/deny/<status> refuses the handshake with that status
//   /ws/drop          opens, then cuts the connection without a close
//   /ws/never         never answers the handshake
//   /ws/client        as gasho-hub: opens once for each device (its cookie), then closes (4000); refuses it later (503)

import { createHash } from "node:crypto";
import { createServer } from "node:http";

const port = Number(process.argv[2] ?? 18730);
const sockets = new Set();
/** The cookies of the devices /ws/client has opened for. */
const devices = new Set();

const pairs = (request) => {
  const headers = [];
  for (let index = 0; index < request.rawHeaders.length; index += 2) {
    headers.push([request.rawHeaders[index].toLowerCase(), request.rawHeaders[index + 1]]);
  }
  return headers;
};

const json = (response, value) => {
  response.writeHead(200, { "Content-Type": "application/json" });
  response.end(JSON.stringify(value));
};

async function echo(request, response) {
  const chunks = [];
  for await (const chunk of request) {
    chunks.push(chunk);
  }
  json(response, {
    method: request.method,
    headers: pairs(request),
    body: Buffer.concat(chunks).toString("base64"),
  });
}

function serve(request, response) {
  const url = new URL(request.url, "http://server");
  const [, name, value] = url.pathname.split("/");
  switch (name) {
    case "echo":
      return echo(request, response);
    case "set-cookie":
      response.writeHead(200, [
        ["Set-Cookie", "gasho_device=gasho-secret-id.token; Path=/; HttpOnly; Expires=Wed, 21 Oct 2037 07:28:00 GMT"],
        ["Set-Cookie", "other=1; Path=/"],
        ["X-Two", "a"],
      ].flat());
      return response.end("cookies");
    case "status":
      response.writeHead(Number(value), { "Content-Type": "text/plain" });
      return response.end(`answer ${value}`);
    case "redirect":
      response.writeHead(Number(url.searchParams.get("status") ?? 302), { Location: url.searchParams.get("to") });
      return response.end("elsewhere");
    case "hops":
      if (Number(value) === 0) {
        return echo(request, response);
      }
      response.writeHead(302, { Location: `/hops/${Number(value) - 1}` });
      return response.end();
    case "slow":
      return setTimeout(() => response.end("late"), Number(url.searchParams.get("ms")));
    case "stall":
      response.writeHead(200, { "Content-Type": "text/plain" });
      return response.write("start");
    case "bytes": {
      let left = Number(value);
      const chunk = Buffer.alloc(16384, 97);
      while (left > 0) {
        response.write(chunk.subarray(0, Math.min(left, chunk.length)));
        left -= chunk.length;
      }
      return response.end();
    }
    case "sockets":
      return json(response, { open: sockets.size });
    case "api":
      if (value === "health") {
        return json(response, { ok: true, version: "test", protocol: 1 });
      }
      if (value === "me") {
        return json(response, { id: "phone", name: "iPhone" });
      }
      response.writeHead(404);
      return response.end("not found");
    default:
      response.writeHead(404);
      return response.end("not found");
  }
}

const TEXT = 1;
const CLOSE = 8;
const PING = 9;
const PONG = 10;

function frame(opcode, payload) {
  const length = payload.length;
  let header;
  if (length < 126) {
    header = Buffer.from([0x80 | opcode, length]);
  } else if (length < 65536) {
    header = Buffer.alloc(4);
    header.writeUInt16BE(length, 2);
    header[1] = 126;
  } else {
    header = Buffer.alloc(10);
    header.writeBigUInt64BE(BigInt(length), 2);
    header[1] = 127;
  }
  header[0] = 0x80 | opcode;
  return Buffer.concat([header, payload]);
}

const text = (value) => frame(TEXT, Buffer.from(value));

function closing(code, reason) {
  const payload = Buffer.alloc(2 + Buffer.byteLength(reason));
  payload.writeUInt16BE(code, 0);
  payload.write(reason, 2);
  return frame(CLOSE, payload);
}

/** Calls `take(opcode, payload)` with each whole message `socket` receives, its fragments put together. */
function readFrames(socket, take) {
  let chunks = [];
  let size = 0;
  let wanted = 2;
  let message = [];
  let kind = 0;
  socket.on("data", (data) => {
    chunks.push(data);
    size += data.length;
    // Put together only once there is enough of it: a message of some MiB comes in thousands of pieces.
    while (size >= wanted) {
      const buffer = chunks.length === 1 ? chunks[0] : Buffer.concat(chunks);
      chunks = [buffer];
      let length = buffer[1] & 127;
      let at = 2;
      if (length === 126) {
        at = 4;
        if (size < at) {
          wanted = at;
          return;
        }
        length = buffer.readUInt16BE(2);
      } else if (length === 127) {
        at = 10;
        if (size < at) {
          wanted = at;
          return;
        }
        length = Number(buffer.readBigUInt64BE(2));
      }
      const masked = (buffer[1] & 128) !== 0;
      const start = at + (masked ? 4 : 0);
      if (size < start + length) {
        wanted = start + length;
        return;
      }
      const payload = Buffer.from(buffer.subarray(start, start + length));
      if (masked) {
        for (let index = 0; index < length; index += 1) {
          payload[index] ^= buffer[at + (index & 3)];
        }
      }
      const rest = buffer.subarray(start + length);
      chunks = [rest];
      size = rest.length;
      wanted = 2;
      const opcode = buffer[0] & 15;
      if (opcode >= CLOSE) {
        take(opcode, payload);
        continue;
      }
      kind = opcode || kind;
      message.push(payload);
      if (buffer[0] & 128) {
        take(kind, Buffer.concat(message));
        message = [];
      }
    }
  });
}

function upgrade(request, socket) {
  let [, , name, value] = new URL(request.url, "http://server").pathname.split("/");
  socket.on("error", () => {});
  if (name === "client" && devices.has(request.headers.cookie)) {
    [name, value] = ["deny", "503"];
  }
  if (name === "never") {
    return;
  }
  if (name === "deny") {
    socket.end(`HTTP/1.1 ${value} Denied\r\nContent-Length: 6\r\nConnection: close\r\n\r\ndenied`);
    return;
  }
  const accept = createHash("sha1")
    .update(`${request.headers["sec-websocket-key"]}258EAFA5-E914-47DA-95CA-C5AB0DC85B11`)
    .digest("base64");
  socket.write(
    "HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n" +
      `Sec-WebSocket-Accept: ${accept}\r\n\r\n`,
  );
  sockets.add(socket);
  socket.on("close", () => sockets.delete(socket));
  readFrames(socket, (opcode, payload) => {
    if (opcode === CLOSE) {
      sockets.delete(socket);
      if (socket.writable) {
        socket.end(frame(CLOSE, payload));
      }
    } else if (opcode === PING) {
      socket.write(frame(PONG, payload));
    } else if (opcode === TEXT && name === "echo") {
      socket.write(frame(TEXT, payload));
    }
  });
  switch (name) {
    case "echo":
      socket.write(text(JSON.stringify(pairs(request))));
      break;
    case "burst":
      socket.write(Buffer.concat([text("one"), text("two"), text("three"), closing(4000, "burst")]));
      break;
    case "close":
      socket.write(closing(Number(value), "test"));
      break;
    case "client":
      devices.add(request.headers.cookie);
      setTimeout(() => socket.write(closing(4000, "")), 200);
      break;
    case "drop":
      setTimeout(() => socket.destroy(), 200);
      break;
  }
}

// Both names of this machine: 127.0.0.1, and localhost, which the simulator may look up as ::1.
for (const host of ["127.0.0.1", "::1"]) {
  createServer(serve).on("upgrade", upgrade).listen(port, host, () => console.log(`listening on ${host} ${port}`));
}
