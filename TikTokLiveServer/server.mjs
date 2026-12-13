import express from 'express';
import http from 'node:http';
import crypto from 'node:crypto';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { WebSocketServer, WebSocket } from 'ws';
import { ControlEvent, TikTokLiveConnection, WebcastEvent } from 'tiktok-live-connector';

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const app = express();
const server = http.createServer(app);
const wss = new WebSocketServer({ noServer: true, maxPayload: 16 * 1024 });
const PORT = Number(process.env.PORT || 3000);
const HOST = process.env.HOST || '127.0.0.1';
const TOKEN = process.env.API_TOKEN || '';
if (TOKEN.length < 32) {
  console.error('API_TOKEN must be set to a random secret of at least 32 characters.');
  process.exit(1);
}
app.disable('x-powered-by');
app.use(express.json({ limit: '16kb' }));
app.use(express.static(path.join(__dirname, 'public'), { etag: true, maxAge: '1h' }));

let liveConnection = null;
let currentUsername = null;
let currentRoomId = null;
let state = 'offline';
let lastError = null;
const viewers = new Map();
const MAX_VIEWERS = 1500;
const recentEvents = [];
const MAX_EVENTS = 300;
const connectAttempts = new Map();

function safeEqual(a, b) {
  const aa = Buffer.from(String(a || ''));
  const bb = Buffer.from(String(b || ''));
  return aa.length === bb.length && crypto.timingSafeEqual(aa, bb);
}
function authorized(req) {
  const header = req.headers.authorization || '';
  return header.startsWith('Bearer ') && safeEqual(header.slice(7), TOKEN);
}
function auth(req, res, next) {
  if (!authorized(req)) return res.status(401).json({ error: 'Unauthorized' });
  next();
}
function profileOf(user) {
  if (!user) return null;
  const displayId = user.displayId || user.uniqueId || user.unique_id || null;
  const id = user.id == null ? null : String(user.id);
  const nickname = user.nickname || user.nickName || displayId || 'TikTok user';
  const avatar = user.profilePicture?.url?.[0] || user.profilePictureUrl || user.avatarThumb?.urlList?.[0] || null;
  return {
    id,
    username: displayId,
    nickname: String(nickname).slice(0, 100),
    avatar: typeof avatar === 'string' && /^https:\/\//i.test(avatar) ? avatar : null,
    profileURL: displayId ? `https://www.tiktok.com/@${encodeURIComponent(displayId)}` : null
  };
}
function emit(type, payload = {}) {
  const item = { type, at: new Date().toISOString(), ...payload };
  recentEvents.push(item);
  if (recentEvents.length > MAX_EVENTS) recentEvents.shift();
  const packet = JSON.stringify({ type: 'event', event: item });
  for (const client of wss.clients) {
    if (client.readyState === WebSocket.OPEN && client.authed) client.send(packet);
  }
}
function rememberViewer(user) {
  const profile = profileOf(user);
  if (!profile) return;
  const key = profile.id || profile.username;
  if (!key) return;
  viewers.delete(key);
  viewers.set(key, { ...profile, lastSeenAt: new Date().toISOString() });
  while (viewers.size > MAX_VIEWERS) viewers.delete(viewers.keys().next().value);
  emit('viewer', { viewer: viewers.get(key), totalKnown: viewers.size });
}
function status() {
  return { state, username: currentUsername, roomId: currentRoomId, viewersKnown: viewers.size,
    lastError, connected: state === 'connected' };
}

app.get('/health', (_req, res) => res.json({ ok: true, service: 'azawy-tiktok-live', state }));
app.get('/api/status', auth, (_req, res) => res.json(status()));
app.get('/api/events', auth, (_req, res) => res.json({ events: recentEvents.slice(-100), viewers: [...viewers.values()].reverse() }));
app.post('/api/connect', auth, async (req, res) => {
  const username = String(req.body?.username || '').trim().replace(/^@/, '').replace(/^https?:\/\/(www\.)?tiktok\.com\/@/i, '').replace(/\/live.*$/i, '').replace(/\?.*$/, '');
  if (!/^[A-Za-z0-9._]{2,40}$/.test(username)) return res.status(400).json({ error: 'Enter a valid TikTok username, without @.' });
  const now = Date.now();
  const previous = connectAttempts.get(req.ip) || 0;
  if (now - previous < 5000) return res.status(429).json({ error: 'Please wait before trying again.' });
  connectAttempts.set(req.ip, now);
  if (liveConnection) {
    if (currentUsername?.toLowerCase() === username.toLowerCase() && state === 'connected') return res.json(status());
    return res.status(409).json({ error: 'A live room is already connected. Disconnect it first.' });
  }
  viewers.clear(); recentEvents.length = 0; lastError = null;
  currentUsername = username; state = 'connecting';
  const connection = new TikTokLiveConnection(username);
  liveConnection = connection;
  const isCurrent = () => liveConnection === connection;
  connection.on(WebcastEvent.CHAT, e => {
    if (!isCurrent()) return;
    const user = profileOf(e.user);
    if (e.user) rememberViewer(e.user);
    emit('chat', { user, text: String(e.content || '').slice(0, 2000) });
  });
  connection.on(WebcastEvent.GIFT, e => {
    if (!isCurrent()) return;
    if (e.user) rememberViewer(e.user);
    emit('gift', { user: profileOf(e.user), giftId: e.giftId ?? null,
      giftName: e.giftDetails?.giftName || e.giftName || null,
      repeatCount: Number(e.repeatCount || 1), diamondCount: Number(e.diamondCount || e.giftDetails?.diamondCount || 0),
      repeatEnd: e.repeatEnd ?? null });
  });
  connection.on(WebcastEvent.MEMBER, e => {
    if (!isCurrent()) return;
    if (e.user) rememberViewer(e.user);
    emit('member', { user: profileOf(e.user), memberCount: e.memberCount ?? null });
  });
  for (const [eventName, type] of [[WebcastEvent.LIKE, 'like'], [WebcastEvent.SOCIAL, 'social'], [WebcastEvent.FOLLOW, 'follow'], [WebcastEvent.SHARE, 'share'], [WebcastEvent.ROOM_USER, 'roomUser']]) {
    if (eventName) connection.on(eventName, e => {
      if (!isCurrent()) return;
      if (e.user) rememberViewer(e.user);
      emit(type, { user: profileOf(e.user), count: e.count ?? e.total ?? null, viewerCount: e.viewerCount ?? e.totalUser ?? null });
    });
  }
  connection.on(ControlEvent.ERROR, ({ info, exception }) => {
    if (!isCurrent()) return;
    lastError = String(info || exception?.message || 'TikTok connection error').slice(0, 500);
    emit('error', { message: lastError });
  });
  connection.on(ControlEvent.DISCONNECTED, ({ code, reason }) => {
    if (!isCurrent()) return;
    state = 'offline';
    lastError = `TikTok disconnected (${code ?? 'unknown'}): ${String(reason || '').slice(0, 200)}`;
    liveConnection = null;
    currentRoomId = null;
    emit('disconnected', { message: lastError });
  });
  try {
    const result = await connection.connect();
    if (!isCurrent()) return res.status(409).json({ error: 'Connection was replaced.' });
    currentRoomId = String(result.roomId || '');
    state = 'connected';
    emit('connected', { username, roomId: currentRoomId });
    return res.json(status());
  } catch (error) {
    if (isCurrent()) {
      state = 'offline'; lastError = String(error?.message || error).slice(0, 500);
      liveConnection = null; currentRoomId = null; currentUsername = null;
      emit('error', { message: lastError });
    }
    return res.status(502).json({ error: lastError || 'Unable to connect to this live room.' });
  }
});
app.post('/api/disconnect', auth, async (_req, res) => {
  const old = liveConnection;
  liveConnection = null; currentRoomId = null; currentUsername = null; state = 'offline';
  if (old) { try { await old.disconnect(); } catch {} }
  emit('disconnected');
  res.json(status());
});

server.on('upgrade', (req, socket, head) => {
  if (req.url?.split('?')[0] !== '/ws') return socket.destroy();
  wss.handleUpgrade(req, socket, head, ws => wss.emit('connection', ws, req));
});
wss.on('connection', ws => {
  ws.authed = false;
  const timer = setTimeout(() => { if (!ws.authed) ws.close(4401, 'Authentication required'); }, 5000);
  ws.on('message', raw => {
    if (ws.authed) return;
    try {
      const msg = JSON.parse(raw.toString());
      if (msg.type !== 'auth' || !safeEqual(msg.token, TOKEN)) return ws.close(4401, 'Unauthorized');
      ws.authed = true; clearTimeout(timer);
      ws.send(JSON.stringify({ type: 'snapshot', status: status(), events: recentEvents.slice(-100), viewers: [...viewers.values()].reverse() }));
    } catch { ws.close(4400, 'Invalid message'); }
  });
  ws.on('close', () => clearTimeout(timer));
});

server.listen(PORT, HOST, () => console.log(`azawy TikTok bridge listening on ${HOST}:${PORT}`));
async function shutdown() {
  state = 'stopping';
  if (liveConnection) { try { await liveConnection.disconnect(); } catch {} }
  server.close(() => process.exit(0));
  setTimeout(() => process.exit(1), 8000).unref();
}
process.once('SIGINT', shutdown);
process.once('SIGTERM', shutdown);
