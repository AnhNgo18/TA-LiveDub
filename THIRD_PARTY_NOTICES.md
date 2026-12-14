# Giấy phép & ghi công (Third-party notices)

**TA-LiveDub** là mã nguồn mở theo giấy phép **MIT**, Copyright (c) 2026 TA-LiveDub (xem file `LICENSE`).
Giấy phép MIT áp dụng cho mã nguồn của TA-LiveDub trong kho này: bản Windows (thư mục gốc), bản Mac (`mac/`) và
extension Chrome (`extension/`). Thư viện, model và giọng đọc của bên thứ ba vẫn theo giấy phép riêng của chúng,
liệt kê dưới đây. Toàn văn các giấy phép nằm trong thư mục `licenses` (trong thư mục cài app Windows:
`_internal\licenses`).

---

## 1. Model và giọng đọc (app tải từ trang gốc khi bạn bấm "Tải và cài đặt")

Các model **không nằm trong file cài và không nằm trong kho mã này**. App chỉ tải thẳng từ trang gốc
(Hugging Face, GitHub, PyPI) về máy bạn. Khi tải và dùng, bạn đồng ý với giấy phép của từng model.

### Model dịch trên máy
- **Gemma 3 4B** (Google) — file `gemma-3-4B-it-QAT-Q4_0.gguf` từ
  [lmstudio-community/gemma-3-4B-it-qat-GGUF](https://huggingface.co/lmstudio-community/gemma-3-4B-it-qat-GGUF)
  (bản lượng tử hoá của [google/gemma-3-4b-it](https://huggingface.co/google/gemma-3-4b-it)).
  - Giấy phép: **Gemma Terms of Use** — <https://gemma.ai/resources/terms/>; phải tuân theo
    **Gemma Prohibited Use Policy** — <https://gemma.ai/resources/prohibited-use/>.
  - Gemma is provided under and subject to the Gemma Terms of Use found at gemma.ai/resources/terms.
- **Gemma 4 E4B** (Google) — file `gemma-4-E4B_q4_0-it.gguf` từ
  [google/gemma-4-E4B-it-qat-q4_0-gguf](https://huggingface.co/google/gemma-4-E4B-it-qat-q4_0-gguf) — **Apache-2.0**
  (<https://ai.google.dev/gemma/docs/gemma_4_license>).
- **Qwen3.5 4B** (Alibaba Qwen) — file `Qwen_Qwen3.5-4B-Q4_K_M.gguf` từ
  [bartowski/Qwen_Qwen3.5-4B-GGUF](https://huggingface.co/bartowski/Qwen_Qwen3.5-4B-GGUF)
  (bản lượng tử hoá của [Qwen/Qwen3.5-4B](https://huggingface.co/Qwen/Qwen3.5-4B)) — **Apache-2.0**.
- Các model chạy bằng [llama.cpp](https://github.com/ggml-org/llama.cpp) bản `b12819`
  (Windows: bản Vulkan; Mac: bản macOS arm64) — MIT.
- Nhà phát triển model không giữ quyền với nội dung model tạo ra (bản dịch); người dùng tự chịu trách nhiệm về cách
  dùng nội dung đó.

### Giọng Neural nhanh — Piper
- Phần mềm: [piper-tts 1.8.0](https://github.com/OHF-Voice/piper1-gpl) — **GPL-3.0-or-later**; kèm
  [eSpeak NG](https://github.com/espeak-ng/espeak-ng) — GPL-3.0. App cài nó vào môi trường Python riêng
  trên máy bạn và chạy như một chương trình riêng; mã nguồn có tại các liên kết trên.
- Giọng **Mai** — [`vi_VN-vais1000-medium`](https://huggingface.co/rhasspy/piper-voices/tree/main/vi/vi_VN/vais1000/medium)
  từ [rhasspy/piper-voices](https://huggingface.co/rhasspy/piper-voices) — MIT.
  - Dữ liệu huấn luyện: [VAIS-1000 Vietnamese speech synthesis corpus](https://ieee-dataport.org/documents/vais-1000-vietnamese-speech-synthesis-corpus) —
    [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/).
  - Model gốc: Hi-Fi TTS reader 92 (Hi-Fi Multi-Speaker English TTS Dataset, NVIDIA —
    [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/)).
- Giọng **Ngọc Lan, Minh Anh, Quang Huy, Thu Hà, Yến Nhi** — Piper v3 Multi-Speaker Vietnamese
  ([CakeByVPBank/piper-pgl-v4-vi_VN-version39_epoch39](https://huggingface.co/CakeByVPBank/piper-pgl-v4-vi_VN-version39_epoch39)) — MIT.
  Ghi công theo yêu cầu của tác giả: [Piper TTS](https://github.com/rhasspy/piper) của Michael Hansen,
  [rhasspy/piper-voices](https://huggingface.co/rhasspy/piper-voices),
  [OHF-Voice/piper1-gpl](https://github.com/OHF-Voice/piper1-gpl).

### Giọng Neural cao cấp — VieNeu-TTS v3 Turbo
- Model: [pnnbao-ump/VieNeu-TTS-v3-Turbo](https://huggingface.co/pnnbao-ump/VieNeu-TTS-v3-Turbo) — **Apache-2.0**
  (gồm cả các giọng có sẵn). Theo tác giả, giọng có sẵn và âm thanh tạo ra được dùng cho mục đích thương mại;
  người cho giọng đã đồng ý cho dùng giọng trong AI.
- Bộ mã hoá âm thanh: [OpenMOSS-Team/MOSS-Audio-Tokenizer-Nano](https://huggingface.co/OpenMOSS-Team/MOSS-Audio-Tokenizer-Nano) — Apache-2.0.
- Thư viện: [vieneu 3.8.5](https://pypi.org/project/vieneu/) — Apache-2.0, cùng các thư viện phụ thuộc
  (mỗi thư viện kèm giấy phép riêng trong môi trường cài).
- TA-LiveDub không có chức năng nhân bản giọng. Đừng dùng VieNeu để nhân bản giọng người khác khi chưa được phép.

### Python riêng cho giọng đọc
- [CPython 3.12](https://www.python.org) (bản đóng gói của
  [python-build-standalone](https://github.com/astral-sh/python-build-standalone)) — Python Software Foundation License
  cùng giấy phép của các thư viện đi kèm.

### Dịch vụ và phần mềm bên ngoài
- App **không kèm** LM Studio, TA-LiveSub Server hay dịch vụ API nào. Khi bạn kết nối tới LM Studio, TA-LiveSub Server
  hoặc dùng API (Anthropic, OpenAI, Google Gemini…), bạn tuân theo điều khoản của phần mềm/nhà cung cấp đó và giấy
  phép của model bạn chọn.
- Giọng đọc Windows (SAPI) và giọng đọc của macOS là một phần của hệ điều hành trên máy bạn; app không phân phối các
  giọng này.
- Phụ đề video lấy từ YouTube ngay trên trình duyệt của bạn; app không lưu lại hay phân phối nội dung video.

---

## 2. Thư viện đi kèm trong file cài Windows

| Thành phần | Phiên bản | Giấy phép |
|---|---|---|
| [Python](https://www.python.org) (gồm OpenSSL, libffi, bzip2, xz, zlib…) | 3.12 | PSF-2.0 (OpenSSL: Apache-2.0) |
| [Qt for Python — PySide6, shiboken6](https://www.qt.io/qt-for-python) (gồm Qt 6) | 6.12.0 | **LGPL-3.0** |
| [NumPy](https://numpy.org) (gồm OpenBLAS) | 2.5.5 | BSD-3-Clause và các giấy phép đi kèm |
| [python-sounddevice](https://github.com/spatialaudio/python-sounddevice) (gồm [PortAudio](http://www.portaudio.com)) | 0.5.6 | MIT |
| cffi / pycparser | — | MIT-0 / BSD-3-Clause |
| [keyring](https://github.com/jaraco/keyring), jaraco.classes, jaraco.context, jaraco.functools, more-itertools | 25.7.0 / — | MIT |
| [pywin32](https://github.com/mhammond/pywin32) | 311 | PSF-2.0 |
| pywin32-ctypes | — | BSD-3-Clause |
| Microsoft Visual C++ Runtime (`vcruntime140.dll`, `msvcp140.dll`) | — | Tệp được phép phân phối lại của Microsoft |
| Trình đóng gói [PyInstaller](https://pyinstaller.org) (bootloader) | 6.22.3 | GPL-2.0 với ngoại lệ cho bootloader (không ràng buộc app) |
| Bộ cài [Inno Setup](https://jrsoftware.org/isinfo.php) | 6.7.4 | Inno Setup License |

Danh sách đầy đủ và đúng phiên bản của từng gói nằm trong `_internal\licenses\README.txt` của app đã cài
(tạo tự động mỗi lần build bằng `scripts/collect_licenses.py`, kèm file giấy phép gốc của từng gói).

### Thư viện LGPL và nơi lấy mã nguồn

Qt và PySide6 theo giấy phép LGPL-3.0. App dùng **đúng bản gốc, không sửa đổi**, liên kết động: mỗi thư viện là
file DLL riêng trong thư mục `_internal` của app, nên bạn có thể thay bằng bản khác tương thích. Mã nguồn đúng
phiên bản:

| Thư viện | Phiên bản | File trong app | Mã nguồn |
|---|---|---|---|
| Qt | 6.12.0 | `_internal\PySide6\Qt6*.dll` | <https://download.qt.io/official_releases/qt/6.12/6.12.0/single/> (`qt-everywhere-src-6.12.0`) |
| PySide6 / shiboken6 | 6.12.0 | `_internal\PySide6`, `_internal\shiboken6` | <https://download.qt.io/official_releases/QtForPython/pyside6/PySide6-6.12.0-src/> (`pyside-setup-everywhere-src-6.12.0`) |

Nếu các liên kết trên không còn, liên hệ qua mục Issues của kho mã TA-LiveDub trên GitHub để nhận bản mã nguồn
tương ứng.

## 3. Bản Mac

App Mac (`mac/`) viết bằng Swift, chỉ dùng thư viện có sẵn của macOS (SwiftUI, AVFoundation, Network…), không gói
kèm thư viện bên thứ ba. Model, giọng đọc, llama.cpp và Python riêng được tải từ trang gốc như mục 1.
