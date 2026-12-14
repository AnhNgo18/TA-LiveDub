// TA-LiveDub — service worker: cầu nối giữa tab YouTube và app trên máy (chỉ 127.0.0.1, không qua máy chủ nào khác).
const APP = 'http://127.0.0.1:38600';
const WS_URL = 'ws://127.0.0.1:38600/v1/ws';

const ports = new Map();   // tabId → port của content script
let activeTab = null;      // tab đang lồng tiếng
let ws = null;
let wsRetry = null;
let lastStatus = '';
let lastProgress = null;   // tiến trình mới nhất app gửi (nạp model / dịch / chuẩn bị giọng)
let title = '';
let reqSeq = 0;
const replies = new Map(); // reqId → resolve

async function getToken() {
  return (await chrome.storage.local.get('token')).token || '';
}

async function api(path, body, method = 'POST') {
  const token = await getToken();
  const r = await fetch(APP + path, {
    method,
    headers: { 'Content-Type': 'application/json', 'X-Dub-Token': token },
    body: method === 'GET' ? undefined : JSON.stringify(body || {}),
  });
  let json = {};
  try { json = await r.json(); } catch (_) {}
  return { status: r.status, json };
}

async function hello() {
  try {
    const r = await api('/v1/hello', null, 'GET');
    return { online: true, paired: !!r.json.paired, info: r.json };
  } catch (_) {
    return { online: false, paired: false, info: {} };
  }
}

async function pair() {
  try {
    const r = await api('/v1/pair', { extId: chrome.runtime.id });
    if (r.status === 200 && r.json.token) {
      await chrome.storage.local.set({ token: r.json.token });
      openSocket();
      return { ok: true };
    }
    return { ok: false, text: r.json.error || `Lỗi ${r.status}` };
  } catch (_) {
    return { ok: false, text: 'Chưa mở app TA-LiveDub.' };
  }
}

// --- WebSocket nhận lệnh từ app (tự nối lại) ---

async function openSocket() {
  if (ws || ports.size === 0) return;
  const token = await getToken();
  if (!token) return;
  try {
    ws = new WebSocket(`${WS_URL}?token=${encodeURIComponent(token)}`);
  } catch (_) {
    ws = null;
    scheduleRetry();
    return;
  }
  ws.onmessage = (e) => {
    let m;
    try { m = JSON.parse(e.data); } catch (_) { return; }
    if (m.type === 'status') { lastStatus = m.text || ''; return; }
    if (m.type === 'progress') lastProgress = m;
    const p = activeTab !== null ? ports.get(activeTab) : null;
    if (p) { try { p.postMessage(m); } catch (_) {} }
  };
  ws.onopen = () => {
    const p = activeTab !== null ? ports.get(activeTab) : null;
    if (p) { try { p.postMessage({ type: 'resend' }); } catch (_) {} }
  };
  ws.onclose = () => { ws = null; scheduleRetry(); };
  ws.onerror = () => {};
}

function scheduleRetry() {
  if (wsRetry || ports.size === 0) return;
  wsRetry = setTimeout(() => { wsRetry = null; openSocket(); }, 2000);
}

function sendState(s) {
  if (ws && ws.readyState === WebSocket.OPEN) {
    ws.send(JSON.stringify(s));
  } else {
    openSocket();
    api('/v1/state', s).catch(() => {});
  }
}

// --- Tab YouTube ---

chrome.runtime.onConnect.addListener((port) => {
  if (port.name !== 'yt' || !port.sender || !port.sender.tab) return;
  const tabId = port.sender.tab.id;
  ports.set(tabId, port);
  openSocket();
  port.onMessage.addListener(async (m) => {
    switch (m.type) {
      case 'state':
        if (tabId === activeTab) sendState(m);
        break;
      case 'video': {
        // Lồng tiếng tab mới thì tab cũ thôi.
        if (activeTab !== null && activeTab !== tabId) {
          const old = ports.get(activeTab);
          if (old) { try { old.postMessage({ type: 'stop', reqId: 0 }); } catch (_) {} }
        }
        activeTab = tabId;
        title = m.payload.title || '';
        try {
          const r = await api('/v1/video', m.payload);
          if (r.status === 401) lastStatus = 'Chưa ghép đôi với app.';
        } catch (_) {
          lastStatus = 'Chưa mở app TA-LiveDub.';
        }
        break;
      }
      case 'resume':
        activeTab = tabId;
        break;
      case 'gone':
        if (tabId === activeTab) {
          activeTab = null;
          api('/v1/gone', { videoId: m.videoId }).catch(() => {});
        }
        break;
      case 'reply': {
        const r = replies.get(m.reqId);
        if (r) { replies.delete(m.reqId); r(m.result); }
        break;
      }
      // Nút trên trình phát hỏi: app đã mở + đã ghép đôi chưa (trước khi tự lồng tiếng).
      case 'ask': {
        const h = await hello();
        if (h.info && h.info.progress) lastProgress = { type: 'progress', ...h.info.progress };
        openSocket();
        try { port.postMessage({ type: 'answer', reqId: m.reqId, result: { online: h.online, paired: h.paired, progress: lastProgress } }); } catch (_) {}
        break;
      }
    }
  });
  port.onDisconnect.addListener(() => {
    ports.delete(tabId);
    if (tabId === activeTab) {
      activeTab = null;
      api('/v1/gone', { videoId: '' }).catch(() => {});
    }
  });
});

function askTab(tabId, msg) {
  return new Promise((resolve) => {
    const p = ports.get(tabId);
    if (!p) return resolve(null);
    const reqId = ++reqSeq;
    replies.set(reqId, resolve);
    try { p.postMessage({ ...msg, reqId }); } catch (_) { replies.delete(reqId); return resolve(null); }
    setTimeout(() => { if (replies.has(reqId)) { replies.delete(reqId); resolve(null); } }, 30000);
  });
}

// --- Popup ---

chrome.runtime.onMessage.addListener((msg, _sender, sendResponse) => {
  (async () => {
    switch (msg.type) {
      case 'status': {
        const h = await hello();
        if (h.info && h.info.progress) lastProgress = { type: 'progress', ...h.info.progress };
        const opts = await chrome.storage.local.get(['autoDub', 'showPanel']);
        const auto = opts.autoDub !== false;
        const tracks = ports.has(msg.tabId) ? await askTab(msg.tabId, { type: 'tracks' }) : null;
        sendResponse({
          online: h.online,
          paired: h.paired,
          duckVolume: h.info.duckVolume,
          socket: !!(ws && ws.readyState === WebSocket.OPEN),
          onYouTube: ports.has(msg.tabId),
          dubbing: activeTab === msg.tabId,
          title,
          status: lastStatus || h.info.status || '',
          tracks,
          progress: activeTab === msg.tabId ? lastProgress : null,
          autoDub: auto,
          showPanel: opts.showPanel !== false,
        });
        break;
      }
      case 'pair': sendResponse(await pair()); break;
      case 'dub': {
        openSocket();
        sendResponse(await askTab(msg.tabId, { type: 'dub', lang: msg.lang }));
        break;
      }
      case 'stop': sendResponse(await askTab(msg.tabId, { type: 'stop' })); break;
      case 'showPanel':
        await chrome.storage.local.set({ showPanel: !!msg.value });
        sendResponse({ ok: true });
        break;
      case 'autoDub':
        await chrome.storage.local.set({ autoDub: !!msg.value });
        sendResponse({ ok: true });
        break;
      case 'duckVolume':
        try { await api('/v1/settings', { duckVolume: msg.value }); } catch (_) {}
        sendResponse({ ok: true });
        break;
      default: sendResponse(null);
    }
  })();
  return true; // trả lời bất đồng bộ
});

// Dùng khi kiểm thử / gỡ lỗi từ DevTools của service worker (không ảnh hưởng hoạt động bình thường).
globalThis.liveDub = {
  tabs: () => [...ports.keys()],
  activeTab: () => activeTab,
  pair,
  hello,
  dub: (tabId, lang) => askTab(tabId, { type: 'dub', lang }),
  stop: (tabId) => askTab(tabId, { type: 'stop' }),
  debug: async () => (await api('/v1/debug', null, 'GET')).json,
};
