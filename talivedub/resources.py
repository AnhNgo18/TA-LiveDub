"""Tìm file đi kèm app (script giọng đọc, icon) cả khi chạy từ mã nguồn lẫn khi đã đóng gói bằng PyInstaller."""
import sys
from pathlib import Path


def base() -> Path:
    if getattr(sys, "frozen", False):
        return Path(getattr(sys, "_MEIPASS", Path(sys.executable).parent))
    return Path(__file__).resolve().parent.parent / "resources"


def path(*parts: str) -> Path:
    return base().joinpath(*parts)
