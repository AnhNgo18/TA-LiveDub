"""Nối mọi thứ: danh sách câu → dịch theo lô → tổng hợp giọng trước → phát theo đồng hồ video (port từ DubController.swift).

Bản 3.0 "Máy này | Máy ngoài": chọn Máy ngoài thì dịch (RemoteTranslator) và tạo giọng (RemoteSynth) chạy trên
TA-LiveSub Server ở máy khác trong mạng nhà (remote_dub.py). Máy này chỉ nhận phụ đề, phát giọng, hạ tiếng video.
Chế độ Máy này phải chạy y như 1.4.7.

Luồng: mọi trạng thái sửa trên luồng giao diện. Dịch chạy trên luồng nền (2 luồng song song), tổng hợp giọng trên
luồng của bộ giọng; kết quả được đưa về luồng giao diện qua `self.post(fn)`.
"""
import json
import re
import threading
import time
import zlib

from PySide6.QtCore import QObject, Qt, QTimer, Signal

from . import remote, remote_lm
from .audio import ClipPlayer
from .bridge import BridgeServer
from .cues import PENDING, SKIPPED, TRANSLATED, Cue, CueStore
from .models import LANGUAGES, LOCAL_MODELS, VERSION, is_cjk, language_from_code
from .scheduler import DubClock, DubScheduler
from .servers import LLAMA, is_installed
from .settings import Settings, cache_dir
from .textutil import (Fragment, WordFilter, is_line_level, is_sound_tag, merge_manual, merge_sentences,
                       parse_captions, split_lines)
from .translator import (AnthropicTranslator, BATCH_SIZE, CONTEXT_SIZE, BatchTranslator, Cancelled,
                         OpenAICompatibleTranslator, TranslatorError)
from .remote_dub import RemoteLink, RemoteSynth, RemoteTranslator
from .voices import NeuralSynth, WindowsSynth

_LOG_LOCK = threading.Lock()


def debug_log(msg: str):
    line = f"{time.time():.3f} {msg}"
    print(line)
    with _LOG_LOCK:
        try:
            with open(cache_dir() / "livedub.log", "a", encoding="utf-8") as f:
                f.write(line + "\n")
        except OSError:
            pass


class Controller(QObject):
    cues_changed = Signal()
    status_changed = Signal(str)
    changed = Signal()          # trạng thái khác đổi (nguồn, giọng, cài đặt…)
    link_changed = Signal()     # kết nối máy ngoài đổi trạng thái / thông tin server mới
    _call = Signal(object)

    TRANSLATE_WORKERS = 2       # llama-server có nhiều khe: 2 lô cùng lúc nhanh gần gấp đôi
    TRANSLATE_AHEAD = 90.0      # model trên máy: chỉ dịch trước chừng này giây video (đỡ nóng máy, nhường giọng đọc)
    PREFETCH_COUNT = 5          # số câu kế tiếp luôn có sẵn giọng
    START_BUFFER = 4            # số câu đầu cần sẵn giọng trước khi cho video phát

    def __init__(self, settings: Settings):
        super().__init__()
        # Nối vào method (không dùng lambda): Qt mới biết chuyển lời gọi từ luồng nền về luồng giao diện.
        self._call.connect(self._run_posted, Qt.QueuedConnection)
        self.s = settings
        self.clock = DubClock()
        self.player = ClipPlayer(post=self.post)
        self.scheduler = DubScheduler(self.clock, self.player, log=debug_log)
        self.bridge = BridgeServer(settings)
        self.lock = threading.RLock()

        self.source = "manual"          # manual (SRT dán tay) | chrome (extension)
        self.chrome_video_id: str | None = None
        self.video_language: str | None = None
        self.title = ""
        self.store: CueStore | None = None
        self.clips: dict[int, tuple[str, object]] = {}
        self.synth_busy: dict[int, float] = {}   # câu đang chờ giọng → lúc gửi (máy ngoài: nhiều câu cùng lúc)
        self.synth_failures: dict[int, int] = {}
        self.generation = 0
        self.translate_gen = 0
        self.in_flight: dict[int, int] = {}
        self.is_translating = False
        self._cancel: threading.Event | None = None
        self.speaking_index: int | None = None
        self.voiced_ahead = 0
        self.lags: list[float] = []
        self.missed = 0
        self.lag_text = ""
        self.filter: WordFilter | None = None
        self._status = 'Mở YouTube trong Chrome và bấm "Lồng tiếng" (nút trên thanh điều khiển video hoặc trong extension).'

        # Chờ giọng
        self.start_hold = False
        self.hold_paused_at: float | None = None
        self.hold_need = 1
        self.hold_mark = -1
        self.hold_moved = time.monotonic()
        self.last_repause = 0.0
        self.expect_playing: bool | None = None
        self.expect_until = 0.0
        # Hạ tiếng video gốc
        self.ducked = False
        self.duck_count = 0
        self.sent_duck_volume = -1.0
        self._unduck_token = 0
        self._last_progress = ""

        self.piper = self.vieneu = None
        self.windows_voice = WindowsSynth()
        # Máy ngoài (TA-LiveSub Server): tạo trước reload_voices / apply_settings vì current_synth cần tới.
        self.link = RemoteLink(on_state=self._link_state_bg)
        self.remote_synth = RemoteSynth(self.link)
        self.link_state = "off"
        self._link_sig = ""
        self._translating_remote = False
        self.reload_voices()

        sch = self.scheduler
        sch.clip_for = self.valid_clip
        sch.on_speaking = self._speaking_changed
        sch.on_will_speak = self._duck
        sch.on_seek = lambda _t: self.prefetch()
        sch.on_started = self._cue_started
        sch.on_missed = self._cue_missed
        sch.pause_video = self._scheduler_pause
        sch.resume_video = self._scheduler_resume

        b = self.bridge
        b.video.connect(self._handle_video)
        b.state.connect(self._handle_state)
        b.gone.connect(self._handle_gone)
        b.settings_changed.connect(self._bridge_settings)
        b.start()

        self.apply_settings()
        self.player.warm_up()
        self.warm_up_translator()

        self._tick_timer = QTimer(self)
        self._tick_timer.setTimerType(Qt.PreciseTimer)
        self._tick_timer.timeout.connect(self.scheduler.tick)
        self._tick_timer.start(10)
        self._ui_timer = QTimer(self)
        self._ui_timer.timeout.connect(self._ui_tick)
        self._ui_timer.start(100)
        self._progress_timer = QTimer(self)
        self._progress_timer.timeout.connect(self._slow_tick)
        self._progress_timer.start(500)
        self._device_timer = QTimer(self)
        self._device_timer.timeout.connect(self.player.check_device)
        self._device_timer.start(2000)

    # ================================================================ tiện ích
    def post(self, fn):
        """Gọi fn trên luồng giao diện (an toàn từ mọi luồng)."""
        self._call.emit(fn)

    def _run_posted(self, fn):
        fn()

    @property
    def status(self) -> str:
        return self._status

    @status.setter
    def status(self, text: str):
        if text == self._status:
            return
        self._status = text
        self.status_changed.emit(text)
        if self.source == "chrome":
            self.bridge.send("status", {"text": text})

    def set_status(self, text: str):
        """Từ luồng nền."""
        self.post(lambda: setattr(self, "status", text))

    @property
    def source_language(self) -> str:
        return self.video_language or self.s.language

    @property
    def cues(self) -> list[Cue]:
        return self.store.cues if self.store else []

    @property
    def translated_count(self) -> int:
        return self.store.translated_count if self.store else 0

    @property
    def duration(self) -> float:
        return max(self.cues[-1].end if self.cues else 0, 1)

    # ================================================================ cài đặt / giọng
    def reload_voices(self):
        for v in (self.piper, self.vieneu):
            if v:
                v.close()
        roots = self.s.data_roots()
        self.piper = NeuralSynth("piper", roots)
        self.vieneu = NeuralSynth("vieneu", roots)
        self._last_voice_key = ""
        self.changed.emit()

    @property
    def synth_in_flight(self) -> int | None:
        return min(self.synth_busy) if self.synth_busy else None

    @property
    def remote_mode(self) -> bool:
        return self.s.compute == "remote"

    @property
    def current_synth(self):
        s = self.s
        if s.compute == "remote":
            if s.remote_engine == "windows" and self.windows_voice.available:
                return self.windows_voice   # giọng Windows chỉ có trên máy này
            if self.remote_synth.available:
                return self.remote_synth
            # chưa / mất kết nối máy ngoài: tạm đọc bằng giọng trên máy này (như dưới)
        e = self.s.voice_engine
        if e == "piper" and self.piper.available:
            return self.piper
        if e == "vieneu" and self.vieneu.available:
            return self.vieneu
        if self.windows_voice.available:
            return self.windows_voice
        return self.piper if self.piper.available else self.vieneu

    _last_voice_key = ""
    _last_translate_key = ""

    def apply_settings(self):
        s = self.s
        self.piper.set_voice(s.piper_voice)
        self.vieneu.set_voice(s.vieneu_voice)
        self.windows_voice.voice_name = s.windows_voice
        self.remote_synth.configure(s.remote_engine, s.remote_voice)
        self.link.use(s.remote_host if s.compute == "remote" else "")
        self.scheduler.base_speed = s.speed
        self.scheduler.set_volume(s.volume)
        if self.ducked and self.sent_duck_volume != s.duck_volume:   # đang hạ tiếng mà kéo thanh → áp dụng ngay
            self.sent_duck_volume = s.duck_volume
            self.bridge.send("duck", {"volume": s.duck_volume})
        self.scheduler.overflow = s.overflow
        self.filter = WordFilter() if s.live_filter else None
        vk = f"{self.current_synth.voice_key}|{s.live_filter}"
        if vk != self._last_voice_key:
            self._last_voice_key = vk
            self.clips.clear()
            self.current_synth.warm_up()
            self.prefetch()
        tk = f"{s.compute}|{s.cache_model_key}|{s.language}|{s.names}|{s.live_filter}"
        if tk != self._last_translate_key:
            first = not self._last_translate_key
            self._last_translate_key = tk
            if not first:
                if s.tier != "fast" or s.compute == "remote":
                    threading.Thread(target=LLAMA.stop, daemon=True).start()   # dịch ở máy khác → tắt model trên máy
                self.warm_up_translator()
                if self.store:
                    self.status = 'Đổi cách dịch: bấm "Dịch lại" để dịch lại bằng cài đặt mới.'
        s.save()
        self.changed.emit()

    # ================================================================ nạp phụ đề
    def load_text(self, text: str, title: str) -> bool:
        parsed = parse_captions(text)
        if not parsed:
            self.status = "Không đọc được phụ đề. Hãy dán nội dung file .srt (có dòng 00:00:01,000 --> 00:00:03,000)."
            return False
        if self.source == "chrome":
            self._leave_chrome()
        self.video_language = None
        cues = [Cue(i, a, b, t) for i, (a, b, t) in enumerate(parsed)]
        self._load(cues, f"srt-{zlib.crc32(text.encode()):08x}", title)
        return True

    def _load(self, cues: list[Cue], video_id: str, title: str):
        self.generation += 1
        self._cancel_translation()
        self.scheduler.stop_voice()
        self.clips.clear()
        self.synth_failures.clear()
        self.synth_busy.clear()
        self.lags, self.missed, self.lag_text = [], 0, ""
        self._unduck(0)
        st = CueStore(video_id, title, cues)
        cached = st.load_cache(cache_dir(), self.s.cache_model_key)
        for c in st.cues:   # câu chỉ có dấu câu / tiếng động → bỏ ngay
            if c.state == PENDING and is_sound_tag(c.source):
                c.state = SKIPPED
        with self.lock:
            self.store = st
        self.scheduler.store = st
        self.title = title
        self.clock.set(0, False, self.clock.rate)
        self.scheduler.resync()
        self.cues_changed.emit()
        self.status = f"Đã nạp {len(st)} câu" + (f", có sẵn {cached} câu dịch trong cache." if cached else ".")
        self.start_translation()

    def retranslate(self):
        if not self.store:
            return
        self._cancel_translation()
        with self.lock:
            for c in self.store.cues:
                c.translation, c.state = None, PENDING
        self.clips.clear()
        self.cues_changed.emit()
        self.start_translation()

    # ================================================================ dịch
    def _cancel_translation(self):
        self.translate_gen += 1
        if self._cancel:
            self._cancel.set()
        self.is_translating = False

    def start_translation(self):
        self._cancel_translation()
        gen = self.translate_gen
        cancel = self._cancel = threading.Event()
        self.is_translating = True
        threading.Thread(target=self._translate_loop, args=(gen, cancel), daemon=True).start()

    def _make_translator(self, cancel):
        s = self.s
        self._translating_remote = False
        if s.compute == "remote":
            link = self.link
            if not link.connected:
                try:
                    link.connect_now(4)
                except remote.RemoteError as e:
                    if not is_installed(s.data_roots(), s.local_model):
                        raise TranslatorError(f"{e}. Mở TA-LiveSub Server trên máy ngoài.") from None
                    debug_log(f"máy ngoài: {e} → tạm dịch trên máy này")
                    self.set_status(f"{e} → tạm dịch trên máy này "
                                    f"({LOCAL_MODELS[s.local_model]['title']}).")
                    LLAMA.ensure_running(s.data_roots(), s.local_model, cache_dir(), log=debug_log)
                    return OpenAICompatibleTranslator(LLAMA.base_url, None, "local", disable_reasoning=True)
            if not link.supports_chat:
                raise TranslatorError(f"TA-LiveSub Server trên máy ngoài là bản {link.server_version or 'cũ'}: "
                                      "cài bản 1.2 trở lên để TA-LiveDub dịch được.")
            self._translating_remote = True
            return RemoteTranslator(link)
        if s.tier == "fast":
            LLAMA.ensure_running(s.data_roots(), s.local_model, cache_dir(), log=debug_log)
            return OpenAICompatibleTranslator(LLAMA.base_url, None, "local", disable_reasoning=True)
        if s.tier == "lan":
            return remote_lm.make_translator(s.lan_url, s.lan_model, s.lan_key, log=debug_log)
        key = s.api_key
        if not key:
            raise TranslatorError("Chưa nhập API key")
        if not s.api_model:
            raise TranslatorError("Chưa nhập tên model")
        if s.api_provider == "anthropic":
            return AnthropicTranslator(key, s.api_model, s.api_base_url)
        return OpenAICompatibleTranslator(s.api_base_url, key, s.api_model)

    def _translate_loop(self, gen: int, cancel: threading.Event):
        store = self.store
        if not store:
            return
        if not any(c.state == PENDING and not is_sound_tag(c.source) for c in store.cues):
            def all_cached():
                for c in store.cues:
                    if c.state == PENDING:
                        c.state = SKIPPED
                self.is_translating = False
                self.cues_changed.emit()
                self.prefetch()
                self.status = f"Đã có đủ bản dịch trong cache ({store.translated_count}/{len(store)} câu)."
            self.post(all_cached)
            return
        s = self.s
        if s.compute == "remote":
            self.set_status("Đang kết nối máy ngoài (TA-LiveSub Server)…" if not self.link.connected
                            else "Đang dịch trên máy ngoài…")
        elif s.tier == "fast" and not LLAMA.is_ready(s.local_model):
            self.set_status(f"Đang bật model dịch {LOCAL_MODELS[s.local_model]['title']} (lần đầu mất 5–60 giây)…")
        elif s.tier == "lan":
            self.set_status("Đang kết nối LM Studio ở máy khác (lần đầu máy kia nạp model mất vài chục giây)…")
        try:
            translator = self._make_translator(cancel)
        except Exception as e:   # noqa: BLE001
            if gen == self.translate_gen:
                self.set_status(f"Không bật được bộ dịch: {e}")
                self.post(lambda: setattr(self, "is_translating", False))
            return
        if gen != self.translate_gen or cancel.is_set():
            return
        bt = BatchTranslator(translator, self.source_language, s.name_list, s.live_filter)
        started = time.monotonic()
        workers = [threading.Thread(target=self._translate_worker, args=(gen, cancel, bt, w), daemon=True)
                   for w in range(self.TRANSLATE_WORKERS)]
        for w in workers:
            w.start()
        for w in workers:
            w.join()
        if gen == self.translate_gen and not cancel.is_set():
            def finished():
                self.is_translating = False
                self.status = f"Đã dịch xong {store.translated_count}/{len(store)} câu trong {time.monotonic() - started:.1f} s."
            self.post(finished)

    def _next_batch(self, store: CueStore, gen: int):
        """Lô kế tiếp chưa ai dịch: ưu tiên từ vị trí đang xem trở đi, xong thì quay lại câu phía trước.
        Trả về list chỉ số, "wait" hoặc "done". Gọi khi giữ self.lock."""
        def open_(k):
            return store[k].state == PENDING and self.in_flight.get(k) != gen
        t = self.clock.time()
        n = len(store)
        frm = store.index_at_or_after(t)
        i = next((k for k in range(frm, n) if open_(k)), None)
        if i is None:
            i = next((k for k in range(0, frm) if open_(k)), None)
        if i is None:
            return "wait" if any(c.state == PENDING for c in store.cues) else "done"
        # Lồng tiếng Chrome với model trên máy này: đã dịch đủ xa (hoặc chỉ còn câu phía sau) → nghỉ, đỡ nóng máy.
        # Model ở máy khác (LM Studio qua mạng, TA-LiveSub Server) không tốn sức máy này → dịch luôn cả video.
        far = self.s.tier == "lan" or self._translating_remote
        if self.source == "chrome" and not far and (i < frm or store[i].start > t + self.TRANSLATE_AHEAD):
            return "wait"
        fresh = i >= frm and (i == frm or not store[i - 1].is_translated)   # mới mở / vừa tua → lô nhỏ, nghe sớm
        size = 4 if fresh else BATCH_SIZE
        batch, j = [], i
        while j < n and open_(j) and len(batch) < size:
            batch.append(j)
            j += 1
        return batch

    def _translate_worker(self, gen, cancel, bt: BatchTranslator, worker: int):
        model_key = self.s.cache_model_key
        failures = 0
        while not cancel.is_set() and gen == self.translate_gen:
            store = self.store
            if not store:
                return
            with self.lock:
                nb = self._next_batch(store, gen)
                if nb == "done":
                    return
                if nb == "wait":
                    batch = None
                else:
                    batch = nb
                    for k in batch:
                        self.in_flight[k] = gen
            if batch is None:
                cancel.wait(1.0)
                continue
            handed_off = False
            try:
                i = batch[0]
                ctx = [(store[k].source, store[k].translation or "") for k in range(i) if store[k].is_translated]
                ctx = ctx[-CONTEXT_SIZE:]
                items = []
                for k in batch:   # thời gian để đọc = tới đầu câu kế (được tràn sang khoảng lặng), tối đa +1,5 s
                    nxt = store[k + 1].start if k + 1 < len(store) else store[k].end + 1.5
                    avail = min(max(store[k].duration, nxt - store[k].start), store[k].duration + 1.5)
                    items.append((store[k].source, avail))
                self.set_status(f"Đang dịch câu {i + 1}–{batch[-1] + 1} / {len(store)}…")
                t0 = time.monotonic()
                out = bt.translate(items, ctx, cancel=cancel)
                if gen != self.translate_gen or cancel.is_set():
                    return
                debug_log(f"dịch[{worker}]: lô {len(batch)} câu (từ câu {i}) trong {int((time.monotonic() - t0) * 1000)} ms")

                def apply(batch=batch, out=out):
                    with self.lock:   # lô đã có kết quả: giờ mới thôi giữ chỗ
                        for k in batch:
                            if self.in_flight.get(k) == gen:
                                del self.in_flight[k]
                    if gen != self.translate_gen:
                        return
                    with self.lock:
                        for k, idx in enumerate(batch):
                            c = store[idx]
                            c.translation = out[k]
                            c.state = TRANSLATED if out[k] else SKIPPED
                    try:
                        store.save_cache(cache_dir(), model_key)
                    except OSError:
                        pass
                    self.cues_changed.emit()
                    self.prefetch()
                # Giữ chỗ các câu tới khi apply chạy trên luồng giao diện: bỏ chỗ ngay ở đây thì luồng dịch kia thấy
                # câu vẫn "chưa dịch" và dịch lại cùng lô (đã gặp khi chạy thử trên Windows).
                handed_off = True
                self.post(apply)
                failures = 0
            except Cancelled:
                return
            except Exception as e:   # noqa: BLE001
                if gen != self.translate_gen or cancel.is_set():
                    return
                failures += 1
                self.set_status(f"Lỗi dịch: {e}")
                if failures >= 3:   # bỏ lô lỗi để không kẹt cả video
                    def skip(batch=batch):
                        with self.lock:
                            for idx in batch:
                                store[idx].state = SKIPPED
                        self.cues_changed.emit()
                    self.post(skip)
                    failures = 0
                cancel.wait(1.0)
            finally:
                with self.lock:
                    for k in ([] if handed_off else batch):
                        if self.in_flight.get(k) == gen:
                            del self.in_flight[k]

    def warm_up_translator(self):
        """Bật sẵn model dịch trên máy khi mở app, để lúc bấm lồng tiếng không phải chờ nạp model."""
        s = self.s
        if s.compute == "remote" or s.tier != "fast" or not is_installed(s.data_roots(), s.local_model):
            return   # máy ngoài: server tự nạp sẵn model khi bật

        def run():
            try:
                LLAMA.ensure_running(s.data_roots(), s.local_model, cache_dir(), log=debug_log)
                OpenAICompatibleTranslator(LLAMA.base_url, None, "local", True).complete("Reply with OK.", "OK", 4, 30)
                debug_log(f"llama: đã bật sẵn {LOCAL_MODELS[s.local_model]['title']}")
            except Exception as e:   # noqa: BLE001
                debug_log(f"llama: không bật sẵn được: {e}")
        threading.Thread(target=run, daemon=True).start()

    # ================================================================ tổng hợp giọng trước
    def speech_text(self, cue: Cue) -> str | None:
        if not cue.is_translated or not cue.translation:
            return None
        s = self.filter.for_speech(cue.translation) if self.filter else cue.translation
        s = re.sub(r"[<>«»]+", " ", s)   # ký hiệu đổi người nói còn sót: không đọc thành tiếng
        s = re.sub(r"\s{2,}", " ", s).strip()
        return s or None

    def _clip_key(self, cue: Cue) -> str | None:
        t = self.speech_text(cue)
        return f"{self.current_synth.voice_key}|{t}" if t else None

    def valid_clip(self, i: int):
        st = self.store
        if not st or i >= len(st):
            return None
        key = self._clip_key(st[i])
        c = self.clips.get(i)
        return c[1] if key and c and c[0] == key else None

    def _no_voice_needed(self, k: int, st: CueStore, t: float) -> bool:
        """Câu không cần / không thể có giọng: bị bỏ, dịch rỗng, tổng hợp hỏng mãi, hoặc đã trôi qua mà chưa dịch."""
        c = st[k]
        if c.state == SKIPPED:
            return True
        if c.is_translated:
            return self.speech_text(c) is None or self.synth_failures.get(k, 0) >= 2
        return c.start < t - 0.3 or c.end <= t

    def prefetch(self):
        st = self.store
        if not st:
            return
        synth = self.current_synth
        # Giọng trên máy: một câu một lúc (như 1.4.7). Máy ngoài: bằng số luồng giọng của server (câu sau làm song song).
        limit = max(1, getattr(synth, "parallel", 1))
        busy = self.synth_busy
        if busy:
            oldest = min(busy, key=busy.get)
            if time.monotonic() - busy[oldest] > 60:   # bộ giọng treo → khởi động lại
                debug_log(f"voice: câu {oldest} chờ giọng quá 60 s → khởi động lại bộ giọng")
                for k in busy:
                    busy[k] = time.monotonic()
                synth.restart()
            if len(busy) >= limit:
                return
        t = self.clock.time()
        frm = self.scheduler.next_index
        for k in [k for k in self.clips if k < frm - 2]:   # bỏ giọng câu đã qua cho đỡ RAM
            del self.clips[k]
        ready, i, looked = 0, frm, 0
        while i < len(st) and looked < self.PREFETCH_COUNT:
            cue = st[i]
            if self._no_voice_needed(i, st, t):
                i += 1
                continue
            looked += 1
            key, text = self._clip_key(cue), self.speech_text(cue)
            if not key or not text:
                break   # chưa dịch: chờ
            if self.clips.get(i, (None,))[0] == key:
                ready += 1
                i += 1
                continue
            if i in busy:   # đang chờ giọng câu này: xét câu sau
                i += 1
                continue
            busy[i] = time.monotonic()
            gen, idx = self.generation, i

            def done(clip, gen=gen, idx=idx, key=key):
                if clip is not None:   # làm sẵn bản co giãn theo tốc độ dự kiến (trên luồng giọng, không chặn giao diện)
                    try:
                        clip.at_rate(self.scheduler.planned_speed(idx, clip))
                    except Exception:   # noqa: BLE001
                        pass

                def apply():
                    if gen != self.generation:
                        return   # đã nạp phụ đề khác: synth_busy đã được xoá lúc nạp
                    self.synth_busy.pop(idx, None)
                    if clip is not None:
                        self.clips[idx] = (key, clip)
                        self.synth_failures.pop(idx, None)
                    else:
                        self.synth_failures[idx] = self.synth_failures.get(idx, 0) + 1
                        debug_log(f"voice: câu {idx} tổng hợp hỏng (lần {self.synth_failures[idx]})")
                    self.prefetch()
                self.post(apply)
            synth.synthesize(text, done)
            if len(busy) >= limit:
                break
            i += 1
        self.voiced_ahead = ready

    # ================================================================ điều khiển (phụ đề dán tay)
    def toggle_play(self):
        if self.source == "chrome":
            self._command_video(not self.clock.playing)
            return
        if self.clock.playing:
            self.clock.pause()
        else:
            if self.clock.time() >= self.duration:
                self.clock.seek(0)
                self.scheduler.resync()
            self.clock.play()

    def seek(self, t: float):
        if self.source == "chrome":
            self.bridge.send("seek", {"time": max(0.0, t)})
            return
        self.clock.seek(min(max(0.0, t), self.duration))
        self.scheduler.resync()
        self.prefetch()
        if self.is_translating:
            self.start_translation()   # dịch ưu tiên vị trí mới

    def set_rate(self, r: float):
        if self.source == "chrome":
            self.bridge.send("rate", {"rate": r})
            return
        self.clock.set_rate(r)

    def preview(self, i: int):
        """Bấm vào câu: Chrome thì tua video tới trước câu đó rồi phát; SRT thì đọc thử ngay."""
        st = self.store
        if not st or i >= len(st):
            return
        if self.source == "chrome":
            self.bridge.send("seek", {"time": max(0.0, st[i].start - 0.5)})
            self._command_video(True)
            return
        if self.clock.playing:
            self.clock.pause()
        self.clock.seek(st[i].start)
        self.scheduler.resync()
        text = self.speech_text(st[i])
        if not text:
            self.status = "Câu này chưa dịch xong."
            return

        def play(clip):
            self.speaking_index = i
            self.player.play(clip, self.s.speed, self.s.volume, lambda: setattr(self, "speaking_index", None))
        if c := self.valid_clip(i):
            play(c)
        else:
            self.current_synth.synthesize(text, lambda clip: clip and self.post(lambda: play(clip)))

    def export_srt(self) -> str | None:
        return self.store.export_srt() if self.store else None

    def display_text(self, cue: Cue) -> str | None:
        if cue.translation is None:
            return None
        return self.filter.mask(cue.translation) if self.filter else cue.translation

    # ================================================================ nhịp
    def _ui_tick(self):
        if self.source == "manual" and self.clock.playing and self.clock.time() >= self.duration + 1:
            self.clock.pause()
            self.clock.seek(self.duration)
        # Extension im quá 2 giây (tab treo / đóng ngang) → coi như video dừng.
        if self.source == "chrome" and self.clock.playing and time.monotonic() - self.bridge.last_state_at > 2:
            self.clock.pause()
        self._check_hold()
        self.prefetch()

    def _slow_tick(self):
        self._send_progress()
        self.bridge.hello_info = {
            "version": VERSION, "duckVolume": self.s.duck_volume, "videoId": self.chrome_video_id or "",
            "title": self.title, "translated": self.translated_count, "total": len(self.cues),
            "status": self.status, "progress": self._progress_info()}
        t = self.clock.time()
        st = self.store
        near = []
        if st:
            k0 = st.index_at_or_after(t)
            near = [{"i": k, "start": st[k].start, "state": st[k].state, "text": st[k].translation or ""}
                    for k in range(max(0, k0 - 5), min(len(st), k0 + 10))]
        self.bridge.debug_info = {
            "lags": self.lags[-200:], "missed": self.missed, "speaking": self.scheduler.speaking if self.scheduler.speaking is not None else -1,
            "now": t, "playing": self.clock.playing, "rate": self.clock.rate, "translated": self.translated_count,
            "total": len(self.cues), "videoId": self.chrome_video_id or "", "ducked": self.ducked,
            "duckCount": self.duck_count, "nextIndex": self.scheduler.next_index,
            "synthInFlight": self.synth_in_flight if self.synth_in_flight is not None else -1,
            "clips": sorted(self.clips), "status": self.status, "near": near}

    # ================================================================ chờ giọng (video Chrome)
    @property
    def model_loading(self) -> bool:
        return (self.status.startswith("Đang bật model") or self.status.startswith("Đang kết nối LM Studio")
                or self.status.startswith("Đang kết nối máy ngoài"))

    def voiced_ahead_from(self, t: float, n: int):
        """(số câu liên tiếp đã có giọng, số câu cần xét, câu đầu tiên cần giọng)."""
        st = self.store
        if not st:
            return 0, 0, None
        k = st.index_at_or_after(t)
        while k < len(st) and st[k].start < t - 0.3:   # câu đang chạy dở: bộ phát bỏ qua
            k += 1
        # Câu bộ phát đã đọc / đang đọc thì không cần giọng nữa (giọng của nó có thể đã bị xoá khỏi bộ nhớ:
        # không bỏ qua thì chờ mãi một giọng không bao giờ được làm lại).
        k = max(k, self.scheduler.next_index)
        ready = total = 0
        nxt = None
        while k < len(st) and total < n:
            if not self._no_voice_needed(k, st, t):
                if nxt is None:
                    nxt = k
                total += 1
                if self.valid_clip(k) is not None and ready == total - 1:
                    ready += 1
            k += 1
        return ready, total, nxt

    def _check_hold(self):
        st = self.store
        if self.source != "chrome" or not st:
            return
        t = self.clock.time()
        now = time.monotonic()
        if self.hold_paused_at is not None:
            ready, total, nxt = self.voiced_ahead_from(t, self.hold_need)
            # Còn nhích (nạp model, dịch thêm, có thêm giọng) thì cứ chờ; đứng yên hẳn 2 phút mới cho phát.
            # Bộ dịch làm câu ở xa không tính là nhích: chỉ tính khi câu đang chờ còn chưa dịch.
            waiting_translation = nxt is not None and not st[nxt].is_translated
            mark = ready * 1_000_000 + (self.translated_count if waiting_translation else 0)
            if mark != self.hold_mark or self.model_loading:
                self.hold_mark, self.hold_moved = mark, now
            stuck = now - self.hold_moved > 120
            if ready >= total or stuck:
                debug_log(f"chờ giọng: phát tiếp sau {int((now - self.hold_paused_at) * 1000)} ms ({ready}/{total} câu"
                          f"{', đứng yên quá lâu' if stuck else ''})")
                self.hold_paused_at = None
                self.start_hold = False
                self.status = "Giọng đọc không tiến triển, cho video phát tiếp." if stuck else "Bắt đầu lồng tiếng."
                self._send_progress()   # báo extension hết chờ trước khi ra lệnh phát
                self._command_video(True)
                return
            # Chưa đủ giọng mà người dùng bấm phát → dừng lại.
            if self.clock.playing and now - self.hold_paused_at > 1.5 and now - self.last_repause > 1.0:
                debug_log(f"chờ giọng: người dùng bấm phát khi chưa đủ giọng ({ready}/{total}) → dừng lại")
                self.last_repause = now
                self._command_video(False)
            msg = f"Đang chuẩn bị giọng đọc {ready}/{total} câu… (video tạm dừng, sẽ tự phát tiếp)"
            if self.status != msg and not self.model_loading:
                self.status = msg
            return
        if not self.clock.playing:
            return
        if self.start_hold:
            self.hold_need = self.START_BUFFER
            ready, total, _ = self.voiced_ahead_from(t, self.hold_need)
            if ready >= total:
                self.start_hold = False
                return
            self._pause_for_voice()
            return
        # Câu sắp tới (trong 0,8 s) chưa có giọng → chờ câu đó và câu kế.
        ready, _total, nxt = self.voiced_ahead_from(t, 1)
        if nxt is not None and ready == 0 and -0.3 < st[nxt].start - t < 0.8 * self.clock.rate:
            self.hold_need = 3
            self._pause_for_voice()

    def _pause_for_voice(self):
        debug_log(f"chờ giọng: tạm dừng video tại {self.clock.time():.1f}")
        self._command_video(False)
        self.hold_paused_at = time.monotonic()
        self.hold_mark, self.hold_moved = -1, time.monotonic()
        self.status = "Đang chuẩn bị giọng đọc… (video tạm dừng, sẽ tự phát tiếp)"

    def _command_video(self, play: bool):
        """Trong ~1 s sau lệnh, trạng thái cũ còn trên đường truyền nói ngược lại → bỏ qua (tránh đọc "khậc khậc")."""
        self.bridge.send("play" if play else "pause")
        self.expect_playing = play
        self.expect_until = time.monotonic() + 1.0

    def _scheduler_pause(self):
        if self.source == "chrome":
            self._command_video(False)
        self.clock.pause()

    def _scheduler_resume(self):
        if self.source == "chrome":
            self._command_video(True)
        self.clock.play()

    # ================================================================ tiến trình cho extension
    def _progress_info(self) -> dict:
        if self.source != "chrome" or not self.chrome_video_id:
            return {"phase": "idle"}
        info = {"videoId": self.chrome_video_id, "translated": self.translated_count, "total": len(self.cues),
                "voiced": self.voiced_ahead, "status": self.status, "hold": self.hold_paused_at is not None}
        if self.model_loading:
            info["phase"] = "model"
        elif self.hold_paused_at is not None:
            ready, total, _ = self.voiced_ahead_from(self.clock.time(), self.hold_need)
            info.update(phase="voice", voiceReady=ready, voiceNeed=max(total, 1))
        elif self.is_translating:
            info["phase"] = "translate"
        else:
            info["phase"] = "ready"
        return info

    def _send_progress(self):
        info = self._progress_info()
        key = json.dumps(info, sort_keys=True, ensure_ascii=False)
        if key != self._last_progress:
            self._last_progress = key
            self.bridge.send("progress", info)

    # ================================================================ nguồn Chrome
    def _bridge_settings(self, j: dict):
        v = j.get("duckVolume")
        if isinstance(v, (int, float)):
            self.s.duck_volume = min(max(float(v), 0.0), 1.0)
            self.apply_settings()

    def _handle_video(self, v: dict):
        self.source = "chrome"
        if not v["cues"]:
            self._leave_chrome()
            self.source = "chrome"
            self.title = v["title"]
            self.status = "Video này không có phụ đề nên chưa lồng tiếng được."
            self.changed.emit()
            return
        lang = language_from_code(v["lang"]) or "auto"
        frags = [Fragment(a, b, t) for a, b, t in v["cues"]]
        cjk = is_cjk(lang)
        if v["kind"] == "asr" and is_line_level(frags, cjk):
            # Phụ đề tự sinh theo dòng (không có mốc từng từ): ghép lại câu bị YouTube cắt ngang khi xuống dòng.
            merged = merge_sentences(split_lines(frags, cjk), cjk, max_seconds=14, max_words=32)
        elif v["kind"] == "asr":
            merged = merge_sentences(frags, cjk)
        else:
            merged = merge_manual(frags, cjk)
        cues = [Cue(i, a, b, t) for i, (a, b, t) in enumerate(merged)]
        # Cùng video, cùng phụ đề (extension gửi lại khi nối lại): giữ nguyên, không dịch lại.
        if v["videoId"] == self.chrome_video_id and self.store and len(self.store) == len(cues) and self.video_language == lang:
            return
        self.video_language = lang
        self.chrome_video_id = v["videoId"]
        debug_log(f"bridge: video {v['videoId']} {v['kind']} {v['lang']}: {len(v['cues'])} mẩu → {len(cues)} câu")
        self._load(cues, f"yt-{v['videoId']}-{v['lang']}-{v['kind']}", v["title"])
        self.start_hold = True
        self.hold_paused_at = None
        st = self.bridge.last_state   # vị trí video tới trước khi nạp xong → dùng luôn để dịch đúng chỗ đang xem
        if st and st["videoId"] == v["videoId"]:
            self._handle_state(st)
        kind = "Phụ đề tự sinh" if v["kind"] == "asr" else "Phụ đề"
        self.status = f"{kind}, {LANGUAGES[lang][0]}: {len(cues)} câu. " + self.status
        self.changed.emit()

    def _handle_state(self, st: dict):
        if self.source != "chrome" or st["videoId"] != self.chrome_video_id:
            return
        if self.expect_playing is not None:
            if st["playing"] == self.expect_playing or time.monotonic() > self.expect_until:
                self.expect_playing = None
            else:
                return
        self.clock.sync(st["time"], st["playing"], st["rate"])

    def _handle_gone(self, vid: str):
        if self.source != "chrome" or (vid and vid != self.chrome_video_id):
            return
        self._leave_chrome()
        self.status = "Đã dừng lồng tiếng (đóng tab hoặc chuyển video)."

    def _leave_chrome(self):
        self.generation += 1
        self._cancel_translation()
        self.scheduler.stop_voice()
        self.scheduler.store = None
        self.clock.set(self.clock.time(), False, self.clock.rate)
        self.chrome_video_id = None
        self.start_hold = False
        self.hold_paused_at = None
        self._unduck(0)
        self.source = "manual"
        self.changed.emit()

    # ================================================================ hạ tiếng video gốc
    def _duck(self):
        self._unduck_token += 1   # huỷ lần trả tiếng đang hẹn
        if self.source != "chrome" or self.ducked:
            return
        self.ducked = True
        self.duck_count += 1
        self.sent_duck_volume = self.s.duck_volume
        self.bridge.send("duck", {"volume": self.s.duck_volume})

    def _unduck(self, delay: float):
        self._unduck_token += 1
        if not self.ducked:
            return
        tok = self._unduck_token

        def run():
            if tok != self._unduck_token or not self.ducked or self.speaking_index is not None:
                return
            self.ducked = False
            self.bridge.send("unduck")
        if delay <= 0:
            run()
        else:
            QTimer.singleShot(int(delay * 1000), run)

    def _speaking_changed(self, i):
        self.speaking_index = i
        if i is not None:
            self._duck()
        else:
            self._unduck(0.3)

    def _cue_started(self, i, planned, actual):
        lag = (actual - planned) / max(0.25, self.clock.rate) + self.player.output_latency
        self.lags.append(lag)
        self._update_lag()
        self.prefetch()

    def _cue_missed(self, _i):
        self.missed += 1
        self._update_lag()

    def _update_lag(self):
        if not self.lags and not self.missed:
            self.lag_text = ""
            return
        a = [abs(x) for x in self.lags]
        mean = sum(a) / len(a) if a else 0
        self.lag_text = (f"Lệch giờ đọc: TB {mean * 1000:.0f} ms · tối đa {max(a, default=0) * 1000:.0f} ms · {len(a)} câu"
                         + (f" · bỏ {self.missed} câu" if self.missed else ""))

    def shutdown(self):
        self._cancel_translation()
        self._unduck(0)
        self.bridge.stop()
        for v in (self.piper, self.vieneu, self.remote_synth):
            v.close()
        self.link.close()
        LLAMA.stop()

    # ================================================================ máy ngoài (TA-LiveSub Server)
    def _link_state_bg(self, state: str, info: dict):
        """Gọi từ luồng kết nối → chuyển về luồng giao diện."""
        self.post(lambda: self._link_state(state))

    def _link_state(self, state: str):
        self.link_state = state
        link, s = self.link, self.s
        if state == "connected" and link.welcome and s.remote_cache_key != link.cache_key():
            s.remote_cache_key = link.cache_key()   # nhớ model server dùng → lần sau mở app khoá cache đúng ngay
        sig = link.signature()
        if sig != self._link_sig and s.compute == "remote":
            self._link_sig = sig
            self.apply_settings()   # giọng / bộ dịch máy ngoài vừa có hoặc vừa mất → chọn lại, làm lại giọng
        self.link_changed.emit()
