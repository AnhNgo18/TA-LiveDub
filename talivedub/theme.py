"""Giao diện tối kiểu "kính đen kim loại" giống bản Mac: nền đen, thẻ xám than, điểm nhấn vàng hổ phách #F0A24A.

Luôn dùng nền tối (không theo chế độ sáng của Windows) để giống hệt app Mac.
"""
import sys
from dataclasses import dataclass

from PySide6.QtGui import QFont


@dataclass(frozen=True)
class Palette:
    dark: bool
    bg: str            # nền cửa sổ
    card: str          # thẻ nhóm
    fill: str          # ô nhập, nút xám
    fill_strong: str
    sep: str           # đường kẻ mảnh
    text: str
    secondary: str
    tertiary: str
    accent: str        # vàng hổ phách
    green: str
    red: str
    yellow: str
    orange: str
    switch_off: str
    segment_bg: str
    segment_on: str
    metal: str         # gradient chữ / nút kim loại (dùng trong qlineargradient)


DARK = Palette(True, "#0B0B0D", "#151518", "rgba(255,255,255,0.07)", "rgba(255,255,255,0.12)",
               "rgba(255,255,255,0.08)", "#F2F2F4", "rgba(235,235,245,0.60)", "rgba(235,235,245,0.30)",
               "#F0A24A", "#32D74B", "#FF453A", "#FFD60A", "#FF9F0A", "#3A3A3F", "#1B1B1F", "#3A3A40",
               "stop:0 #FFFFFF, stop:0.45 #C9CDD4, stop:0.55 #7D828C, stop:1 #E4E6EA")


def current() -> Palette:
    return DARK


def app_font() -> QFont:
    f = QFont()
    if sys.platform == "win32":
        f.setFamilies(["Segoe UI Variable Text", "Segoe UI", "Arial"])
    else:
        f.setFamilies([".AppleSystemUIFont", "SF Pro Text", "Helvetica Neue"])
    f.setPointSizeF(10)
    f.setHintingPreference(QFont.PreferNoHinting)
    return f


def stylesheet(p: Palette, chevron: str = "") -> str:
    return f"""
* {{ color: {p.text}; outline: none; }}
QMainWindow, QDialog, QWidget#page {{
    background: qlineargradient(x1:0, y1:0, x2:0, y2:1, stop:0 #0B0B0D, stop:1 #050506);
}}
QWidget#sidebar {{ background: rgba(255,255,255,0.025); border-right: 1px solid {p.sep}; }}
QScrollArea, QScrollArea > QWidget > QWidget {{ background: transparent; border: none; }}
QLabel {{ background: transparent; }}

QLabel#largeTitle {{ font-size: 21pt; font-weight: 700; }}
QLabel#eyebrow {{ color: {p.accent}; font-size: 8.5pt; font-weight: 700; letter-spacing: 2px; }}
QLabel#sectionTitle {{ color: {p.secondary}; font-size: 8.5pt; padding: 14px 16px 6px 16px; }}
QLabel#footnote {{ color: {p.secondary}; font-size: 8.5pt; padding: 6px 16px 0 16px; }}
QLabel#caption {{ color: {p.secondary}; font-size: 8.5pt; }}
QLabel#rowLabel {{ font-size: 10pt; }}
QLabel#value {{ color: {p.secondary}; }}
QLabel#status {{ color: {p.text}; font-size: 10pt; }}
QLabel#warn {{ color: {p.orange}; font-size: 8.5pt; }}
QLabel#ok {{ color: {p.green}; font-size: 9pt; }}
QLabel#bad {{ color: {p.red}; font-size: 9pt; }}
QLabel#time {{ color: {p.secondary}; font-family: Consolas, Menlo, monospace; }}

QFrame#card {{ background: {p.card}; border: 1px solid {p.sep}; border-radius: 12px; }}
QFrame#row {{ background: transparent; border: none; border-bottom: 1px solid {p.sep}; }}
QFrame#row[last="true"] {{ border-bottom: none; }}

QLineEdit, QSpinBox, QComboBox, QPlainTextEdit {{
    background: {p.fill}; border: none; border-radius: 8px; padding: 6px 10px; min-height: 18px;
    selection-background-color: {p.accent}; selection-color: black;
}}
QPlainTextEdit {{ font-family: Consolas, Menlo, monospace; font-size: 9pt; }}
QLineEdit:focus, QSpinBox:focus, QPlainTextEdit:focus {{ background: {p.fill_strong}; }}
QComboBox::drop-down {{ border: none; width: 22px; }}
QComboBox::down-arrow {{ image: url("{chevron}"); width: 12px; height: 12px; }}
QComboBox QAbstractItemView {{
    background: {p.card}; border: 1px solid {p.sep}; border-radius: 10px; padding: 4px;
    selection-background-color: {p.accent}; selection-color: black;
}}

QPushButton {{
    background: {p.fill}; color: {p.text}; border: 1px solid {p.sep}; border-radius: 10px;
    padding: 7px 16px; font-weight: 600;
}}
QPushButton:hover {{ background: {p.fill_strong}; }}
QPushButton:disabled {{ color: {p.tertiary}; }}
QPushButton#plain {{ background: transparent; color: {p.accent}; border: none; padding: 4px 6px; }}
QPushButton#plain:hover {{ background: {p.fill}; }}
QPushButton#primary {{
    background: qlineargradient(x1:0, y1:0, x2:0, y2:1, stop:0 #F7B866, stop:1 #E08A2C);
    color: #1A1206; border: none; border-radius: 14px; padding: 11px 18px; font-size: 11pt;
}}
QPushButton#primary:disabled {{ background: {p.fill_strong}; color: {p.secondary}; }}
QPushButton#metal {{
    background: qlineargradient(x1:0, y1:0, x2:0, y2:1, {p.metal});
    color: #111114; border: none; border-radius: 22px; font-size: 14pt; padding: 0;
}}
QPushButton#danger {{ background: {p.red}; color: white; border: none; border-radius: 14px; padding: 11px 18px; }}
QPushButton#tinted {{ border-radius: 14px; padding: 11px 18px; font-size: 11pt; }}

QSlider {{ min-height: 26px; background: transparent; }}
QSlider::groove:horizontal {{ height: 4px; background: {p.fill_strong}; border-radius: 2px; }}
QSlider::sub-page:horizontal {{ background: {p.accent}; border-radius: 2px; }}
QSlider::handle:horizontal {{
    background: qlineargradient(x1:0, y1:0, x2:0, y2:1, {p.metal});
    width: 20px; height: 20px; margin: -8px 0; border-radius: 10px;
}}

QProgressBar {{ background: {p.fill_strong}; border: none; border-radius: 3px; max-height: 6px; }}
QProgressBar::chunk {{ background: {p.accent}; border-radius: 3px; }}

QListWidget {{ background: {p.card}; border: 1px solid {p.sep}; border-radius: 12px; padding: 4px 0; }}
QListWidget::item {{ padding: 8px 12px; border-bottom: 1px solid {p.sep}; }}
QListWidget::item:selected {{ background: rgba(240,162,74,0.16); color: {p.text}; }}

QScrollBar:vertical {{ background: transparent; width: 8px; margin: 4px 1px; }}
QScrollBar::handle:vertical {{ background: {p.tertiary}; border-radius: 3px; min-height: 30px; }}
QScrollBar::add-line, QScrollBar::sub-line, QScrollBar::add-page, QScrollBar::sub-page {{ background: none; height: 0; }}
QToolTip {{ background: {p.card}; color: {p.text}; border: 1px solid {p.sep}; border-radius: 6px; padding: 4px 8px; }}
QMessageBox {{ background: {p.bg}; }}
"""


def apply(app) -> Palette:
    p = current()
    app.setFont(app_font())
    from . import resources
    app.setStyleSheet(stylesheet(p, resources.path("chevron.svg").as_posix()))
    return p
