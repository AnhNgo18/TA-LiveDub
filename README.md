# TA-LiveDub

Lồng tiếng Việt cho video YouTube ngay trên trình duyệt Chrome. Extension đi kèm gửi phụ đề của video sang app; app
dịch sang tiếng Việt bằng model AI chạy trên máy, tạo giọng đọc trước rồi phát đúng lúc theo video và hạ tiếng
video gốc khi đang đọc. Có bản **Windows** và bản **Mac** (chip Apple).

## Tính năng

- **Lồng tiếng YouTube trong Chrome**: bấm một nút trên video có phụ đề (phụ đề tay hoặc phụ đề tự sinh).
  Câu bị YouTube cắt ngang khi xuống dòng được ghép lại thành câu trọn vẹn trước khi dịch và đọc.
- **Dịch offline** bằng model trên máy: Gemma 3 4B, Gemma 4 E4B hoặc Qwen3.5 4B. Hoặc dịch bằng **LM Studio** ở máy
  khác trong nhà, hoặc API (Claude, OpenAI, Gemini).
- **Giọng đọc tiếng Việt**: Piper (rất nhanh, 6 giọng) và VieNeu (tự nhiên nhất, 25 giọng), hoặc giọng có sẵn của
  Windows / macOS.
- **Video chờ giọng**: chưa có giọng cho mấy câu đầu thì app giữ video dừng, đủ giọng mới phát. Câu dài được đọc
  nhanh hơn một chút cho vừa khe.
- **Máy ngoài (mới ở 3.0)**: có máy thứ hai trong nhà chạy **TA-LiveSub Server** (của app anh em
  [TA-LiveSub](../../../TA-LiveSub)) thì máy đó dịch và tạo giọng đọc, máy xem video chỉ phát tiếng, nên mát và nhẹ hơn.
- **Lọc từ vi phạm** khi livestream; xuất phụ đề tiếng Việt ra file `.srt`.

## Tải và cài

> **Bản vá 3.0.2 (18/12/2026)**: sửa lỗi cài giọng VieNeu báo `'tokenizers.Tokenizer' object has no attribute 'encode'` (thư viện tokenizers 1.0.0 ra ngày 16/12/2026 không tương thích với VieNeu; app nay khoá về bản cũ). Ai đã gặp lỗi: cài bản 3.0.2 rồi bấm cài lại giọng VieNeu.

Vào mục **[Releases](../../releases)** của trang này, phần **Assets** của bản mới nhất.

### Windows
1. Tải **`TA-LiveDub-Setup-3.0.2.exe`** và chạy. App cài cho riêng tài khoản đang dùng, không cần quyền Admin.
   Nếu Windows SmartScreen cảnh báo, bấm **More info → Run anyway** (app chưa mua chứng chỉ ký số; mã nguồn đầy đủ
   nằm ngay trong kho này).
2. Lần đầu mở, trang **Cài đặt model & giọng** tự hiện → bấm **Tải và cài đặt** (giọng Piper + model dịch, khoảng
   3–5 GB). Máy đã có TA-LiveSub thì giọng đọc dùng chung, không tải lại.

Yêu cầu: Windows 10 (1809) trở lên, 64-bit. Model dịch chạy bằng card đồ hoạ (Vulkan: NVIDIA, AMD, Intel);
card 4–6 GB chọn Gemma 3 4B hoặc Qwen3.5 4B, card từ 8 GB chọn Gemma 4 E4B.

### Mac
1. Tải **`TA-LiveDub-3.0.2.dmg`**, mở ra, kéo **TA-LiveDub** vào **Applications**.
2. Mở app lần đầu, macOS sẽ chặn (app chưa đăng ký với Apple): vào **System Settings → Privacy & Security**, kéo
   xuống, bấm **Open Anyway** rồi nhập mật khẩu máy. Từ lần sau mở bình thường.
3. App hỏi quyền (Mạng cục bộ…) thì bấm **Cho phép**. Trang cài đặt model hiện ra → bấm tải như bản Windows.

Yêu cầu: Mac chip Apple (M1 trở lên), macOS 14 trở lên. Mac chip Intel không chạy được.

### Cài extension Chrome (cả hai bản)
1. Trong app bấm **Cách cài extension…** (hoặc **Chép đường dẫn thư mục extension**).
2. Chrome → `chrome://extensions` → bật **Developer mode** → **Load unpacked** → chọn thư mục extension app chỉ.
3. Bấm biểu tượng TA-LiveDub trên thanh Chrome → **Ghép đôi với app** → app hỏi thì bấm **Cho phép**.
4. Mở video YouTube có phụ đề → bấm **Lồng tiếng video này**.

## Dịch và đọc trên máy ngoài

Trên máy thứ hai (Windows), cài **TA-LiveSub Server** bản 1.2 trở lên (file `TA-LiveSub-Server-Setup-1.3.2.exe` có sẵn ở
mục Releases của kho này) rồi cài model dịch và giọng đọc ngay trong cửa sổ server. Trong TA-LiveDub, mục
**Dịch và đọc trên** chọn **Máy ngoài** → **Tìm máy** (hoặc gõ IP máy đó). Hai máy phải cùng mạng nhà; tường lửa
Windows hỏi thì cho phép mạng **Private**. Mất kết nối giữa chừng: app tạm dịch và đọc trên máy này (nếu đã cài) và
tự nối lại. Chọn **Máy này** thì app chạy độc lập như cũ.

## Tự build từ mã nguồn

- **Windows** (thư mục gốc): bấm đúp **`build.bat`**. Lần đầu cần mạng, mất khoảng 5–15 phút; script tự tải Python
  riêng, thư viện, PyInstaller và Inno Setup vào thư mục `tools`, không cài gì vào hệ thống. Kết quả:
  `Output\TA-LiveDub-Setup-3.0.2.exe`. Chạy thử không đóng gói: `pip install -r requirements.txt` rồi `python run.py`.
- **Mac** (thư mục `mac/`, cần Xcode Command Line Tools): `cd mac && ./build_app.sh` → `build/TA-LiveDub.app`;
  đóng gói: `tools/make_dmg.sh` → `dist/TA-LiveDub-<phiên bản>.dmg`. Kiểm tra lõi: `tests/run_core_tests.sh`.

## Cấu trúc mã nguồn

| Thư mục / file | Việc |
|---|---|
| `talivedub/` | App Windows (Python + PySide6): đọc phụ đề, ghép câu, dịch theo lô, giọng đọc, lịch đọc, giao diện |
| `talivedub/remote.py`, `remote_dub.py` | Chế độ Máy ngoài: nói chuyện với TA-LiveSub Server |
| `resources/tts/*.py` | Script giọng đọc (Piper, VieNeu), dùng chung với bản Mac |
| `extension/` | Extension Chrome (dùng chung cho Windows và Mac) |
| `mac/Sources/DubCore` | Lõi bản Mac (Swift): phụ đề, ghép câu, dịch, lịch đọc |
| `mac/Sources/DubMac` | App Mac (SwiftUI), cầu nối extension, giọng đọc, máy ngoài |
| `scripts/collect_licenses.py` | Gom giấy phép các thư viện vào app Windows lúc build |
| `installer.iss`, `installer-license.txt` | File cài Windows (Inno Setup) và trang giấy phép người cài phải đồng ý |

## Giấy phép và ghi công

- Mã nguồn TA-LiveDub (Windows, Mac, extension): **[MIT](LICENSE)**.
- Thư viện, model và giọng đọc của bên thứ ba giữ giấy phép riêng, ghi công đầy đủ trong
  **[THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)**. File cài Windows hiện trang giấy phép để người dùng đồng ý
  trước khi cài và chép toàn văn giấy phép vào `_internal\licenses`.
- Model **không** nằm trong kho này hay trong file cài: app tải từ trang gốc khi bạn bấm cài. Khi dùng, bạn tuân theo
  giấy phép của từng model, ví dụ Gemma 3 theo [Gemma Terms of Use](https://gemma.ai/resources/terms/) và
  [Prohibited Use Policy](https://gemma.ai/resources/prohibited-use/).
- Video và phụ đề bạn xem thuộc bản quyền của chủ sở hữu. App không tải video về; khi đăng lại nội dung đã lồng tiếng,
  hãy tuân theo chính sách của chủ video và nền tảng.
