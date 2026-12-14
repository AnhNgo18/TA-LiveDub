// TA-LiveDub — content script (thế giới riêng của extension) trên YouTube.
// - Nhận phụ đề từ yt-hook.js, chuyển cho background.
// - Gửi vị trí video ~4 lần/giây khi đang lồng tiếng.
// - Làm theo lệnh của app: hạ / trả tiếng video gốc, dừng, phát, tua, đổi tốc độ.
(() => {
  let port = null;
  let dubbing = false;      // tab này đang lồng tiếng
  let want = '';            // ngôn ngữ phụ đề đã chọn ("en|manual")
  let videoId = '';
  let duck = null;          // { factor } khi đang hạ tiếng (tỉ lệ so với âm lượng bình thường)
  let base = null;          // âm lượng bình thường của người dùng (khi không hạ tiếng)
  let expected = null;      // mức extension vừa đặt (null = không điều khiển, để người dùng / YouTube tự chỉnh)
  let duckedLevel = null;   // mức hạ tiếng gần nhất (để nhận ra YouTube đặt lại mức cũ sau quảng cáo)
  let rampTimer = null;
  let reqSeq = 0;
  const pending = new Map();

  function connect() {
    try {
      port = chrome.runtime.connect({ name: 'yt' });
    } catch (_) {
      return; // extension vừa được tải lại: trang cần tải lại
    }
    port.onMessage.addListener(onCommand);
    port.onDisconnect.addListener(() => {
      port = null;
      setTimeout(connect, 1000);
    });
    if (dubbing) send({ type: 'resume', videoId }); // service worker khởi động lại
  }

  function send(msg) {
    try { if (port) port.postMessage(msg); } catch (_) {}
  }

  const video = () => document.querySelector('#movie_player video.html5-main-video') || document.querySelector('video');
  const isAd = () => !!document.querySelector('#movie_player.ad-showing');

  function currentVideoId() {
    return new URL(location.href).searchParams.get('v') || '';
  }

  function askHook(type, extra = {}) {
    return new Promise((resolve) => {
      const reqId = ++reqSeq;
      pending.set(reqId, resolve);
      window.postMessage({ source: 'livedub-content', type, reqId, ...extra }, '*');
      setTimeout(() => { if (pending.has(reqId)) { pending.delete(reqId); resolve(null); } }, 15000);
    });
  }

  window.addEventListener('message', (e) => {
    if (e.source !== window || !e.data || e.data.source !== 'livedub-hook') return;
    const r = pending.get(e.data.reqId);
    if (r) { pending.delete(e.data.reqId); r(e.data.payload); }
  });

  function state() {
    const v = video();
    if (!v) return null;
    return {
      type: 'state',
      videoId,
      time: v.currentTime,
      // Đang tải (khựng) hoặc đang chạy quảng cáo thì coi như dừng.
      playing: !v.paused && !v.ended && v.readyState >= 3 && !isAd(),
      rate: v.playbackRate,
      volume: v.volume,
    };
  }

  function sendState() {
    if (!dubbing) return;
    const s = state();
    if (s) send(s);
  }

  setInterval(() => { watchVolume(); sendState(); }, 250);
  let hooked = null;
  setInterval(() => {
    const v = video();
    if (v && v !== hooked) {
      hooked = v;
      v.addEventListener('play', guardPlay);
      for (const ev of ['seeked', 'seeking', 'pause', 'play', 'playing', 'ratechange', 'waiting']) {
        v.addEventListener(ev, sendState);
      }
    }
  }, 1000);

  /** App đang giữ video chờ giọng đọc (chưa đủ câu có giọng) mà người dùng bấm phát → dừng lại ngay.
   *  Lệnh phát của chính app (lúc giọng đã sẵn) thì cho qua. */
  let appPlayAt = 0;
  function guardPlay() {
    const v = video();
    if (!v || !dubbing || !progress || !progress.hold || Date.now() - appPlayAt < 1500) return;
    v.pause();
    const r = progress.voiceReady, n = progress.voiceNeed;
    flash(progress.phase === 'model' ? 'Chờ chút: đang nạp model dịch, video sẽ tự phát'
      : `Chờ chút: đang chuẩn bị giọng đọc${n ? ` ${r || 0}/${n}` : ''}, video sẽ tự phát`, 3000);
  }

  const clamp = (x) => Math.min(1, Math.max(0, x));

  /** Đổi âm lượng mượt. Chỉ một lần đổi chạy tại một thời điểm: lần mới huỷ lần cũ (trước đây các lần
   *  hạ / trả tiếng chồng nhau → mức "bình thường" bị nhớ sai, video nhỏ dần hoặc không hạ được). */
  function ramp(target, ms) {
    const v = video();
    if (!v) return;
    clearInterval(rampTimer);
    target = clamp(target);
    expected = target;
    const from = v.volume;
    const steps = Math.max(1, Math.round(ms / 20));
    let k = 0;
    rampTimer = setInterval(() => {
      k += 1;
      v.volume = clamp(from + (target - from) * k / steps);
      if (k >= steps) { clearInterval(rampTimer); rampTimer = null; }
    }, ms / steps);
  }

  /** 4 lần/giây: theo dõi âm lượng do người dùng hoặc YouTube đổi (YouTube đặt lại âm lượng sau quảng cáo,
   *  khi đổi chất lượng…) để luôn biết mức bình thường và giữ đúng mức hạ tiếng. */
  function watchVolume() {
    const v = video();
    if (!v || rampTimer || isAd()) return;
    const cur = v.volume;
    if (expected !== null && Math.abs(cur - expected) <= 0.02) return;   // vẫn đúng mức đã đặt
    // YouTube đặt lại đúng mức hạ tiếng cũ (không phải người dùng chọn) → bỏ qua, dùng mức bình thường đã biết.
    const stale = duckedLevel !== null && base !== null && Math.abs(cur - duckedLevel) <= 0.02 && Math.abs(base - duckedLevel) > 0.02;
    if (!stale) base = cur;
    if (duck) { duckedLevel = clamp(base * duck.factor); ramp(duckedLevel, 120); }
    else if (stale) ramp(base, 250);
    else expected = null;
  }

  // Đang chiếu quảng cáo: trình phát chưa cho lấy phụ đề của video → chờ hết quảng cáo rồi tự lồng tiếng.
  let adWait = null;
  let adSeq = 0;            // tăng mỗi lần huỷ chờ: lần thử lại đã hẹn mà số không khớp thì bỏ
  const AD_NOTE = 'Đang có quảng cáo: hết quảng cáo sẽ tự lồng tiếng.';

  function cancelAdWait() {
    adSeq++;
    if (adWait) { clearInterval(adWait); adWait = null; }
  }

  function afterAd() {
    cancelAdWait();
    const id = currentVideoId();
    const t0 = Date.now();
    adWait = setInterval(() => {
      // Chuyển video khác hoặc chờ quá 10 phút → thôi.
      if (currentVideoId() !== id || Date.now() - t0 > 10 * 60000) { cancelAdWait(); flash(''); return; }
      if (isAd()) return;
      clearInterval(adWait);
      adWait = null;
      const seq = adSeq;
      // Hết quảng cáo: đợi trình phát nạp video chính một chút rồi lấy phụ đề (trừ khi đã dừng / bấm lại / chuyển video).
      setTimeout(async () => {
        if (seq !== adSeq || currentVideoId() !== id) return;
        const r = await startDub();
        if (!r.ok) flash(r.text);
        else if (r.cues) flash('');
      }, 1500);
    }, 500);
    flash(AD_NOTE, 0);
    return { ok: true, cues: 0, waiting: true, note: AD_NOTE };
  }

  async function startDub(lang) {
    if (lang !== undefined) want = lang;
    cancelAdWait();
    if (duck) unduck();
    videoId = currentVideoId();
    if (!videoId) return { ok: false, text: 'Mở một video YouTube trước.' };
    if (isAd()) return afterAd();
    // Trình phát chưa sẵn sàng ngay sau khi chuyển trang: thử lại vài lần.
    let payload = null;
    for (let i = 0; i < 5; i++) {
      payload = await askHook('load', { want });
      if (payload && payload.videoId === videoId) break;
      await new Promise((r) => setTimeout(r, 800));
    }
    // Quảng cáo bắt đầu trong lúc đang lấy phụ đề → không có câu nào: chờ hết quảng cáo rồi thử lại.
    if ((!payload || payload.error || !payload.cues.length) && isAd()) return afterAd();
    if (!payload || payload.error) return { ok: false, text: 'Không đọc được trình phát YouTube.' };
    dubbing = true;
    progress = null;
    send({ type: 'video', payload });
    sendState();
    uiUpdate();
    if (!payload.cues.length) flash(payload.note || 'Video không có phụ đề để lồng tiếng.');
    return { ok: true, cues: payload.cues.length, kind: payload.kind, lang: payload.lang, note: payload.note };
  }

  function stopDub() {
    if (adWait) flash('');
    cancelAdWait();
    if (!dubbing) return;
    dubbing = false;
    unduck();
    send({ type: 'gone', videoId });
    progress = null;
    uiUpdate();
  }

  function unduck() {
    if (!duck) return;
    duck = null;
    if (base !== null) ramp(base, 250);
  }

  function onCommand(m) {
    const v = video();
    switch (m.type) {
      case 'duck': {
        // Đang quảng cáo: không đụng âm lượng (YouTube tự đặt lại sau quảng cáo).
        if (!v || !dubbing || isAd()) return;
        // Mức bình thường: lấy mức hiện tại nếu extension không đang điều khiển (người dùng / YouTube vừa chỉnh).
        if (base === null || (!duck && !rampTimer && expected === null)) base = v.volume;
        duck = { factor: clamp(Number(m.volume)) };
        duckedLevel = clamp(base * duck.factor);
        ramp(duckedLevel, 120);
        break;
      }
      case 'unduck': unduck(); break;
      case 'pause': if (v && dubbing) v.pause(); break;
      case 'play':
        appPlayAt = Date.now();
        if (progress) progress = { ...progress, hold: false };
        if (v && dubbing) v.play().catch(() => {});
        break;
      case 'seek': if (v && dubbing) v.currentTime = Number(m.time) || 0; break;
      case 'rate': if (v && dubbing) v.playbackRate = Number(m.rate) || 1; break;
      // Từ popup (qua background), có trả lời theo reqId.
      case 'dub':
        startDub(m.lang).then((r) => send({ type: 'reply', reqId: m.reqId, result: r }));
        break;
      // App vừa mở lại (WebSocket nối lại): gửi lại video đang lồng tiếng.
      case 'resend':
        if (dubbing) startDub();
        break;
      case 'stop':
        stopDub();
        send({ type: 'reply', reqId: m.reqId, result: { ok: true } });
        break;
      // Tiến trình từ app: nạp model / dịch / chuẩn bị giọng.
      case 'progress':
        if (m.phase === 'idle' || (m.videoId && m.videoId !== videoId)) return;
        progress = m;
        uiUpdate();
        break;
      case 'answer': {
        const r = bgPending.get(m.reqId);
        if (r) { bgPending.delete(m.reqId); r(m.result); }
        break;
      }
      case 'tracks':
        askHook('tracks').then((r) => send({ type: 'reply', reqId: m.reqId, result: { ...(r || {}), dubbing, want } }));
        break;
    }
  }

  // Chuyển video trong YouTube (không tải lại trang): báo video cũ đã xong, tự lồng tiếng video mới.
  document.addEventListener('yt-navigate-finish', () => {
    const id = currentVideoId();
    if (!dubbing || id === videoId) return;
    send({ type: 'gone', videoId });
    if (duck) unduck();
    if (id) setTimeout(() => startDub(), 1200);
    else { dubbing = false; progress = null; uiUpdate(); }
  });

  window.addEventListener('pagehide', () => { if (dubbing) send({ type: 'gone', videoId }); });


  // ===================== Giao diện trên trình phát (nút, tiến trình, tự động) =====================

  let progress = null;      // bản tin tiến trình mới nhất của app cho video này
  let autoDub = true;       // tự lồng tiếng khi mở video mới (bật / tắt trong popup)
  let showPanel = true;     // hiện khung tiến trình trên video (bật / tắt trong popup)
  let autoTried = '';       // video đã thử tự lồng tiếng (không thử lại, kể cả khi người dùng bấm dừng)
  let flashText = '';
  let flashTimer = null;
  const bgPending = new Map();

  function askBg(what) {
    return new Promise((resolve) => {
      if (!port) return resolve(null);
      const reqId = ++reqSeq;
      bgPending.set(reqId, resolve);
      send({ type: 'ask', what, reqId });
      setTimeout(() => { if (bgPending.has(reqId)) { bgPending.delete(reqId); resolve(null); } }, 5000);
    });
  }

  // YouTube bắt buộc Trusted Types (cấm gán innerHTML) → dựng phần tử bằng DOM.
  function el(tag, cls, text) {
    const e = document.createElement(tag);
    if (cls) e.className = cls;
    if (text) e.textContent = text;
    return e;
  }
  function logo() {
    const NS = 'http://www.w3.org/2000/svg';
    const svg = document.createElementNS(NS, 'svg');
    svg.setAttribute('viewBox', '0 0 24 24');
    svg.setAttribute('aria-hidden', 'true');
    const paths = [
      ['M6.5 3.5h11a4 4 0 0 1 4 4v6a4 4 0 0 1-4 4h-6.2l-4.6 3.6c-.5.4-1.2 0-1.1-.6l.5-3h-.1a3.5 3.5 0 0 1-3.5-3.5V7.5a4 4 0 0 1 4-4z', 'round', 'none'],
      ['M8 10v1.5M10.5 8.5v4.5M13 7.5v6.5M15.5 8.5v4.5M18 10v1.5', null, 'none'],
    ];
    for (const [d, join] of paths) {
      const pth = document.createElementNS(NS, 'path');
      pth.setAttribute('d', d);
      pth.setAttribute('fill', 'none');
      pth.setAttribute('stroke', 'currentColor');
      pth.setAttribute('stroke-width', '1.8');
      if (join) pth.setAttribute('stroke-linejoin', join); else pth.setAttribute('stroke-linecap', 'round');
      svg.appendChild(pth);
    }
    return svg;
  }

  const CSS = `
  .livedub-btn{display:inline-flex;align-items:center;gap:6px;height:30px;margin:auto 8px auto 4px;padding:0 13px 0 10px;
    border-radius:999px;border:1px solid rgba(255,255,255,.28);background:linear-gradient(180deg,rgba(48,48,54,.82),rgba(8,8,10,.72));
    backdrop-filter:blur(14px) saturate(1.4);-webkit-backdrop-filter:blur(14px) saturate(1.4);color:#f2f3f5;cursor:pointer;
    font:500 12.5px/1 "SF Pro Text",-apple-system,"Segoe UI",Roboto,sans-serif;letter-spacing:.2px;white-space:nowrap;
    box-shadow:0 0 14px rgba(255,255,255,.10),inset 0 1px 0 rgba(255,255,255,.25);position:relative;overflow:hidden;vertical-align:top;
    transition:border-color .2s,box-shadow .2s,background .2s}
  .livedub-btn:hover{border-color:rgba(255,255,255,.55);box-shadow:0 0 18px rgba(255,255,255,.22),inset 0 1px 0 rgba(255,255,255,.3)}
  .livedub-btn svg{width:17px;height:17px;flex:none}
  .livedub-btn .ld-label{background:linear-gradient(100deg,#fff,#c9cdd4 40%,#7d828c 60%,#e4e6ea);-webkit-background-clip:text;background-clip:text;color:transparent}
  .livedub-btn.on{border-color:rgba(240,162,74,.75);box-shadow:0 0 16px rgba(240,162,74,.38),inset 0 1px 0 rgba(255,255,255,.25)}
  .livedub-btn.on svg{color:#f0a24a;filter:drop-shadow(0 0 4px rgba(240,162,74,.7))}
  .livedub-btn .ld-line{position:absolute;left:0;bottom:0;height:2px;width:0;background:linear-gradient(90deg,#f0a24a,#fff);transition:width .4s}
  .livedub-panel{position:absolute;left:16px;top:16px;z-index:2000;width:300px;max-width:calc(100% - 32px);padding:12px 14px 13px;border-radius:16px;
    background:linear-gradient(160deg,rgba(28,28,32,.78),rgba(8,8,10,.72));backdrop-filter:blur(18px) saturate(1.5);-webkit-backdrop-filter:blur(18px) saturate(1.5);
    border:1px solid rgba(255,255,255,.18);box-shadow:0 0 22px rgba(255,255,255,.07),0 12px 30px rgba(0,0,0,.45),inset 0 1px 0 rgba(255,255,255,.18);
    color:#f2f3f5;font:400 13px/1.35 "SF Pro Text",-apple-system,"Segoe UI",Roboto,sans-serif;pointer-events:none;
    opacity:0;transform:translateY(-6px);transition:opacity .35s,transform .35s}
  .livedub-panel.show{opacity:1;transform:none}
  #movie_player.ytp-autohide .livedub-panel.soft{opacity:0}
  .livedub-panel .ld-top{display:flex;align-items:center;gap:7px;margin-bottom:7px}
  .livedub-panel .ld-top svg{width:15px;height:15px;color:#f0a24a;filter:drop-shadow(0 0 4px rgba(240,162,74,.6))}
  .livedub-panel .ld-brand{font-size:10px;font-weight:500;letter-spacing:3px;color:#f0a24a}
  .livedub-panel .ld-pct{margin-left:auto;font-size:12px;color:#c9cdd4;font-variant-numeric:tabular-nums}
  .livedub-panel .ld-text{font-weight:300;font-size:14px;margin-bottom:9px}
  .livedub-panel .ld-bar{height:5px;border-radius:99px;background:rgba(255,255,255,.10);overflow:hidden;position:relative}
  .livedub-panel .ld-fill{height:100%;width:0;border-radius:99px;background:linear-gradient(90deg,#7d828c,#fff 55%,#f0a24a);
    box-shadow:0 0 10px rgba(255,255,255,.5);transition:width .45s}
  .livedub-panel .ld-fill.busy{width:35%!important;animation:ldbusy 1.2s ease-in-out infinite}
  @keyframes ldbusy{0%{transform:translateX(-100%)}100%{transform:translateX(300%)}}
  .livedub-panel .ld-sub{margin-top:7px;font-size:11px;color:rgba(242,243,245,.55)}
  `;

  function ensureUI() {
    if (location.pathname !== '/watch') return;
    if (!document.getElementById('livedub-style')) {
      const st = document.createElement('style');
      st.id = 'livedub-style';
      st.textContent = CSS;
      (document.head || document.documentElement).appendChild(st);
    }
    const player = document.getElementById('movie_player');
    const right = player && player.querySelector('.ytp-right-controls');
    if (right && !right.querySelector('.livedub-btn')) {
      const b = document.createElement('button');
      b.className = 'livedub-btn';
      b.type = 'button';
      b.title = 'TA-LiveDub: lồng tiếng Việt video này';
      b.append(logo(), el('span', 'ld-label', 'Lồng tiếng'), el('span', 'ld-line'));
      b.addEventListener('click', (e) => { e.stopPropagation(); onButton(); });
      right.insertBefore(b, right.firstChild);
      uiUpdate();
    }
    if (player && !player.querySelector('.livedub-panel')) {
      const pnl = document.createElement('div');
      pnl.className = 'livedub-panel';
      const top = el('div', 'ld-top');
      top.append(logo(), el('span', 'ld-brand', 'TA-LIVEDUB'), el('span', 'ld-pct'));
      const bar = el('div', 'ld-bar');
      bar.append(el('div', 'ld-fill'));
      pnl.append(top, el('div', 'ld-text'), bar, el('div', 'ld-sub'));
      player.appendChild(pnl);
      uiUpdate();
    }
  }

  async function onButton() {
    if (dubbing) { autoTried = videoId; stopDub(); flash('Đã dừng lồng tiếng.'); return; }
    autoTried = currentVideoId();
    await begin(false);
  }

  /** Kiểm tra app rồi lồng tiếng video đang mở. `auto` = do chế độ tự động (lỗi thì im lặng hơn). */
  async function begin(auto) {
    if (showPanel) flash(auto ? 'Tự động lồng tiếng video mới…' : 'Đang lấy phụ đề…', 0);
    const h = await askBg('hello');
    if (!h || !h.online) { flash(auto ? '' : 'Chưa mở app TA-LiveDub trên máy.'); return; }
    if (!h.paired) { flash('Chưa ghép đôi: bấm biểu tượng TA-LiveDub trên thanh Chrome → "Ghép đôi với app".'); return; }
    const r = await startDub();
    if (!r.ok) flash(r.text);
    else if (r.cues) flash('');
  }

  function maybeAuto() {
    if (!autoDub || dubbing || location.pathname !== '/watch' || document.visibilityState !== 'visible') return;
    const id = currentVideoId();
    if (!id || id === autoTried) return;
    autoTried = id;
    setTimeout(() => { if (!dubbing && currentVideoId() === id) begin(true); }, 1200);
  }

  /** Thông báo ngắn trên khung tiến trình. ms = 0: giữ tới khi có tiến trình thật. */
  function flash(text, ms = 4000) {
    flashText = text;
    clearTimeout(flashTimer);
    if (text && ms) flashTimer = setTimeout(() => { flashText = ''; uiUpdate(); }, ms);
    uiUpdate();
  }

  function view() {
    const p = dubbing ? progress : null;
    if (!p) return { btn: dubbing ? 'Đang lồng tiếng' : 'Lồng tiếng', pct: null, text: '', sub: '' };
    const t = p.total || 0, d = p.translated || 0;
    const tr = t ? Math.round(d * 100 / t) : 0;
    switch (p.phase) {
      case 'model': return { btn: 'Đang nạp model…', pct: -1, text: 'Đang nạp model dịch…', sub: 'Lần đầu có thể mất vài chục giây.' };
      case 'voice': {
        const need = p.voiceNeed || 1, ok = Math.min(p.voiceReady || 0, need);
        return { btn: `Giọng ${ok}/${need}`, pct: Math.round(ok * 100 / need), text: `Đang chuẩn bị giọng đọc ${ok}/${need} câu`,
                 sub: 'Video tạm dừng, sẽ tự phát tiếp.' };
      }
      case 'translate': return { btn: `Dịch ${tr}%`, pct: tr, text: `Đang dịch ${d}/${t} câu`, sub: `Giọng đọc sẵn ${p.voiced || 0} câu phía trước.`, soft: true };
      default: return { btn: 'Đang lồng tiếng', pct: t ? tr : null, text: `Sẵn sàng · đã dịch ${d}/${t} câu`, sub: '', ready: true };
    }
  }

  function uiUpdate() {
    const v = view();
    const b = document.querySelector('#movie_player .livedub-btn');
    if (b) {
      b.classList.toggle('on', dubbing);
      b.querySelector('.ld-label').textContent = v.btn;
      b.querySelector('.ld-line').style.width = (v.pct !== null && v.pct >= 0 && !v.ready) ? `${v.pct}%` : '0';
      b.title = dubbing ? 'TA-LiveDub: bấm để dừng lồng tiếng' : 'TA-LiveDub: lồng tiếng Việt video này';
    }
    const pnl = document.querySelector('#movie_player .livedub-panel');
    if (!pnl) return;
    const busy = !!progress && (progress.phase === 'model' || progress.phase === 'voice');
    const show = !!flashText || (showPanel && dubbing && busy);
    pnl.classList.toggle('show', show);
    pnl.classList.toggle('soft', !flashText && !!v.soft);
    if (!show) return;
    pnl.querySelector('.ld-text').textContent = flashText || v.text;
    pnl.querySelector('.ld-sub').textContent = flashText ? '' : v.sub;
    const fill = pnl.querySelector('.ld-fill');
    const bar = pnl.querySelector('.ld-bar');
    const pct = flashText ? null : v.pct;
    bar.style.display = pct === null ? 'none' : '';
    fill.classList.toggle('busy', pct === -1);
    if (pct !== null && pct >= 0) fill.style.width = `${pct}%`;
    pnl.querySelector('.ld-pct').textContent = pct !== null && pct >= 0 ? `${pct}%` : '';
  }

  try {
    chrome.storage.local.get(['autoDub', 'showPanel']).then((r) => {
      autoDub = r.autoDub !== false;
      showPanel = r.showPanel !== false;
      uiUpdate();
      maybeAuto();
    });
    chrome.storage.onChanged.addListener((ch) => {
      if (ch.showPanel) { showPanel = ch.showPanel.newValue !== false; uiUpdate(); }
      if (ch.autoDub) { autoDub = ch.autoDub.newValue !== false; if (autoDub) { autoTried = ''; maybeAuto(); } }
    });
  } catch (_) {}
  document.addEventListener('yt-navigate-finish', () => { ensureUI(); uiUpdate(); maybeAuto(); });
  document.addEventListener('visibilitychange', maybeAuto);
  setInterval(ensureUI, 1000);   // YouTube dựng lại thanh điều khiển (đổi chế độ rạp, toàn màn hình…)

  connect();
})();
