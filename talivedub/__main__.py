"""Chạy TA-LiveDub: python -m talivedub"""
import sys


def _install_args(argv: list[str]) -> list[str]:
    """--install-models model-gemma4B,piper[,vieneu]: trình cài đặt truyền các mục người dùng đã tích."""
    for i, a in enumerate(argv):
        if a == "--install-models" and i + 1 < len(argv):
            return [k.strip() for k in argv[i + 1].split(",") if k.strip()]
        if a.startswith("--install-models="):
            return [k.strip() for k in a.split("=", 1)[1].split(",") if k.strip()]
    return []


def main():
    if sys.platform == "win32":
        import ctypes
        # Để Windows hiện đúng icon của app trên thanh taskbar (không phải icon Python).
        ctypes.windll.shell32.SetCurrentProcessExplicitAppUserModelID("TA.LiveDub")
    from PySide6.QtWidgets import QApplication

    from . import theme
    from .ui_main import MainWindow

    app = QApplication(sys.argv)
    app.setApplicationName("TA-LiveDub")
    app.setStyle("Fusion")
    theme.apply(app)
    w = MainWindow(auto_install=_install_args(sys.argv[1:]))
    w.show()
    sys.exit(app.exec())


if __name__ == "__main__":
    main()
