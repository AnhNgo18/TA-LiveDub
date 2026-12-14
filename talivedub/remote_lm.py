"""Dùng LM Studio của một máy khác trong mạng (hoặc chính máy này) làm model dịch (port từ RemoteLM.swift).

Máy chạy LM Studio: tab Developer → Start Server + bật "Serve on Local Network" (cổng mặc định 1234).
Mọi hàm đều chặn: gọi từ luồng nền.
"""
import ipaddress
import socket
from concurrent.futures import ThreadPoolExecutor, as_completed
from dataclasses import dataclass
from urllib.parse import urlsplit

from .translator import OpenAICompatibleTranslator, RawCompletionTranslator, TranslatorError, get_json

DEFAULT_PORT = 1234


@dataclass
class RemoteModel:
    id: str
    loaded: bool | None = None   # None = máy chủ không cho biết
    arch: str | None = None


@dataclass
class Found:
    base: str
    models: int
    is_this_pc: bool

    @property
    def host(self) -> str:
        return urlsplit(self.base).hostname or self.base


def normalize(raw: str) -> str | None:
    """ "192.168.1.20" / "192.168.1.20:1234" / "http://may-kia:1234/v1" → "http://192.168.1.20:1234"."""
    s = (raw or "").strip()
    if not s:
        return None
    if "://" not in s:
        s = "http://" + s
    try:
        u = urlsplit(s)
        host, port = u.hostname, u.port
    except ValueError:
        return None
    if not host:
        return None
    if ":" in host:
        host = f"[{host}]"
    return f"{u.scheme}://{host}:{port or DEFAULT_PORT}"


def host_of(base: str) -> str:
    return urlsplit(base).hostname or base


def fetch_models(base: str, key: str = "", timeout: float = 4) -> list[RemoteModel]:
    """Ưu tiên API riêng của LM Studio (/api/v0/models: biết model nào đang nạp); máy chủ khác thì /v1/models."""
    try:
        data = get_json(base + "/api/v0/models", key, timeout).get("data")
        if isinstance(data, list):
            return [RemoteModel(m["id"], (m.get("state") == "loaded") if "state" in m else None, m.get("arch"))
                    for m in data if m.get("id") and m.get("type") != "embeddings"]
    except TranslatorError as e:
        if e.http in (401, 403):
            raise
    except (ValueError, KeyError, AttributeError):
        pass
    data = get_json(base + "/v1/models", key, timeout).get("data")
    if not isinstance(data, list):
        raise TranslatorError("Máy kia trả lời nhưng không phải LM Studio / máy chủ OpenAI-compatible")
    return [RemoteModel(m["id"]) for m in data if m.get("id") and "embed" not in m["id"].lower()]


def explain(error: Exception, base: str) -> str:
    host = host_of(base)
    if isinstance(error, TranslatorError):
        if error.http in (401, 403):
            return "Máy kia bật yêu cầu API token: nhập token (LM Studio → Developer → Server Settings)."
        if error.net in ("timeout", "refused"):
            return (f"Không kết nối được {host}. Trên máy chạy LM Studio: tab Developer → bật Start Server và "
                    "\"Serve on Local Network\"; hai máy cùng một mạng. Windows có thể hỏi tường lửa: bấm Allow.")
        if error.net == "dns":
            return f"Không tìm thấy máy {host}. Kiểm tra lại địa chỉ IP."
    return f"Lỗi kết nối {host}: {error}"


def local_ipv4() -> list[str]:
    """IPv4 mạng nội bộ của máy này (Wi-Fi / LAN), bỏ loopback."""
    ips = set()
    try:   # địa chỉ của đường ra mạng chính (UDP connect không gửi gói nào)
        s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        s.connect(("10.255.255.255", 1))
        ips.add(s.getsockname()[0])
        s.close()
    except OSError:
        pass
    try:
        for info in socket.getaddrinfo(socket.gethostname(), None, socket.AF_INET):
            ips.add(info[4][0])
    except OSError:
        pass
    return sorted(ip for ip in ips if ipaddress.ip_address(ip).is_private and not ip.startswith("127."))


def _ip_key(ip: str) -> int:
    try:
        return int(ipaddress.ip_address(ip))
    except ValueError:
        return 0


def scan(on_found=None) -> list[Found]:
    """Hỏi cổng 1234 của mọi máy cùng dải /24 với máy này (+ chính máy này). Mất vài giây."""
    mine = local_ipv4()
    targets = {"127.0.0.1"}
    for ip in mine:
        prefix = ".".join(ip.split(".")[:3])
        targets.update(f"{prefix}.{i}" for i in range(1, 255))

    def probe(ip):
        base = f"http://{ip}:{DEFAULT_PORT}"
        try:
            get_json(base + "/v1/models", "", 0.8)   # hỏi nhanh; chỉ máy trả lời mới hỏi kỹ
            models = fetch_models(base, "", 3)
        except Exception:   # noqa: BLE001
            return None
        return Found(base, len(models), ip in mine or ip == "127.0.0.1")

    found: list[Found] = []
    with ThreadPoolExecutor(max_workers=96) as ex:
        for fut in as_completed([ex.submit(probe, ip) for ip in targets]):
            r = fut.result()
            if r:
                found.append(r)
                if on_found:
                    on_found(r)
    # Máy chính nó trả lời cả 127.0.0.1 lẫn IP LAN: giữ một.
    if any(f.is_this_pc and f.host != "127.0.0.1" for f in found):
        found = [f for f in found if f.host != "127.0.0.1"]
    return sorted(found, key=lambda f: (f.is_this_pc, _ip_key(f.host)))


def make_translator(url: str, model: str, key: str = "", log=print):
    """Kiểm tra máy kia, nạp sẵn model (LM Studio tự nạp khi được gọi lần đầu) rồi trả bộ dịch."""
    base = normalize(url)
    if not base:
        raise TranslatorError("Chưa nhập địa chỉ máy chạy LM Studio (mục Dịch → Máy khác)")
    if not model:
        raise TranslatorError("Chưa chọn model của máy khác")
    try:
        models = fetch_models(base, key, 5)
    except TranslatorError as e:
        raise TranslatorError(explain(e, base)) from None
    if models and not any(m.id == model for m in models):
        raise TranslatorError(f"Máy kia không có model \"{model}\". Chọn lại model ở mục Dịch → Máy khác.")
    last = None
    for tuned in (True, False):   # có bản LM Studio / model không nhận tham số tắt "suy nghĩ"
        t = OpenAICompatibleTranslator(base + "/v1", key or None, model, disable_reasoning=tuned)
        try:
            t.complete("Reply with OK.", "OK", 4, 120, timeout=120)
            log(f"lan: sẵn sàng {model} ở {base}{'' if tuned else ' (cách gọi thường)'}")
            return t
        except TranslatorError as e:
            if e.http is None:
                raise TranslatorError(explain(e, base)) from None
            log(f"lan: {model} trả HTTP {e.http} {e}")
            last = e
    # LM Studio có bản lỗi cả cổng chat với một số model → cổng /v1/completions, tự soạn khuôn hội thoại.
    arch = next((m.arch for m in models if m.id == model and m.arch), None) or model
    raw = RawCompletionTranslator(base + "/v1", key or None, model, arch)
    try:
        raw.complete("Reply with OK.", "OK", 4, 120, timeout=120)
        log(f"lan: sẵn sàng {model} ở {base} (cổng completions, khuôn {raw.template})")
        return raw
    except TranslatorError as e:
        log(f"lan: cổng completions cũng lỗi: {e}")
    raise last or TranslatorError("Model không trả về nội dung")


def test(url: str, model: str, key: str = "") -> str:
    """Dịch thử một câu → "✓ …" hoặc "✗ …"."""
    import time
    t0 = time.monotonic()
    try:
        t = make_translator(url, model, key, log=lambda *_: None)
        out = t.complete("Translate the user's English sentence into natural Vietnamese. Reply with the translation only.",
                         "Welcome back to the channel, today we have something special.", 80, 90)
        return f"✓ {out.strip()}  ({time.monotonic() - t0:.1f} s)"
    except TranslatorError as e:
        return f"✗ {e}"
