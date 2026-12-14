"""Gom giấy phép vào dist\\TA-LiveDub\\_internal\\licenses (build.bat gọi ngay sau PyInstaller, trước Inno Setup).

- LICENSE của TA-LiveDub + THIRD_PARTY_NOTICES.md
- licenses\\*.txt: toàn văn LGPL-3.0, GPL-3.0, Apache-2.0
- Giấy phép của Python (bản trong tools\\python)
- Mọi file LICENSE / COPYING / NOTICE của từng thư viện Python THẬT SỰ nằm trong app đã đóng gói (kể cả giấy
  phép của các thư viện C/C++ mà gói đã gói sẵn, ví dụ numpy, sounddevice)

Chạy: .venv-build\\Scripts\\python.exe scripts\\collect_licenses.py [thư mục app, mặc định dist\\TA-LiveDub]
"""
import importlib.metadata as md
import os
import re
import shutil
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
APP = Path(sys.argv[1]) if len(sys.argv) > 1 else ROOT / "dist" / "TA-LiveDub"
EXE = APP / f"{APP.name}.exe"   # dist\TA-LiveDub\TA-LiveDub.exe
INTERNAL = APP / "_internal"
OUT = INTERNAL / "licenses"
PATTERN = re.compile(r"(LICEN[CS]E|COPYING|NOTICE|COPYRIGHT)", re.I)


def norm(name: str) -> str:
    return re.sub(r"[-_.]+", "-", name).lower()


def bundled_distributions() -> list:
    """Gói Python nằm trong app: đọc danh sách module trong TA-LiveDub.exe (PYZ) + các mục trong _internal."""
    from PyInstaller.archive.readers import CArchiveReader, ZlibArchiveReader
    car = CArchiveReader(str(EXE))
    pyz_name = next(n for n in car.toc if n.endswith(".pyz"))
    tmp = Path(tempfile.mkdtemp()) / "app.pyz"
    tmp.write_bytes(car.extract(pyz_name))
    mods = {m.split(".")[0] for m in ZlibArchiveReader(str(tmp)).toc}
    shutil.rmtree(tmp.parent, ignore_errors=True)
    mods |= {e.split(".")[0] for e in os.listdir(INTERNAL)}
    p2d = md.packages_distributions()
    names = {d for m in mods for d in p2d.get(m, [])}
    return sorted((md.distribution(n) for n in names), key=lambda d: norm(d.metadata["Name"]))


def license_name(dist) -> str:
    lic = dist.metadata.get("License-Expression") or (dist.metadata.get("License") or "").split("\n")[0].strip()
    if not lic:
        lic = ", ".join(c.split(" :: ")[-1] for c in dist.metadata.get_all("Classifier") or []
                        if c.startswith("License ::"))
    return lic or "?"


def main():
    if not EXE.exists():
        sys.exit(f"Chưa có app đã đóng gói ở {APP} (chạy PyInstaller trước)")
    if OUT.exists():
        shutil.rmtree(OUT)
    (OUT / "texts").mkdir(parents=True)
    shutil.copy2(ROOT / "LICENSE", OUT / "LICENSE.txt")
    shutil.copy2(ROOT / "THIRD_PARTY_NOTICES.md", OUT / "THIRD_PARTY_NOTICES.md")
    for f in sorted((ROOT / "licenses").glob("*.txt")):
        shutil.copy2(f, OUT / "texts" / f.name)

    py_license = ROOT / "tools" / "python" / "LICENSE.txt"
    if not py_license.exists():
        py_license = Path(sys.base_prefix) / "LICENSE.txt"
    if py_license.exists():
        (OUT / "python").mkdir()
        shutil.copy2(py_license, OUT / "python" / "LICENSE.txt")

    index = []
    for dist in bundled_distributions():
        name = dist.metadata["Name"]
        dest = OUT / "packages" / f"{norm(name)}-{dist.version}"
        dest.mkdir(parents=True, exist_ok=True)
        for f in dist.files or []:
            if not PATTERN.search(f.name) or f.suffix in (".py", ".pyc", ".pyi"):
                continue
            src = Path(dist.locate_file(f))
            if not src.is_file():
                continue
            rel = re.sub(r"^[^/]+\.dist-info/(licenses/)?", "", str(f).replace("\\", "/"))   # bỏ tiền tố dist-info
            shutil.copy2(src, dest / rel.replace("/", "__"))
        if norm(name) == "sounddevice":   # PortAudio đi kèm: ghi chú bản quyền nằm trong README
            readme = Path(dist.locate_file("_sounddevice_data/portaudio-binaries/README.md"))
            if readme.exists():
                shutil.copy2(readme, dest / "portaudio-binaries__README.md")
        if any(dest.iterdir()):
            index.append(f"{name} {dist.version} — {license_name(dist)}")
        else:
            dest.rmdir()
            index.append(f"{name} {dist.version} — {license_name(dist)} (gói không kèm file giấy phép)")

    (OUT / "README.txt").write_text(
        "Giấy phép của TA-LiveDub và các thành phần bên thứ ba\n"
        "======================================================\n\n"
        "LICENSE.txt              Giấy phép MIT của TA-LiveDub\n"
        "THIRD_PARTY_NOTICES.md   Danh sách thư viện, model, giọng đọc và giấy phép (ghi công)\n"
        "texts\\                   Toàn văn LGPL-3.0, GPL-3.0, Apache-2.0\n"
        "python\\                  Giấy phép của Python\n"
        "packages\\                Giấy phép gốc của từng thư viện Python đi kèm app\n\n"
        "Thư viện đi kèm:\n" + "\n".join("  " + x for x in index) + "\n",
        "utf-8-sig")
    print(f"Đã gom giấy phép của {len(index)} thư viện vào {OUT}")


if __name__ == "__main__":
    main()
