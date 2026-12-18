"""Trang "Cài đặt model & giọng": tự tải Python riêng, giọng Piper / VieNeu, llama.cpp (Vulkan) và model dịch.

Chép từ setup_manager.py của TA-LiveSub bản Windows, đổi: 3 model dịch như bản Mac (Gemma 3 4B, Gemma 4 E4B,
Qwen3.5 4B), bỏ Whisper. Phiên bản cố định để lần nào cài cũng giống nhau; tải tiếp được nếu mạng rớt (.part).
Máy đã có TA-LiveSub thì mục nào nó đã cài được tính là "đã có" (dùng chung, không tải lại).
"""
import os
import shutil
import subprocess
import sys
import tarfile
import threading
import urllib.request
import zipfile
from pathlib import Path

from . import resources
from .models import LOCAL_MODELS
from .servers import NO_WINDOW, llama_binary, model_path
from .voices import voice_root

IS_WINDOWS = sys.platform == "win32"
HF = "https://huggingface.co"
GH = "https://github.com"

if IS_WINDOWS:
    PYTHON_URL = f"{GH}/astral-sh/python-build-standalone/releases/download/20261124/cpython-3.12.16%2B20261124-x86_64-pc-windows-msvc-install_only.tar.gz"
else:   # để chạy thử trên Mac khi phát triển
    PYTHON_URL = f"{GH}/astral-sh/python-build-standalone/releases/download/20261124/cpython-3.12.16%2B20261124-aarch64-apple-darwin-install_only.tar.gz"
LLAMA_TAG = "b12819"   # cùng bản với app Mac
LLAMA_URL = f"{GH}/ggml-org/llama.cpp/releases/download/{LLAMA_TAG}/llama-{LLAMA_TAG}-bin-win-vulkan-x64.zip"
PIPER_PACKAGE = "piper-tts==1.8.0"
VIENEU_PACKAGE = "vieneu==3.8.5"
# VieNeu chỉ đòi tokenizers>=0.20, không chặn bản trên. tokenizers 1.0.0 (16/12/2026) bỏ Tokenizer.encode nên
# VieNeu cài mới bị lỗi "'tokenizers.Tokenizer' object has no attribute 'encode'": khoá về 0.x (đã thử với 0.23.3).
VIENEU_PINS = ["tokenizers>=0.20,<1.0"]


PIPER_VOICES = [
    ("vi_VN-vais1000-medium", f"{HF}/rhasspy/piper-voices/resolve/main/vi/vi_VN/vais1000/medium/vi_VN-vais1000-medium", 63_221_984),
    ("vi_VN-csa-v3-medium", f"{HF}/CakeByVPBank/piper-pgl-v4-vi_VN-version39_epoch39/resolve/main/vi_VN-csa-voice-piper-v3-medium", 77_100_991),
]

# khoá: (tên, mô tả, dung lượng ước tính)
ITEMS = {f"model-{k}": (m["title"], m["note"], m["bytes"] + 40_000_000) for k, m in LOCAL_MODELS.items()}
ITEMS.update({
    "piper": ("Giọng Piper (nhanh, nhẹ máy)", "6 giọng nam/nữ, đọc gần như tức thì. Nên chọn cho máy yếu.", 510_000_000),
    "vieneu": ("Giọng VieNeu (tự nhiên nhất)", "25 giọng tự nhiên, 48 kHz. Tốn máy hơn Piper.", 1_500_000_000),
})


def item_bytes(key: str, roots: list[Path]) -> int:
    if key.startswith("model-") and llama_binary(roots):
        return LOCAL_MODELS[key[6:]]["bytes"]
    return ITEMS[key][2]


def venv_python(data: Path, name: str) -> Path:
    return data / "tts" / name / ("Scripts/python.exe" if IS_WINDOWS else "bin/python")


def is_installed(key: str, roots: list[Path]) -> bool:
    if key.startswith("model-"):
        return bool(llama_binary(roots) and model_path(roots, key[6:]))
    if key == "piper":
        return any(_piper_complete(r) for r in roots)
    if key == "vieneu":
        return voice_root("vieneu", roots) is not None
    return False


def _piper_complete(data: Path) -> bool:
    return (venv_python(data, "venv").exists() and (data / "tts" / "piper_server.py").exists()
            and all((data / "models" / "piper" / f"{f}.onnx").exists() and
                    (data / "models" / "piper" / f"{f}.onnx.json").exists() for f, _, _ in PIPER_VOICES))


def is_shared(key: str, own: Path, roots: list[Path]) -> bool:
    """Mục đã có sẵn nhờ TA-LiveSub (không nằm trong thư mục của LiveDub)."""
    return is_installed(key, roots) and not is_installed(key, [own])


class Cancelled(Exception):
    pass


class SetupManager:
    """on_state(key, text, fraction|None, status) với status ∈ {"idle","installed","working","failed"}."""

    def __init__(self, data: Path, roots: list[Path], on_state, on_log, on_done):
        self.data = data
        self.roots = roots
        self.on_state, self.on_log, self.on_done = on_state, on_log, on_done
        self._cancel = threading.Event()
        self._proc: subprocess.Popen | None = None
        self.busy = False

    def install(self, keys: list[str]):
        if self.busy:
            return
        self.busy = True
        self._cancel.clear()
        threading.Thread(target=self._run, args=(keys,), daemon=True).start()

    def cancel(self):
        self._cancel.set()
        if self._proc:
            try:
                self._proc.terminate()
            except Exception:   # noqa: BLE001
                pass

    def _run(self, keys):
        for key in keys:
            if self._cancel.is_set():
                break
            try:
                self.data.mkdir(parents=True, exist_ok=True)
                if key.startswith("model-"):
                    self._install_model(key, key[6:])
                else:
                    getattr(self, f"_install_{key}")()
                ok = is_installed(key, [self.data] + self.roots)
                self.on_state(key, "Đã cài" if ok else "Cài xong nhưng thiếu file, bấm cài lại.", None,
                              "installed" if ok else "failed")
            except Cancelled:
                self.on_state(key, "Đã dừng", None, "idle")
            except Exception as e:   # noqa: BLE001
                self.on_state(key, str(e), None, "idle" if self._cancel.is_set() else "failed")
        self.busy = False
        self.on_done()

    # ------------------------------------------------------------ từng mục
    def _install_model(self, key, m):
        info = LOCAL_MODELS[m]
        if not llama_binary([self.data] + self.roots):
            self._fetch_zip(LLAMA_URL, self.data / "runtime" / "llama", 40_000_000, key, "Tải bộ chạy llama.cpp (Vulkan)")
        if not model_path([self.data] + self.roots, m):
            self._download(info["url"], self.data / "models" / "llm" / info["file"], info["bytes"], key,
                           f"Tải {info['title']}")

    def _install_piper(self):
        self._python("piper")
        self._venv("venv", PIPER_PACKAGE, "piper")
        self._copy_script("piper_server.py")
        for i, (f, url, size) in enumerate(PIPER_VOICES, 1):
            label = f"Tải giọng {i}/{len(PIPER_VOICES)}"
            self._download(url + ".onnx.json", self.data / "models" / "piper" / f"{f}.onnx.json", 8_000, "piper", label)
            self._download(url + ".onnx", self.data / "models" / "piper" / f"{f}.onnx", size, "piper", label)

    def _install_vieneu(self):
        self._python("vieneu")
        self._venv("vieneu-venv", VIENEU_PACKAGE, "vieneu", VIENEU_PINS)
        self._copy_script("vieneu_server.py")
        hf = self.data / "models" / "hf"
        hf.mkdir(parents=True, exist_ok=True)
        code = ("from vieneu import Vieneu\n"
                "tts = Vieneu(mode='v3turbo', precision='fp32')\n"
                "tts.infer('Xin chào.', voice=tts.get_preset_voice(None), show_progress=False)\n"
                "print('ok')\n")
        self.on_state("vieneu", "Tải model giọng VieNeu (~600 MB)…", None, "working")
        self._exec([str(venv_python(self.data, "vieneu-venv")), "-c", code],
                   env={"HF_HOME": str(hf), "HF_HUB_DISABLE_TELEMETRY": "1"})

    # ------------------------------------------------------------ công cụ
    def _python(self, key):
        py = self.data / "runtime" / "python" / ("python.exe" if IS_WINDOWS else "bin/python3")
        if py.exists():
            return py
        tgz = self.data / "runtime" / "python.tar.gz"
        self._download(PYTHON_URL, tgz, 47_000_000 if IS_WINDOWS else 25_000_000, key, "Tải Python")
        self.on_state(key, "Giải nén Python…", None, "working")
        with tarfile.open(tgz) as t:
            t.extractall(self.data / "runtime", filter="data")
        tgz.unlink(missing_ok=True)
        return py

    def _venv(self, name, package, key, extra=()):
        py = self._python(key)
        venv = self.data / "tts" / name
        if not venv_python(self.data, name).exists():
            self.on_state(key, "Tạo môi trường Python…", None, "working")
            (self.data / "tts").mkdir(parents=True, exist_ok=True)
            self._exec([str(py), "-m", "venv", str(venv)])
        self.on_state(key, f"Cài thư viện {package} (có thể mất vài phút)…", None, "working")
        self._exec([str(venv_python(self.data, name)), "-m", "pip", "install",
                    "--disable-pip-version-check", "--no-input", package, *extra])

    def _copy_script(self, name):
        src = resources.path("tts", name)
        dst = self.data / "tts" / name
        if src.resolve() != dst.resolve():
            shutil.copyfile(src, dst)

    def _fetch_zip(self, url, dest: Path, size, key, label):
        z = dest.with_suffix(".zip")
        self._download(url, z, size, key, label)
        self.on_state(key, "Giải nén…", None, "working")
        if dest.exists():
            shutil.rmtree(dest)
        with zipfile.ZipFile(z) as f:
            f.extractall(dest)
        z.unlink(missing_ok=True)

    def _download(self, url, dest: Path, approx: int, key, label):
        if dest.exists():
            return
        dest.parent.mkdir(parents=True, exist_ok=True)
        part = dest.with_name(dest.name + ".part")
        for attempt in range(4):
            have = part.stat().st_size if part.exists() else 0
            req = urllib.request.Request(url, headers={"User-Agent": "TA-LiveDub",
                                                       **({"Range": f"bytes={have}-"} if have else {})})
            try:
                with urllib.request.urlopen(req, timeout=30) as r:
                    if have and r.status != 206:   # máy chủ không hỗ trợ tải tiếp → tải lại từ đầu
                        have = 0
                    total = have + int(r.headers.get("Content-Length") or 0) or approx
                    with open(part, "ab" if have else "wb") as f:
                        done = have
                        while chunk := r.read(1 << 20):
                            if self._cancel.is_set():
                                raise Cancelled
                            f.write(chunk)
                            done += len(chunk)
                            self.on_state(key, f"{label}: {fmt_bytes(done)} / {fmt_bytes(total)}",
                                          min(done / total, 0.99), "working")
                part.replace(dest)
                return
            except Cancelled:
                raise
            except Exception as e:   # noqa: BLE001
                if attempt == 3:
                    raise RuntimeError(f"Tải thất bại ({e}). Kiểm tra mạng rồi bấm cài lại, app sẽ tải tiếp phần còn thiếu.")
                self.on_state(key, f"{label}: mạng chập chờn, thử lại…", None, "working")
                self._cancel.wait(3)

    def _exec(self, cmd, env=None):
        if self._cancel.is_set():
            raise Cancelled
        full_env = dict(os.environ, PYTHONNOUSERSITE="1", PYTHONIOENCODING="utf-8", **(env or {}))
        self._proc = subprocess.Popen(cmd, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, env=full_env,
                                      creationflags=NO_WINDOW)
        last = ""
        for raw in self._proc.stdout:
            line = raw.decode("utf-8", "replace").strip()
            if line:
                last = line[:200]
                self.on_log(last)
        code = self._proc.wait()
        self._proc = None
        if self._cancel.is_set():
            raise Cancelled
        if code != 0:
            raise RuntimeError(f"Lỗi khi chạy {Path(cmd[0]).name} (mã {code}). {last}")


def fmt_bytes(n: float) -> str:
    for unit in ("B", "KB", "MB", "GB"):
        if n < 1024 or unit == "GB":
            return f"{n:.0f} {unit}" if unit in ("B", "KB") else f"{n:.1f} {unit}"
        n /= 1024
    return str(n)


def free_bytes(path: Path) -> int:
    p = path
    while not p.exists() and p.parent != p:
        p = p.parent
    try:
        return shutil.disk_usage(p).free
    except OSError:
        return 0
