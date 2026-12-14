# TA-LiveDub — Đóng gói và cài trên máy khác

## Tạo file cài
```
tools/make_icon.sh   # chỉ khi đổi logo: vẽ Resources/AppIcon.png, .icns và biểu tượng extension
tools/make_dmg.sh    # → dist/TA-LiveDub-<phiên bản>.dmg (~1 MB, không kèm model)
```
Trong DMG: `TA-LiveDub.app`, lối tắt `Applications`, `Đọc trước khi cài.txt` (cách cài app, chọn model, cài extension).
App chứa sẵn `Resources/tts/*.py` (script giọng đọc) và `Resources/extension/`.

## Thư mục dữ liệu
- Thư mục riêng của LiveDub: mặc định `~/TA-LiveDub Data` (đổi trong trang cài đặt). Trình cài chỉ ghi vào đây:
  `runtime/llama`, `runtime/python`, `tts/`, `models/llm/*.gguf`, `models/piper`, `models/hf`, `Extension Chrome/`.
- Máy đã có TA-LiveSub: tìm thư mục dữ liệu của TA-LiveSub (cài đặt đã lưu của TA-LiveSub → `Desktop/CLOUDE THƯ MỤC LÀM VIỆC/LiveSub/data`
  → `~/TA-LiveSub Data`) và **chỉ đọc**: Python, Piper, VieNeu, llama-server, Gemma 3 4B có sẵn thì dùng chung, không tải lại.
- Model còn được tìm trong `LiveDub/models` (máy làm app).

## Trang "Cài đặt model AI & giọng đọc"
Tự mở khi máy chưa có model dịch nào. Mục: Gemma 3 4B (đề xuất), Gemma 4 E4B, Qwen3.5 4B, giọng Piper (đề xuất), giọng VieNeu.
Bộ chạy llama.cpp b12819 tự cài kèm model đầu tiên. Tải bằng curl, tải tiếp được khi mất mạng.
Cài xong: app nạp lại giọng, tự chọn model đã có, đổi từ giọng Apple sang giọng neural vừa cài.

## Kiểm tra
`LiveDub --setupcheck` in trạng thái các mục rồi thoát (không bật cầu nối, không bật model).
Giả lập máy bạn bè: `LIVEDUB_NO_LIVESUB=1 LIVEDUB_HOME=/tmp/x/home LIVEDUB_DATA=/tmp/x/data LiveDub --setupcheck`.
- Máy làm app: 3 model và 2 giọng "có sẵn", không cần tải.
- Máy trống: đề xuất Gemma 3 4B + Piper, cần ~2,84 GB; extension được chép ra `…/Extension Chrome`.
