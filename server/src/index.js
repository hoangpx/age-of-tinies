// Sảnh chung Age of Tinies: đếm người online, ghép trận theo số trận dương (thắng trừ thua), chuyển tiếp dữ liệu trận, ghi thắng/thua.
// Một Durable Object "Lobby" giữ mọi kết nối. Tin chữ = JSON của sảnh; tin nhị phân = dữ liệu trận.
import { DurableObject } from "cloudflare:workers";

const ACCEPT_MS = 10000;
const WINDOW_BASE = 3;        // chênh số trận dương cho phép lúc mới tìm
const WINDOW_PER_SEC = 0.5;   // chờ càng lâu càng nới
const GRACE_MS = 60000;       // rớt mạng giữa trận: giữ trận chừng này để vào lại
const SILENT_MS = 12000;      // bản có nhịp tim mà im lâu hơn thế → coi như rớt
const WATCH_MS = 4000;

export default {
  async fetch(request, env) {
    const url = new URL(request.url);
    if (url.pathname === "/ws") {
      if (request.headers.get("Upgrade") !== "websocket") return new Response("websocket only", { status: 426 });
      return env.LOBBY.get(env.LOBBY.idFromName("main")).fetch(request);
    }
    return new Response("Age of Tinies lobby");
  },
};

export class Lobby extends DurableObject {
  async fetch() {
    const pair = new WebSocketPair();
    this.ctx.acceptWebSocket(pair[1]);
    pair[1].serializeAttachment({ state: "new" });
    return new Response(null, { status: 101, webSocket: pair[0] });
  }

  // ---------- tiện ích ----------
  att(ws) { return ws.deserializeAttachment() || { state: "new" }; }
  set(ws, patch) { ws.serializeAttachment({ ...this.att(ws), ...patch }); }
  send(ws, msg) { try { ws.send(JSON.stringify(msg)); } catch { /* đã đóng */ } }
  players() { return this.ctx.getWebSockets().filter((w) => w.readyState === 1 && this.att(w).pid); }
  socketOf(pid) { return this.players().find((w) => this.att(w).pid === pid); }

  stats() {
    const list = this.players().map((w) => this.att(w));
    const msg = {
      t: "stats",
      online: list.length,
      queue: list.filter((a) => a.state === "queued").length,
      matches: Math.floor(list.filter((a) => a.state === "playing").length / 2),
    };
    for (const w of this.players()) this.send(w, msg);
  }

  profile(p) { return { name: p.name, wins: p.wins, losses: p.losses }; }

  async webSocketMessage(ws, data) {
    const a = this.att(ws);
    if (typeof data !== "string") return this.relay(a, data);
    let m;
    try { m = JSON.parse(data); } catch { return; }
    if (m.t === "ping") { this.set(ws, { seen: Date.now() }); return this.send(ws, { t: "pong" }); }
    if (m.t === "auth") return this.auth(ws, m);
    if (!a.pid) return;
    switch (m.t) {
      case "find":
        if (a.state !== "idle") return;
        this.set(ws, { state: "queued", since: Date.now() });
        this.send(ws, { t: "queued" });
        await this.matchmake();
        break;
      case "cancel":
        if (a.state === "queued") { this.set(ws, { state: "idle" }); this.send(ws, { t: "idle" }); }
        break;
      case "accept": await this.accept(ws, a, m.match); break;
      case "decline": if (a.state === "found") await this.abort(a.match, a.pid); break;
      case "result": await this.result(a, m); break;
      case "leave": await this.leave(ws, a); break;
    }
    this.stats();
  }

  async auth(ws, m) {
    const id = String(m.id || "").slice(0, 64);
    const secret = String(m.secret || "").slice(0, 64);
    if (id.length < 8 || secret.length < 8) return this.send(ws, { t: "error", m: "Bad account" });
    const name = String(m.name || "Player").replace(/[\u0000-\u001f]/g, "").trim().slice(0, 16) || "Player";
    const key = "player:" + id;
    let p = await this.ctx.storage.get(key);
    if (!p) p = { secret, name, wins: 0, losses: 0 };
    else if (p.secret !== secret) return this.send(ws, { t: "error", m: "Wrong account key" });
    p.name = name;
    await this.ctx.storage.put(key, p);
    const old = this.socketOf(id);
    if (old && old !== ws) {
      await this.dropped(old);
      this.set(old, { pid: null, state: "new" });
      old.close(4000, "Signed in from another window");
    }
    const rc = m.rc === 1;        // bản game biết vào lại trận
    this.set(ws, { pid: id, name, v: String(m.v || ""), rc, seen: null, state: "idle", match: null });
    this.send(ws, { t: "welcome", me: this.profile(p) });
    if (rc) await this.resume(ws, id, String(m.match || ""), p);
    this.stats();
  }

  // Người vừa đăng nhập còn trận dở? Cho vào lại, hoặc báo kết quả nếu trận đã đóng.
  async resume(ws, pid, had, p) {
    for (const [key, m] of await this.ctx.storage.list({ prefix: "match:" })) {
      if (m.state !== "playing" || !m.pids.includes(pid)) continue;
      const id = key.slice(6);
      const side = m.pids.indexOf(pid);
      const peer = m.pids[1 - side];
      this.set(ws, { state: "playing", side, peer, match: id });
      // máy tính trận (side 0) mà mở lại app thì mất trạng thái trận → xử thua
      if (had !== id && side === 0) return this.finish(id, m, 1);
      if (m.away) delete m.away[pid];
      await this.ctx.storage.put(key, m);
      const o = await this.ctx.storage.get("player:" + peer);
      this.send(ws, { t: "rejoin", match: id, side, opponent: { name: o.name, wins: o.wins, losses: o.losses } });
      const s = this.socketOf(peer);
      if (s && this.att(s).match === id) this.send(s, { t: "peer_back" });
      if (m.away && m.away[peer]) this.send(ws, { t: "peer_away", seconds: Math.max(0, Math.round((m.away[peer] - Date.now()) / 1000)) });
      return this.schedule();
    }
    if (!had) return;
    if (p.last && p.last.match === had) this.send(ws, { t: "rating", match: had, won: p.last.won, me: this.profile(p) });
    else this.send(ws, { t: "gone", match: had });
  }

  // ---------- ghép trận: cặp đang chờ có số trận dương gần nhau nhất (cùng phiên bản game) ----------
  async matchmake() {
    const now = Date.now();
    const queue = [];
    for (const ws of this.players()) {
      const a = this.att(ws);
      if (a.state !== "queued") continue;
      const p = await this.ctx.storage.get("player:" + a.pid);
      queue.push({ ws, a, p, wait: (now - a.since) / 1000 });
    }
    queue.sort((x, y) => x.a.since - y.a.since);
    const used = new Set();
    for (const x of queue) {
      if (used.has(x)) continue;
      let best = null, gap = Infinity;
      for (const y of queue) {
        if (y === x || used.has(y) || y.a.v !== x.a.v) continue;
        const d = Math.abs((x.p.wins - x.p.losses) - (y.p.wins - y.p.losses));
        if (d <= WINDOW_BASE + WINDOW_PER_SEC * Math.max(x.wait, y.wait) && d < gap) { best = y; gap = d; }
      }
      if (!best) continue;
      used.add(x).add(best);
      const id = crypto.randomUUID();
      // người chờ lâu hơn là Xanh (máy tính trận)
      await this.ctx.storage.put("match:" + id, {
        pids: [x.a.pid, best.a.pid], accepted: [], state: "pending", deadline: now + ACCEPT_MS, claims: {},
      });
      for (const [me, other] of [[x, best], [best, x]]) {
        this.set(me.ws, { state: "found", match: id });
        this.send(me.ws, { t: "found", match: id, seconds: ACCEPT_MS / 1000, opponent: { name: other.p.name, wins: other.p.wins, losses: other.p.losses } });
      }
    }
    await this.schedule();
  }

  async schedule() {
    const queued = this.players().filter((w) => this.att(w).state === "queued").length;
    const pending = [...(await this.ctx.storage.list({ prefix: "match:" })).values()].filter((m) => m.state === "pending");
    const playing = [...(await this.ctx.storage.list({ prefix: "match:" })).values()].some((m) => m.state === "playing");
    let at = Infinity;
    if (playing) at = Date.now() + WATCH_MS;
    if (queued >= 2) at = Math.min(at, Date.now() + 1000);
    for (const m of pending) at = Math.min(at, m.deadline);
    if (at !== Infinity) await this.ctx.storage.setAlarm(at);
  }

  async alarm() {
    for (const [key, m] of await this.ctx.storage.list({ prefix: "match:" })) {
      if (m.state === "pending" && m.deadline <= Date.now()) await this.abort(key.slice(6), null, m.accepted);
      if (m.state === "playing") await this.watch(key.slice(6));
    }
    await this.matchmake();
    this.stats();
  }

  async accept(ws, a, id) {
    const m = await this.ctx.storage.get("match:" + id);
    if (!m || m.state !== "pending" || a.match !== id || m.accepted.includes(a.pid)) return;
    m.accepted.push(a.pid);
    if (m.accepted.length === 2) {
      m.state = "playing";
      m.started = Date.now();
    }
    await this.ctx.storage.put("match:" + id, m);
    if (m.state !== "playing") return;
    await this.ctx.storage.setAlarm(Date.now() + WATCH_MS);
    // gửi cho máy tính trận (side 0) trước, để nó sẵn sàng khi gói đầu của máy kia tới
    m.pids.forEach((pid, side) => {
      const s = this.socketOf(pid);
      if (!s) return;
      this.set(s, { state: "playing", side, peer: m.pids[1 - side] });
      this.send(s, { t: "start", match: id, side });
    });
  }

  // Hủy lời mời: người từ chối/không bấm bị ra khỏi hàng; người đã Accept quay lại hàng.
  async abort(id, declinedPid, accepted = null) {
    const m = await this.ctx.storage.get("match:" + id);
    if (!m || m.state !== "pending") return;
    await this.ctx.storage.delete("match:" + id);
    for (const pid of m.pids) {
      const s = this.socketOf(pid);
      if (!s || this.att(s).match !== id) continue;
      const back = declinedPid ? pid !== declinedPid : (accepted || []).includes(pid);
      this.set(s, back ? { state: "queued", match: null } : { state: "idle", match: null });
      this.send(s, { t: back ? "requeue" : "idle" });
    }
  }

  relay(a, data) {
    if (a.state !== "playing") return;
    const peer = this.socketOf(a.peer);
    if (peer && this.att(peer).match === a.match) { try { peer.send(data); } catch { /* đã đóng */ } }
  }

  // Lời nhận THUA được tin ngay. Tự nhận THẮNG thì phải đợi đối thủ xác nhận (hoặc rời trận).
  async result(a, msg) {
    const m = await this.ctx.storage.get("match:" + msg.match);
    if (!m || m.state !== "playing" || !m.pids.includes(a.pid)) return;
    const side = m.pids.indexOf(a.pid);
    const winner = msg.winner === 0 ? 0 : 1;
    if (winner !== side) return this.finish(msg.match, m, winner);
    m.claims[side] = winner;
    await this.ctx.storage.put("match:" + msg.match, m);
  }

  async leave(ws, a) {
    if (a.state === "playing") await this.forfeit(a);
    else if (a.state === "found") await this.abort(a.match, a.pid);
    this.set(ws, { state: "idle", match: null });
    this.send(ws, { t: "idle" });
  }

  async forfeit(a) {
    const m = await this.ctx.storage.get("match:" + a.match);
    if (!m || m.state !== "playing") return;
    const side = m.pids.indexOf(a.pid);
    const peer = this.socketOf(a.peer);
    if (peer) this.send(peer, { t: "peer_left" });
    await this.finish(a.match, m, 1 - side);
  }

  async finish(id, m, winner) {
    await this.ctx.storage.delete("match:" + id);
    const keys = m.pids.map((p) => "player:" + p);
    const ps = [await this.ctx.storage.get(keys[0]), await this.ctx.storage.get(keys[1])];
    for (const side of [0, 1]) {
      const p = ps[side];
      const won = side === winner;
      delete p.mmr;   // tài khoản tạo từ bản cũ
      if (won) p.wins++; else p.losses++;
      p.last = { match: id, won };   // người đang rớt mạng vào lại còn biết kết quả
      await this.ctx.storage.put(keys[side], p);
      const s = this.socketOf(m.pids[side]);
      if (s) {
        if (this.att(s).match === id) this.set(s, { state: "idle", match: null });
        this.send(s, { t: "rating", match: id, won, me: this.profile(p) });
      }
    }
  }

  // Canh trận đang đánh: ai im lặng quá lâu → tính là rớt; rớt quá hạn → xử thua.
  async watch(id) {
    let m = await this.ctx.storage.get("match:" + id);
    if (!m || m.state !== "playing") return;
    for (const pid of m.pids) {
      const s = this.socketOf(pid);
      if (!s) continue;
      const a = this.att(s);
      if (a.match !== id || !a.seen || Date.now() - a.seen <= SILENT_MS) continue;
      await this.away(a);
      this.set(s, { pid: null, state: "new" });
      try { s.close(4001, "Silent"); } catch { /* đã đóng */ }
    }
    m = await this.ctx.storage.get("match:" + id);
    if (!m || !m.away) return;
    for (const side of [0, 1]) {
      const t = m.away[m.pids[side]];
      if (!t || t > Date.now()) continue;
      // cả hai cùng mất mạng thì hủy trận, không ai bị tính thua
      if (m.away[m.pids[1 - side]]) return this.ctx.storage.delete("match:" + id);
      return this.finish(id, m, 1 - side);
    }
  }

  async away(a) {
    const m = await this.ctx.storage.get("match:" + a.match);
    if (!m || m.state !== "playing") return;
    m.away = m.away || {};
    if (m.away[a.pid]) return;
    m.away[a.pid] = Date.now() + GRACE_MS;
    await this.ctx.storage.put("match:" + a.match, m);
    const peer = this.socketOf(a.peer);
    if (peer && this.att(peer).match === a.match) this.send(peer, { t: "peer_away", seconds: GRACE_MS / 1000 });
    await this.schedule();
  }

  // Mất kết nối: đang chờ Accept thì hủy lời mời, đang đánh thì giữ trận chờ vào lại (bản cũ: xử thua ngay).
  async dropped(ws) {
    const a = this.att(ws);
    if (!a.pid) return;
    if (a.state === "found") await this.abort(a.match, a.pid);
    else if (a.state === "playing") await (a.rc ? this.away(a) : this.forfeit(a));
  }

  async webSocketClose(ws) {
    await this.dropped(ws);
    this.set(ws, { pid: null, state: "new" });
    try { ws.close(); } catch { /* đã đóng */ }
    this.stats();
  }

  async webSocketError(ws) { await this.webSocketClose(ws); }
}
