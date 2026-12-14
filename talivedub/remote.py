"""Kết nối tới TA-LiveSub Server ("Máy ngoài", bản 3.0): máy khác trong mạng nhà chạy model dịch và giọng đọc.

TA-LiveDub nói cùng giao thức với app TA-LiveSub (file talivesub/remote.py của TA-LiveSub, chép sang và bỏ phần
riêng của TA-LiveSub). Một kết nối TCP luôn mở, chia thành các khung: [loại u8][mã việc u32][độ dài u32][dữ liệu].
Việc TA-LiveDub dùng:
  "chat"  (server 1.2 trở lên): gửi nguyên lời dặn dịch theo lô → server chạy model dịch, trả chữ model viết.
  "speak": server tạo giọng Piper / VieNeu → trả âm thanh từng đoạn (PCM int16 mono) → app ghép thành một câu.
Chỉ dùng thư viện chuẩn.
"""
import json
import socket
import struct
import threading
import time

PORT = 8765
PROTOCOL = 1
MAX_FRAME = 64_000_000

HEADER = struct.Struct("<BII")

# app → server
HELLO, JOB, CANCEL, PING = 1, 2, 3, 4
# server → app
WELCOME, PONG, TEXT_PARTIAL, TEXT_FINAL, SKIP, AUDIO_START, AUDIO_CHUNK, AUDIO_END, ERROR, DONE = range(20, 30)


class RemoteError(Exception):
    pass


def send_frame(sock: socket.socket, lock: threading.Lock, kind: int, job: int, payload: bytes = b"") -> None:
    with lock:
        sock.sendall(HEADER.pack(kind, job, len(payload)) + payload)


def send_json(sock, lock, kind: int, job: int, obj) -> None:
    send_frame(sock, lock, kind, job, json.dumps(obj, ensure_ascii=False).encode("utf-8"))


def recv_exact(sock: socket.socket, n: int) -> bytes:
    buf = bytearray()
    while len(buf) < n:
        part = sock.recv(min(n - len(buf), 1 << 20))
        if not part:
            raise ConnectionError("mất kết nối")
        buf += part
    return bytes(buf)


def recv_frame(sock: socket.socket) -> tuple[int, int, bytes]:
    kind, job, n = HEADER.unpack(recv_exact(sock, HEADER.size))
    if n > MAX_FRAME:
        raise ConnectionError("khung dữ liệu lỗi")
    return kind, job, recv_exact(sock, n) if n else b""


class JobHandlers:
    """Các hàm gọi lại cho một việc; chạy trên luồng đọc của kết nối (giao diện tự chuyển về luồng chính)."""
    def partial(self, text: str): ...
    def final(self, result: str, info: dict): ...
    def skip(self, reason: str): ...
    def audio_start(self, sample_rate: int): ...
    def audio(self, pcm: bytes): ...
    def audio_end(self, info: dict): ...
    def error(self, message: str): ...
    def done(self): ...


class RemoteClient:
    def __init__(self, host: str, port: int | None = None, app: str = "TA-LiveDub", version: str = ""):
        self.host, self.port = host, port or PORT
        self.app, self.version = app, version
        self.welcome: dict = {}
        self.on_disconnect = None          # hàm(lý do) khi mất kết nối
        self._sock: socket.socket | None = None
        self._send_lock = threading.Lock()
        self._jobs: dict[int, JobHandlers] = {}
        self._jobs_lock = threading.Lock()
        self._next = 1
        self._pong = threading.Event()
        self._closed = False

    @property
    def connected(self) -> bool:
        return self._sock is not None

    def connect(self, timeout: float = 4) -> dict:
        try:
            s = socket.create_connection((self.host, self.port), timeout=timeout)
        except OSError as e:
            raise RemoteError(f"Không kết nối được {self.host}:{self.port} ({e.strerror or e})") from None
        s.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
        s.setsockopt(socket.SOL_SOCKET, socket.SO_KEEPALIVE, 1)
        try:
            send_json(s, self._send_lock, HELLO, 0, {"app": self.app, "version": self.version, "protocol": PROTOCOL})
            kind, _, payload = recv_frame(s)
        except (OSError, ConnectionError) as e:
            s.close()
            raise RemoteError(f"Máy {self.host} không trả lời đúng ({e})") from None
        if kind != WELCOME:
            s.close()
            raise RemoteError(f"Máy {self.host} không phải TA-LiveSub Server")
        self.welcome = json.loads(payload)
        s.settimeout(None)
        self._sock, self._closed = s, False
        threading.Thread(target=self._reader, args=(s,), daemon=True).start()
        return self.welcome

    def submit(self, job: dict, handlers: JobHandlers) -> int:
        if not self._sock:
            raise RemoteError("Chưa kết nối máy ngoài")
        with self._jobs_lock:
            jid = self._next
            self._next += 1
            self._jobs[jid] = handlers
        try:
            send_json(self._sock, self._send_lock, JOB, jid, job)
        except OSError as e:
            with self._jobs_lock:
                self._jobs.pop(jid, None)
            raise RemoteError(f"Mất kết nối máy ngoài ({e})") from None
        return jid

    def cancel(self, jid: int) -> None:
        if self._sock:
            try:
                send_frame(self._sock, self._send_lock, CANCEL, jid)
            except OSError:
                pass

    def ping(self, timeout: float = 2) -> float | None:
        """Thời gian đi-về (ms) hoặc None nếu không trả lời."""
        if not self._sock:
            return None
        self._pong.clear()
        t0 = time.perf_counter()
        try:
            send_frame(self._sock, self._send_lock, PING, 0)
        except OSError:
            return None
        return (time.perf_counter() - t0) * 1000 if self._pong.wait(timeout) else None

    def close(self) -> None:
        self._closed = True
        s, self._sock = self._sock, None
        if s:
            try:
                s.shutdown(socket.SHUT_RDWR)
            except OSError:
                pass
            s.close()

    def _reader(self, s: socket.socket):
        reason = ""
        try:
            while True:
                kind, jid, payload = recv_frame(s)
                if kind == PONG:
                    self._pong.set()
                    continue
                with self._jobs_lock:
                    h = self._jobs.get(jid)
                if h is None:
                    continue
                try:
                    self._dispatch(h, kind, payload)
                except Exception:   # noqa: BLE001 — lỗi ở hàm gọi lại không được làm đứt kết nối
                    pass
                if kind == DONE:
                    with self._jobs_lock:
                        self._jobs.pop(jid, None)
        except (OSError, ConnectionError, struct.error, ValueError) as e:
            reason = str(e) or "mất kết nối"
        if self._sock is s:
            self._sock = None
        with self._jobs_lock:
            pending, self._jobs = list(self._jobs.values()), {}
        for h in pending:
            try:
                h.error("Mất kết nối máy ngoài")
                h.done()
            except Exception:   # noqa: BLE001
                pass
        if not self._closed and self.on_disconnect:
            self.on_disconnect(reason)

    @staticmethod
    def _dispatch(h: JobHandlers, kind: int, payload: bytes):
        if kind == TEXT_PARTIAL:
            h.partial(payload.decode("utf-8", "replace"))
        elif kind == TEXT_FINAL:
            info = json.loads(payload)
            h.final(info.get("result", ""), info)
        elif kind == SKIP:
            h.skip(json.loads(payload).get("reason", ""))
        elif kind == AUDIO_START:
            h.audio_start(struct.unpack("<I", payload[:4])[0])
        elif kind == AUDIO_CHUNK:
            h.audio(payload)
        elif kind == AUDIO_END:
            h.audio_end(json.loads(payload) if payload else {})
        elif kind == ERROR:
            h.error(payload.decode("utf-8", "replace"))
        elif kind == DONE:
            h.done()


def chat_job(system: str, user: str, max_tokens: int, max_seconds: float) -> dict:
    """Lời dặn tự soạn (BatchTranslator) → server chỉ chạy model dịch đang dùng."""
    return {"kind": "chat", "system": system, "user": user, "max_tokens": int(max_tokens),
            "max_seconds": float(max_seconds)}


def speak_job(text: str, *, engine: str = "vieneu", voice: str | None = None, speed: float = 1.0) -> dict:
    """Chỉ đọc. TA-LiveDub tự lọc từ và tự co giãn tốc độ → filter None, speed 1."""
    return {"kind": "speak", "text": text, "filter": None, "engine": engine, "voice": voice, "speed": speed}


def probe(host: str, port: int | None = None, timeout: float = 0.6) -> dict | None:
    """Hỏi nhanh một máy có phải TA-LiveSub Server không (dùng khi dò mạng)."""
    c = RemoteClient(host, port, app="probe")
    try:
        return c.connect(timeout)
    except RemoteError:
        return None
    finally:
        c.close()


def scan(port: int | None = None) -> list[tuple[str, dict]]:
    """Dò TA-LiveSub Server trong mạng nhà (cùng dải /24 với máy này), giống nút "Tìm" của LM Studio."""
    from concurrent.futures import ThreadPoolExecutor
    from .remote_lm import local_ipv4
    ips: list[str] = []
    for own in local_ipv4():
        prefix = own.rsplit(".", 1)[0]
        ips += [f"{prefix}.{i}" for i in range(1, 255)]
    ips = list(dict.fromkeys(["127.0.0.1", *ips]))
    with ThreadPoolExecutor(64) as pool:
        found = [(ip, w) for ip, w in zip(ips, pool.map(lambda ip: probe(ip, port), ips)) if w]
    return found
