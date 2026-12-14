"""Máy chủ giọng đọc Piper cho LiveSub (nhiều giọng, nạp mỗi giọng một lần).

Giao thức (stdin/stdout, số nguyên uint32 little-endian):
  - Khởi động xong: ghi 1 (sẵn sàng).
  - Mỗi dòng stdin: JSON {"text", "model", "speaker_id", "length_scale"}
    → ghi sample rate, rồi các khối [độ dài N][N byte PCM int16 mono], kết thúc bằng 0.
"""
import json
import struct
import sys

import os

from piper import PiperVoice, SynthesisConfig
from piper.phonemize_espeak import ESPEAK_DATA_DIR

out = sys.stdout.buffer
voices = {}

# espeak-ng không đọc được dữ liệu nằm ở đường dẫn quá dài (thư mục dữ liệu nằm sâu)
# → trỏ qua một lối tắt ngắn trong /tmp.
espeak_dir = str(ESPEAK_DATA_DIR)
# Windows không có os.getuid / symlink thường → bỏ qua (gọi os.getuid ở đây làm máy chủ giọng sập ngay khi khởi động).
if len(espeak_dir.encode()) > 100 and hasattr(os, "getuid"):
    link = f"/tmp/talivesub-espeak-{os.getuid()}"
    try:
        if os.path.realpath(link) != os.path.realpath(espeak_dir):
            if os.path.lexists(link):
                os.remove(link)
            os.symlink(espeak_dir, link)
        espeak_dir = link
    except OSError as e:
        print(f"piper: không tạo được lối tắt espeak: {e}", file=sys.stderr, flush=True)


def u32(n):
    out.write(struct.pack("<I", n))


u32(1)
out.flush()

for line in sys.stdin:
    header_sent = False
    try:
        req = json.loads(line)
        path = req["model"]
        if path not in voices:
            voices[path] = PiperVoice.load(path, espeak_data_dir=espeak_dir)
        voice = voices[path]
        cfg = SynthesisConfig(
            speaker_id=req.get("speaker_id"),
            length_scale=float(req.get("length_scale", 1.0)),
        )
        u32(voice.config.sample_rate)
        header_sent = True
        for chunk in voice.synthesize(req["text"], syn_config=cfg):
            data = chunk.audio_int16_bytes
            if data:
                u32(len(data))
                out.write(data)
                out.flush()
    except Exception as e:  # một câu lỗi không làm sập máy chủ
        print(f"piper error: {e}", file=sys.stderr, flush=True)
        # Lỗi giữa câu: chỉ kết thúc bằng 0. Gửi lại sample rate ở đây làm app hiểu nhầm là độ dài khối → kẹt.
        if not header_sent:
            u32(22050)
    u32(0)
    out.flush()
