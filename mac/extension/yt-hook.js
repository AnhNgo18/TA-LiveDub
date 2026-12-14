// TA-LiveDub — chạy TRONG trang YouTube ("world": "MAIN") để đọc danh sách phụ đề của trình phát
// và tải phụ đề kèm mốc thời gian. Chỉ nói chuyện với yt-content.js qua window.postMessage.
(() => {
  if (window.__liveDubHook) return;
  window.__liveDubHook = true;

  // YouTube đòi mã xác thực (tham số `pot`) khi tải phụ đề. Cách vững nhất: nhìn chính các yêu cầu
  // /api/timedtext mà trình phát gửi, nhớ URL đó theo videoId rồi tự tải lại với fmt=json3.
  const captured = {}; // videoId → URL timedtext (ưu tiên URL có pot)
  // Nội dung phụ đề trình phát YouTube đã nhận: "videoId|lang|kind" → chữ (json3 hoặc XML).
  const bodies = {};

  function keyOf(raw) {
    const u = new URL(raw, location.href);
    return `${u.searchParams.get('v')}|${u.searchParams.get('lang')}|${u.searchParams.get('kind') === 'asr' ? 'asr' : 'manual'}|${u.searchParams.get('name') || ''}`;
  }

  function keepBody(raw, text) {
    try {
      if (!text || !String(raw).includes('/api/timedtext')) return;
      const u = new URL(raw, location.href);
      if (u.searchParams.get('tlang')) return; // bản YouTube tự dịch, không dùng
      bodies[keyOf(raw)] = text;
    } catch (_) {}
  }

  function noteUrl(raw) {
    try {
      const u = new URL(raw, location.href);
      if (!u.pathname.includes('/api/timedtext')) return;
      const v = u.searchParams.get('v');
      if (!v) return;
      if (u.searchParams.get('pot') || !captured[v]) captured[v] = u.href;
    } catch (_) { /* bỏ qua */ }
  }

  const origFetch = window.fetch;
  window.fetch = function (input, init) {
    const url = typeof input === 'string' ? input : (input && input.url);
    try { noteUrl(url); } catch (_) {}
    const p = origFetch.apply(this, arguments);
    if (url && String(url).includes('/api/timedtext')) {
      p.then((r) => r.clone().text()).then((t) => keepBody(url, t)).catch(() => {});
    }
    return p;
  };
  const origOpen = XMLHttpRequest.prototype.open;
  XMLHttpRequest.prototype.open = function (method, url) {
    try {
      noteUrl(url);
      if (String(url).includes('/api/timedtext')) {
        this.addEventListener('load', () => {
          try {
            let t = '';
            if (this.responseType === '' || this.responseType === 'text') t = this.responseText;
            else if (this.responseType === 'arraybuffer' && this.response) t = new TextDecoder().decode(this.response);
            else if (this.responseType === 'json' && this.response) t = JSON.stringify(this.response);
            keepBody(String(url), t);
          } catch (_) {}
        });
      }
    } catch (_) {}
    return origOpen.apply(this, arguments);
  };
  try {
    new PerformanceObserver((list) => list.getEntries().forEach((e) => noteUrl(e.name)))
      .observe({ type: 'resource', buffered: true });
  } catch (_) {}

  const player = () => document.getElementById('movie_player');

  function currentVideoId() {
    const p = player();
    const d = p && p.getVideoData && p.getVideoData();
    return (d && d.video_id) || new URL(location.href).searchParams.get('v') || '';
  }

  function playerResponse() {
    const vid = currentVideoId();
    const p = player();
    const r = p && p.getPlayerResponse && p.getPlayerResponse();
    if (r && r.videoDetails && r.videoDetails.videoId === vid) return r;
    const init = window.ytInitialPlayerResponse;
    if (init && init.videoDetails && init.videoDetails.videoId === vid) return init;
    return r || null;
  }

  function textOf(name) {
    if (!name) return '';
    if (name.simpleText) return name.simpleText;
    return (name.runs || []).map((x) => x.text).join('');
  }

  function tracks() {
    const r = playerResponse();
    const list = (r && r.captions && r.captions.playerCaptionsTracklistRenderer &&
      r.captions.playerCaptionsTracklistRenderer.captionTracks) || [];
    return list.map((t) => {
      let vname = '';
      try { vname = new URL(t.baseUrl, location.href).searchParams.get('name') || ''; } catch (_) {}
      return {
        lang: t.languageCode,
        kind: t.kind === 'asr' ? 'asr' : 'manual',
        name: textOf(t.name) || t.languageCode,
        vname,   // tên riêng của track trong URL (vd "Standard", "Animated")
        baseUrl: t.baseUrl,
      };
    });
  }

  /** Phụ đề hiệu ứng (karaoke: tô sáng từng từ) gửi lại cả đoạn cho mỗi từ → tránh nếu có track thường. */
  const animated = (t) => /animat|karaoke|highlight|hiệu ứng/i.test(`${t.name} ${t.vname}`);

  const baseLang = (l) => String(l || '').toLowerCase().split(/[-_.]/)[0];

  /** Ngôn ngữ giọng gốc của video. Video có nhiều bản lồng tiếng AI (Ả Rập, Đức…) thì mỗi bản có
   *  phụ đề tự sinh riêng → phải biết đâu là giọng gốc để không lấy nhầm phụ đề của bản lồng tiếng. */
  function originalLang() {
    const r = playerResponse();
    const fmts = (r && r.streamingData && r.streamingData.adaptiveFormats) || [];
    const audio = fmts.map((f) => f.audioTrack).filter(Boolean);
    const o = audio.find((a) => !a.isAutoDubbed && a.audioIsDefault) ||
      audio.find((a) => !a.isAutoDubbed && /original|gốc/i.test(a.displayName || '')) ||
      audio.find((a) => !a.isAutoDubbed);
    if (o && o.id) return baseLang(o.id);
    return baseLang(r && r.videoDetails && r.videoDetails.defaultAudioLanguage);
  }

  /** Chọn phụ đề: đúng bản người dùng chọn → phụ đề tay đúng giọng gốc / tiếng Anh → tự sinh của giọng gốc
   *  → phụ đề tay khác → tự sinh tiếng Anh → tự sinh bất kỳ. */
  function pickTrack(list, want) {
    if (want) {
      const [lang, kind, vname] = want.split('|');
      const t = list.find((x) => x.lang === lang && (!kind || x.kind === kind) && (vname === undefined || x.vname === vname));
      if (t) return t;
    }
    const ol = originalLang();
    const isOl = (x) => ol && baseLang(x.lang) === ol;
    const isEn = (x) => baseLang(x.lang) === 'en';
    const manual = list.filter((x) => x.kind === 'manual');
    const asr = list.filter((x) => x.kind === 'asr');
    return manual.find((x) => isOl(x) && !animated(x)) ||
      manual.find((x) => isEn(x) && !animated(x)) ||
      asr.find(isOl) ||
      manual.find((x) => !animated(x)) ||
      manual.find(isOl) || manual.find(isEn) || manual[0] ||
      asr.find(isEn) || asr[0] || null;
  }

  const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

  function urlsFor(t, vid) {
    const out = [];
    if (captured[vid]) {
      const u = new URL(captured[vid]);
      u.searchParams.set('lang', t.lang);
      if (t.kind === 'asr') u.searchParams.set('kind', 'asr'); else u.searchParams.delete('kind');
      u.searchParams.delete('tlang');
      if (t.vname) u.searchParams.set('name', t.vname); else u.searchParams.delete('name');
      u.searchParams.set('fmt', 'json3');
      out.push(u.href);
    }
    const b = new URL(t.baseUrl, location.href);
    b.searchParams.set('fmt', 'json3');
    out.push(b.href);
    return out;
  }

  async function tryFetch(t, vid) {
    for (const u of urlsFor(t, vid)) {
      try {
        const r = await origFetch(u, { credentials: 'include' });
        const txt = await r.text();
        if (txt && txt.trim().startsWith('{')) {
          const j = JSON.parse(txt);
          if (j.events && j.events.length) return j;
        }
      } catch (_) {}
    }
    return null;
  }

  /** Bật phụ đề một lần để trình phát tự gửi yêu cầu có `pot`, rồi trả lại như cũ. */
  async function primePot(t, vid) {
    const p = player();
    if (!p || !p.setOption) return;
    let before = null;
    try { before = p.getOption('captions', 'track'); } catch (_) {}
    try {
      if (p.loadModule) p.loadModule('captions');
      const opt = { languageCode: t.lang };
      if (t.kind === 'asr') opt.kind = 'asr';
      if (t.vname) opt.name = t.vname;
      p.setOption('captions', 'track', opt);
    } catch (_) {}
    for (let i = 0; i < 25 && !bodies[`${vid}|${t.lang}|${t.kind}|${t.vname}`] &&
      !(captured[vid] && captured[vid].includes('pot=')); i++) await sleep(200);
    await sleep(300);
    const wasOff = !before || !before.languageCode;
    if (wasOff) {
      try { p.setOption('captions', 'track', {}); } catch (_) {}
      try { if (p.unloadModule) p.unloadModule('captions'); } catch (_) {}
    } else {
      // Người dùng đang xem phụ đề khác → trả lại đúng phụ đề họ đã chọn trên YouTube.
      try { p.setOption('captions', 'track', before); } catch (_) {}
    }
  }

  function parseJson3(j, asr) {
    const out = [];
    for (const ev of j.events || []) {
      if (!ev.segs) continue;
      const t0 = (ev.tStartMs || 0) / 1000;
      const end = t0 + (ev.dDurationMs || 2000) / 1000;
      if (!asr) {
        const text = ev.segs.map((s) => s.utf8 || '').join('').replace(/\u200b/g, '').replace(/\s+/g, ' ').trim();
        if (!text) continue;
        const last = out[out.length - 1];
        // Phụ đề karaoke / cuộn dòng: khung sau lặp lại (hoặc nối thêm vào) chữ của khung trước → cùng một câu, chỉ kéo dài.
        if (last && last.start <= t0 && t0 - last.end < 0.5 && (text === last.text || text.startsWith(last.text))) {
          last.text = text;
          last.end = Math.max(last.end, end);
          continue;
        }
        out.push({ start: t0, end, text });
      } else {
        const segs = ev.segs.filter((s) => (s.utf8 || '').trim());
        segs.forEach((s, i) => {
          const st = t0 + (s.tOffsetMs || 0) / 1000;
          const next = i + 1 < segs.length ? t0 + (segs[i + 1].tOffsetMs || 0) / 1000 : end;
          // Mẩu cuối của dòng kéo dài tới khi dòng sau hiện: giới hạn ~1 s để còn thấy khoảng lặng.
          const en = Math.min(next, st + 1.0);
          out.push({ start: st, end: Math.max(en, st + 0.05), text: s.utf8.replace(/\s+/g, ' ').trim() });
        });
      }
    }
    out.sort((a, b) => a.start - b.start);
    for (let i = 0; i + 1 < out.length; i++) {
      if (out[i].end > out[i + 1].start) out[i].end = Math.max(out[i].start + 0.05, out[i + 1].start);
    }
    return out;
  }

  /** Phụ đề dạng XML (srv3: <p t d><s t>…; srv1: <text start dur>) → cùng dạng json3. */
  function xmlToJson3(text) {
    const doc = new DOMParser().parseFromString(text, 'text/xml');
    const events = [];
    for (const p of doc.querySelectorAll('body > p')) {
      const t = Number(p.getAttribute('t') || 0), d = Number(p.getAttribute('d') || 2000);
      const ss = [...p.querySelectorAll('s')];
      const segs = ss.length ? ss.map((x) => ({ utf8: x.textContent, tOffsetMs: Number(x.getAttribute('t') || 0) }))
        : [{ utf8: p.textContent }];
      events.push({ tStartMs: t, dDurationMs: d, segs });
    }
    for (const x of doc.querySelectorAll('transcript > text')) {
      events.push({ tStartMs: Number(x.getAttribute('start')) * 1000, dDurationMs: Number(x.getAttribute('dur') || 2) * 1000,
        segs: [{ utf8: x.textContent }] });
    }
    return { events };
  }

  function parseBody(text) {
    if (!text) return null;
    const t = text.trim();
    try {
      const j = t.startsWith('{') ? JSON.parse(t) : t.startsWith('<') ? xmlToJson3(t) : null;
      return j && j.events && j.events.length ? j : null;
    } catch (_) { return null; }
  }

  const fromPlayer = (t, vid) => parseBody(bodies[`${vid}|${t.lang}|${t.kind}|${t.vname}`]);

  async function load(want) {
    const vid = currentVideoId();
    const r = playerResponse();
    const details = (r && r.videoDetails) || {};
    const base = {
      videoId: vid,
      url: location.href,
      title: details.title || document.title.replace(/ - YouTube$/, ''),
      durationSec: Number(details.lengthSeconds || 0),
    };
    const list = tracks();
    const t = pickTrack(list, want);
    if (!t) return { ...base, lang: '', kind: 'manual', cues: [], note: 'Video không có phụ đề' };
    let j = fromPlayer(t, vid) || await tryFetch(t, vid);
    if (!j) {
      await primePot(t, vid);
      j = fromPlayer(t, vid) || await tryFetch(t, vid);
    }
    if (!j) return { ...base, lang: t.lang, kind: t.kind, cues: [], note: 'Không tải được phụ đề' };
    return { ...base, lang: t.lang, kind: t.kind, cues: parseJson3(j, t.kind === 'asr') };
  }

  window.addEventListener('message', async (e) => {
    if (e.source !== window || !e.data || e.data.source !== 'livedub-content') return;
    const { type, reqId, want } = e.data;
    let payload = null;
    try {
      if (type === 'tracks') payload = { videoId: currentVideoId(), tracks: tracks().map(({ baseUrl, ...x }) => x) };
      else if (type === 'load') payload = await load(want);
    } catch (err) {
      payload = { error: String(err) };
    }
    window.postMessage({ source: 'livedub-hook', reqId, payload }, '*');
  });
})();
