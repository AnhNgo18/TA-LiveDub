"""Xử lý chữ: đọc phụ đề (SRT / WebVTT / json3), ghép câu, nhận tiếng động, kiểm tra bản dịch, lọc từ livestream.

Port từ bản Mac: CaptionParser.swift, SentenceMerger.swift, Quality.swift, WordFilter.swift, BatchTranslator.isSoundTag.
"""
import json
import re
import unicodedata
from dataclasses import dataclass


# ======================================================================= thời gian

def time_short(t: float) -> str:
    """75.5 → "01:15.5"; có giờ thì "1:02:03.0"."""
    s = max(0.0, t)
    h, m = int(s) // 3600, (int(s) % 3600) // 60
    sec = s - (h * 3600 + m * 60)
    return f"{h}:{m:02d}:{sec:04.1f}" if h else f"{m:02d}:{sec:04.1f}"


def time_srt(t: float) -> str:
    ms = int(round(max(0.0, t) * 1000))
    return f"{ms // 3_600_000:02d}:{(ms // 60_000) % 60:02d}:{(ms // 1000) % 60:02d},{ms % 1000:03d}"


def normalize(s: str) -> str:
    return " ".join(s.lower().split())


# ======================================================================= đọc phụ đề

@dataclass
class Fragment:
    """Một mẩu chữ có mốc thời gian riêng (phụ đề tự sinh có từng mẩu 1–3 từ)."""
    start: float
    end: float
    text: str


_ENTITIES = {"&amp;": "&", "&lt;": "<", "&gt;": ">", "&quot;": '"', "&#39;": "'", "&nbsp;": " "}


def clean(s: str) -> str:
    """Bỏ thẻ <i>, <c>, {\\an8}, HTML entity, ">>" đổi người nói, khoảng trắng thừa."""
    t = re.sub(r"<[^>]*>", "", s)
    t = re.sub(r"\{\\[^}]*\}", "", t)
    for k, v in _ENTITIES.items():
        t = t.replace(k, v)
    # ">>" / "»" YouTube dùng để đánh dấu đổi người nói: không phải lời thoại (không thì giọng đọc "lớn hơn lớn hơn").
    t = re.sub(r">{2,}|»", " ", t)
    return " ".join(t.split())


def parse_time(s: str) -> float | None:
    """ "01:02:03,456" | "02:03.456" → giây."""
    comps = s.strip().replace(",", ".").split(":")
    if not 2 <= len(comps) <= 3:
        return None
    total = 0.0
    for c in comps:
        try:
            total = total * 60 + float(c)
        except ValueError:
            return None
    return total


def _parse_range(line: str):
    parts = line.split("-->")
    if len(parts) != 2:
        return None
    a = parts[0].strip()
    b = (parts[1].strip().split() or [""])[0]   # WebVTT có thể kèm "align:start"
    s, e = parse_time(a), parse_time(b)
    return (s, e) if s is not None and e is not None else None


def parse_captions(text: str) -> list[tuple[float, float, str]]:
    """SRT / WebVTT / json3 → [(start, end, text)]."""
    t = text.strip()
    if t.startswith("{"):
        return _parse_json3(t)
    lines = t.replace("\r\n", "\n").replace("\r", "\n").split("\n")
    out, i = [], 0
    while i < len(lines):
        line = lines[i]
        rng = _parse_range(line) if "-->" in line else None
        if not rng:
            i += 1
            continue
        i += 1
        body = []
        while i < len(lines) and lines[i].strip() and "-->" not in lines[i]:
            body.append(lines[i])
            i += 1
        # Dòng cuối có thể là số thứ tự của khối sau (thiếu dòng trống).
        if body and i < len(lines) and "-->" in lines[i] and body[-1].strip().isdigit():
            body.pop()
        txt = clean(" ".join(body))
        if txt and rng[1] > rng[0]:
            out.append((rng[0], rng[1], txt))
    return out


def _parse_json3(text: str):
    try:
        events = json.loads(text).get("events") or []
    except ValueError:
        return []
    out = []
    for ev in events:
        segs = ev.get("segs")
        if not segs or "tStartMs" not in ev:
            continue
        t0 = float(ev["tStartMs"])
        dur = float(ev.get("dDurationMs") or 2000)
        txt = clean("".join(s.get("utf8", "") for s in segs))
        if txt:
            out.append([t0 / 1000, (t0 + dur) / 1000, txt])
    for i in range(len(out) - 1):
        if out[i][1] > out[i + 1][0]:
            out[i][1] = max(out[i][0] + 0.2, out[i + 1][0])
    return [tuple(x) for x in out]


# ======================================================================= tiếng động / ghép câu

def _is_punct_or_space(c: str) -> bool:
    return c.isspace() or unicodedata.category(c).startswith("P")


def is_sound_tag(text: str) -> bool:
    """ "[Music]", "♪♪", "(laughs)", "[Applause]" → không phải lời thoại."""
    t = re.sub(r"\[[^\]]*\]|\([^)]*\)", "", text).replace("♪", "").replace("♫", "")
    return all(_is_punct_or_space(c) for c in t)


_ENDERS = set(".?!。？！…")


def merge_sentences(fragments: list[Fragment], cjk=False, gap=0.6, max_seconds=12.0, max_words=25):
    """Ghép mẩu phụ đề thành câu trọn vẹn để dịch và đọc → [(start, end, text)].
    Ngắt câu khi: khoảng lặng ≥ gap; mẩu trước kết thúc bằng dấu câu; câu quá dài."""
    out, cur = [], []

    def join(parts):
        s = ("" if cjk else " ").join(parts)
        return " ".join(s.split())

    def words(parts):
        if cjk:
            return len("".join(parts)) // 2
        return sum(len(p.split()) for p in parts)

    def flush():
        if cur:
            text = join([f.text for f in cur])
            if text:
                out.append((cur[0].start, cur[-1].end, text))
            cur.clear()

    for f in fragments:
        t = f.text.strip()
        if not t:
            continue
        if is_sound_tag(t):   # tiếng động đứng riêng một câu
            flush()
            cur.append(Fragment(f.start, f.end, t))
            flush()
            continue
        if cur:
            silence = f.start - cur[-1].end
            last = cur[-1].text.strip()
            ended = bool(last) and last[-1] in _ENDERS
            if silence >= gap or ended or f.end - cur[0].start > max_seconds or words([x.text for x in cur]) >= max_words:
                flush()
        cur.append(Fragment(f.start, f.end, t))
    flush()
    return out


def merge_manual(fragments: list[Fragment], cjk=False):
    """Phụ đề tay: mỗi dòng thường là nửa câu → ghép nhẹ hơn để giọng đọc liền mạch."""
    return merge_sentences(fragments, cjk=cjk, gap=0.25, max_seconds=8, max_words=22)


def is_line_level(fragments: list[Fragment], cjk=False) -> bool:
    """Phụ đề tự sinh mà mỗi mẩu là cả một dòng (không có mốc từng từ), thay vì 1–3 từ một mẩu."""
    if len(fragments) < 3:
        return False
    if cjk:
        sizes = sorted(len(f.text.strip()) // 2 for f in fragments)
    else:
        sizes = sorted(len(f.text.split()) for f in fragments)
    return sizes[len(sizes) // 2] >= 5


_SPLIT_RE = re.compile(r"(?<=[.?!。？！…])\s+")
_CJK_SPLIT_RE = re.compile(r"(?<=[。？！])")


def split_lines(fragments: list[Fragment], cjk=False) -> list[Fragment]:
    """Phụ đề tự sinh theo dòng: dòng YouTube thường cắt ngang câu ("anh đã ăn cơm chưa cơm hôm nay" | "rất là ngon").
    - Extension chỉ cho mỗi dòng dài ~1 s (vì tưởng là mẩu cuối của dòng) → nối đuôi dòng tới lúc dòng sau hiện,
      để không bị tưởng là khoảng lặng.
    - Dòng chứa cuối câu này và đầu câu sau → tách ở dấu câu, chia thời gian theo số chữ.
    Sau đó merge_sentences ghép lại thành câu trọn vẹn."""
    frags = sorted((f for f in fragments if f.text.strip()), key=lambda f: f.start)
    out: list[Fragment] = []
    for i, f in enumerate(frags):
        text = " ".join(f.text.split())
        n = len(text.split()) if not cjk else max(1, len(text) // 2)
        guess = f.start + max(1.0, n * 0.45)   # ~2,2 từ/giây
        end = max(f.end, guess)
        if i + 1 < len(frags):
            nxt = frags[i + 1].start
            # Dòng sau hiện ngay sau (nói liền) → dòng này kéo tới đó; cách xa (lặng thật) → giữ ước lượng.
            end = nxt if nxt <= guess + 1.5 else min(end, nxt)
        end = max(end, f.start + 0.05)
        parts = [p for p in (_CJK_SPLIT_RE if cjk else _SPLIT_RE).split(text) if p.strip()]
        if len(parts) <= 1 or is_sound_tag(text):
            out.append(Fragment(f.start, end, text))
            continue
        total, pos = len(text), 0
        for k, p in enumerate(parts):
            a = f.start + (end - f.start) * pos / total
            pos += len(p) + (0 if cjk else 1)
            b = end if k == len(parts) - 1 else f.start + (end - f.start) * min(pos, total) / total
            out.append(Fragment(a, max(b, a + 0.05), p.strip()))
    return out


# ======================================================================= kiểm tra bản dịch

SKIP_TOKEN = "<skip>"


def _is_cjk_char(c: str) -> bool:
    o = ord(c)
    return 0x3040 <= o <= 0x30FF or 0x3400 <= o <= 0x9FFF or 0xAC00 <= o <= 0xD7AF


def is_skip(result: str) -> bool:
    r = result.strip().lower()
    return SKIP_TOKEN in r or r in ("skip", "<skip", "skip>")


def looks_hallucinated(source: str, result: str) -> bool:
    """Bản dịch dài bất thường (model bịa thêm) hoặc lẫn nhiều chữ Nhật/Trung/Hàn."""
    src = "".join(source.split())
    out = "".join(result.split())
    if len(out) > 4 * len(src) + 40:
        return True
    cjk = sum(1 for c in out if _is_cjk_char(c))
    return cjk > 0 and cjk >= len(out) * 0.3


# ======================================================================= lọc từ livestream

_VI = [
    # chửi thề
    r"địt", r"đụ", r"đéo", r"đ[ée]ch", r"lồn", r"l[oồ]z", r"cặc", r"buồi", r"đĩ", r"điếm",
    r"đ[mờ]m+", r"đcm", r"đkm", r"vcl", r"vkl", r"vl", r"clm", r"cmn", r"cmm", r"đmm",
    r"mẹ\s+kiếp", r"mẹ\s+mày", r"bố\s+mày", r"con\s+mẹ\s+(?:mày|nó)", r"vãi\s+(?:lồn|cả\s+lồn|đái|chưởng)",
    r"chó\s+chết", r"chó\s+má", r"khốn\s+nạn", r"khốn\s+kiếp", r"súc\s+vật", r"đồ\s+chó", r"thằng\s+chó",
    r"con\s+chó\s+cái", r"đồ\s+khốn", r"tiên\s+sư", r"bố\s+khỉ", r"cứt", r"đồ\s+rác\s+rưởi",
    # lăng mạ / bắt nạt
    r"óc\s+chó", r"óc\s+lợn", r"não\s+(?:lợn|cá\s+vàng|tôm)", r"đồ\s+(?:ngu|đần|ngốc|điên|hèn|vô\s+dụng|phế\s+vật)",
    r"thằng\s+(?:ngu|đần|điên|hề|ngốc|khùng)", r"con\s+(?:ngu|đần|điên|khùng)", r"ngu\s+(?:như\s+bò|như\s+lợn|vãi)",
    r"(?:béo|mập)\s+như\s+(?:lợn|heo|trâu)", r"xấu\s+như\s+(?:ma|quỷ|chó)", r"mặt\s+(?:lợn|chó)",
    r"đồ\s+phế\s+thải", r"cút\s+đi", r"câm\s+mồm", r"câm\s+miệng", r"im\s+mồm",
    r"(?:mày|bạn|cậu|mi|em|anh|chị)\s+(?:thật\s+|rất\s+|quá\s+|đúng\s+là\s+)?"
    r"(?:xấu\s+xí|xấu\s+như\s+\w+|béo\s+ú|béo|mập|ngu(?:\s+ngốc)?|đần(?:\s+độn)?|ngốc|vô\s+dụng|thảm\s+hại)",
    r"(?:đồ|thằng)\s+(?:heo|lợn)(?:\s+(?:béo|mập|ú))?", r"(?:con\s+)?(?:heo|lợn)\s+(?:béo|mập|ú)",
    r"(?:chẳng|không)\s+ai\s+(?:thích|ưa|cần|yêu)\s+(?:mày|bạn|cậu|mi|em)(?:\s+(?:cả|đâu))?",
    # thù ghét / miệt thị
    r"mọi\s+rợ", r"đồ\s+mọi", r"bọn\s+mọi", r"bê\s*đê", r"pê\s*đê", r"đồ\s+đồng\s+bóng", r"ái\s+nam\s+ái\s+nữ",
    r"thằng\s+(?:tàn\s+tật|què|mù|câm)", r"đồ\s+(?:tàn\s+tật|què|thiểu\s+năng)", r"thiểu\s+năng",
    r"da\s+đen\s+bẩn", r"bọn\s+(?:tàu|khựa)", r"tàu\s+khựa", r"khựa", r"mọi\s+đen",
    # tình dục
    r"chịch", r"làm\s+tình", r"hiếp\s+dâm", r"cưỡng\s+hiếp", r"dâm\s+đãng", r"thủ\s+dâm", r"khoả\s+thân",
    r"khỏa\s+thân", r"sex", r"xoạc", r"bú\s+(?:cu|cặc|lồn)", r"nứng", r"dâm\s+dục",
    # đe doạ / tự hại
    r"(?:tao|tôi)\s+(?:sẽ\s+)?giết\s+(?:mày|mi|cậu|bạn)", r"giết\s+chết\s+mày", r"đi\s+chết\s+đi", r"chết\s+mẹ\s+mày",
    r"tự\s+tử\s+đi", r"tự\s+sát\s+đi", r"mày\s+chết\s+đi", r"treo\s+cổ\s+đi",
]
_EN = [
    r"f+u+c+k\w*", r"motherf\w*", r"sh[i1]t\w*", r"bullshit", r"b[i1]tch\w*", r"bastard\w*",
    r"ass(?:hole|hat|wipe)?s?", r"dick(?:head|s)?", r"cunt\w*", r"pr[i1]ck\w*", r"wh[o0]re\w*", r"slut\w*",
    r"goddamn\w*", r"wtf", r"stfu",
    r"retard\w*", r"loser", r"idiot\w*", r"moron\w*", r"dumbass\w*", r"shut\s+up", r"fat\s+pig", r"ugly\s+(?:bitch|pig)",
    r"n[i1]gg\w*", r"fag\w*", r"tranny\w*", r"chink\w*", r"sp[i1]c", r"kike\w*", r"gook\w*",
    r"porn\w*", r"pussy\w*", r"cock(?:s|sucker\w*)?", r"blowjob\w*", r"rape\w*", r"rapist\w*", r"nude\w*", r"horny",
    r"kill\s+yourself", r"kys", r"go\s+die", r"i(?:'ll|\s+will)\s+kill\s+you",
]


def _nfc(s: str) -> str:
    return unicodedata.normalize("NFC", s)


class WordFilter:
    """Livestream: che *** trên màn hình, không đọc thành tiếng từ vi phạm."""
    MASK = "***"

    def __init__(self):
        pats = [_nfc(p) for p in _VI + _EN]
        self.regex = re.compile(r"(?<!\w)(?:" + "|".join(pats) + r")(?!\w)", re.IGNORECASE)

    def mask(self, text: str) -> str:
        return self.regex.sub(self.MASK, _nfc(text)) if text else text

    def for_speech(self, text: str) -> str:
        if not text:
            return text
        out = self.regex.sub(" ", _nfc(text))
        out = re.sub(r"\s+([,.!?…])", r"\1", out)
        out = re.sub(r"[,;:]+(?=\s*(?:[,.!?…]|$))", "", out, flags=re.MULTILINE)   # dấu phẩy mồ côi
        out = re.sub(r"(^|[\n.!?…]\s*)[,;:]\s*", r"\1", out)
        out = re.sub(r"[ \t]{2,}", " ", out)
        return "\n".join(x.strip() for x in out.split("\n")).strip()
