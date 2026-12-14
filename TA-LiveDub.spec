# PyInstaller: đóng gói TA-LiveDub thành thư mục dist\TA-LiveDub (TA-LiveDub.exe + thư viện).
# Chạy qua build.bat, không cần gọi tay.
datas = [("resources", "."), ("extension", "extension")]   # extension Chrome đi kèm để người dùng "Load unpacked"
# PortAudio (DLL) của sounddevice: hook có sẵn trong pyinstaller-hooks-contrib tự gom.

a = Analysis(
    ["run.py"],
    pathex=["."],
    binaries=[],
    datas=datas,
    hiddenimports=["win32com.client", "pythoncom", "keyring.backends.Windows"],
    excludes=["tkinter", "matplotlib", "PySide6.QtWebEngineCore", "PySide6.Qt3DCore", "PySide6.QtQuick3D"],
    noarchive=False,
)
pyz = PYZ(a.pure)
exe = EXE(
    pyz,
    a.scripts,
    [],
    exclude_binaries=True,
    name="TA-LiveDub",
    icon="build\\icon.ico",
    console=False,
    version=None,
)
coll = COLLECT(exe, a.binaries, a.datas, strip=False, upx=False, name="TA-LiveDub")
