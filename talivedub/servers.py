"""Chạy llama-server (llama.cpp bản Vulkan: card NVIDIA / AMD / Intel đều chạy) ở nền làm model dịch trên máy.

Port từ LlamaServer.swift: cổng 8090, chỉ một model chạy tại một lúc, dùng lại máy chủ của lần chạy trước
(app bị tắt ngang) nếu đúng model.
"""
import json
import os
import subprocess
import sys
import threading
import time
import urllib.request
from pathlib import Path

from .models import LLAMA_PORT, LOCAL_MODELS

IS_WINDOWS = sys.platform == "win32"
NO_WINDOW = 0x08000000 if IS_WINDOWS else 0   # CREATE_NO_WINDOW: không bật cửa sổ đen
EXE = ".exe" if IS_WINDOWS else ""


def find_file(root: Path, name: str) -> Path | None:
    """Tìm file trong thư mục (bản giải nén có thể nằm trong thư mục con)."""
    if not root.exists():
        return None
    if (root / name).exists():
        return root / name
    return next(iter(root.rglob(name)), None)


def llama_binary(roots: list[Path]) -> Path | None:
    for r in roots:
        if p := find_file(r / "runtime" / "llama", "llama-server" + EXE):
            return p
    return None


def model_path(roots: list[Path], key: str) -> Path | None:
    f = LOCAL_MODELS[key]["file"]
    for r in roots:
        cands = [r / "models" / "llm" / f]
        if key == "gemma4B":
            cands.append(r / "models" / "lmstudio" / "lmstudio-community" / "gemma-3-4B-it-qat-GGUF" / f)
        for p in cands:
            if p.exists():
                return p
    return None


def is_installed(roots, key) -> bool:
    return bool(llama_binary(roots) and model_path(roots, key))


class LlamaServer:
    def __init__(self, port: int = LLAMA_PORT):
        self.port = port
        self.proc: subprocess.Popen | None = None
        self.running: str | None = None   # khoá model đang chạy
        self._adopted_dir: Path | None = None   # đang dùng lại máy chủ của lần chạy trước (không do app này bật)
        self._lock = threading.Lock()

    @property
    def base_url(self) -> str:
        return f"http://127.0.0.1:{self.port}/v1"

    def _get(self, path, timeout=2):
        with urllib.request.urlopen(f"http://127.0.0.1:{self.port}{path}", timeout=timeout) as r:
            return r.status, r.read()

    def healthy(self) -> bool:
        try:
            return self._get("/health")[0] == 200
        except Exception:   # noqa: BLE001
            return False

    def is_ready(self, key: str) -> bool:
        if self.running != key:
            return False
        return self.proc.poll() is None if self.proc is not None else self._adopted_dir is not None

    def _loaded_model_path(self) -> str | None:
        try:
            return json.loads(self._get("/props")[1]).get("model_path")
        except Exception:   # noqa: BLE001
            return None

    def ensure_running(self, roots: list[Path], key: str, log_dir: Path, log=print, timeout: float = 240):
        """Bật máy chủ với model `key` (tắt model khác nếu đang chạy) và chờ nạp xong. Chặn — gọi từ luồng nền."""
        with self._lock:
            if self.running == key and self.healthy():
                return
            self.stop()
            exe, model = llama_binary(roots), model_path(roots, key)
            title = LOCAL_MODELS[key]["title"]
            if not exe or not model:
                raise RuntimeError(f'Chưa cài {title}. Bấm "Cài đặt model & giọng…" ở cột bên trái.')
            if self.healthy():
                # Cổng đang có máy chủ: thường là llama-server của lần chạy trước (app bị tắt ngang).
                loaded = self._loaded_model_path()
                if loaded and Path(loaded).resolve() == model.resolve():
                    self.running = key
                    self._adopted_dir = log_dir
                    log(f"llama: dùng lại máy chủ đang chạy ({title})")
                    return
                self._kill_leftover(log_dir, log)
                for _ in range(40):
                    if not self.healthy():
                        break
                    time.sleep(0.25)
                if self.healthy():
                    raise RuntimeError(f"Cổng {self.port} đang bị chương trình khác chiếm. Thoát chương trình đó rồi thử lại.")
            log_dir.mkdir(parents=True, exist_ok=True)
            fh = open(log_dir / "llama-server.log", "wb")
            self.proc = subprocess.Popen(
                [str(exe), "-m", str(model), "--host", "127.0.0.1", "--port", str(self.port),
                 "-ngl", "99", "-c", "8192", "--alias", "local"],
                cwd=str(exe.parent), stdout=fh, stderr=subprocess.STDOUT, stdin=subprocess.DEVNULL,
                creationflags=NO_WINDOW)
            (log_dir / "llama-server.pid").write_text(str(self.proc.pid))
            log(f"llama: bật {title} (pid {self.proc.pid})")
            deadline = time.time() + timeout
            while time.time() < deadline:
                if self.healthy():
                    self.running = key
                    return
                if self.proc.poll() is not None:
                    break
                time.sleep(0.5)
            self.stop()
            raise RuntimeError(f"Không bật được model dịch {title} (xem {log_dir / 'llama-server.log'}).")

    def _kill_leftover(self, log_dir: Path, log):
        pid_file = log_dir / "llama-server.pid"
        try:
            pid = int(pid_file.read_text().strip())
        except (OSError, ValueError):
            return
        log(f"llama: tắt máy chủ cũ pid {pid} (khác model)")
        try:
            if IS_WINDOWS:
                subprocess.run(["taskkill", "/PID", str(pid), "/T", "/F"], capture_output=True, creationflags=NO_WINDOW)
            else:
                os.kill(pid, 15)
        except Exception:   # noqa: BLE001
            pass

    def stop(self):
        if self.proc is None and self._adopted_dir is not None:
            # Máy chủ dùng lại của lần trước: tắt theo pid đã ghi (không thì thoát app vẫn còn chiếm VRAM).
            self._kill_leftover(self._adopted_dir, lambda _m: None)
        self._adopted_dir = None
        if self.proc:
            try:
                self.proc.terminate()
                self.proc.wait(timeout=5)
            except Exception:   # noqa: BLE001
                try:
                    self.proc.kill()
                except Exception:   # noqa: BLE001
                    pass
        self.proc = None
        self.running = None


LLAMA = LlamaServer()
