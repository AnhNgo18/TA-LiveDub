"""Máy chủ giọng đọc VieNeu-TTS v3 Turbo cho LiveSub (giọng neural cao cấp, 48 kHz).

Model lưu trong data/models/hf (biến môi trường HF_HOME do app đặt).
Giao thức giống piper_server.py:
  - Khởi động xong: ghi 1 (sẵn sàng).
  - Mỗi dòng stdin: JSON {"text", "voice", "speed" (tuỳ chọn)}
    → ghi sample rate, rồi các khối [N][PCM int16 mono] phát dần (streaming), kết thúc bằng 0.
"""
import json
import struct
import sys

import numpy as np
from vieneu import Vieneu

out = sys.stdout.buffer


def u32(n):
    out.write(struct.pack("<I", n))


# fp32: bản int8 cần CPU Intel có VNNI, trên Apple Silicon sẽ méo tiếng.
tts = Vieneu(mode="v3turbo", precision="fp32")
voice_cache = {}
tts.infer("Xin chào.", voice=tts.get_preset_voice(None), show_progress=False)  # làm nóng
u32(1)
out.flush()


def _warm_time_stretch():
    # Lần đầu kéo giãn tốc độ, librosa mất ~15–20 giây để biên dịch → làm sẵn ở nền.
    try:
        import librosa
        librosa.effects.time_stretch(np.zeros(8192, dtype=np.float32), rate=1.2)
    except Exception:
        pass


import threading  # noqa: E402

threading.Thread(target=_warm_time_stretch, daemon=True).start()

for line in sys.stdin:
    header_sent = False
    try:
        req = json.loads(line)
        name = req.get("voice") or None
        if name not in voice_cache:
            voice_cache[name] = tts.get_preset_voice(name)
        speed = float(req.get("speed") or 1.0)   # bản Windows gửi tốc độ; bản Mac tự đổi tốc độ khi phát
        u32(tts.sample_rate)
        header_sent = True
        for chunk in tts.infer_stream(req["text"], voice=voice_cache[name]):
            audio = np.asarray(chunk, dtype=np.float32)
            if abs(speed - 1) > 0.01 and audio.size > 2048:
                import librosa  # đi kèm vieneu; kéo giãn thời gian, giữ nguyên cao độ giọng
                audio = librosa.effects.time_stretch(audio, rate=speed)
            pcm = (np.clip(audio, -1, 1) * 32767).astype("<i2").tobytes()
            if pcm:
                u32(len(pcm))
                out.write(pcm)
                out.flush()
    except Exception as e:
        print(f"vieneu error: {e}", file=sys.stderr, flush=True)
        # Lỗi giữa câu: chỉ kết thúc bằng 0. Gửi lại sample rate ở đây làm app hiểu nhầm là độ dài khối → kẹt.
        if not header_sent:
            u32(48000)
    u32(0)
    out.flush()
