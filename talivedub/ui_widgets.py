"""Thành phần giao diện: công tắc gạt, nút phân đoạn, thẻ nhóm (chép từ TA-LiveSub bản Windows)."""
from PySide6.QtCore import QEasingCurve, QPropertyAnimation, QRectF, QSize, Qt, Property, Signal
from PySide6.QtGui import QColor, QPainter
from PySide6.QtWidgets import (QAbstractButton, QButtonGroup, QFrame, QGraphicsDropShadowEffect, QHBoxLayout,
                               QLabel, QPushButton, QSizePolicy, QVBoxLayout, QWidget)

from . import theme


# ======================================================================= iOS controls

class ToggleSwitch(QAbstractButton):
    """Công tắc gạt kiểu iOS (màu vàng khi bật), có hiệu ứng trượt."""

    def __init__(self, parent=None):
        super().__init__(parent)
        self.setCheckable(True)
        self.setCursor(Qt.PointingHandCursor)
        self._pos = 0.0
        self._anim = QPropertyAnimation(self, b"knob", self)
        self._anim.setDuration(180)
        self._anim.setEasingCurve(QEasingCurve.OutCubic)
        self.toggled.connect(self._animate)

    def sizeHint(self):
        return QSize(51, 31)

    def _get(self):
        return self._pos

    def _set(self, v):
        self._pos = v
        self.update()

    knob = Property(float, _get, _set)

    def _animate(self, on):
        self._anim.stop()
        self._anim.setStartValue(self._pos)
        self._anim.setEndValue(1.0 if on else 0.0)
        self._anim.start()

    def setChecked(self, on):   # đặt từ code: không cần hiệu ứng
        super().setChecked(on)
        self._anim.stop()
        self._pos = 1.0 if on else 0.0
        self.update()

    def paintEvent(self, _):
        p = theme.current()
        g = QPainter(self)
        g.setRenderHint(QPainter.Antialiasing)
        w, h = 51, 31
        g.translate((self.width() - w) / 2, (self.height() - h) / 2)
        off, on = QColor(p.switch_off), QColor(p.accent)
        t = self._pos
        track = QColor(int(off.red() + (on.red() - off.red()) * t), int(off.green() + (on.green() - off.green()) * t),
                       int(off.blue() + (on.blue() - off.blue()) * t))
        if not self.isEnabled():
            track.setAlpha(110)
        g.setPen(Qt.NoPen)
        g.setBrush(track)
        g.drawRoundedRect(QRectF(0, 0, w, h), h / 2, h / 2)
        x = 2 + t * (w - h)
        g.setBrush(QColor(0, 0, 0, 30))
        g.drawEllipse(QRectF(x, 3, h - 4, h - 4))
        g.setBrush(QColor("white"))
        g.drawEllipse(QRectF(x, 2, h - 4, h - 4))


class SegmentedControl(QWidget):
    """Nút phân đoạn kiểu iOS. items: [(nhãn, giá trị)]."""
    changed = Signal(object)

    def __init__(self, items, parent=None):
        super().__init__(parent)
        self.setObjectName("segmented")
        self._values = [v for _, v in items]
        self._group = QButtonGroup(self)
        self._group.setExclusive(True)
        lay = QHBoxLayout(self)
        lay.setContentsMargins(2, 2, 2, 2)
        lay.setSpacing(2)
        for i, (label, _) in enumerate(items):
            b = QPushButton(label)
            b.setCheckable(True)
            b.setCursor(Qt.PointingHandCursor)
            b.setObjectName("segment")
            b.setSizePolicy(QSizePolicy.Expanding, QSizePolicy.Fixed)
            self._group.addButton(b, i)
            lay.addWidget(b)
        self._group.idClicked.connect(lambda i: self.changed.emit(self._values[i]))
        self.restyle()

    def restyle(self):
        p = theme.current()
        self.setStyleSheet(f"""
            QWidget#segmented {{ background: {p.segment_bg}; border-radius: 9px; }}
            QPushButton#segment {{ background: transparent; color: {p.secondary}; border: none; border-radius: 7px;
                                   padding: 5px 8px; font-weight: 500; }}
            QPushButton#segment:checked {{ background: {p.segment_on}; color: {p.text}; font-weight: 600;
                                           border: 1px solid rgba(255,255,255,0.10); }}
        """)
        self.setAttribute(Qt.WA_StyledBackground, True)

    def set_value(self, value):
        if value in self._values:
            self._group.button(self._values.index(value)).setChecked(True)

    def value(self):
        i = self._group.checkedId()
        return self._values[i] if i >= 0 else None


class Card(QFrame):
    """Thẻ nhóm kiểu "inset grouped" của iOS: các dòng cách nhau bằng đường kẻ mảnh."""

    def __init__(self, parent=None):
        super().__init__(parent)
        self.setObjectName("card")
        self.lay = QVBoxLayout(self)
        self.lay.setContentsMargins(0, 0, 0, 0)
        self.lay.setSpacing(0)
        self.rows: list[QFrame] = []

    def add_row(self, label: str | None, widget: QWidget | None = None, stacked=False) -> QFrame:
        """Một dòng: nhãn bên trái, điều khiển bên phải (stacked=True: điều khiển xuống dòng dưới)."""
        row = QFrame()
        row.setObjectName("row")
        box = QVBoxLayout(row) if stacked else QHBoxLayout(row)
        box.setContentsMargins(16, 9, 16, 9)
        box.setSpacing(6 if stacked else 12)
        if label:
            lbl = QLabel(label)
            lbl.setObjectName("rowLabel")
            box.addWidget(lbl, 0 if not stacked else 0)
        if widget is not None:
            if not stacked and label:
                box.addStretch(1)
            box.addWidget(widget, 1 if (stacked or not label) else 0)
        self.lay.addWidget(row)
        self.rows.append(row)
        self.refresh_last()
        return row

    def refresh_last(self):
        visible = [r for r in self.rows if not r.isHidden()]
        for r in self.rows:
            r.setProperty("last", r is (visible[-1] if visible else None))
            r.style().unpolish(r)
            r.style().polish(r)


def section(title: str) -> QLabel:
    lbl = QLabel(title.upper())
    lbl.setObjectName("sectionTitle")
    return lbl


def footnote(text: str) -> QLabel:
    lbl = QLabel(text)
    lbl.setObjectName("footnote")
    lbl.setWordWrap(True)
    return lbl


def soft_shadow(w: QWidget, blur=24, alpha=40, dy=4):
    eff = QGraphicsDropShadowEffect(w)
    eff.setBlurRadius(blur)
    eff.setOffset(0, dy)
    eff.setColor(QColor(0, 0, 0, alpha))
    w.setGraphicsEffect(eff)


