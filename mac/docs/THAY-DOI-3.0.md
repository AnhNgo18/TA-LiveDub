# TA-LiveDub cho Mac: các thay đổi ở bản 3.0.0

Bản 3.0.0 (build 18, 14/12/2026) đưa tính năng **Máy ngoài** của TA-LiveDub 3.0 cho Windows sang Mac (nâng từ 1.4.8).
Số phiên bản nhảy thẳng lên 3.0.0 để trùng với bản Windows có cùng tính năng.

Giữ nguyên: bundle id `local.livedub.translator`, extension Chrome và cổng cầu nối 38600, các khoá cài đặt cũ,
lời dặn dịch (`promptVersion` p3). Chế độ **Máy này** chạy như 1.4.8. Không sửa bản Windows và TA-LiveSub Server.
Bộ cài cũ vẫn còn ở `dist/TA-LiveDub-1.4.8.dmg`; mã trước khi nâng cấp: tag `truoc-3.0` (và `v1.4.8`).

## A. "Dịch và đọc trên: Máy này | Máy ngoài"

Máy ngoài = máy khác trong mạng nhà chạy **TA-LiveSub Server 1.2+** (server của TA-LiveSub, không cần server riêng).

| File | Việc |
|---|---|
| `DubMac/Remote.swift` (mới) | Giao thức TCP cổng 8765, chép từ TA-LiveSub Mac 3.0.0; việc "chat" (dịch theo lời dặn của app) và "speak" (chỉ đọc). |
| `DubMac/RemoteDub.swift` (mới) | `RemoteSession` (chép từ TA-LiveSub Mac: kết nối luôn mở, tự nối lại mỗi 3 s, ping, hỏi lại thông tin server mỗi 10 s). `RemoteTranslator`: BatchTranslator vẫn tự soạn lời dặn (lô câu, giới hạn số chữ vừa khe) → gửi nguyên văn qua "chat"; mất kết nối chờ nối lại 15 s. `RemoteSynth`: server tạo giọng Piper/VieNeu, gửi PCM → `VoiceClip`; app tự co giãn, hạ tiếng video, phát đúng lúc như giọng trên máy. |
| `DubMac/DubController.swift` | Bộ dịch máy ngoài; không nối được mà Mac có model → tạm dịch trên Mac. Giọng máy ngoài; chưa / mất kết nối → tạm đọc bằng giọng trên Mac. Làm giọng song song bằng số luồng giọng của server (VieNeu 2 luồng). Dịch ở máy ngoài thì dịch luôn cả video (không nghỉ như khi model chạy trên Mac). `RemoteLinkState` cho giao diện (tách riêng để ping đổi không vẽ lại cả cửa sổ). Nút Tìm máy. |
| `DubMac/DubSettings.swift` | Khoá mới (bảng dưới). Khoá cache bản dịch ở chế độ máy ngoài theo model server: Gemma 3 4B → `gemma3-4b-p3`, dùng chung cache với Máy này. |
| `DubMac/ContentView.swift` | Mục "Dịch và đọc trên" đầu cột trái (địa chỉ, Tìm máy, máy tìm thấy, trạng thái: tên máy, phản hồi, bộ dịch, giọng có sẵn). Mục Dịch: "Dịch trên máy ngoài: …" thay cho Mức dịch. Mục Giọng đọc: Piper / VieNeu của máy ngoài (giọng theo danh sách server gửi về) hoặc giọng Apple của Mac. |
| `DubMac/RemoteCheck.swift` (mới) | `LiveDub --remotecheck [IP]`: dò server, dịch một lô, tạo giọng song song, huỷ giữa chừng. |
| `DubMac/SelfTest.swift` | Thêm `--remote IP`, `--remote-engine`, `--silent`; trả lại cài đặt như cũ khi xong. |

Khác bản Windows: giọng "của máy này" khi dùng máy ngoài là giọng Apple (Windows: giọng Windows).

## B. Bỏ 3 giọng Piper giấy phép không rõ
Trầm Vang, Điềm Đạm, Alto Trầm (`vnhellboy/vietnamese-piper-voices`, không ghi giấy phép) bị bỏ khỏi danh sách giọng
và trang Cài đặt model. Giọng Piper mặc định: Quang Huy (`csa2`); ai đang chọn 3 giọng cũ tự chuyển sang Quang Huy.

## Cài đặt mới (UserDefaults)
| Khoá | Mặc định | Ý nghĩa |
|---|---|---|
| `compute` | `local` | `local` = Máy này, `remote` = Máy ngoài |
| `remoteHost` | "" | IP máy chạy TA-LiveSub Server |
| `remoteEngine` | `vieneu` | `piper` / `vieneu` (máy ngoài tạo giọng) / `apple` (giọng Apple của Mac) |
| `remoteVoice` | "" | Giọng máy ngoài; không có trên server thì lấy giọng đầu |
| `remoteCacheKey` | "" | Model dịch server dùng lần trước (khoá cache) |

## Đã thử (14/12/2026, MacBook ↔ Xeon chạy TA-LiveSub Server 1.2, Turbo tắt)
- `--remotecheck`: server 1.2 có "chat"; Gemma 3 4B → khoá cache `gemma3-4b`. Lô 5 câu dịch trong 2,0 s, "[Music]" bị bỏ.
  Piper: 3 câu xong sau 0,44 s; VieNeu (2 luồng): 3 câu sau 4,7 s. Huỷ giữa chừng: trả về ngay.
- `--selftest` (phụ đề mẫu 36 câu, `--silent`): dịch hết trên máy ngoài trong 16 s. Phát 60 s: 17 câu, không bỏ câu nào;
  lệch so với lịch: Piper TB 23 ms (lớn nhất 230 ms), VieNeu TB 102 ms (lớn nhất 459 ms).
- Máy ngoài không nối được (IP sai): tạm dịch bằng model trên Mac, đọc bằng giọng trên Mac, 5/5 câu đúng lịch.

## Bản 3.0.1 (build 19): sửa lỗi đọc nửa câu
Phụ đề tự sinh của YouTube có video chỉ có mốc theo dòng (không có mốc từng từ). Dòng hay xuống giữa câu và extension
chỉ cho mỗi dòng dài ~1 s, nên app tưởng có khoảng lặng và cắt câu: đọc "anh đã ăn cơm chưa cơm hôm nay" rồi chờ
dòng sau mới đọc "rất là ngon đấy". Bản Windows đã sửa (`split_lines` trong `textutil.py`); Mac làm giống hệt:
- `SentenceMerger.isLineLevel`: nhận ra phụ đề theo dòng (trung vị mỗi mẩu ≥ 5 từ).
- `SentenceMerger.splitLines`: kéo đuôi dòng tới lúc dòng sau hiện (nếu cách ≤ ước lượng + 1,5 s), tách dòng ở dấu
  kết câu và chia thời gian theo số chữ; rồi `merge` với câu tối đa 14 s / 32 từ.
- `DubController.handleVideo` dùng hai hàm trên cho phụ đề tự sinh theo dòng. Có bài kiểm tra trong `tests/CoreTests.swift`.

## Chưa thử (cần người dùng)
- Giao diện mục mới, nghe tiếng thật, lồng tiếng YouTube thật qua extension Chrome, rút mạng giữa chừng.
