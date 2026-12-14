"""Giọng đọc đã tổng hợp (VoiceClip) và bộ phát (ClipPlayer) — port từ ClipPlayer.swift.

Bản Mac đổi tốc độ đọc bằng AVAudioUnitTimePitch (giữ cao độ). Ở đây dùng WSOLA viết bằng numpy:
ghép các khung 30 ms, mỗi khung dịch ±10 ms cho khớp sóng với khung trước → đọc nhanh/chậm mà không "giọng chuột".
"""
import threading

import numpy as np

SR = 48_000   # mọi câu đổi về 48 kHz để bộ phát không phải mở lại luồng khi đổi giọng


# ======================================================================= đổi tốc độ giữ cao độ

def time_stretch(x: np.ndarray, rate: float, sr: int = SR) -> np.ndarray:
    """rate > 1: đọc nhanh hơn (ngắn lại), giữ cao độ."""
    if abs(rate - 1) < 0.02 or len(x) < sr // 10:
        return x
    win = int(sr * 0.030)
    hop_out = win // 2
    hop_in = hop_out * rate
    tol = int(sr * 0.010)
    dec = 4   # tìm chỗ khớp trên tín hiệu thưa 4 lần cho nhanh, rồi tinh chỉnh ±dec mẫu
    window = np.hanning(win).astype(np.float32)
    n = len(x)
    frames = int((n - win - tol - hop_out) / hop_in)
    if frames < 2:
        return x
    out = np.zeros(frames * hop_out + win, dtype=np.float32)
    norm = np.zeros_like(out)
    xd = x[::dec]
    start = 0
    for k in range(frames):
        frame = x[start:start + win]
        if len(frame) < win:
            break
        o = k * hop_out
        out[o:o + win] += frame * window
        norm[o:o + win] += window
        nat = start + hop_out                       # nối tự nhiên của khung vừa đặt
        target = int((k + 1) * hop_in)              # chỗ khung sau "nên" lấy theo tốc độ
        lo, hi = max(0, target - tol), min(n - win, target + tol)
        if hi <= lo or nat + win > n:
            start = min(max(0, target), n - win)
            continue
        ref = xd[nat // dec:(nat + win) // dec]
        seg = xd[lo // dec:(hi + win) // dec]
        if len(seg) < len(ref) or len(ref) == 0:
            start = target
            continue
        best = lo + int(np.argmax(np.correlate(seg, ref, mode="valid"))) * dec
        a, b = max(0, best - dec), min(n - win, best + dec)   # tinh chỉnh ở độ phân giải đầy đủ
        if b > a:
            full = x[nat:nat + win]
            scores = [float(np.dot(x[p:p + win], full)) for p in range(a, b + 1)]
            best = a + int(np.argmax(scores))
        start = best
    return (out / np.maximum(norm, 1e-3)).astype(np.float32)


def resample(x: np.ndarray, sr_from: int, sr_to: int = SR) -> np.ndarray:
    if sr_from == sr_to or len(x) == 0:
        return x.astype(np.float32)
    n = int(round(len(x) * sr_to / sr_from))
    t = np.linspace(0, len(x) - 1, n)
    return np.interp(t, np.arange(len(x)), x).astype(np.float32)


class VoiceClip:
    """Giọng một câu: mono float32 48 kHz. Bản đọc nhanh/chậm được làm sẵn và nhớ lại theo tốc độ."""

    def __init__(self, samples: np.ndarray):
        self.samples = samples.astype(np.float32)
        self._stretched: dict[int, np.ndarray] = {}
        self._lock = threading.Lock()

    @classmethod
    def from_int16(cls, pcm: bytes, sr: int) -> "VoiceClip | None":
        if len(pcm) < 2:
            return None
        x = np.frombuffer(pcm[: len(pcm) // 2 * 2], dtype="<i2").astype(np.float32) / 32768
        return cls(resample(x, sr)).trimmed()

    @property
    def duration(self) -> float:
        return len(self.samples) / SR

    def trimmed(self, threshold: float = 0.015) -> "VoiceClip":
        """Cắt khoảng lặng đầu/cuối (giữ đệm 20 ms), vào/ra nhỏ dần 10/40 ms để không "tách"."""
        x = self.samples
        idx = np.flatnonzero(np.abs(x) > threshold)
        if len(idx) == 0:
            return self
        pad = int(0.02 * SR)
        out = x[max(0, idx[0] - pad):min(len(x), idx[-1] + pad)].copy()
        fin, fout = min(len(out) // 4, int(0.010 * SR)), min(len(out) // 4, int(0.040 * SR))
        if fin:
            out[:fin] *= np.linspace(0, 1, fin, endpoint=False, dtype=np.float32)
        if fout:
            out[-fout:] *= np.linspace(1, 0, fout, endpoint=False, dtype=np.float32)
        return VoiceClip(out)

    def at_rate(self, rate: float) -> np.ndarray:
        key = int(round(rate * 50))   # bước 0,02
        with self._lock:
            if key == 50:
                return self.samples
            if key not in self._stretched:
                self._stretched[key] = time_stretch(self.samples, key / 50)
            return self._stretched[key]


# ======================================================================= bộ phát

class ClipPlayer:
    """Phát từng câu qua một luồng âm thanh mở sẵn (độ trễ thấp). `post(fn)` chuyển lời gọi về luồng giao diện."""

    def __init__(self, post=lambda fn: fn()):
        self.post = post
        self._lock = threading.Lock()
        self._stream = None
        self._device_name = None
        self._buf: np.ndarray | None = None
        self._pos = 0
        self._gain = 1.0
        self._fade_left = 0      # số mẫu còn lại của đoạn nhỏ dần (0 = không nhỏ dần)
        self._fade_total = 0
        self._on_done = None
        self._token = 0
        self.output_latency = 0.05

    # ---------------------------------------------------------------- luồng âm thanh
    def warm_up(self):
        try:
            self._ensure_stream()
        except Exception:   # noqa: BLE001
            pass

    def _ensure_stream(self):
        import sounddevice as sd
        if self._stream is not None and self._stream.active:
            return
        self._close_stream()
        self._stream = sd.OutputStream(samplerate=SR, channels=1, dtype="float32", latency="low",
                                       callback=self._callback)
        self._stream.start()
        self.output_latency = float(self._stream.latency or 0.05)
        try:
            self._device_name = sd.query_devices(kind="output")["name"]
        except Exception:   # noqa: BLE001
            self._device_name = None

    def _close_stream(self):
        s, self._stream = self._stream, None
        if s is not None:
            try:
                s.abort()
                s.close()
            except Exception:   # noqa: BLE001
                pass

    def check_device(self):
        """Gọi định kỳ khi không đọc: đổi loa ↔ tai nghe thì mở lại luồng theo thiết bị mặc định mới."""
        if self.is_playing:
            return
        try:
            import sounddevice as sd
            name = sd.query_devices(kind="output")["name"]
        except Exception:   # noqa: BLE001
            return
        if self._stream is None or name != self._device_name:
            try:
                sd._terminate()   # PortAudio chỉ thấy thiết bị mới sau khi khởi tạo lại
                sd._initialize()
            except Exception:   # noqa: BLE001
                pass
            self._close_stream()
            self.warm_up()

    def _callback(self, outdata, frames, _time, _status):
        done = None
        with self._lock:
            buf = self._buf
            if buf is None:
                outdata.fill(0)
                return
            n = min(frames, len(buf) - self._pos)
            chunk = buf[self._pos:self._pos + n] * self._gain
            if self._fade_total:
                k = min(n, self._fade_left)
                ramp = (self._fade_left - np.arange(n, dtype=np.float32)) / self._fade_total
                chunk = chunk * np.clip(ramp, 0, 1)
                self._fade_left -= k
                if self._fade_left <= 0:
                    n = k
                    chunk = chunk[:k]
            outdata[:n, 0] = np.clip(chunk, -1, 1)
            outdata[n:, 0] = 0
            self._pos += n
            if self._pos >= len(buf) or (self._fade_total and self._fade_left <= 0):
                self._buf = None
                done, self._on_done = self._on_done, None
        if done:
            self.post(done)

    # ---------------------------------------------------------------- điều khiển (luồng giao diện)
    @property
    def is_playing(self) -> bool:
        return self._buf is not None

    @property
    def fading(self) -> bool:
        return self._buf is not None and self._fade_total > 0

    @property
    def remaining(self) -> float:
        b = self._buf
        return (len(b) - self._pos) / SR if b is not None else 0.0

    def set_volume(self, v: float):
        self._gain = float(v)

    def play(self, clip: VoiceClip, rate: float, volume: float, on_done=None):
        try:
            self._ensure_stream()
        except Exception:   # noqa: BLE001
            if on_done:
                self.post(on_done)
            return
        data = clip.at_rate(rate)
        with self._lock:
            old, self._on_done = self._on_done, on_done
            self._buf, self._pos = data, 0
            self._gain = float(volume)
            self._fade_left = self._fade_total = 0
        if old:
            self.post(old)

    def stop(self, fade: float = 0.0):
        with self._lock:
            if self._buf is None:
                return
            if fade > 0:
                self._fade_total = self._fade_left = max(1, int(fade * SR))
                return
            self._buf = None
            done, self._on_done = self._on_done, None
        if done:
            self.post(done)
