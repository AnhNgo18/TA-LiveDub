"""Máy chủ HTTP + WebSocket nhỏ ở 127.0.0.1:38600 cho extension Chrome (port từ BridgeServer.swift).

Giao thức giống hệt bản Mac → dùng chung thư mục extension/:
- Ghép đôi: POST /v1/pair {extId} → app hỏi người dùng → trả token.
- Mọi yêu cầu khác cần header X-Dub-Token (WebSocket: ?token=) và Origin chrome-extension://<id đã ghép>.
- Extension → app: POST /v1/video, /v1/state, /v1/gone, /v1/settings; GET /v1/hello, /v1/debug; WS "state", "gone".
- App → extension (WS): duck, unduck, pause, play, seek, rate, status, progress.
Các sự kiện được báo về luồng giao diện qua tín hiệu Qt.
"""
import base64
import hashlib
import json
import secrets
import socket
import socketserver
import threading
import time
from urllib.parse import parse_qs, urlsplit

from PySide6.QtCore import QObject, Signal

from .models import BRIDGE_PORT
from .settings import Settings
from .textutil import clean

_WS_GUID = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"
_REASON = {200: "OK", 204: "No Content", 400: "Bad Request", 401: "Unauthorized", 403: "Forbidden",
           404: "Not Found", 409: "Conflict"}


def _num(v):
    return float(v) if isinstance(v, (int, float)) and not isinstance(v, bool) else None


def parse_video(j: dict) -> dict | None:
    vid = j.get("videoId")
    if not isinstance(vid, str) or not vid:
        return None
    cues = []
    for c in j.get("cues") or []:
        s, e, raw = _num(c.get("start")), _num(c.get("end")), c.get("text")
        if s is None or e is None or not isinstance(raw, str):
            continue
        t = clean(raw)   # bỏ ">>" đổi người nói, thẻ, entity; dòng chỉ có ký hiệu thì bỏ
        if t:
            cues.append((s, max(e, s + 0.05), t))
    return {"videoId": vid, "url": j.get("url") or "", "title": j.get("title") or vid,
            "durationSec": _num(j.get("durationSec")) or 0, "lang": j.get("lang") or "",
            "kind": j.get("kind") or "manual", "cues": cues}


def parse_state(j: dict) -> dict | None:
    vid, t = j.get("videoId"), _num(j.get("time"))
    if not isinstance(vid, str) or t is None:
        return None
    return {"videoId": vid, "time": t, "playing": bool(j.get("playing")),
            "rate": _num(j.get("rate")) or 1.0, "volume": _num(j.get("volume")) or 1.0}


class _WS:
    """Một kết nối WebSocket phía máy chủ (RFC 6455): nhận khung có mặt nạ, gửi khung chữ không mặt nạ."""

    def __init__(self, sock: socket.socket):
        self.sock = sock
        self.lock = threading.Lock()
        self.closed = False

    def send_text(self, s: str):
        self._frame(0x1, s.encode("utf-8"))

    def _frame(self, op: int, payload: bytes):
        if self.closed:
            return
        n = len(payload)
        head = bytes([0x80 | op])
        if n < 126:
            head += bytes([n])
        elif n < 65536:
            head += bytes([126]) + n.to_bytes(2, "big")
        else:
            head += bytes([127]) + n.to_bytes(8, "big")
        try:
            with self.lock:
                self.sock.sendall(head + payload)
        except OSError:
            self.close()

    def close(self):
        if self.closed:
            return
        self.closed = True
        try:
            with self.lock:
                self.sock.sendall(b"\x88\x00")
        except OSError:
            pass
        try:
            self.sock.close()
        except OSError:
            pass

    def recv_loop(self, on_text):
        buf, frags = b"", b""
        while not self.closed:
            try:
                data = self.sock.recv(65536)
            except OSError:
                break
            if not data:
                break
            buf += data
            while len(buf) >= 2:
                fin, op = buf[0] & 0x80, buf[0] & 0x0F
                masked, ln, off = buf[1] & 0x80, buf[1] & 0x7F, 2
                if ln == 126:
                    if len(buf) < 4:
                        break
                    ln, off = int.from_bytes(buf[2:4], "big"), 4
                elif ln == 127:
                    if len(buf) < 10:
                        break
                    ln, off = int.from_bytes(buf[2:10], "big"), 10
                mlen = 4 if masked else 0
                if len(buf) < off + mlen + ln:
                    break
                mask = buf[off:off + mlen]
                payload = bytearray(buf[off + mlen:off + mlen + ln])
                if masked:
                    for i in range(len(payload)):
                        payload[i] ^= mask[i % 4]
                buf = buf[off + mlen + ln:]
                if op in (0x0, 0x1):
                    frags += bytes(payload)
                    if fin:
                        try:
                            on_text(frags.decode("utf-8"))
                        except UnicodeDecodeError:
                            pass
                        frags = b""
                elif op == 0x8:
                    self.close()
                    return
                elif op == 0x9:
                    self._frame(0xA, bytes(payload))
        self.close()


class BridgeServer(QObject):
    video = Signal(dict)
    state = Signal(dict)
    gone = Signal(str)
    settings_changed = Signal(dict)
    pair_request = Signal(str, object)   # (extId, hộp trả lời) — giao diện hỏi người dùng rồi gọi box.answer(bool)
    sockets_changed = Signal(int)
    error = Signal(str)

    def __init__(self, settings: Settings):
        super().__init__()
        self.settings = settings
        self._token = settings.bridge_token
        self._sockets: set[_WS] = set()
        self._lock = threading.Lock()
        self._pairing = False
        self.last_state: dict | None = None
        self.last_state_at = 0.0
        # Thông tin cho GET /v1/hello và /v1/debug: luồng giao diện cập nhật định kỳ (máy chủ chạy trên luồng khác).
        self.hello_info: dict = {}
        self.debug_info: dict = {}
        self.server = None
        self.running = False
        self.last_error = ""

    @property
    def paired_ext_id(self) -> str:
        return self.settings.bridge_ext_id if self._token else ""

    @property
    def socket_count(self) -> int:
        return len(self._sockets)

    def start(self):
        bridge = self

        class Handler(socketserver.BaseRequestHandler):
            def handle(self):
                bridge._handle(self.request)

        class Server(socketserver.ThreadingTCPServer):
            daemon_threads = True
            allow_reuse_address = False   # Windows: cho phép dùng lại cổng = hai app cùng nghe một cổng → tắt

        try:
            self.server = Server(("127.0.0.1", BRIDGE_PORT), Handler)
        except OSError as e:
            self.last_error = f"Không mở được cổng {BRIDGE_PORT}: {e}. Có thể app đang mở ở cửa sổ khác."
            self.error.emit(self.last_error)
            return
        self.running = True
        threading.Thread(target=self.server.serve_forever, daemon=True).start()

    def stop(self):
        if self.server:
            self.server.shutdown()
            self.server.server_close()
            self.server = None
        self.running = False

    def unpair(self):
        self._token = ""
        Settings.set_secret("bridgeToken", "")
        self.settings.bridge_ext_id = ""
        self.settings.save()
        self._close_all()

    def _close_all(self):
        with self._lock:
            socks, self._sockets = list(self._sockets), set()
        for s in socks:
            s.close()
        self.sockets_changed.emit(0)

    def send(self, type_: str, fields: dict | None = None):
        """Gửi lệnh cho extension qua WebSocket."""
        text = json.dumps({**(fields or {}), "type": type_}, ensure_ascii=False)
        with self._lock:
            socks = list(self._sockets)
        for s in socks:
            s.send_text(text)

    # ------------------------------------------------------------------ HTTP
    @staticmethod
    def _read_request(sock: socket.socket):
        sock.settimeout(10)
        buf = b""
        while b"\r\n\r\n" not in buf:
            chunk = sock.recv(65536)
            if not chunk:
                return None
            buf += chunk
            if len(buf) > 1 << 20:
                return None
        head, _, body = buf.partition(b"\r\n\r\n")
        lines = head.decode("utf-8", "replace").split("\r\n")
        first = lines[0].split(" ")
        if len(first) < 2:
            return None
        headers = {}
        for line in lines[1:]:
            k, sep, v = line.partition(":")
            if sep:
                headers[k.strip().lower()] = v.strip()
        length = int(headers.get("content-length") or 0)
        if length > 64 << 20:
            return None
        while len(body) < length:
            chunk = sock.recv(min(1 << 20, length - len(body)))
            if not chunk:
                return None
            body += chunk
        u = urlsplit(first[1])
        query = {k: v[0] for k, v in parse_qs(u.query).items()}
        return first[0], u.path, query, headers, body[:length]

    @staticmethod
    def _respond(sock, status: int, obj: dict, origin: str | None):
        body = json.dumps(obj, ensure_ascii=False).encode("utf-8")
        head = f"HTTP/1.1 {status} {_REASON.get(status, 'OK')}\r\n"
        head += f"Content-Type: application/json; charset=utf-8\r\nContent-Length: {len(body)}\r\n"
        if origin and origin.startswith("chrome-extension://"):
            head += f"Access-Control-Allow-Origin: {origin}\r\n"
            head += "Access-Control-Allow-Headers: Content-Type, X-Dub-Token\r\nAccess-Control-Allow-Methods: GET, POST, OPTIONS\r\n"
        head += "Connection: close\r\n\r\n"
        try:
            sock.sendall(head.encode() + body)
        except OSError:
            pass
        try:
            sock.close()
        except OSError:
            pass

    def _origin_ok(self, method, headers) -> bool:
        """Origin phải là extension đã ghép. Chrome không gửi Origin cho GET từ service worker → cho qua (vẫn cần token)."""
        ext = self.paired_ext_id
        if not ext:
            return False
        o = headers.get("origin")
        if o is None:
            return method == "GET"
        return o == f"chrome-extension://{ext}"

    def _authorized(self, method, headers, query) -> bool:
        t = self._token
        return bool(t) and self._origin_ok(method, headers) and (headers.get("x-dub-token") == t or query.get("token") == t)

    def _handle(self, sock):
        try:
            req = self._read_request(sock)
        except OSError:
            req = None
        if not req:
            try:
                sock.close()
            except OSError:
                pass
            return
        method, path, query, headers, body = req
        origin = headers.get("origin")
        if (origin and not origin.startswith("chrome-extension://")) or (origin is None and method != "GET"):
            return self._respond(sock, 403, {"error": "Chỉ extension TA-LiveDub được kết nối"}, None)
        o = origin or ""
        if method == "OPTIONS":
            return self._respond(sock, 204, {}, o)
        if (method, path) == ("GET", "/v1/hello"):
            info = dict(self.hello_info)
            info["app"] = "TA-LiveDub"
            info["paired"] = bool(self._token) and self._origin_ok(method, headers) and headers.get("x-dub-token") == self._token
            return self._respond(sock, 200, info, o)
        if (method, path) == ("POST", "/v1/pair"):
            return self._pair(sock, headers, body, o)
        if (method, path) == ("GET", "/v1/ws"):
            key = headers.get("sec-websocket-key")
            if not self._authorized(method, headers, query) or not key:
                return self._respond(sock, 401, {"error": "Chưa ghép đôi"}, o)
            return self._upgrade(sock, key)
        if not self._authorized(method, headers, query):
            return self._respond(sock, 401, {"error": "Chưa ghép đôi"}, o)
        try:
            j = json.loads(body or b"{}")
            j = j if isinstance(j, dict) else {}
        except ValueError:
            j = {}
        if (method, path) == ("POST", "/v1/video"):
            v = parse_video(j)
            if not v:
                return self._respond(sock, 400, {"error": "Thiếu videoId"}, o)
            self.video.emit(v)
            return self._respond(sock, 200, {"ok": True, "cues": len(v["cues"])}, o)
        if (method, path) == ("POST", "/v1/state"):
            if s := parse_state(j):
                self._got_state(s)
            return self._respond(sock, 200, {"ok": True}, o)
        if (method, path) == ("POST", "/v1/gone"):
            self.gone.emit(j.get("videoId") or "")
            return self._respond(sock, 200, {"ok": True}, o)
        if (method, path) == ("POST", "/v1/settings"):
            self.settings_changed.emit(j)
            return self._respond(sock, 200, {"ok": True}, o)
        if (method, path) == ("GET", "/v1/debug"):
            return self._respond(sock, 200, dict(self.debug_info), o)
        return self._respond(sock, 404, {"error": f"Không có {path}"}, o)

    def _got_state(self, s: dict):
        self.last_state, self.last_state_at = s, time.monotonic()
        self.state.emit(s)

    # ------------------------------------------------------------------ ghép đôi
    class _Answer:
        def __init__(self):
            self.event = threading.Event()
            self.ok = False

        def answer(self, ok: bool):
            self.ok = ok
            self.event.set()

    def _pair(self, sock, headers, body, origin):
        try:
            ext = (json.loads(body or b"{}") or {}).get("extId") or ""
        except ValueError:
            ext = ""
        if not ext or origin != f"chrome-extension://{ext}":
            return self._respond(sock, 400, {"error": "extId không khớp Origin"}, origin)
        # Đã ghép đúng extension này: trả lại token cũ.
        if ext == self.paired_ext_id and self._token and headers.get("x-dub-token") == self._token:
            return self._respond(sock, 200, {"token": self._token}, origin)
        if self._pairing:
            return self._respond(sock, 409, {"error": "Đang chờ người dùng trả lời"}, origin)
        self._pairing = True
        try:
            box = self._Answer()
            self.pair_request.emit(ext, box)
            box.event.wait(180)
        finally:
            self._pairing = False
        if not box.ok:
            return self._respond(sock, 403, {"error": "Người dùng không cho phép"}, origin)
        token = secrets.token_hex(24)
        self._token = token
        Settings.set_secret("bridgeToken", token)
        self.settings.bridge_ext_id = ext
        self.settings.save()
        self._close_all()   # extension cũ (nếu có) mất quyền
        return self._respond(sock, 200, {"token": token}, origin)

    # ------------------------------------------------------------------ WebSocket
    def _upgrade(self, sock, key: str):
        accept = base64.b64encode(hashlib.sha1((key + _WS_GUID).encode()).digest()).decode()
        try:
            sock.settimeout(None)
            sock.sendall(("HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n"
                          f"Sec-WebSocket-Accept: {accept}\r\n\r\n").encode())
        except OSError:
            return
        ws = _WS(sock)
        with self._lock:
            self._sockets.add(ws)
        self.sockets_changed.emit(len(self._sockets))

        def on_text(text):
            try:
                j = json.loads(text)
            except ValueError:
                return
            if j.get("type") == "state":
                if s := parse_state(j):
                    self._got_state(s)
            elif j.get("type") == "gone":
                self.gone.emit(j.get("videoId") or "")
        ws.recv_loop(on_text)   # chạy trên luồng của kết nối này tới khi đóng
        with self._lock:
            self._sockets.discard(ws)
        self.sockets_changed.emit(len(self._sockets))
