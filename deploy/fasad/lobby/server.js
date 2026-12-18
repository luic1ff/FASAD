// ФАСАД lobby: online rooms with invite codes (see SERVER.md).
// POST /api/rooms {"mode": "city"|"regions"} -> {"code": "K7QX2M"}: starts a headless Godot server
//   for that room on 127.0.0.1 (WebSocket). GET /api/rooms/CODE -> {"mode", "age"} or 404.
// WebSocket /play/CODE: piped straight to that room's Godot server; players never reach it directly.
// A room's Godot quits by itself after --idle-exit seconds with nobody in it; the room then disappears.
// No dependencies: plain Node.
"use strict";
const http = require("http");
const net = require("net");
const crypto = require("crypto");
const { spawn } = require("child_process");

const PORT = Number(process.env.PORT || 8080);
const GODOT = process.env.GODOT_BIN || "/opt/godot/godot";
const GAME_DIR = process.env.GAME_DIR || "/opt/fasad";
const PORT_FROM = Number(process.env.ROOM_PORT_FROM || 7800);
const PORT_TO = Number(process.env.ROOM_PORT_TO || 7815);
const MAX_ROOMS = Number(process.env.MAX_ROOMS || 6);
const IDLE_EXIT = String(process.env.IDLE_EXIT || 120); // after everybody left
const FIRST_JOIN = String(process.env.FIRST_JOIN || 90); // nobody ever came in
const START_TIMEOUT_MS = 30000;
const CREATE_PER_MIN = 3; // per address
const ALPHABET = "ABCDEFGHJKLMNPQRSTUVWXYZ23456789"; // no 0/O, 1/I: codes are read aloud

const rooms = new Map(); // code -> {port, mode, proc, created, ready, waiters}
const createdBy = new Map(); // ip -> [timestamps]

function newCode() {
  let code;
  do {
    code = Array.from(crypto.randomBytes(6), (b) => ALPHABET[b % ALPHABET.length]).join("");
  } while (rooms.has(code));
  return code;
}

function freePort() {
  const used = new Set([...rooms.values()].map((r) => r.port));
  for (let p = PORT_FROM; p <= PORT_TO; p++) if (!used.has(p)) return p;
  return 0;
}

function clientIp(req) {
  return String(req.headers["x-forwarded-for"] || req.socket.remoteAddress || "").split(",")[0].trim();
}

function rateLimited(ip) {
  const now = Date.now();
  const recent = (createdBy.get(ip) || []).filter((t) => now - t < 60000);
  const over = recent.length >= CREATE_PER_MIN;
  if (!over) recent.push(now);
  createdBy.set(ip, recent);
  return over;
}

function reply(res, status, body) {
  res.writeHead(status, { "content-type": "application/json; charset=utf-8", "cache-control": "no-store" });
  res.end(JSON.stringify(body));
}

function startRoom(mode) {
  const port = freePort();
  if (!port) return null;
  const code = newCode();
  const args = ["--headless", "--path", GAME_DIR, "res://src/server/dedicated_main.tscn", "--",
    `--port=${port}`, "--ws", `--idle-exit=${IDLE_EXIT}`, `--first-join=${FIRST_JOIN}`];
  if (mode === "regions") args.push("--mode=regions");
  const proc = spawn(GODOT, args, { stdio: ["ignore", "pipe", "pipe"] });
  const room = { port, mode, proc, created: Date.now(), ready: false, waiters: [], players: 0 };
  rooms.set(code, room);
  const onLine = (chunk) => {
    const text = chunk.toString();
    process.stdout.write(`[${code}] ${text}`);
    const seen = text.match(/Dedicated: players (\d+)/g);
    if (seen) room.players = Number(seen[seen.length - 1].split(" ").pop());
    if (!room.ready && text.includes("Dedicated: listening")) {
      room.ready = true;
      room.waiters.splice(0).forEach((w) => w(true));
    }
  };
  proc.stdout.on("data", onLine);
  proc.stderr.on("data", (c) => process.stdout.write(`[${code}] ${c}`));
  proc.on("exit", (exitCode) => {
    console.log(`[${code}] room closed (${exitCode})`);
    rooms.delete(code);
    room.waiters.splice(0).forEach((w) => w(false));
  });
  console.log(`[${code}] room opened: ${mode}, port ${port}`);
  return code;
}

// Full house: close the oldest room nobody is in (a game abandoned a minute ago, a room never joined).
function evictEmptyRoom() {
  let oldest = null;
  for (const [code, r] of rooms) {
    if (r.players === 0 && r.ready && (!oldest || r.created < oldest[1].created)) oldest = [code, r];
  }
  if (!oldest) return Promise.resolve(false);
  console.log(`[${oldest[0]}] closed to make room`);
  return new Promise((resolve) => {
    oldest[1].proc.once("exit", () => resolve(true));
    oldest[1].proc.kill("SIGTERM");
    setTimeout(() => resolve(!rooms.has(oldest[0])), 3000);
  });
}

function whenReady(room) {
  if (room.ready) return Promise.resolve(true);
  return new Promise((resolve) => {
    room.waiters.push(resolve);
    setTimeout(() => resolve(room.ready), START_TIMEOUT_MS);
  });
}

function readBody(req) {
  return new Promise((resolve) => {
    let data = "";
    req.on("data", (c) => {
      data += c;
      if (data.length > 1024) req.destroy();
    });
    req.on("end", () => resolve(data));
  });
}

const server = http.createServer(async (req, res) => {
  const url = new URL(req.url, "http://lobby");
  if (req.method === "GET" && url.pathname === "/api/health") {
    return reply(res, 200, { ok: true, rooms: rooms.size, max: MAX_ROOMS, empty: [...rooms.values()].filter((r) => r.players === 0).length });
  }
  if (req.method === "POST" && url.pathname === "/api/rooms") {
    let mode = "city";
    try {
      const body = JSON.parse((await readBody(req)) || "{}");
      if (body.mode === "regions") mode = "regions";
    } catch (_) { /* default mode */ }
    if (rateLimited(clientIp(req))) return reply(res, 429, { error: "Слишком часто: подождите минуту" });
    if (rooms.size >= MAX_ROOMS) await evictEmptyRoom();
    if (rooms.size >= MAX_ROOMS) return reply(res, 503, { error: "Все комнаты заняты игроками, попробуйте позже" });
    const code = startRoom(mode);
    if (!code) return reply(res, 503, { error: "Нет свободных комнат" });
    const ok = await whenReady(rooms.get(code) || { ready: false, waiters: [] });
    if (!ok) return reply(res, 500, { error: "Сервер комнаты не запустился" });
    return reply(res, 201, { code, mode });
  }
  const m = url.pathname.match(/^\/api\/rooms\/([A-Z0-9]{6})$/);
  if (req.method === "GET" && m) {
    const room = rooms.get(m[1]);
    if (!room) return reply(res, 404, { error: "Комната не найдена" });
    return reply(res, 200, { code: m[1], mode: room.mode, players: room.players, age: Math.round((Date.now() - room.created) / 1000) });
  }
  reply(res, 404, { error: "not found" });
});

// /play/CODE: hand the WebSocket over to the room's Godot server untouched.
server.on("upgrade", (req, socket, head) => {
  const m = (req.url || "").match(/^\/play\/([A-Z0-9]{6})\/?$/);
  const room = m ? rooms.get(m[1]) : null;
  if (!room || !room.ready) {
    socket.end("HTTP/1.1 404 Not Found\r\nConnection: close\r\n\r\n");
    return;
  }
  const upstream = net.connect(room.port, "127.0.0.1", () => {
    let head_lines = `GET / HTTP/1.1\r\n`;
    for (let i = 0; i < req.rawHeaders.length; i += 2) head_lines += `${req.rawHeaders[i]}: ${req.rawHeaders[i + 1]}\r\n`;
    upstream.write(head_lines + "\r\n");
    if (head && head.length) upstream.write(head);
    socket.pipe(upstream).pipe(socket);
  });
  const close = () => { socket.destroy(); upstream.destroy(); };
  upstream.on("error", close);
  socket.on("error", close);
  socket.on("close", () => upstream.destroy());
  upstream.on("close", () => socket.destroy());
});

server.listen(PORT, () => console.log(`lobby on :${PORT}, godot ${GODOT}, game ${GAME_DIR}`));
process.on("SIGTERM", () => {
  for (const r of rooms.values()) r.proc.kill("SIGTERM");
  process.exit(0);
});
