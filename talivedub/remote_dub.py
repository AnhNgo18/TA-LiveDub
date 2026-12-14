"""Chế độ "Máy ngoài" (bản 3.0): dịch và tạo giọng trên TA-LiveSub Server ở máy khác trong mạng nhà.

TA-LiveDub không cần server riêng: nối thẳng vào TA-LiveSub Server (bản 1.2 trở lên) đang chạy cho TA-LiveSub.
- RemoteLink: một kết nối luôn mở; mất kết nối thì tự nối lại vài giây một lần; đo thời gian phản hồi; hỏi lại
  thông tin server (bộ dịch đang dùng, giọng có sẵn) định kỳ. Port từ RemoteSession của TA-LiveSub.
- RemoteTranslator: thay bộ dịch. BatchTranslator vẫn tự soạn lời dặn (lô 10 câu, giới hạn số chữ cho vừa khe,
  PROMPT_VERSION giữ nguyên) → gửi nguyên văn cho server chạy model dịch của nó (việc "chat").
- RemoteSynth: thay bộ giọng. Server tạo giọng Piper / VieNeu và gửi PCM về; app ghép thành VoiceClip rồi tự co
  giãn, hạ tiếng video và phát đúng lúc như giọng trên máy. Chạy nhiều câu cùng lúc bằng số luồng giọng server có.
"""
import queue
import re
import threading
import time

from . import remote
from .audio import VoiceClip
from .models import LOCAL_MODELS, VERSION
from .translator import Cancelled, TranslatorError, _Streaming, clean, trim_repetition
from .voices import Voice

RECONNECT_S = 3.0      # mất kết nối: thử nối lại mỗi chừng này giây
INFO_EVERY_S = 10.0    # hỏi lại thông tin server mỗi chừng này giây
WAIT_LINK_S = 15.0     # đang dịch mà mất kết nối: chờ nối lại chừng này giây rồi mới báo lỗi lô đó
CHAT_EXTRA_S = 45.0    # chờ thêm ngoài max_seconds: hàng đợi trên server, lần đầu server nạp model
SYNTH_STALL_S = 45.0   # server im lặng quá chừng này giây giữa một câu → bỏ câu đó (controller tự làm lại)
SYNTH_THREADS = 4      # số câu gửi đi cùng lúc tối đa (controller giới hạn tiếp bằng số luồng giọng của server)
SERVER_ENGINES = ("piper", "vieneu")


class RemoteLink:
    """Kết nối tới TA-LiveSub Server. on_state(state, info) được gọi từ luồng nền:
    state = "connecting" | "connected" | "disconnected"; info = welcome của server hoặc lý do lỗi."""

    def __init__(self, on_state=None):
        self.host = ""
        self.client: remote.RemoteClient | None = None
        self.welcome: dict = {}
        self.ping_ms: float | None = None
        self.error = ""
        self.on_state = on_state or (lambda state, info: None)
        self._want = False
        self._lock = threading.Lock()
        self._connecting = threading.Lock()   # luồng tự nối lại và luồng dịch không mở hai kết nối cùng lúc
        self._wake = threading.Event()
        self._up = threading.Event()          # đang kết nối (để luồng dịch chờ nối lại)
        threading.Thread(target=self._loop, daemon=True).start()

    # ------------------------------------------------------------------ trạng thái
    @property
    def connected(self) -> bool:
        c = self.client
        return bool(c and c.connected)

    @property
    def wanted(self) -> bool:
        return self._want

    @property
    def supports_chat(self) -> bool:
        return "chat" in (self.welcome.get("features") or [])

    @property
    def server_version(self) -> str:
        return str(self.welcome.get("version") or "")

    def translator_info(self) -> dict:
        return self.welcome.get("translator") or {}

    def engines(self) -> dict:
        return self.welcome.get("engines") or {}

    def cache_key(self) -> str:
        """Khoá cache bản dịch theo model server đang dùng. Server dùng đúng file Gemma 3 4B như app → dùng chung
        cache với chế độ "Trên máy" (cùng model, cùng lời dặn → cùng bản dịch)."""
        t = self.translator_info()
        model = (t.get("model") or "").strip()
        for m in LOCAL_MODELS.values():
            if model and model.lower() == m["file"].rsplit(".", 1)[0].lower():
                return m["cache_key"]
        slug = re.sub(r"[^a-z0-9._-]+", "-", (model or t.get("kind") or "server").lower()).strip("-")
        return f"srv-{slug or 'server'}"

    def signature(self) -> str:
        """Đổi khi những thứ ảnh hưởng tới dịch / giọng đổi (để controller chỉ áp dụng lại lúc cần)."""
        w = self.welcome
        voices = {k: (e.get("available"), e.get("workers"), len(e.get("voices") or []))
                  for k, e in self.engines().items()}
        return f"{self.connected}|{self.cache_key() if w else ''}|{self.supports_chat}|{voices}"

    # ------------------------------------------------------------------ kết nối
    def use(self, host: str | None):
        """Bật chế độ máy ngoài với địa chỉ host (None/"" = tắt, ngắt kết nối)."""
        host = (host or "").strip()
        with self._lock:
            changed = host != self.host
            self.host, self._want = host, bool(host)
            if changed or not host:
                self._drop()
        self._wake.set()

    def connect_now(self, timeout: float = 4) -> dict:
        """Nối ngay (chặn luồng gọi). Lỗi → remote.RemoteError có lời giải thích."""
        with self._connecting:
            return self._connect(timeout)

    def wait_connected(self, timeout: float) -> bool:
        return self.connected or (self._up.wait(timeout) and self.connected)

    def _connect(self, timeout: float) -> dict:
        with self._lock:
            if self.connected:
                return self.welcome
            host = self.host
        if not host:
            raise remote.RemoteError("Chưa nhập địa chỉ máy ngoài")
        self.on_state("connecting", {})
        c = remote.RemoteClient(host, app="TA-LiveDub", version=VERSION)
        try:
            w = c.connect(timeout)
        except remote.RemoteError as e:
            self.error = str(e)
            self.on_state("disconnected", {"reason": self.error})
            raise
        c.on_disconnect = lambda reason, c=c: self._lost(c, reason)
        with self._lock:
            if self.host != host:   # người dùng vừa đổi địa chỉ trong lúc đang nối
                c.close()
                raise remote.RemoteError("Đã đổi địa chỉ máy ngoài")
            self._drop()
            self.client, self.welcome, self.error = c, w, ""
        self.ping_ms = c.ping()
        self._up.set()
        self.on_state("connected", w)
        return w

    def _drop(self):
        c, self.client = self.client, None
        self._up.clear()
        if c:
            c.close()

    def _lost(self, c, reason):
        with self._lock:
            if self.client is not c:
                return
            self.client = None
            self._up.clear()
        self.error = "Mất kết nối máy ngoài"
        self.on_state("disconnected", {"reason": self.error})
        self._wake.set()

    def _loop(self):
        last_info = 0.0
        while True:
            self._wake.wait(RECONNECT_S)
            self._wake.clear()
            if not self._want:
                continue
            if not self.connected:
                try:
                    self.connect_now(3)
                    last_info = time.monotonic()
                except remote.RemoteError:
                    pass
                continue
            c = self.client
            ms = c.ping(3) if c else None
            if ms is None and c is not None and self.connected:
                c.close()   # không trả lời ping → coi như mất, vòng sau nối lại
                self._lost(c, "không phản hồi")
                continue
            self.ping_ms = ms
            if time.monotonic() - last_info >= INFO_EVERY_S:
                last_info = time.monotonic()
                info = remote.probe(self.host, timeout=2)   # thông tin mới nhất (bộ dịch vừa đổi, đang nạp model…)
                if info:
                    self.welcome = info
            self.on_state("connected", self.welcome)

    def submit(self, job: dict, handlers: remote.JobHandlers) -> int:
        c = self.client
        if not c:
            raise remote.RemoteError("Chưa kết nối máy ngoài")
        return c.submit(job, handlers)

    def cancel(self, jid: int):
        c = self.client
        if c:
            c.cancel(jid)

    def close(self):
        self.use("")


# ======================================================================= dịch

class _TextReply(remote.JobHandlers):
    def __init__(self):
        self.text = ""
        self.err = ""      # không đặt tên "error": sẽ che mất hàm error() mà RemoteClient gọi
        self.ev = threading.Event()

    def final(self, result: str, info: dict):
        self.text = result

    def error(self, message: str):
        self.err = message

    def done(self):
        self.ev.set()


class RemoteTranslator(_Streaming):
    """Bộ dịch chạy trên máy ngoài. Cùng giao diện với OpenAICompatibleTranslator: complete() và translate()
    (translate có sẵn trong _Streaming, gọi complete với lời dặn dịch một câu)."""

    def __init__(self, link: RemoteLink):
        self.link = link

    def complete(self, system, user, max_tokens, max_seconds, cancel=None, timeout=60) -> str:
        link = self.link
        if not link.connected and not link.wait_connected(WAIT_LINK_S):
            raise TranslatorError("Mất kết nối máy ngoài (TA-LiveSub Server)", net="refused")
        if not link.supports_chat:
            raise TranslatorError(f"TA-LiveSub Server trên máy ngoài là bản {link.server_version or 'cũ'}: "
                                  "cần bản 1.2 trở lên để TA-LiveDub dịch được")
        box = _TextReply()
        try:
            jid = link.submit(remote.chat_job(system, user, max_tokens, max_seconds), box)
        except remote.RemoteError as e:
            raise TranslatorError(str(e), net="refused") from None
        deadline = time.monotonic() + max_seconds + CHAT_EXTRA_S
        while not box.ev.wait(0.2):
            if cancel is not None and cancel.is_set():
                link.cancel(jid)
                raise Cancelled
            if time.monotonic() > deadline:
                link.cancel(jid)
                raise TranslatorError("Máy ngoài trả lời chậm quá", net="timeout")
        if cancel is not None and cancel.is_set():
            raise Cancelled
        if box.err:
            raise TranslatorError(f"Máy ngoài: {box.err}")
        result = trim_repetition(clean(box.text))[0]
        if not result:
            raise TranslatorError("Model trên máy ngoài không trả về nội dung")
        return result


# ======================================================================= giọng đọc

class _AudioReply(remote.JobHandlers):
    def __init__(self):
        self.sr = 0
        self.pcm = bytearray()
        self.err = ""
        self.cancelled = False
        self.last_io = time.monotonic()
        self.ev = threading.Event()

    def audio_start(self, sample_rate: int):
        self.sr = sample_rate
        self.last_io = time.monotonic()

    def audio(self, pcm: bytes):
        self.pcm += pcm
        self.last_io = time.monotonic()

    def error(self, message: str):
        self.err = message

    def done(self):
        self.ev.set()


class RemoteSynth:
    """Giọng do máy ngoài tạo. Cùng giao diện với bộ giọng trên máy (voices._SynthBase):
    synthesize(text, done) → done(VoiceClip | None) gọi trên luồng nền; voice_key; available; restart; warm_up."""

    def __init__(self, link: RemoteLink):
        self.link = link
        self.engine = "vieneu"
        self.wanted_voice = ""
        self._q: queue.Queue = queue.Queue()
        self._active: dict[int, _AudioReply] = {}
        self._lock = threading.Lock()
        for _ in range(SYNTH_THREADS):
            threading.Thread(target=self._loop, daemon=True).start()

    def configure(self, engine: str, voice: str):
        self.engine = engine if engine in SERVER_ENGINES else "vieneu"
        self.wanted_voice = voice or ""

    # ------------------------------------------------------------------ thông tin
    def engine_info(self, engine: str | None = None) -> dict:
        return self.link.engines().get(engine or self.engine) or {}

    @property
    def voices(self) -> list[Voice]:
        return [Voice(v.get("id", ""), v.get("name", v.get("id", "")), v.get("detail", ""), bool(v.get("male")))
                for v in self.engine_info().get("voices") or []]

    @property
    def voice_id(self) -> str:
        ids = [v.id for v in self.voices]
        return self.wanted_voice if self.wanted_voice in ids else (ids[0] if ids else "")

    @property
    def available(self) -> bool:
        return self.link.connected and bool(self.engine_info().get("available")) and bool(self.voices)

    @property
    def parallel(self) -> int:
        """Số câu nên tạo cùng lúc = số luồng giọng của server (server 2 luồng VieNeu → câu sau làm song song)."""
        return max(1, min(SYNTH_THREADS, int(self.engine_info().get("workers") or 1)))

    @property
    def voice_key(self) -> str:
        return f"srv-{self.engine}-{self.voice_id}"

    # ------------------------------------------------------------------ tạo giọng
    def synthesize(self, text: str, done):
        self._q.put((text, self.engine, self.voice_id, done))

    def _loop(self):
        while True:
            text, engine, voice, done = self._q.get()
            try:
                clip = self._make(text, engine, voice)
            except Exception:   # noqa: BLE001
                clip = None
            try:
                done(clip)
            except Exception:   # noqa: BLE001
                pass

    def _make(self, text: str, engine: str, voice: str) -> VoiceClip | None:
        if not text or not self.link.connected:
            return None
        box = _AudioReply()
        try:
            jid = self.link.submit(remote.speak_job(text, engine=engine, voice=voice or None), box)
        except remote.RemoteError:
            return None
        with self._lock:
            self._active[jid] = box
        try:
            while not box.ev.wait(0.25):
                if box.cancelled or time.monotonic() - box.last_io > SYNTH_STALL_S:
                    self.link.cancel(jid)
                    return None
        finally:
            with self._lock:
                self._active.pop(jid, None)
        if box.cancelled or box.err or not box.sr or not box.pcm:
            return None
        return VoiceClip.from_int16(bytes(box.pcm), box.sr)

    def restart(self):
        """Bỏ các câu đang chờ server (controller tự gửi lại)."""
        with self._lock:
            for box in self._active.values():
                box.cancelled = True

    def warm_up(self):
        pass   # server tự nạp sẵn giọng khi bật

    def close(self):
        self.restart()
