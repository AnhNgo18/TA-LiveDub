// TA-LiveDub — popup của extension.
const $ = (id) => document.getElementById(id);
let tabId = null;
let dubbing = false;

const ask = (msg) => chrome.runtime.sendMessage(msg);

async function refresh() {
  const [tab] = await chrome.tabs.query({ active: true, currentWindow: true });
  tabId = tab ? tab.id : null;
  const s = await ask({ type: 'status', tabId });
  const dot = $('dot');
  dot.className = 'dot';
  if (!s.online) {
    dot.classList.add('bad');
    $('conn').textContent = 'Chưa mở app';
  } else if (!s.paired) {
    dot.classList.add('warn');
    $('conn').textContent = 'Chưa ghép đôi';
  } else {
    dot.classList.add('ok');
    $('conn').textContent = 'Đã kết nối';
  }
  $('pair').classList.toggle('hidden', !s.online || s.paired);
  $('yt').classList.toggle('hidden', !s.onYouTube);
  $('notyt').classList.toggle('hidden', s.onYouTube);
  $('langRow').classList.toggle('hidden', !s.onYouTube);
  $('auto').checked = s.autoDub !== false;
  $('panel').checked = s.showPanel !== false;
  showProgress(s.dubbing ? s.progress : null);
  $('dub').disabled = !(s.online && s.paired);
  dubbing = s.dubbing;
  $('dub').textContent = dubbing ? 'Dừng lồng tiếng' : 'Lồng tiếng video này';
  $('dub').className = dubbing ? 'stop' : 'primary';
  $('title').textContent = dubbing && s.title ? s.title : 'Video YouTube đang mở';
  if (typeof s.duckVolume === 'number') {
    $('duck').value = Math.round(s.duckVolume * 100);
    $('duckVal').textContent = `${$('duck').value}%`;
  }
  const sel = $('lang');
  const tracks = (s.tracks && s.tracks.tracks) || [];
  const want = (s.tracks && s.tracks.want) || '';
  const sig = JSON.stringify(tracks);
  if (sel.dataset.sig !== sig) {   // chỉ dựng lại khi danh sách đổi, để không mất lựa chọn đang chọn
    const keep = sel.dataset.sig ? sel.value : want;
    sel.dataset.sig = sig;
    sel.innerHTML = '';
    const auto = document.createElement('option');
    auto.value = '';
    auto.textContent = tracks.length ? 'Tự chọn (ưu tiên phụ đề tay tiếng Anh)' : 'Video không có phụ đề';
    sel.appendChild(auto);
    for (const t of tracks) {
      const o = document.createElement('option');
      o.value = `${t.lang}|${t.kind}|${t.vname || ''}`;
      o.textContent = `${t.name}${t.kind === 'asr' ? ' (tự sinh)' : ''}`;
      sel.appendChild(o);
    }
    sel.value = keep;
  }
  if (s.status) $('status').textContent = s.status;
}

$('pair').addEventListener('click', async () => {
  $('status').textContent = 'Hãy bấm "Cho phép" trong app TA-LiveDub…';
  const r = await ask({ type: 'pair' });
  $('status').textContent = r.ok ? 'Ghép đôi xong.' : r.text;
  refresh();
});

$('dub').addEventListener('click', async () => {
  $('dub').disabled = true;
  if (dubbing) {
    await ask({ type: 'stop', tabId });
    $('status').textContent = 'Đã dừng.';
  } else {
    $('status').textContent = 'Đang lấy phụ đề…';
    const r = await ask({ type: 'dub', tabId, lang: $('lang').value });
    if (!r) $('status').textContent = 'Tab chưa sẵn sàng, hãy tải lại trang YouTube.';
    else if (!r.ok) $('status').textContent = r.text;
    else if (!r.cues) $('status').textContent = r.note || 'Video không có phụ đề.';
    else $('status').textContent = `Đã gửi ${r.cues} dòng phụ đề (${r.lang}${r.kind === 'asr' ? ', tự sinh' : ''}). App đang dịch…`;
  }
  setTimeout(refresh, 300);
});

/** Thanh tiến trình: nạp model / dịch / chuẩn bị giọng (giống khung trên trình phát). */
function showProgress(p) {
  $('prog').classList.toggle('hidden', !p);
  if (!p) return;
  const t = p.total || 0, d = p.translated || 0, tr = t ? Math.round(d * 100 / t) : 0;
  let pct = tr, text = `Đã dịch ${d}/${t} câu`;
  if (p.phase === 'model') { pct = -1; text = 'Đang nạp model dịch…'; }
  else if (p.phase === 'voice') {
    const need = p.voiceNeed || 1, ok = Math.min(p.voiceReady || 0, need);
    pct = Math.round(ok * 100 / need); text = `Chuẩn bị giọng đọc ${ok}/${need} câu`;
  } else if (p.phase === 'translate') text = `Đang dịch ${d}/${t} câu`;
  $('fill').classList.toggle('busy', pct < 0);
  if (pct >= 0) $('fill').style.width = `${pct}%`;
  $('ptxt').textContent = text;
  $('ppct').textContent = pct >= 0 ? `${pct}%` : '';
}

$('auto').addEventListener('change', () => ask({ type: 'autoDub', value: $('auto').checked }));
$('panel').addEventListener('change', () => ask({ type: 'showPanel', value: $('panel').checked }));

$('duck').addEventListener('input', () => { $('duckVal').textContent = `${$('duck').value}%`; });
$('duck').addEventListener('change', () => ask({ type: 'duckVolume', value: Number($('duck').value) / 100 }));

refresh();
setInterval(refresh, 1000);
