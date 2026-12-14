"""Danh sách câu của một video: tìm câu theo thời gian, lưu / đọc cache bản dịch (port từ Cue.swift, CueStore.swift).

File cache cùng định dạng với bản Mac (JSON: videoId, model, items[start, source, translation, premium]).
"""
import bisect
import json
import re
from dataclasses import dataclass
from pathlib import Path

from .textutil import normalize, time_srt

PENDING, TRANSLATED, PREMIUM, SKIPPED = "pending", "translated", "premium", "skipped"


@dataclass
class Cue:
    id: int
    start: float
    end: float
    source: str
    translation: str | None = None
    state: str = PENDING

    @property
    def duration(self) -> float:
        return max(0.0, self.end - self.start)

    @property
    def is_translated(self) -> bool:
        return self.state in (TRANSLATED, PREMIUM)


class CueStore:
    def __init__(self, video_id: str, title: str, cues: list[Cue]):
        self.video_id = video_id
        self.title = title
        self.cues = sorted(cues, key=lambda c: c.start)
        for i, c in enumerate(self.cues):
            c.id = i
        self._ends = [c.end for c in self.cues]   # thời gian không đổi sau khi nạp

    def __len__(self):
        return len(self.cues)

    def __getitem__(self, i) -> Cue:
        return self.cues[i]

    @property
    def translated_count(self) -> int:
        return sum(1 for c in self.cues if c.is_translated or c.state == SKIPPED)

    def index_at_or_after(self, t: float) -> int:
        """Chỉ số câu đầu tiên có end > t (câu đang nói hoặc sắp nói tại t)."""
        return bisect.bisect_right(self._ends, t)

    def cue_at(self, t: float) -> Cue | None:
        i = self.index_at_or_after(t)
        if i < len(self.cues) and self.cues[i].start <= t:
            return self.cues[i]
        return None

    def export_srt(self) -> str:
        out, n = [], 1
        for c in self.cues:
            if c.state == SKIPPED:
                continue
            out.append(f"{n}\n{time_srt(c.start)} --> {time_srt(c.end)}\n{c.translation or c.source}\n")
            n += 1
        return "\n".join(out)

    # ------------------------------------------------------------------ cache bản dịch
    @staticmethod
    def cache_path(cache_dir: Path, video_id: str, model: str) -> Path:
        safe = lambda s: re.sub(r"[^\w\-]", "_", s)   # noqa: E731
        return cache_dir / "translations" / f"{safe(video_id)}__{safe(model)}.json"

    @staticmethod
    def _key(start: float, source: str) -> str:
        return f"{int(round(start * 10))}|{normalize(source)}"

    def save_cache(self, cache_dir: Path, model: str):
        items = [{"start": c.start, "source": c.source, "translation": c.translation, "premium": c.state == PREMIUM}
                 for c in self.cues if c.is_translated and c.translation is not None]
        if not items:
            return
        path = self.cache_path(cache_dir, self.video_id, model)
        path.parent.mkdir(parents=True, exist_ok=True)
        tmp = path.with_suffix(".tmp")
        tmp.write_text(json.dumps({"videoId": self.video_id, "model": model, "items": items}, ensure_ascii=False), "utf-8")
        tmp.replace(path)

    def load_cache(self, cache_dir: Path, model: str) -> int:
        try:
            data = json.loads(self.cache_path(cache_dir, self.video_id, model).read_text("utf-8"))
        except (OSError, ValueError):
            return 0
        m = {self._key(it["start"], it["source"]): it for it in data.get("items", [])}
        n = 0
        for c in self.cues:
            it = m.get(self._key(c.start, c.source))
            if it:
                c.translation = it["translation"]
                c.state = PREMIUM if it.get("premium") else TRANSLATED
                n += 1
        return n
