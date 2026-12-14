"""Trang "Cài đặt model & giọng đọc": chọn thư mục lưu, bật mục cần cài, app tự tải và cài (chép từ TA-LiveSub)."""
import os
import subprocess
import sys
from pathlib import Path

from PySide6.QtCore import QObject, Qt, QTimer, Signal
from PySide6.QtWidgets import (QDialog, QFileDialog, QFrame, QHBoxLayout, QLabel, QProgressBar, QPushButton,
                               QVBoxLayout, QWidget)

from .settings import livesub_data_dir
from .setup_manager import ITEMS, SetupManager, fmt_bytes as _fmt, free_bytes, is_installed, is_shared, item_bytes
from .ui_widgets import Card, ToggleSwitch, section


class _Bridge(QObject):
    state = Signal(str, str, object, str)
    log = Signal(str)
    done = Signal()


class _Row(QFrame):
    def __init__(self, key: str):
        super().__init__()
        self.key = key
        self.setObjectName("row")
        title, detail, _ = ITEMS[key]
        self.check = ToggleSwitch()
        name = QLabel(title)
        name.setStyleSheet("font-weight: 600;")
        self.size = QLabel()
        self.size.setObjectName("caption")
        self.detail = QLabel(detail)
        self.detail.setWordWrap(True)
        self.detail.setObjectName("caption")
        self.bar = QProgressBar()
        self.bar.setRange(0, 1000)
        self.bar.setTextVisible(False)
        self.bar.hide()
        self.status = QLabel()
        self.status.setWordWrap(True)
        self.status.setObjectName("caption")
        self.status.setTextInteractionFlags(Qt.TextSelectableByMouse)
        text = QVBoxLayout()
        text.setSpacing(2)
        top = QHBoxLayout()
        top.addWidget(name)
        top.addStretch(1)
        top.addWidget(self.size)
        text.addLayout(top)
        text.addWidget(self.detail)
        text.addWidget(self.bar)
        text.addWidget(self.status)
        lay = QHBoxLayout(self)
        lay.setContentsMargins(16, 10, 16, 10)
        lay.setSpacing(14)
        lay.addLayout(text, 1)
        lay.addWidget(self.check, 0, Qt.AlignVCenter)


class SetupDialog(QDialog):
    dataChanged = Signal(str)   # đường dẫn thư mục dữ liệu mới
    finished_install = Signal()

    def __init__(self, data_dir: str, parent=None, auto_keys: list[str] | None = None):
        """auto_keys: các mục người dùng đã tích lúc cài app (trình cài đặt mở app với --install-models)
        → chọn sẵn đúng các mục đó và tự bắt đầu tải."""
        super().__init__(parent)
        self._auto_keys = [k for k in (auto_keys or []) if k in ITEMS]
        self.setWindowTitle("Cài đặt model & giọng đọc")
        self.setMinimumWidth(660)
        self.data = Path(data_dir)
        self.bridge = _Bridge()
        self.bridge.state.connect(self._on_state)
        self.bridge.log.connect(lambda s: self.log.setText(s))
        self.bridge.done.connect(self._on_done)
        self.manager = self._new_manager()

        title = QLabel("Cài đặt model & giọng đọc")
        title.setObjectName("largeTitle")
        intro = QLabel("Bật mục muốn dùng, app tự tải và cài, không cần làm gì thêm. "
                       "Cần mạng trong lúc tải; tải xong dùng offline hoàn toàn.")
        intro.setWordWrap(True)
        intro.setObjectName("caption")

        box = Card()
        self.path_label = QLabel()
        self.path_label.setTextInteractionFlags(Qt.TextSelectableByMouse)
        self.path_label.setWordWrap(True)
        self.choose_btn = QPushButton("Chọn thư mục…")
        self.choose_btn.setObjectName("plain")
        self.choose_btn.clicked.connect(self._choose)
        open_btn = QPushButton("Mở thư mục")
        open_btn.setObjectName("plain")
        open_btn.clicked.connect(self._open_folder)
        self.free_label = QLabel()
        self.free_label.setObjectName("caption")
        box.add_row(None, self.path_label)
        btns = QWidget()
        bl = QHBoxLayout(btns)
        bl.setContentsMargins(0, 0, 0, 0)
        bl.addWidget(self.choose_btn)
        bl.addWidget(open_btn)
        bl.addStretch(1)
        bl.addWidget(self.free_label)
        box.add_row(None, btns)

        self.rows = {k: _Row(k) for k in ITEMS}
        for r in self.rows.values():
            r.check.toggled.connect(self._refresh_totals)

        self.log = QLabel()
        self.log.setObjectName("footnote")
        self.need = QLabel()
        self.close_btn = QPushButton("Đóng")
        self.close_btn.setObjectName("tinted")
        self.close_btn.clicked.connect(self._close_or_cancel)
        self.install_btn = QPushButton("Tải và cài đặt")
        self.install_btn.setObjectName("primary")
        self.install_btn.setDefault(True)
        self.install_btn.clicked.connect(self._install)
        bottom = QHBoxLayout()
        bottom.addWidget(self.need, 1)
        bottom.addWidget(self.close_btn)
        bottom.addWidget(self.install_btn)

        items = Card()
        for r in self.rows.values():
            items.lay.addWidget(r)
            items.rows.append(r)
        items.refresh_last()

        lay = QVBoxLayout(self)
        lay.setContentsMargins(22, 18, 22, 18)
        lay.setSpacing(0)
        lay.addWidget(title)
        lay.addWidget(intro)
        lay.addWidget(section("Thư mục lưu dữ liệu"))
        lay.addWidget(box)
        lay.addWidget(section("Chọn mục cần cài"))
        lay.addWidget(items)
        lay.addWidget(self.log)
        lay.addSpacing(14)
        lay.addLayout(bottom)
        self._refresh()
        if self._auto_keys:
            for key, r in self.rows.items():
                if r.check.isEnabled():
                    r.check.setChecked(key in self._auto_keys)
            self._refresh_totals()
            if self.install_btn.isEnabled():
                QTimer.singleShot(300, self._install)

    def _new_manager(self):
        b = self.bridge
        return SetupManager(self.data, self._roots(), on_state=lambda *a: b.state.emit(*a),
                            on_log=lambda s: b.log.emit(s), on_done=lambda: b.done.emit())

    # ------------------------------------------------------------
    def _roots(self):
        other = livesub_data_dir()
        return [self.data] + ([other] if other and other.resolve() != self.data.resolve() else [])

    def _refresh(self):
        self.path_label.setText(str(self.data))
        for key, r in self.rows.items():
            done = is_installed(key, self._roots())
            r.check.setChecked(not key.startswith("model-") or key == "model-gemma4B" or done)   # mặc định: giọng + model nhẹ nhất
            r.check.setEnabled(not done)
            shared = is_shared(key, self.data, self._roots())
            r.size.setText(("✓ Dùng chung TA-LiveSub" if shared else "✓ Đã cài") if done else f"~{_fmt(item_bytes(key, self._roots()))}")
            r.size.setObjectName("ok" if done else "caption")
            r.size.style().unpolish(r.size)
            r.size.style().polish(r.size)
            r.status.setText("")
            r.bar.hide()
        self._refresh_totals()

    def _refresh_totals(self):
        free = free_bytes(self.data)
        self.free_label.setText(f"Ổ đĩa còn trống: {_fmt(free)}")
        need = sum(item_bytes(k, self._roots()) for k, r in self.rows.items() if r.check.isChecked() and r.check.isEnabled())
        enough = need < free
        if need:
            self.need.setText(f"Cần tải khoảng {_fmt(need)}" + ("" if enough else " — ổ đĩa không đủ chỗ"))
            self.need.setObjectName("caption" if enough else "bad")
        else:
            all_done = all(is_installed(k, self._roots()) for k in ITEMS)
            self.need.setText("✓ Đã cài đủ tất cả" if all_done else "")
            self.need.setObjectName("ok")
        self.need.style().unpolish(self.need)
        self.need.style().polish(self.need)
        self.install_btn.setEnabled(not self.manager.busy and need > 0 and enough)

    def _choose(self):
        picked = QFileDialog.getExistingDirectory(self, "Chọn nơi lưu model và giọng đọc (cần tối đa ~13 GB)",
                                                  str(self.data.parent))
        if not picked:
            return
        p = Path(picked)
        empty = not any(x for x in p.iterdir() if not x.name.startswith(".")) if p.exists() else True
        looks = (p / "tts").exists() or (p / "models").exists()
        target = p if (empty or looks) else p / "TA-LiveDub Data"
        target.mkdir(parents=True, exist_ok=True)
        self.data = target
        self.manager = self._new_manager()
        self._refresh()
        self.dataChanged.emit(str(target))

    def _open_folder(self):
        self.data.mkdir(parents=True, exist_ok=True)
        if sys.platform == "win32":
            os.startfile(self.data)   # noqa: S606
        else:
            subprocess.Popen(["open", str(self.data)])

    def _install(self):
        keys = [k for k, r in self.rows.items() if r.check.isChecked() and r.check.isEnabled()]
        if not keys:
            return
        self.dataChanged.emit(str(self.data))   # lưu thư mục đã chọn
        for r in self.rows.values():
            r.check.setEnabled(False)
        self.choose_btn.setEnabled(False)
        self.install_btn.setEnabled(False)
        self.close_btn.setText("Dừng tải")
        self.manager.install(keys)

    def _close_or_cancel(self):
        if self.manager.busy:
            self.manager.cancel()
        else:
            self.accept()

    def _on_state(self, key, text, fraction, status):
        r = self.rows[key]
        r.status.setText(text if status != "installed" else "")
        r.status.setObjectName("bad" if status == "failed" else "caption")
        r.status.style().unpolish(r.status)
        r.status.style().polish(r.status)
        if status == "working":
            r.bar.show()
            if fraction is None:
                r.bar.setRange(0, 0)
            else:
                r.bar.setRange(0, 1000)
                r.bar.setValue(int(fraction * 1000))
        else:
            r.bar.hide()
        if status == "installed":
            r.size.setText("✓ Đã cài")
            r.size.setObjectName("ok")
            r.size.style().unpolish(r.size)
            r.size.style().polish(r.size)
        if status == "failed":
            r.status.setText(text + '  Bấm "Tải và cài đặt" để thử lại.')

    def _on_done(self):
        self.close_btn.setText("Đóng")
        self.choose_btn.setEnabled(True)
        self.log.setText("")
        for key, r in self.rows.items():
            done = is_installed(key, self._roots())
            r.check.setEnabled(not done)
            if done:
                r.check.setChecked(True)
        self._refresh_totals()
        self.finished_install.emit()

    def closeEvent(self, e):
        if self.manager.busy:
            self.manager.cancel()
        super().closeEvent(e)
