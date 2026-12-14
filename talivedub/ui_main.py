"""Cửa sổ chính, bố cục như bản Mac (ContentView.swift): cột cài đặt bên trái, khu lồng tiếng bên phải.

Quy tắc luồng: chỉ nối tín hiệu của controller / bridge vào method của QWidget (không dùng lambda) để Qt tự
chuyển về luồng giao diện. Việc chạy lâu (quét mạng, thử dịch) chạy luồng nền rồi gọi lại qua `self.c.post(fn)`.
"""
import os
import shutil
import subprocess
import sys
import threading
from pathlib import Path

from PySide6.QtCore import Qt, QTimer
from PySide6.QtGui import QBrush, QColor, QGuiApplication, QIcon, QStandardItemModel
from PySide6.QtWidgets import (QComboBox, QFileDialog, QHBoxLayout, QLabel, QLineEdit, QListWidget, QListWidgetItem,
                               QMainWindow, QMessageBox, QPlainTextEdit, QPushButton, QScrollArea, QSlider,
                               QVBoxLayout, QWidget)

from . import remote, remote_lm, resources
from .controller import Controller
from .cues import PENDING, SKIPPED
from .models import API_PROVIDERS, APP_NAME, COMPUTE, LANGUAGES, LOCAL_MODELS, OVERFLOW, SPEECH_ENGINES, TIERS, VERSION
from .servers import is_installed as llm_installed
from .settings import Settings, cache_dir
from .setup_manager import ITEMS, fmt_bytes
from .setup_manager import is_installed as item_installed
from .textutil import time_short
from .ui_setup import SetupDialog
from .ui_widgets import Card, SegmentedControl, ToggleSwitch, footnote, section
from .voices import WindowsSynth

IS_WINDOWS = sys.platform == "win32"


def open_path(p: Path):
    if IS_WINDOWS:
        os.startfile(p)   # noqa: S606
    else:
        subprocess.Popen(["open", str(p)])


def extension_dir() -> Path:
    """Thư mục extension Chrome đi kèm app (dùng chung với bản Mac, không sửa)."""
    p = resources.path("extension")
    if p.exists():
        return p
    return Path(__file__).resolve().parent.parent / "extension"   # chạy từ mã nguồn


def dir_bytes(p: Path) -> int:
    total = 0
    for root, _dirs, files in os.walk(p):
        for f in files:
            try:
                total += (Path(root) / f).stat().st_size
            except OSError:
                pass
    return total


def ask(parent, title: str, text: str, yes: str, no: str = "Không") -> bool:
    """Hỏi có / không với nút chữ tiếng Việt (QMessageBox mặc định hiện "Yes / No" tiếng Anh)."""
    box = QMessageBox(parent)
    box.setWindowTitle(title)
    box.setText(text)
    yes_btn = box.addButton(yes, QMessageBox.AcceptRole)
    no_btn = box.addButton(no, QMessageBox.RejectRole)
    box.setDefaultButton(no_btn)
    box.exec()
    return box.clickedButton() is yes_btn


def _relook(w):
    w.style().unpolish(w)
    w.style().polish(w)


class LabeledSlider(QWidget):
    """Thanh trượt có nhãn giá trị bên phải. Giá trị thật = vị trí / scale."""

    def __init__(self, lo: float, hi: float, step: float, fmt, on_change):
        super().__init__()
        self.scale = round(1 / step)
        self.fmt = fmt
        self.on_change = on_change
        self.slider = QSlider(Qt.Horizontal)
        self.slider.setRange(round(lo * self.scale), round(hi * self.scale))
        self.value_label = QLabel()
        self.value_label.setObjectName("value")
        self.value_label.setMinimumWidth(52)
        self.value_label.setAlignment(Qt.AlignRight | Qt.AlignVCenter)
        lay = QHBoxLayout(self)
        lay.setContentsMargins(0, 0, 0, 0)
        lay.addWidget(self.slider, 1)
        lay.addWidget(self.value_label)
        self.slider.valueChanged.connect(self._changed)

    def set_value(self, v: float):
        self.slider.blockSignals(True)
        self.slider.setValue(round(v * self.scale))
        self.slider.blockSignals(False)
        self.value_label.setText(self.fmt(v))

    def _changed(self, raw: int):
        v = raw / self.scale
        self.value_label.setText(self.fmt(v))
        self.on_change(v)


class MainWindow(QMainWindow):
    def __init__(self, auto_install: list[str] | None = None):
        super().__init__()
        self.setWindowTitle(f"{APP_NAME} {VERSION}")
        icon = resources.path("icon.png")
        if icon.exists():
            self.setWindowIcon(QIcon(str(icon)))
        self.resize(1240, 820)
        self.setMinimumSize(980, 640)

        self.s = Settings.load()
        self.c = Controller(self.s)
        self._dragging = False
        self._cue_count = -1
        self._cues_dirty = True
        self._last_speaking = None
        self._lan_models: list[str] = []
        self._building = True    # đang dựng giao diện: chưa ghi cài đặt
        self._remote_scanning = False
        self._remote_voice_sig = None
        self._pasting = False   # đang mở khung dán phụ đề khác

        root = QWidget()
        root.setObjectName("page")
        h = QHBoxLayout(root)
        h.setContentsMargins(0, 0, 0, 0)
        h.setSpacing(0)
        h.addWidget(self._build_sidebar())
        h.addWidget(self._build_main(), 1)
        self.setCentralWidget(root)

        c = self.c
        c.status_changed.connect(self._on_status)
        c.cues_changed.connect(self._on_cues_changed)
        c.changed.connect(self._on_changed)
        c.link_changed.connect(self._on_link_changed)
        c.bridge.pair_request.connect(self._on_pair_request)
        c.bridge.sockets_changed.connect(self._on_sockets)
        c.bridge.error.connect(self._on_bridge_error)
        if c.bridge.last_error:
            self._on_bridge_error(c.bridge.last_error)

        self._timer = QTimer(self)
        self._timer.timeout.connect(self._refresh_live)
        self._timer.start(200)

        self._load_settings_into_ui()
        self._refresh_ext()   # hiện trạng thái ghép đôi ngay lúc mở app (trước đây để trống tới khi có sự kiện)
        self._on_status(c.status)
        self._on_cues_changed()
        roots = self.s.data_roots()
        if auto_install:
            # Lúc cài app người dùng đã tích "Tải model dịch và giọng đọc": tự mở trang cài và tải luôn
            # (mục nào đã có, kể cả dùng chung của TA-LiveSub, thì bỏ qua).
            self.s.setup_prompted = True
            self.s.save()
            if any(not item_installed(k, roots) for k in auto_install if k in ITEMS):
                QTimer.singleShot(600, lambda: self.open_setup(auto_install))
        elif not self.s.setup_prompted and not any(item_installed(k, roots) for k in ITEMS):
            self.s.setup_prompted = True
            self.s.save()
            QTimer.singleShot(400, self.open_setup)

    # ================================================================== cột trái: cài đặt
    def _build_sidebar(self) -> QWidget:
        side = QWidget()
        side.setObjectName("sidebar")
        side.setFixedWidth(400)
        outer = QVBoxLayout(side)
        outer.setContentsMargins(0, 0, 0, 0)
        scroll = QScrollArea()
        scroll.setWidgetResizable(True)
        scroll.setHorizontalScrollBarPolicy(Qt.ScrollBarAlwaysOff)
        outer.addWidget(scroll)
        inner = QWidget()
        lay = QVBoxLayout(inner)
        lay.setContentsMargins(16, 20, 16, 24)
        lay.setSpacing(0)
        scroll.setWidget(inner)

        eyebrow = QLabel("TA-LIVEDUB")
        eyebrow.setObjectName("eyebrow")
        title = QLabel("Cài đặt")
        title.setObjectName("largeTitle")
        lay.addWidget(eyebrow)
        lay.addWidget(title)

        # ---------------------------------------------------- Dịch và đọc trên (bản 3.0)
        lay.addWidget(section("Dịch và đọc trên"))
        card = Card()
        self.compute = SegmentedControl([(v, k) for k, v in COMPUTE.items()])
        self.compute.changed.connect(self._compute_changed)
        card.add_row(None, self.compute)
        self.remote_status = QLabel()
        self.remote_status.setWordWrap(True)
        self.remote_status.setTextInteractionFlags(Qt.TextSelectableByMouse)
        self.row_remote_status = card.add_row(None, self.remote_status)
        self.remote_host = QLineEdit()
        self.remote_host.setPlaceholderText("IP máy chạy TA-LiveSub Server, ví dụ 192.168.1.20")
        self.remote_host.editingFinished.connect(self._remote_host_done)
        self.remote_scan_btn = QPushButton("Tìm máy")
        self.remote_scan_btn.setToolTip("Tìm máy chạy TA-LiveSub Server trong mạng nhà (cổng 8765)")
        self.remote_scan_btn.clicked.connect(self._remote_scan)
        w = QWidget()
        wl = QHBoxLayout(w)
        wl.setContentsMargins(0, 0, 0, 0)
        wl.addWidget(self.remote_host, 1)
        wl.addWidget(self.remote_scan_btn)
        self.row_remote_host = card.add_row("Địa chỉ", w, stacked=True)
        self.remote_found = QComboBox()
        self.remote_found.activated.connect(self._remote_pick_found)
        self.row_remote_found = card.add_row("Máy tìm thấy", self.remote_found)
        self.compute_card = card
        lay.addWidget(card)
        lay.addWidget(footnote(
            "Máy ngoài: máy khác trong mạng nhà chạy TA-LiveSub Server (bản 1.2 trở lên) làm phần nặng: model dịch "
            "và giọng đọc. Máy này chỉ nhận phụ đề, phát giọng và hạ tiếng video → nhẹ hơn khi vừa xem vừa làm việc "
            "khác. Mất kết nối giữa chừng: giọng tạm đọc trên máy này và app tự nối lại."))

        # ---------------------------------------------------- Âm lượng & tốc độ
        lay.addWidget(section("Âm lượng & tốc độ"))
        card = Card()
        self.vol = LabeledSlider(0, 2, 0.01, lambda v: f"{round(v * 100)}%", lambda v: self._set("volume", v))
        self.duck = LabeledSlider(0, 1, 0.01, lambda v: f"{round(v * 100)}%", lambda v: self._set("duck_volume", v))
        self.speed = LabeledSlider(0.8, 1.4, 0.05, lambda v: f"×{v:.2f}", lambda v: self._set("speed", v))
        card.add_row("Giọng đọc", self.vol, stacked=True)
        card.add_row("Video gốc khi đang đọc", self.duck, stacked=True)
        card.add_row("Tốc độ đọc", self.speed, stacked=True)
        lay.addWidget(card)

        # ---------------------------------------------------- Nguồn: Chrome
        lay.addWidget(section("Nguồn: Chrome (extension)"))
        card = Card()
        self.ext_status = QLabel()
        self.ext_status.setWordWrap(True)
        card.add_row(None, self.ext_status)
        btns = QWidget()
        bl = QHBoxLayout(btns)
        bl.setContentsMargins(0, 0, 0, 0)
        guide = QPushButton("Cách cài extension…")
        guide.setObjectName("plain")
        guide.clicked.connect(self.show_extension_guide)
        self.unpair_btn = QPushButton("Huỷ ghép đôi")
        self.unpair_btn.setObjectName("plain")
        self.unpair_btn.clicked.connect(self._unpair)
        bl.addWidget(guide)
        bl.addStretch(1)
        bl.addWidget(self.unpair_btn)
        card.add_row(None, btns)
        lay.addWidget(card)

        # ---------------------------------------------------- Dịch
        lay.addWidget(section("Dịch"))
        card = Card()
        self.tier = SegmentedControl([(v, k) for k, v in TIERS.items()])
        self.tier.changed.connect(self._tier_changed)
        self.row_tier = card.add_row(None, self.tier)
        self.remote_trans = QLabel()
        self.remote_trans.setObjectName("caption")
        self.remote_trans.setWordWrap(True)
        self.row_remote_trans = card.add_row(None, self.remote_trans)

        # Trên máy
        self.local_model = QComboBox()
        self.local_model.currentIndexChanged.connect(self._local_model_changed)
        self.row_local = card.add_row("Model dịch", self.local_model)
        self.local_note = QLabel()
        self.local_note.setObjectName("caption")
        self.local_note.setWordWrap(True)
        self.install_model_btn = QPushButton("Cài model…")
        self.install_model_btn.setObjectName("plain")
        self.install_model_btn.clicked.connect(self.open_setup)
        w = QWidget()
        wl = QVBoxLayout(w)
        wl.setContentsMargins(0, 0, 0, 0)
        wl.addWidget(self.local_note)
        wl.addWidget(self.install_model_btn, 0, Qt.AlignLeft)
        self.row_local_note = card.add_row(None, w)

        # Máy khác (LM Studio trong mạng nhà)
        self.lan_url = QLineEdit()
        self.lan_url.setPlaceholderText("192.168.1.x hoặc http://máy:1234")
        self.lan_url.editingFinished.connect(self._lan_url_done)
        scan = QPushButton("Tìm")
        scan.setToolTip("Tìm LM Studio trong mạng nhà (cổng 1234)")
        scan.clicked.connect(self._lan_scan)
        self.scan_btn = scan
        w = QWidget()
        wl = QHBoxLayout(w)
        wl.setContentsMargins(0, 0, 0, 0)
        wl.addWidget(self.lan_url, 1)
        wl.addWidget(scan)
        self.row_lan_url = card.add_row("Địa chỉ", w, stacked=True)
        self.lan_found = QComboBox()
        self.lan_found.activated.connect(self._lan_pick_found)
        self.row_lan_found = card.add_row("Máy tìm thấy", self.lan_found)
        self.lan_model = QComboBox()
        self.lan_model.setEditable(True)
        self.lan_model.activated.connect(self._lan_model_done)
        self.lan_model.lineEdit().editingFinished.connect(self._lan_model_done)
        reload_models = QPushButton("Tải danh sách")
        reload_models.clicked.connect(self._lan_fetch_models)
        w = QWidget()
        wl = QHBoxLayout(w)
        wl.setContentsMargins(0, 0, 0, 0)
        wl.addWidget(self.lan_model, 1)
        wl.addWidget(reload_models)
        self.row_lan_model = card.add_row("Model", w, stacked=True)
        self.lan_key = QLineEdit()
        self.lan_key.setEchoMode(QLineEdit.Password)
        self.lan_key.setPlaceholderText("Để trống nếu LM Studio không bật mật khẩu")
        self.lan_key.editingFinished.connect(lambda: Settings.set_secret("lan-lmstudio", self.lan_key.text().strip()))
        self.row_lan_key = card.add_row("API token", self.lan_key, stacked=True)
        self.lan_test_btn = QPushButton("Dịch thử một câu")
        self.lan_test_btn.clicked.connect(self._lan_test)
        self.lan_result = QLabel()
        self.lan_result.setObjectName("caption")
        self.lan_result.setWordWrap(True)
        self.lan_result.setTextInteractionFlags(Qt.TextSelectableByMouse)
        w = QWidget()
        wl = QVBoxLayout(w)
        wl.setContentsMargins(0, 0, 0, 0)
        wl.addWidget(self.lan_test_btn, 0, Qt.AlignLeft)
        wl.addWidget(self.lan_result)
        self.row_lan_test = card.add_row(None, w)

        # API
        self.provider = QComboBox()
        for k, (name, _u, _m) in API_PROVIDERS.items():
            self.provider.addItem(name, k)
        self.provider.currentIndexChanged.connect(self._provider_changed)
        self.row_provider = card.add_row("Nhà cung cấp", self.provider)
        self.api_url = QLineEdit()
        self.api_url.setPlaceholderText("Base URL")
        self.api_url.editingFinished.connect(lambda: self._set("api_base_url", self.api_url.text().strip()))
        self.row_api_url = card.add_row("Base URL", self.api_url, stacked=True)
        self.api_model = QLineEdit()
        self.api_model.editingFinished.connect(lambda: self._set("api_model", self.api_model.text().strip()))
        self.row_api_model = card.add_row("Model", self.api_model, stacked=True)
        self.api_key = QLineEdit()
        self.api_key.setEchoMode(QLineEdit.Password)
        self.api_key.editingFinished.connect(self._api_key_done)
        self.row_api_key = card.add_row("API key", self.api_key, stacked=True)

        self.language = QComboBox()
        for k, (name, _p) in LANGUAGES.items():
            self.language.addItem(name, k)
        self.language.currentIndexChanged.connect(
            lambda _i: self._set("language", self.language.currentData()))
        card.add_row("Ngôn ngữ gốc", self.language)
        self.names = QLineEdit()
        self.names.setPlaceholderText("Tên riêng giữ nguyên (cách nhau dấu phẩy)")
        self.names.editingFinished.connect(lambda: self._set("names", self.names.text().strip()))
        card.add_row(None, self.names)
        self.live_filter = ToggleSwitch()
        self.live_filter.toggled.connect(lambda on: self._set("live_filter", bool(on)))
        card.add_row("Lọc từ khi livestream", self.live_filter)
        self.translate_card = card
        lay.addWidget(card)

        # ---------------------------------------------------- Giọng đọc
        lay.addWidget(section("Giọng đọc"))
        card = Card()
        self.engine = QComboBox()
        self.engine.currentIndexChanged.connect(self._engine_changed)
        card.add_row("Bộ đọc", self.engine)
        self.voice = QComboBox()
        self.voice.currentIndexChanged.connect(self._voice_changed)
        self.row_voice = card.add_row("Giọng", self.voice)
        self.voice_missing = QLabel()
        self.voice_missing.setObjectName("warn")
        self.voice_missing.setWordWrap(True)
        install_voice = QPushButton("Cài giọng…")
        install_voice.setObjectName("plain")
        install_voice.clicked.connect(self.open_setup)
        self.install_voice_btn = install_voice
        w = QWidget()
        wl = QVBoxLayout(w)
        wl.setContentsMargins(0, 0, 0, 0)
        wl.addWidget(self.voice_missing)
        wl.addWidget(install_voice, 0, Qt.AlignLeft)
        self.row_voice_missing = card.add_row(None, w)
        self.overflow = QComboBox()
        for k, name in OVERFLOW.items():
            self.overflow.addItem(name, k)
        self.overflow.currentIndexChanged.connect(lambda _i: self._set("overflow", self.overflow.currentData()))
        card.add_row("Câu dài hơn khe", self.overflow, stacked=True)
        self.voice_card = card
        lay.addWidget(card)
        lay.addWidget(footnote("Giọng tự đọc nhanh hơn (tối đa ×1,3) cho vừa thời gian câu; vẫn dài thì đọc tràn sang "
                               "khoảng lặng, rồi cắt khi tới câu sau."))

        # ---------------------------------------------------- Model & dữ liệu
        lay.addWidget(section("Model & dữ liệu"))
        card = Card()
        self.data_label = QLabel()
        self.data_label.setObjectName("caption")
        self.data_label.setWordWrap(True)
        self.data_label.setTextInteractionFlags(Qt.TextSelectableByMouse)
        card.add_row(None, self.data_label)
        setup_btn = QPushButton("Cài đặt model & giọng…")
        setup_btn.clicked.connect(self.open_setup)
        card.add_row(None, setup_btn)
        self.cache_label = QLabel()
        self.cache_label.setObjectName("caption")
        clear = QPushButton("Xoá cache bản dịch")
        clear.setObjectName("plain")
        clear.clicked.connect(self._clear_cache)
        w = QWidget()
        wl = QHBoxLayout(w)
        wl.setContentsMargins(0, 0, 0, 0)
        wl.addWidget(self.cache_label)
        wl.addStretch(1)
        wl.addWidget(clear)
        card.add_row(None, w)
        lay.addWidget(card)
        lay.addStretch(1)
        return side

    # ================================================================== bên phải: lồng tiếng
    def _build_main(self) -> QWidget:
        main = QWidget()
        lay = QVBoxLayout(main)
        lay.setContentsMargins(28, 20, 28, 20)
        lay.setSpacing(10)

        eyebrow = QLabel("YOUTUBE · CHROME")
        eyebrow.setObjectName("eyebrow")
        title = QLabel("Lồng tiếng Việt")
        title.setObjectName("largeTitle")
        self.video_title = QLabel()
        self.video_title.setStyleSheet("font-size: 12pt; font-weight: 600;")
        self.video_title.setWordWrap(True)
        self.status_label = QLabel()
        self.status_label.setObjectName("status")
        self.status_label.setWordWrap(True)
        self.status_label.setTextInteractionFlags(Qt.TextSelectableByMouse)
        self.stats_label = QLabel()
        self.stats_label.setObjectName("caption")
        lay.addWidget(eyebrow)
        lay.addWidget(title)
        lay.addWidget(self.video_title)
        lay.addWidget(self.status_label)
        lay.addWidget(self.stats_label)

        # Phụ đề dán tay
        self.srt_box = QWidget()
        sl = QVBoxLayout(self.srt_box)
        sl.setContentsMargins(0, 0, 0, 0)
        self.srt_text = QPlainTextEdit()
        self.srt_text.setPlaceholderText('Dán nội dung file .srt / .vtt vào đây… (hoặc mở YouTube trong Chrome và bấm '
                                         '"Lồng tiếng video này")')
        self.srt_text.textChanged.connect(lambda: self.load_btn.setEnabled(bool(self.srt_text.toPlainText().strip())))
        open_btn = QPushButton("Mở file…")
        open_btn.clicked.connect(self._open_file)
        self.load_btn = QPushButton("Nạp phụ đề")
        self.load_btn.setObjectName("primary")
        self.load_btn.setEnabled(False)
        self.load_btn.clicked.connect(self._load_srt)
        row = QHBoxLayout()
        row.addWidget(open_btn)
        row.addStretch(1)
        row.addWidget(self.load_btn)
        sl.addWidget(self.srt_text, 1)
        sl.addLayout(row)
        lay.addWidget(self.srt_box, 1)

        # Khu đã nạp phụ đề
        self.loaded_box = QWidget()
        ll = QVBoxLayout(self.loaded_box)
        ll.setContentsMargins(0, 0, 0, 0)
        ll.setSpacing(10)
        actions = QHBoxLayout()
        self.retranslate_btn = QPushButton("Dịch lại")
        self.retranslate_btn.clicked.connect(self.c.retranslate)
        export = QPushButton("Xuất .srt tiếng Việt")
        export.clicked.connect(self._export)
        paste = QPushButton("Dán phụ đề khác")
        paste.clicked.connect(self._show_paste)
        actions.addWidget(self.retranslate_btn)
        actions.addWidget(export)
        actions.addStretch(1)
        actions.addWidget(paste)
        ll.addLayout(actions)

        bar = QHBoxLayout()
        self.play_btn = QPushButton("▶")
        self.play_btn.setObjectName("metal")
        self.play_btn.setFixedSize(44, 44)
        self.play_btn.clicked.connect(self.c.toggle_play)
        self.time_label = QLabel("0:00 / 0:00")
        self.time_label.setObjectName("time")
        self.seek_slider = QSlider(Qt.Horizontal)
        self.seek_slider.setRange(0, 1000)
        self.seek_slider.sliderPressed.connect(lambda: setattr(self, "_dragging", True))
        self.seek_slider.sliderReleased.connect(self._seek_released)
        self.rate = QComboBox()
        for label, r in (("0,75×", 0.75), ("1×", 1.0), ("1,25×", 1.25), ("1,5×", 1.5)):
            self.rate.addItem(label, r)
        self.rate.setCurrentIndex(1)
        self.rate.activated.connect(lambda _i: self.c.set_rate(self.rate.currentData()))
        bar.addWidget(self.play_btn)
        bar.addWidget(self.time_label)
        bar.addWidget(self.seek_slider, 1)
        bar.addWidget(self.rate)
        ll.addLayout(bar)

        self.count_label = QLabel()
        self.count_label.setObjectName("caption")
        ll.addWidget(self.count_label)
        self.cue_list = QListWidget()
        self.cue_list.setWordWrap(True)
        self.cue_list.setUniformItemSizes(False)
        self.cue_list.itemClicked.connect(lambda it: self.c.preview(self.cue_list.row(it)))
        ll.addWidget(self.cue_list, 1)
        lay.addWidget(self.loaded_box, 1)
        self.loaded_box.hide()
        return main

    # ================================================================== nạp cài đặt vào giao diện
    def _load_settings_into_ui(self):
        s = self.s
        self._building = True
        self.vol.set_value(s.volume)
        self.duck.set_value(s.duck_volume)
        self.speed.set_value(s.speed)
        self.compute.set_value(s.compute)
        self.remote_host.setText(s.remote_host)
        self.tier.set_value(s.tier)
        self._fill_local_models()
        self.lan_url.setText(s.lan_url)
        self.lan_model.setEditText(s.lan_model)
        if s.lan_model and self.lan_model.findText(s.lan_model) < 0:
            self.lan_model.addItem(s.lan_model)
            self.lan_model.setCurrentText(s.lan_model)
        self.lan_key.setText(s.lan_key)
        self.provider.setCurrentIndex(max(0, self.provider.findData(s.api_provider)))
        self.api_url.setText(s.api_base_url)
        self.api_model.setText(s.api_model)
        self.api_key.setText(s.api_key)
        self.language.setCurrentIndex(max(0, self.language.findData(s.language)))
        self.names.setText(s.names)
        self.live_filter.setChecked(s.live_filter)
        self.overflow.setCurrentIndex(max(0, self.overflow.findData(s.overflow)))
        self._fill_engines()
        self._building = False
        self._update_compute_rows()
        self._update_tier_rows()
        self._update_voice_rows()
        self._refresh_data_labels()

    def _fill_local_models(self):
        roots = self.s.data_roots()
        self.local_model.blockSignals(True)
        self.local_model.clear()
        for k, m in LOCAL_MODELS.items():
            self.local_model.addItem(m["title"] + ("" if llm_installed(roots, k) else " (chưa cài)"), k)
        self.local_model.setCurrentIndex(max(0, self.local_model.findData(self.s.local_model)))
        self.local_model.blockSignals(False)
        self._update_local_note()

    def _update_local_note(self):
        k = self.s.local_model
        ok = llm_installed(self.s.data_roots(), k)
        self.local_note.setText(LOCAL_MODELS[k]["note"] + ("" if ok else f"\nChưa cài {LOCAL_MODELS[k]['title']}."))
        self.install_model_btn.setVisible(not ok)

    def _fill_engines(self):
        c = self.c
        self.engine.blockSignals(True)
        self.engine.clear()
        if c.remote_mode:
            engines = c.link.engines()
            for k in ("piper", "vieneu"):
                e = engines.get(k)
                note = "" if (e and e.get("available")) else " (máy ngoài chưa cài)" if c.link.connected else ""
                self.engine.addItem(SPEECH_ENGINES[k] + note, k)
            self.engine.addItem("Giọng Windows (máy này)", "windows")
            self.engine.setCurrentIndex(max(0, self.engine.findData(self.s.remote_engine)))
            self._remote_voice_sig = self._voice_sig()
        else:
            avail = {"piper": c.piper.available, "vieneu": c.vieneu.available, "windows": WindowsSynth.available}
            for k, name in SPEECH_ENGINES.items():
                self.engine.addItem(name + ("" if avail[k] else " (chưa cài)"), k)
            self.engine.setCurrentIndex(max(0, self.engine.findData(self.s.voice_engine)))
        self.engine.blockSignals(False)
        self._fill_voices()

    def _voice_sig(self):
        """Đổi khi danh sách giọng của máy ngoài đổi (vừa kết nối, server vừa cài thêm giọng…)."""
        return (self.c.link.connected,
                tuple((k, bool(e.get("available")), tuple(v.get("id") for v in e.get("voices") or []))
                      for k, e in sorted(self.c.link.engines().items())))

    def _fill_voices(self):
        c, s = self.c, self.s
        far = c.remote_mode
        e = s.remote_engine if far else s.voice_engine
        self.voice.blockSignals(True)
        self.voice.clear()
        if e in ("piper", "vieneu"):
            synth = c.remote_synth if far else c.piper if e == "piper" else c.vieneu
            model = self.voice.model()
            for male, head in ((True, "Nam"), (False, "Nữ")):
                group = [v for v in synth.voices if v.male == male]
                if not group:
                    continue
                self.voice.addItem(f"— {head} —", None)
                if isinstance(model, QStandardItemModel):
                    model.item(self.voice.count() - 1).setEnabled(False)
                for v in group:
                    self.voice.addItem(f"{v.name} — {v.detail}" if v.detail else v.name, v.id)
            cur = s.remote_voice if far else s.piper_voice if e == "piper" else s.vieneu_voice
        else:
            self.voice.addItem("Mặc định", "")
            for name in WindowsSynth.voices():
                self.voice.addItem(name, name)
            cur = s.windows_voice
        i = self.voice.findData(cur)
        if i < 0:
            i = next((j for j in range(self.voice.count()) if self.voice.itemData(j) is not None), 0)
        self.voice.setCurrentIndex(i)
        self.voice.blockSignals(False)

    # ================================================================== cài đặt thay đổi
    def _set(self, name: str, value):
        if self._building or getattr(self.s, name) == value:
            return
        setattr(self.s, name, value)
        self.c.apply_settings()

    def _tier_changed(self, tier):
        self._set("tier", tier)
        self._update_tier_rows()

    def _update_tier_rows(self):
        far = self.s.compute == "remote"
        t = None if far else self.s.tier   # máy ngoài: bộ dịch do server chọn → ẩn các lựa chọn dịch trên máy này
        self.row_tier.setVisible(not far)
        self.row_remote_trans.setVisible(far)
        for r in (self.row_local, self.row_local_note):
            r.setVisible(t == "fast")
        for r in (self.row_lan_url, self.row_lan_model, self.row_lan_key, self.row_lan_test):
            r.setVisible(t == "lan")
        self.row_lan_found.setVisible(t == "lan" and self.lan_found.count() > 0)
        for r in (self.row_provider, self.row_api_url, self.row_api_model, self.row_api_key):
            r.setVisible(t == "api")
        self.translate_card.refresh_last()

    # ------------------------------------------------------------------ Máy ngoài (TA-LiveSub Server)
    def _compute_changed(self, value):
        if self._building or value == self.s.compute:
            return
        self.s.compute = value
        self.c.apply_settings()
        self._building = True
        self._fill_engines()
        self._building = False
        self._update_compute_rows()
        self._update_tier_rows()
        self._update_voice_rows()
        if value == "remote" and not self.s.remote_host and not self._remote_scanning:
            self._remote_scan()   # chưa có địa chỉ: tự dò luôn

    def _update_compute_rows(self):
        far = self.s.compute == "remote"
        for r in (self.row_remote_status, self.row_remote_host):
            r.setVisible(far)
        self.row_remote_found.setVisible(far and self.remote_found.count() > 0)
        self.compute_card.refresh_last()
        self._paint_remote()

    def _remote_host_done(self):
        raw = self.remote_host.text().strip()
        host = raw.split("://", 1)[-1].split("/", 1)[0].rsplit(":", 1)[0] if raw else ""
        if host != raw:
            self.remote_host.setText(host)
        if host != self.s.remote_host:
            self._set("remote_host", host)
            self._paint_remote()

    def _remote_scan(self):
        if self._remote_scanning:
            return
        self._remote_scanning = True
        self.remote_scan_btn.setEnabled(False)
        self.remote_scan_btn.setText("Đang tìm…")
        if not self.c.link.connected:
            self.remote_status.setText("Đang dò máy chạy TA-LiveSub Server trong mạng nhà (vài giây)…")

        def run():
            try:
                found = remote.scan()
            except Exception:   # noqa: BLE001
                found = []
            self.c.post(lambda: self._remote_scan_done(found))
        threading.Thread(target=run, daemon=True).start()

    def _remote_scan_done(self, found):
        self._remote_scanning = False
        self.remote_scan_btn.setEnabled(True)
        self.remote_scan_btn.setText("Tìm máy")
        self.remote_found.clear()
        for ip, w in found:
            name = "Máy này" if ip == "127.0.0.1" else (w.get("host") or ip)
            self.remote_found.addItem(f"{name} ({ip}) · server {w.get('version', '?')}", ip)
        if found and self.s.remote_host not in [ip for ip, _ in found]:
            i = next((k for k, (ip, _) in enumerate(found) if ip != "127.0.0.1"), 0)   # ưu tiên máy khác
            self.remote_found.setCurrentIndex(i)
            self._remote_pick_found(i)
        elif found:
            self.remote_found.setCurrentIndex(self.remote_found.findData(self.s.remote_host))
        self._update_compute_rows()
        if not found and not self.c.link.connected:
            self.remote_status.setObjectName("bad")
            self.remote_status.setText("Không thấy máy nào chạy TA-LiveSub Server. Kiểm tra máy đó đã mở server "
                                       "và cùng mạng nhà, hoặc gõ thẳng IP máy đó vào ô Địa chỉ.")
            _relook(self.remote_status)

    def _remote_pick_found(self, _i):
        ip = self.remote_found.currentData()
        if ip:
            self.remote_host.setText(ip)
            self._remote_host_done()

    def _on_link_changed(self):
        if self.c.remote_mode and self._voice_sig() != self._remote_voice_sig:
            self._building = True
            self._fill_engines()   # vừa kết nối / server đổi giọng → hiện danh sách giọng của server
            self._building = False
            self._update_voice_rows()
        self._paint_remote()

    def _paint_remote(self):
        s, c = self.s, self.c
        link = c.link
        w = link.welcome or {}
        t = w.get("translator") or {}
        name, state = t.get("name") or "?", t.get("state") or ""
        if s.compute != "remote":
            return
        if not s.remote_host:
            text, obj = "Nhập IP máy chạy TA-LiveSub Server, hoặc bấm Tìm máy.", "caption"
        elif link.connected:
            ping = ("" if link.ping_ms is None else f" · phản hồi {link.ping_ms:.0f} ms" if link.ping_ms >= 1
                    else " · phản hồi <1 ms")
            voices = ", ".join(f"{e.get('name', k)} {'✓' if e.get('available') else '✗ chưa cài'}"
                               for k, e in link.engines().items())
            text = (f"● Đã kết nối {w.get('host') or s.remote_host} ({s.remote_host}){ping}\n"
                    f"Dịch: {name}{' · ' + state if state else ''}\nGiọng: {voices or '—'}")
            obj = "ok"
            if not link.supports_chat:
                text += (f"\n⚠ Server bản {link.server_version or 'cũ'}: cài TA-LiveSub Server 1.2 trở lên "
                         "trên máy đó để TA-LiveDub dịch được.")
                obj = "warn"
        elif link.error:
            text, obj = f"● {link.error}. Đang thử nối lại…", "bad"
        else:
            text, obj = f"Đang kết nối {s.remote_host}…", "caption"
        if self.remote_status.text() != text:
            self.remote_status.setText(text)
        if self.remote_status.objectName() != obj:
            self.remote_status.setObjectName(obj)
            _relook(self.remote_status)
        if link.connected:
            warn = not t.get("installed", True) or state.startswith("Lỗi") or not link.supports_chat
            trans = (f"Dịch trên máy ngoài: {name}" + (f" · {state}" if state else "")
                     + ("" if warn else "\nĐổi bộ dịch trong cửa sổ TA-LiveSub Server trên máy đó."))
            obj = "warn" if warn else "caption"
        else:
            trans, obj = "Dịch trên máy ngoài (chưa kết nối).", "warn"
        if self.remote_trans.text() != trans:
            self.remote_trans.setText(trans)
        if self.remote_trans.objectName() != obj:
            self.remote_trans.setObjectName(obj)
            _relook(self.remote_trans)

    def _local_model_changed(self, _i):
        self._set("local_model", self.local_model.currentData())
        self._update_local_note()

    def _provider_changed(self, _i):
        if self._building:
            return
        self.s.switch_provider(self.provider.currentData())
        self._building = True
        self.api_url.setText(self.s.api_base_url)
        self.api_model.setText(self.s.api_model)
        self.api_key.setText(self.s.api_key)
        self._building = False
        self.c.apply_settings()

    def _api_key_done(self):
        Settings.set_secret(f"apiKey.{self.s.api_provider}", self.api_key.text().strip())
        self.c.warm_up_translator()

    def _engine_changed(self, _i):
        if self._building:
            return
        if self.c.remote_mode:
            self.s.remote_engine = self.engine.currentData()
        else:
            self.s.voice_engine = self.engine.currentData()
        self._fill_voices()
        self._update_voice_rows()
        self.c.apply_settings()

    def _voice_changed(self, _i):
        vid = self.voice.currentData()
        if vid is None or self._building:
            return
        if self.c.remote_mode:
            field = "windows_voice" if self.s.remote_engine == "windows" else "remote_voice"
        else:
            field = {"piper": "piper_voice", "vieneu": "vieneu_voice"}.get(self.s.voice_engine, "windows_voice")
        self._set(field, vid)

    def _update_voice_rows(self):
        e = self.s.voice_engine
        c = self.c
        missing = ""
        far = c.remote_mode
        self.install_voice_btn.setVisible(not far)
        if far:
            re_ = self.s.remote_engine
            if re_ == "windows":
                pass
            elif not c.link.connected:
                missing = "Chưa kết nối máy ngoài → tạm đọc bằng giọng trên máy này."
            elif not c.remote_synth.available:
                missing = ("Máy ngoài chưa cài giọng này → tạm đọc bằng giọng trên máy này. Cài giọng trong cửa sổ "
                           "TA-LiveSub Server trên máy đó (Cài đặt model…).")
        elif e == "piper" and not c.piper.available:
            missing = "Chưa cài giọng Piper → đang dùng giọng Windows."
        elif e == "vieneu" and not c.vieneu.available:
            missing = "Chưa cài giọng VieNeu → đang dùng giọng Windows."
        self.voice_missing.setText(missing)
        self.row_voice_missing.setVisible(bool(missing))
        self.row_voice.setVisible(not missing)
        self.voice_card.refresh_last()

    # ------------------------------------------------------------------ Máy khác (LM Studio)
    def _lan_url_done(self):
        raw = self.lan_url.text().strip()
        if not raw:
            self._set("lan_url", "")
            return
        url = remote_lm.normalize(raw)
        if not url:
            self.lan_result.setText("✗ Địa chỉ không hợp lệ. Ví dụ: 192.168.1.20 hoặc http://192.168.1.20:1234")
            return
        self.lan_url.setText(url)
        if url != self.s.lan_url:
            self._set("lan_url", url)
            self._lan_fetch_models()

    def _lan_scan(self):
        self.scan_btn.setEnabled(False)
        self.scan_btn.setText("Đang tìm…")
        self.lan_result.setText("Đang tìm LM Studio trong mạng nhà (vài giây)…")

        def run():
            found = remote_lm.scan()
            self.c.post(lambda: self._lan_scan_done(found))
        threading.Thread(target=run, daemon=True).start()

    def _lan_scan_done(self, found):
        self.scan_btn.setEnabled(True)
        self.scan_btn.setText("Tìm")
        self.lan_found.clear()
        for f in found:
            self.lan_found.addItem(f"{f.host}{' (máy này)' if f.is_this_pc else ''} · {f.models} model", f.base)
        if not found:
            self.lan_result.setText("Không thấy máy nào. Trên máy kia: mở LM Studio → Developer → bật "
                                    "\"Serve on Local Network\" và Start Server (cổng 1234).")
        else:
            self.lan_result.setText(f"Tìm thấy {len(found)} máy. Chọn một máy ở mục \"Máy tìm thấy\".")
            if not self.s.lan_url:
                self.lan_found.setCurrentIndex(0)
                self._lan_pick_found(0)
        self._update_tier_rows()

    def _lan_pick_found(self, _i):
        base = self.lan_found.currentData()
        if base:
            self.lan_url.setText(base)
            self._lan_url_done()

    def _lan_fetch_models(self):
        url = self.s.lan_url
        if not url:
            return
        key = self.lan_key.text().strip()
        self.lan_result.setText("Đang hỏi danh sách model…")

        def run():
            try:
                models = remote_lm.fetch_models(url, key)
                self.c.post(lambda: self._lan_models_done(models, ""))
            except Exception as e:   # noqa: BLE001
                msg = remote_lm.explain(e, url)
                self.c.post(lambda: self._lan_models_done([], msg))
        threading.Thread(target=run, daemon=True).start()

    def _lan_models_done(self, models, error):
        if error:
            self.lan_result.setText(f"✗ {error}")
            return
        cur = self.s.lan_model
        self.lan_model.blockSignals(True)
        self.lan_model.clear()
        for m in models:
            self.lan_model.addItem(m.id + (" (đang nạp)" if m.loaded else ""), m.id)
        i = self.lan_model.findData(cur)
        if i < 0 and models:
            loaded = [j for j, m in enumerate(models) if m.loaded]
            i = loaded[0] if loaded else 0
        self.lan_model.setCurrentIndex(max(0, i))
        self.lan_model.blockSignals(False)
        self.lan_result.setText(f"Máy này có {len(models)} model." if models else "Máy này chưa có model nào.")
        self._lan_model_done()

    def _lan_model_done(self, *_):
        i = self.lan_model.currentIndex()
        data = self.lan_model.itemData(i) if i >= 0 else None
        text = self.lan_model.currentText().strip()
        model = data if data and self.lan_model.itemText(i) == text else text.replace(" (đang nạp)", "")
        if model:
            self._set("lan_model", model)

    def _lan_test(self):
        url, model, key = self.s.lan_url, self.s.lan_model, self.lan_key.text().strip()
        if not url or not model:
            self.lan_result.setText("Nhập địa chỉ và chọn model trước.")
            return
        self.lan_test_btn.setEnabled(False)
        self.lan_result.setText("Đang dịch thử (lần đầu máy kia có thể phải nạp model, chờ chút)…")

        def run():
            out = remote_lm.test(url, model, key)
            self.c.post(lambda: (self.lan_result.setText(out), self.lan_test_btn.setEnabled(True)))
        threading.Thread(target=run, daemon=True).start()

    # ------------------------------------------------------------------ extension
    def show_extension_guide(self):
        ext = extension_dir()
        box = QMessageBox(self)
        box.setWindowTitle("Cài extension Chrome")
        box.setTextFormat(Qt.RichText)
        box.setText(
            "<b>Cài extension TA-LiveDub vào Chrome (một lần):</b><ol>"
            "<li>Mở trang <b>chrome://extensions</b> (dán vào thanh địa chỉ).</li>"
            "<li>Bật <b>Developer mode</b> ở góc trên bên phải.</li>"
            "<li>Bấm <b>Load unpacked</b> → chọn thư mục extension (nút \"Sao chép đường dẫn\" bên dưới, "
            "dán vào ô địa chỉ của hộp chọn thư mục).</li>"
            "<li>Ghim biểu tượng TA-LiveDub trên thanh Chrome (hình mảnh ghép), bấm vào nó → "
            "<b>Ghép đôi với app</b> → app hỏi thì bấm <b>Cho phép</b>.</li></ol>"
            f"Thư mục extension:<br><code>{ext}</code><br><br>"
            "Phụ đề dán tay (SRT) ở khung bên phải vẫn dùng được để thử.")
        copy = box.addButton("Sao chép đường dẫn", QMessageBox.ActionRole)
        open_ = box.addButton("Mở thư mục", QMessageBox.ActionRole)
        box.addButton("Đóng", QMessageBox.RejectRole)
        box.exec()
        if box.clickedButton() is copy:
            QGuiApplication.clipboard().setText(str(ext))
        elif box.clickedButton() is open_:
            open_path(ext)

    def _on_pair_request(self, ext_id: str, answer_box):
        self.raise_()
        self.activateWindow()
        ok = ask(self, "Ghép đôi extension Chrome",
                 f"Extension Chrome muốn kết nối với {APP_NAME}:\n{ext_id}\n\n"
                 "Chỉ bấm \"Cho phép\" nếu bạn vừa bấm \"Ghép đôi với app\" trong extension TA-LiveDub.",
                 "Cho phép", "Từ chối")
        answer_box.answer(ok)
        QTimer.singleShot(300, self._refresh_ext)

    def _unpair(self):
        self.c.bridge.unpair()
        self._refresh_ext()

    def _on_sockets(self, _n: int):
        self._refresh_ext()

    def _on_bridge_error(self, msg: str):
        self.ext_status.setText(f"⚠ {msg}")
        self.ext_status.setObjectName("bad")
        _relook(self.ext_status)

    def _refresh_ext(self):
        b = self.c.bridge
        if not b.running:
            return
        if b.socket_count:
            text, name = "● Đang kết nối với Chrome", "ok"
        elif b.paired_ext_id:
            text, name = "● Đã ghép đôi · chờ mở video YouTube trong Chrome", "caption"
        else:
            text, name = "○ Chưa ghép đôi. Cài extension rồi bấm \"Ghép đôi với app\" trong extension.", "warn"
        if self.ext_status.text() != text:
            self.ext_status.setText(text)
            self.ext_status.setObjectName(name)
            _relook(self.ext_status)
        self.unpair_btn.setVisible(bool(b.paired_ext_id))

    # ------------------------------------------------------------------ dữ liệu
    def open_setup(self, auto_keys: list[str] | None = None):
        dlg = SetupDialog(self.s.data_dir, self, auto_keys=auto_keys if isinstance(auto_keys, list) else None)
        dlg.dataChanged.connect(self._data_dir_changed)
        dlg.finished_install.connect(self._after_install)
        dlg.exec()
        self._after_install()

    def _data_dir_changed(self, path: str):
        if path != self.s.data_dir:
            self.s.data_dir = path
            self.s.save()
            self._refresh_data_labels()

    def _after_install(self):
        self.c.reload_voices()
        self._building = True
        self._fill_local_models()
        self._fill_engines()
        self._building = False
        self._update_voice_rows()
        self.c.apply_settings()
        self.c.warm_up_translator()
        self._refresh_data_labels()

    def _refresh_data_labels(self):
        roots = self.s.data_roots()
        text = f"Thư mục dữ liệu: {roots[0]}"
        if len(roots) > 1:
            text += f"\nDùng chung model / giọng của TA-LiveSub: {roots[1]}"
        self.data_label.setText(text)
        self.cache_label.setText(f"Cache: {fmt_bytes(dir_bytes(cache_dir() / 'translations'))}")

    def _clear_cache(self):
        d = cache_dir() / "translations"
        if not ask(self, "Xoá cache bản dịch",
                   "Xoá toàn bộ bản dịch đã lưu? Video xem lại sẽ phải dịch lại từ đầu.", "Xoá", "Huỷ"):
            return
        shutil.rmtree(d, ignore_errors=True)
        self.c.status = "Đã xoá cache bản dịch."
        self._refresh_data_labels()

    # ------------------------------------------------------------------ phụ đề dán tay
    def _open_file(self):
        path, _ = QFileDialog.getOpenFileName(self, "Mở phụ đề", str(Path.home()),
                                              "Phụ đề (*.srt *.vtt *.json *.json3 *.txt);;Mọi file (*)")
        if not path:
            return
        try:
            raw = Path(path).read_bytes()
            text = raw.decode("utf-8-sig", errors="replace")
        except OSError as e:
            QMessageBox.warning(self, "Không mở được file", str(e))
            return
        if self.c.load_text(text, Path(path).stem):
            self.srt_text.clear()
            self._pasting = False
            self._cues_dirty = True

    def _load_srt(self):
        if self.c.load_text(self.srt_text.toPlainText(), "Phụ đề dán tay"):
            self.srt_text.clear()
            self._pasting = False
            self._cues_dirty = True

    def _show_paste(self):
        self._pasting = True
        self.loaded_box.hide()
        self.srt_box.show()
        self.srt_text.setFocus()

    def _export(self):
        srt = self.c.export_srt()
        if not srt:
            return
        name = (self.c.title or "phu-de").strip()
        name = "".join(ch for ch in name if ch not in '\\/:*?"<>|')[:80] or "phu-de"
        path, _ = QFileDialog.getSaveFileName(self, "Xuất phụ đề tiếng Việt", str(Path.home() / f"{name}.vi.srt"),
                                              "Phụ đề SRT (*.srt)")
        if path:
            Path(path).write_text(srt, "utf-8")
            self.c.status = f"Đã lưu {Path(path).name}"

    def _seek_released(self):
        self._dragging = False
        self.c.seek(self.seek_slider.value() / 1000 * self.c.duration)

    # ================================================================== cập nhật từ controller
    def _on_status(self, text: str):
        self.status_label.setText(text)

    def _on_changed(self):
        if self.c.source == "chrome" and self._pasting:   # Chrome bắt đầu lồng tiếng → về danh sách câu
            self._pasting = False
            self._cues_dirty = True
        self._refresh_ext()
        self.video_title.setText(self.c.title)
        if self.c.piper and (self.engine.count() == 0):
            self._fill_engines()

    def _on_cues_changed(self):
        self._cues_dirty = True

    def _cue_text(self, i: int, cue) -> str:
        if cue.state == SKIPPED:
            vi = "(không đọc)"
        elif cue.state == PENDING or cue.translation is None:
            vi = "…"
        else:
            vi = self.c.display_text(cue) or ""
        return f"{time_short(cue.start)}   {cue.source}\n→ {vi}"

    def _sync_cue_list(self):
        cues = self.c.cues
        lst = self.cue_list
        if len(cues) != self._cue_count:
            self._cue_count = len(cues)
            self._last_speaking = None
            lst.clear()
            for i, cue in enumerate(cues):
                lst.addItem(QListWidgetItem(self._cue_text(i, cue)))
        else:
            for i, cue in enumerate(cues):
                it = lst.item(i)
                t = self._cue_text(i, cue)
                if it.text() != t:
                    it.setText(t)
        show_list = bool(cues) and not self._pasting
        self.srt_box.setVisible(not show_list)
        self.loaded_box.setVisible(show_list)

    def _refresh_live(self):
        c = self.c
        if self._cues_dirty:
            self._cues_dirty = False
            self._sync_cue_list()
        # Câu đang đọc: tô vàng nhạt và cuộn tới.
        sp = c.speaking_index
        if sp != self._last_speaking:
            if self._last_speaking is not None and self._last_speaking < self.cue_list.count():
                self.cue_list.item(self._last_speaking).setBackground(QBrush())
            if sp is not None and sp < self.cue_list.count():
                it = self.cue_list.item(sp)
                it.setBackground(QBrush(QColor(240, 162, 74, 60)))
                self.cue_list.scrollToItem(it, QListWidget.PositionAtCenter)
            self._last_speaking = sp
        now, dur = c.clock.time(), c.duration
        self.time_label.setText(f"{time_short(now)} / {time_short(dur)}")
        if not self._dragging:
            self.seek_slider.blockSignals(True)
            self.seek_slider.setValue(int(min(1.0, now / dur) * 1000))
            self.seek_slider.blockSignals(False)
        self.play_btn.setText("❚❚" if c.clock.playing else "▶")
        rate_i = self.rate.findData(round(c.clock.rate, 2))
        if rate_i >= 0 and rate_i != self.rate.currentIndex() and not self.rate.view().isVisible():
            self.rate.setCurrentIndex(rate_i)
        total = len(c.cues)
        self.count_label.setText(f"{total} câu · bấm một câu để nghe" if c.source == "manual"
                                 else f"{total} câu · bấm một câu để tua video tới đó")
        parts = []
        if total:
            parts.append(f"Đã dịch {c.translated_count}/{total}")
            parts.append(f"có sẵn giọng {c.voiced_ahead} câu tới")
        if c.lag_text:
            parts.append(c.lag_text)
        self.stats_label.setText(" · ".join(parts))
        self.retranslate_btn.setEnabled(bool(total))

    def closeEvent(self, e):
        self._timer.stop()
        try:
            self.c.shutdown()
        finally:
            super().closeEvent(e)
