"""Tổng hợp giọng trước (chưa phát): Piper, VieNeu (máy chủ Python ở nền, giao thức giống bản Mac) và giọng Windows.

Port từ NeuralBackend.swift (phần synthesize) và tts.py của TA-LiveSub bản Windows.
Giao thức máy chủ giọng (resources/tts/*_server.py): khởi động xong ghi u32 1; mỗi dòng stdin một JSON
{"text", ...giọng} → u32 sample rate, rồi các khối [u32 N][PCM int16 mono], kết thúc bằng u32 0.
"""
import json
import os
import queue
import struct
import subprocess
import sys
import threading
import time
from dataclasses import dataclass, field
from pathlib import Path

from .audio import SR, VoiceClip
from .servers import NO_WINDOW

IS_WINDOWS = sys.platform == "win32"


@dataclass
class Voice:
    id: str
    name: str
    detail: str
    male: bool
    request: dict = field(default_factory=dict)


_PIPER = [
    ("csa2", "Quang Huy", "Nam · Bắc · nhẹ nhàng", True, "vi_VN-csa-v3-medium.onnx", 2),
    ("vais1000", "Mai", "Nữ · Bắc · rõ ràng", False, "vi_VN-vais1000-medium.onnx", None),
    ("csa0", "Ngọc Lan", "Nữ · Bắc · tự nhiên", False, "vi_VN-csa-v3-medium.onnx", 0),
    ("csa1", "Minh Anh", "Nữ · Bắc · trang trọng", False, "vi_VN-csa-v3-medium.onnx", 1),
    ("csa3", "Thu Hà", "Nữ · Bắc · thân thiện", False, "vi_VN-csa-v3-medium.onnx", 3),
    ("csa4", "Yến Nhi", "Nữ · Nam · tươi vui", False, "vi_VN-csa-v3-medium.onnx", 4),
]


def piper_voices(data: Path) -> list[Voice]:
    out = []
    for vid, name, detail, male, f, spk in _PIPER:
        model = data / "models" / "piper" / f
        if model.exists():
            req = {"model": str(model)}
            if spk is not None:
                req["speaker_id"] = spk
            out.append(Voice(vid, name, detail, male, req))
    return out


_VIENEU = [
    ("Adam bựa", True, "Bắc · tự nhiên"), ("Thiện Minh", True, "Bắc · kể chuyện"),
    ("Hải Đăng", True, "Bắc · tự nhiên"), ("Thiền Tâm Đức", True, "Bắc · kể chuyện"),
    ("Quang Sơn", True, "Trung · tự nhiên"), ("Minh Đức", True, "Bắc · tin tức"),
    ("Phạm Tuyên", True, "Bắc · tự nhiên"), ("Thái Sơn", True, "Nam · kể chuyện"),
    ("Xuân Vĩnh", True, "Bắc · tự nhiên"), ("Thanh Bình", True, "Bắc · kể chuyện"),
    ("Minh Triết", True, "Nam · tin tức"), ("Đức Trí", True, "Nam · đọc truyện"),
    ("Adam", True, "Nam · tự nhiên"), ("Quốc Tuấn", True, "Bắc · tự nhiên"),
    ("Trúc Ly", False, "Bắc · tự nhiên"), ("Mai Anh", False, "Bắc · tin tức"),
    ("Thùy Dung", False, "Nam · tin tức"), ("Ngọc Huyền", False, "Bắc · tự nhiên"),
    ("Ngọc Trân", False, "Trung · tự nhiên"), ("Ngọc Linh", False, "Bắc · kể chuyện"),
    ("Đoan Trang", False, "Bắc · tự nhiên"), ("Thục Đoan", False, "Nam · kể chuyện"),
    ("Mỹ Duyên", False, "Nam · đọc truyện"), ("Quỳnh Anh", False, "Bắc · đọc truyện"),
    ("Kim Thanh", False, "Nam · đọc truyện"),
]
VIENEU_VOICES = [Voice(n, n, f"{'Nam' if m else 'Nữ'} · {d}", m, {"voice": n}) for n, m, d in _VIENEU]


def _venv_python(data: Path, venv: str) -> Path:
    return data / "tts" / venv / ("Scripts/python.exe" if IS_WINDOWS else "bin/python")


def voice_root(kind: str, roots: list[Path]) -> Path | None:
    """Thư mục dữ liệu có bộ đọc này (của LiveDub trước, rồi của TA-LiveSub)."""
    venv = "venv" if kind == "piper" else "vieneu-venv"
    for r in roots:
        if not (_venv_python(r, venv).exists() and (r / "tts" / f"{kind}_server.py").exists()):
            continue
        if kind == "vieneu" and not (r / "models" / "hf" / "hub").exists():
            continue
        # tokenizers 1.x (cài sau 16/12/2026) làm VieNeu lỗi: coi như chưa cài để người dùng bấm cài lại (lần cài
        # lại khoá tokenizers về 0.x, xem VIENEU_PINS trong setup_manager.py).
        if kind == "vieneu" and any((r / "tts" / venv).glob("**/site-packages/tokenizers-1.*.dist-info")):
            continue
        if kind == "piper" and not piper_voices(r):
            continue
        return r
    return None


class _SynthBase:
    """Hàng đợi tổng hợp chạy trên một luồng riêng; `synthesize(text, done)` gọi done(VoiceClip|None) trên luồng nền."""

    def __init__(self):
        self._q: queue.Queue = queue.Queue()
        threading.Thread(target=self._loop, daemon=True).start()

    @property
    def voice_key(self) -> str:
        raise NotImplementedError

    def synthesize(self, text: str, done):
        self._q.put((text, done))

    def _loop(self):
        while True:
            text, done = self._q.get()
            try:
                clip = self._make(text)
            except Exception:   # noqa: BLE001
                clip = None
            try:
                done(clip)
            except Exception:   # noqa: BLE001
                pass

    def _make(self, text: str) -> VoiceClip | None:
        raise NotImplementedError

    def restart(self):
        pass

    def warm_up(self):
        pass

    def close(self):
        pass


class NeuralSynth(_SynthBase):
    """Piper (nhanh) hoặc VieNeu (tự nhiên nhất): script Python chạy nền, model nạp một lần."""

    TIMEOUT = 30   # máy chủ im lặng quá chừng này giây giữa câu → coi như treo

    def __init__(self, kind: str, roots: list[Path]):
        self.kind = kind
        self.data = voice_root(kind, roots)
        self.voices = (piper_voices(self.data) if kind == "piper" else VIENEU_VOICES) if self.data else []
        self.voice: Voice | None = self.voices[0] if self.voices else None
        self.proc: subprocess.Popen | None = None
        self._last_io = time.monotonic()
        self._busy = False
        super().__init__()
        threading.Thread(target=self._watchdog, daemon=True).start()

    @property
    def available(self) -> bool:
        return self.data is not None and bool(self.voices)

    @property
    def voice_key(self) -> str:
        return f"{self.kind}-{self.voice.id if self.voice else ''}"

    def set_voice(self, vid: str):
        self.voice = next((v for v in self.voices if v.id == vid), self.voices[0] if self.voices else None)

    def _ensure(self):
        if self.proc and self.proc.poll() is None:
            return
        venv = "venv" if self.kind == "piper" else "vieneu-venv"
        env = dict(os.environ, HF_HOME=str(self.data / "models" / "hf"), HF_HUB_OFFLINE="1",
                   HF_HUB_DISABLE_TELEMETRY="1", PYTHONNOUSERSITE="1", PYTHONIOENCODING="utf-8",
                   PYTHONDONTWRITEBYTECODE="1")
        self.proc = subprocess.Popen([str(_venv_python(self.data, venv)), str(self.data / "tts" / f"{self.kind}_server.py")],
                                     cwd=str(self.data), stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                                     stderr=subprocess.DEVNULL, env=env, creationflags=NO_WINDOW)
        self._last_io = time.monotonic()
        if self._u32() != 1:
            self.proc = None
            raise RuntimeError(f"Không khởi động được giọng {self.kind}")

    def _read(self, n: int) -> bytes:
        buf = b""
        while len(buf) < n:
            part = self.proc.stdout.read(n - len(buf))
            if not part:
                raise EOFError
            buf += part
            self._last_io = time.monotonic()
        return buf

    def _u32(self) -> int:
        return struct.unpack("<I", self._read(4))[0]

    def _make(self, text: str) -> VoiceClip | None:
        if not self.available:
            return None
        if not text:   # câu rỗng = chỉ bật sẵn máy chủ giọng (làm nóng), không tổng hợp
            try:
                self._ensure()
            except Exception:   # noqa: BLE001
                self.proc = None
            return None
        req = {"text": text, **(self.voice.request if self.voice else {})}   # tốc độ ×1: bộ phát tự co giãn
        try:
            self._ensure()   # lần đầu nạp model có thể lâu: chưa tính là "đang giữa câu"
            self._busy = True
            self.proc.stdin.write((json.dumps(req, ensure_ascii=False) + "\n").encode("utf-8"))
            self.proc.stdin.flush()
            self._last_io = time.monotonic()
            sr = self._u32()
            pcm = bytearray()
            while (n := self._u32()) > 0:
                pcm += self._read(n)
            return VoiceClip.from_int16(bytes(pcm), sr)
        except (EOFError, BrokenPipeError, OSError, ValueError, struct.error):
            self.proc = None
            return None
        finally:
            self._busy = False

    def _watchdog(self):
        # Lần đầu nạp model VieNeu có thể mất cả phút → chỉ coi là treo khi đang giữa câu mà im quá lâu.
        while True:
            time.sleep(2)
            p = self.proc
            if p and self._busy and p.poll() is None and time.monotonic() - self._last_io > self.TIMEOUT * 4:
                self.restart()

    def restart(self):
        p, self.proc = self.proc, None
        if p:
            try:
                p.kill()   # câu đang làm nhận EOF → trả None, câu sau tự khởi động lại
            except Exception:   # noqa: BLE001
                pass

    def warm_up(self):
        if self.available:
            self._q.put(("", lambda _c: None))   # _make("") không gửi câu rỗng: chỉ bật máy chủ

    def close(self):
        self.restart()


class WindowsSynth(_SynthBase):
    """Giọng có sẵn của Windows (SAPI) — tiếng Việt: "Microsoft An" (cài gói ngôn ngữ Tiếng Việt)."""

    def __init__(self):
        self.voice_name = ""
        super().__init__()

    available = IS_WINDOWS

    @property
    def voice_key(self) -> str:
        return f"windows-{self.voice_name}"

    # Giọng cài từ Settings → Time & language → Speech (vd. "Microsoft An" tiếng Việt) là giọng OneCore:
    # SAPI.SpVoice.GetVoices() không liệt kê, phải đọc thêm danh mục OneCore.
    _ONECORE = r"HKEY_LOCAL_MACHINE\SOFTWARE\Microsoft\Speech_OneCore\Voices"

    @classmethod
    def _tokens(cls, client) -> list:
        out, seen = [], set()
        try:
            groups = [list(client.Dispatch("SAPI.SpVoice").GetVoices())]
        except Exception:   # noqa: BLE001
            groups = []
        try:
            cat = client.Dispatch("SAPI.SpObjectTokenCategory")
            cat.SetId(cls._ONECORE, False)
            groups.append(list(cat.EnumerateTokens()))
        except Exception:   # noqa: BLE001
            pass
        for g in groups:
            for t in g:
                try:
                    d = t.GetDescription()
                except Exception:   # noqa: BLE001
                    continue
                key = d.replace(" Desktop", "")   # cùng một giọng có ở cả hai danh mục → giữ một
                if key not in seen:
                    seen.add(key)
                    out.append(t)
        return out

    @classmethod
    def voices(cls) -> list[str]:
        if not IS_WINDOWS:
            return []
        try:
            import pythoncom
            import win32com.client
            pythoncom.CoInitialize()
            return [t.GetDescription() for t in cls._tokens(win32com.client)]
        except Exception:   # noqa: BLE001
            return []

    def _make(self, text: str) -> VoiceClip | None:
        if not IS_WINDOWS:
            return None
        import pythoncom
        import win32com.client
        pythoncom.CoInitialize()
        v = win32com.client.Dispatch("SAPI.SpVoice")
        tokens = self._tokens(win32com.client)
        pick = next((t for t in tokens if self.voice_name and t.GetDescription() == self.voice_name), None)
        pick = pick or next((t for t in tokens if "vietnam" in t.GetDescription().lower()
                             or " an " in f" {t.GetDescription().lower()} "), None)
        if pick is not None:
            v.Voice = pick
        fmt = win32com.client.Dispatch("SAPI.SpAudioFormat")
        fmt.Type = 39   # SAFT48kHz16BitMono
        stream = win32com.client.Dispatch("SAPI.SpMemoryStream")
        stream.Format = fmt
        v.AudioOutputStream = stream
        v.Speak(text, 0)   # đồng bộ: ghi vào bộ nhớ, không phát
        return VoiceClip.from_int16(bytes(stream.GetData()), SR)
