#!/bin/bash
# Đóng gói TA-LiveDub thành file cài đặt dist/TA-LiveDub-<phiên bản>.dmg
# (kéo app vào thư mục Applications như phần mềm bình thường).
set -euo pipefail
cd "$(dirname "$0")/.."

./build_app.sh
APP=build/TA-LiveDub.app
VERSION=$(/usr/libexec/PlistBuddy -c "Print CFBundleShortVersionString" "$APP/Contents/Info.plist")
NAME="TA-LiveDub"
OUT="dist/$NAME-$VERSION.dmg"

STAGE=build/dmg
rm -rf "$STAGE"; mkdir -p "$STAGE" dist
cp -R "$APP" "$STAGE/"
ln -s /Applications "$STAGE/Applications"
cat > "$STAGE/Đọc trước khi cài.txt" <<'TXT'
CÀI ĐẶT TA-LiveDub (lồng tiếng Việt cho video YouTube)
=====================================================
Yêu cầu: macOS 14 trở lên, máy Apple Silicon (M1 trở lên), trình duyệt Google Chrome.

1. Kéo TA-LiveDub vào thư mục Applications.
2. Lần đầu mở: chuột phải vào TA-LiveDub trong Applications, chọn "Mở", rồi bấm "Mở"
   (app chưa đăng ký chứng chỉ Apple nên macOS sẽ hỏi lại một lần).
   Nếu macOS vẫn chặn: Cài đặt hệ thống → Quyền riêng tư & Bảo mật → "Vẫn mở".
3. App tự mở trang "Cài đặt model AI & giọng đọc":
   - Model AI dịch (chọn ít nhất 1):
       Gemma 3 4B  (2,4 GB) — nhanh, nhẹ RAM, hợp máy 8 GB. ĐỀ XUẤT.
       Gemma 4 E4B (5,2 GB) — dịch hay nhất, nên có từ 16 GB RAM.
       Qwen3.5 4B  (3,0 GB) — nhanh như Gemma 3 4B.
   - Giọng đọc: Piper (nhanh, nhẹ máy — ĐỀ XUẤT) và/hoặc VieNeu (tự nhiên hơn, tốn máy hơn).
   Bấm "Tải và cài đặt", chờ tải xong (cần mạng). Sau đó dùng offline hoàn toàn.
   Dữ liệu lưu ở thư mục "TA-LiveDub Data" trong thư mục người dùng (đổi được trong trang cài đặt).
   Muốn cài thêm model khác sau này: cột trái → "Cài đặt model & giọng…".

CÀI EXTENSION CHROME (để lồng tiếng YouTube)
4. Trong app, mục "Nguồn: Chrome (extension)" có sẵn phần "Cách cài extension":
   bấm "Mở trang extension của Chrome" (Chrome tự mở trang chrome://extensions).
5. Trên trang đó, bật "Developer mode" (góc trên bên phải).
6. Quay lại app, bấm "Chép đường dẫn thư mục extension". Sang Chrome bấm "Load unpacked",
   nhấn ⌘⇧G (Command + Shift + G), dán (⌘V), Enter, rồi bấm "Select".
7. Bấm biểu tượng mảnh ghép trên thanh Chrome, ghim TA-LiveDub. Bấm biểu tượng → "Ghép đôi với app"
   → app hỏi thì bấm "Cho phép".
8. Mở video YouTube có phụ đề → bấm biểu tượng TA-LiveDub → "Lồng tiếng video này".
   Lần đầu app dừng video vài giây để dịch trước, rồi tự phát.

CÓ GÌ MỚI Ở BẢN 3.0.2
- Sửa lỗi cài giọng VieNeu báo "'tokenizers.Tokenizer' object has no attribute 'encode'". Ngày 16/12/2026
  thư viện tokenizers ra bản 1.0.0 không tương thích với VieNeu; app nay khoá về bản cũ chạy ổn định.
  Ai đã gặp lỗi: cài bản này rồi mở "Cài đặt model…", bấm cài lại giọng VieNeu.

CÓ GÌ MỚI Ở BẢN 3.0.1
- Sửa lỗi đọc nửa câu: phụ đề tự sinh của YouTube xuống dòng giữa câu ("anh đã ăn cơm chưa cơm hôm nay"
  | "rất là ngon đấy") giờ được ghép lại và đọc liền thành một câu, như bản Windows.

CÓ GÌ MỚI Ở BẢN 3.0.0 (cùng tính năng với TA-LiveDub 3.0 cho Windows)
- Mục đầu cột trái "Dịch và đọc trên: Máy này | Máy ngoài". Có máy thứ hai trong nhà chạy
  TA-LiveSub Server (bản 1.2 trở lên) thì chọn Máy ngoài: máy đó dịch và tạo giọng đọc, Mac chỉ phát giọng
  và hạ tiếng video → Mac mát, nhẹ hơn. Bấm "Tìm máy" để app tự dò, hoặc gõ IP máy đó.
  Mất kết nối giữa chừng: app tạm dịch và đọc trên Mac (nếu đã cài model / giọng) và tự nối lại.
- Bỏ 3 giọng Piper không rõ giấy phép (Trầm Vang, Điềm Đạm, Alto Trầm); ai đang dùng tự chuyển sang Quang Huy.
- Extension Chrome giữ nguyên, không cần cài lại.

MUỐN QUAY LẠI BẢN CŨ 1.4.8
Thoát TA-LiveDub, mở lại file TA-LiveDub-1.4.8.dmg và kéo app vào Applications, chọn "Thay thế".
Cài đặt của bạn vẫn được giữ nguyên.

MẸO
- Kéo "Âm lượng giọng" (tới 200%) và "Tiếng video gốc khi đang đọc" ở cột trái.
- Máy nóng / video phải dừng chờ giọng: dùng giọng Piper thay VieNeu, model Gemma 3 4B.
- Phụ đề chỉ để xem cá nhân; app không tải video về máy.

GỠ CÀI ĐẶT
Kéo TA-LiveDub từ Applications vào Thùng rác, xoá thư mục "TA-LiveDub Data" trong thư mục người dùng,
và gỡ extension trong chrome://extensions.
TXT

rm -f "$OUT"
hdiutil create -volname "$NAME" -srcfolder "$STAGE" -fs HFS+ -format UDZO -imagekey zlib-level=9 -ov "$OUT" >/dev/null
echo "✓ $PWD/$OUT ($(du -h "$OUT" | cut -f1))"
