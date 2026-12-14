# TA-LiveDub — Giai đoạn 2: extension Chrome và cầu nối

## Cài extension
1. Chrome → `chrome://extensions` → bật **Developer mode** (góc trên phải).
2. **Load unpacked** → chọn thư mục `LiveDub/extension`.
3. Ghim biểu tượng TA-LiveDub lên thanh Chrome. Mở app TA-LiveDub.
4. Bấm biểu tượng → **Ghép đôi với app** → trong app bấm **Cho phép**.
5. Mở video YouTube → bấm biểu tượng → **Lồng tiếng video này**.

Extension tự lồng tiếng tiếp khi chuyển sang video khác trong cùng tab. Bấm lại nút để dừng.

## Cách chạy
```
YouTube (trang)                       extension                         app TA-LiveDub
yt-hook.js (MAIN)  ──postMessage──▶  yt-content.js ──port──▶ background.js ──HTTP/WS 127.0.0.1:38600──▶ BridgeServer
  đọc captionTracks, bắt yêu cầu      vị trí video 4 lần/s,      giữ WebSocket,                     → DubController
  /api/timedtext của trình phát       hạ/trả tiếng, pause/play   chuyển lệnh về tab                   → DubScheduler
```
- Lấy phụ đề: (1) nội dung phụ đề trình phát vừa nhận, (2) tải lại URL có `pot` của trình phát với `fmt=json3`, (3) `baseUrl`. Không được thì bật phụ đề một lần cho trình phát tự tải, rồi tắt lại nếu trước đó đang tắt.
- Phụ đề tự sinh: extension gửi từng mẩu (giới hạn mỗi mẩu ≤ 1 s), app ghép câu bằng `SentenceMerger` (lặng ≥ 0,6 s, dấu câu, ≤ 12 s, ≤ 25 từ).
- Phụ đề tay: ghép nhẹ các nửa câu (lặng < 0,25 s, ≤ 8 s) để giọng liền mạch.
- Quảng cáo, video đang tải: gửi `playing: false` → app dừng đọc.
- Đồng hồ: `DubClock.sync` chỉ đặt lại khi đổi phát/dừng, đổi tốc độ, hoặc lệch > 80 ms (đường truyền rung nhẹ không làm giật).
- Hạ tiếng: `duck` khi còn 150 ms tới câu (giọng đã sẵn), `unduck` 300 ms sau khi đọc xong; extension đổi âm lượng mượt trong 120/250 ms.
- Extension im quá 2 s → app coi như video dừng.

## Giao thức (cổng 38600, chỉ 127.0.0.1)
Như mục 6.3 bản thiết kế, thêm:
- `GET /v1/hello` → `{app, paired, duckVolume, videoId, title, translated, total, status}`.
- `POST /v1/settings {duckVolume}` (thanh âm lượng trong popup).
- `GET /v1/debug` → số đo lệch giờ, câu bỏ, danh sách câu (để kiểm thử).
- Lệnh app → extension thêm `seek {time}`, `rate {rate}` (nút trong app, bấm vào câu để nghe).
- WebSocket nhận token qua `?token=` (trình duyệt không cho đặt header khi mở WebSocket).
- Bảo mật: yêu cầu có `Origin` khác `chrome-extension://…` bị từ chối (403). POST bắt buộc Origin đúng extension đã ghép + token. Chrome không gửi Origin cho GET từ service worker nên GET chỉ cần token.

## File mới / sửa
| File | Việc |
|---|---|
| `DubMac/BridgeServer.swift` | HTTP + WebSocket (RFC 6455) tự viết trên Network.framework; ghép đôi bằng hộp thoại; token trong UserDefaults (`bridgeToken`, `bridgeExtId`) |
| `DubCore/SentenceMerger.swift` | Ghép mẩu phụ đề tự sinh thành câu; `mergeManual` cho phụ đề tay |
| `DubCore/DubPlanner.swift` | `DubClock.sync` |
| `DubCore/Models.swift` | `SourceLanguage.other` (ngôn ngữ khác, model tự nhận), `from(code:)` |
| `DubMac/DubScheduler.swift` | `onWillSpeak` (hạ tiếng trước 150 ms) |
| `DubMac/DubController.swift` | Nguồn Chrome: nhận video/trạng thái/đóng tab, hạ tiếng, điều khiển video từ app |
| `DubMac/ContentView.swift` | Mục "Nguồn: Chrome (extension)", thanh "Tiếng video gốc khi đang đọc" |
| `extension/*` | manifest, yt-hook.js, yt-content.js, background.js, popup |

Biến môi trường chỉ dùng khi kiểm thử tự động: `LIVEDUB_AUTOPAIR=1` (tự đồng ý ghép đôi).

## Đã thử
- 28/28 kiểm tra logic (thêm ghép câu, đồng hồ).
- Extension giả (script nói đúng giao thức, video 2 phút, tua 30→60 s, dừng 3 s, ×1,5):
  trang lạ bị chặn (403), chưa ghép đôi bị chặn (401), extId sai Origin bị chặn (400);
  hạ tiếng trước câu TB 155 ms, âm lượng 0,15; đọc 25 câu, bỏ 0; lệch TB 7 ms, tối đa 32 ms.
- Chrome thật: extension nạp được, hộp thoại ghép đôi hiện đúng, người dùng bấm Cho phép → ghép đôi xong.
- Chrome điều khiển tự động: YouTube trả phụ đề rỗng cho trình duyệt tự động (cả trình phát YouTube cũng không hiện phụ đề),
  nên phần tải phụ đề phải thử trên Chrome thường của người dùng.

## Sửa sau khi thử trên Chrome thật
- Phụ đề YouTube tải được trên Chrome thường (video Kurzgesagt: 105 dòng phụ đề tay → 92 câu).
- llama-server còn sót từ lần chạy trước giữ cổng 8090 → app không bật được bộ dịch. Nay ghi pid vào `cache/llama-server.pid`:
  cùng model thì dùng lại, khác model thì tắt máy chủ cũ.
- Bản dịch có "N|" ở đầu câu và đôi khi lệch dòng (model 4B chép chữ "N" trong prompt, chép lại câu ngữ cảnh).
  Sửa prompt (ví dụ cụ thể `1| …`), bỏ tiền tố "N|"/số lặp, phát hiện dòng chép câu ngữ cảnh → chia lô dịch lại.
  Khoá cache thêm `-p2` để bỏ bản dịch cũ lỗi.
- Đỡ chậm lúc đầu: bật sẵn model khi mở app (~3 s); 2 lô dịch chạy song song; lô đầu 4 câu bắt đầu từ chỗ đang xem
  (dùng vị trí video tới trước cả phụ đề).
- Chờ giọng: bấm lồng tiếng rồi phát → app tạm dừng video tới khi 4 câu tới đã dịch và có giọng (thử thật: dừng 15 s rồi tự phát,
  đọc đủ câu không bỏ câu nào). Đang xem mà câu sắp tới chưa có giọng (tua tới chỗ chưa dịch) thì cũng tạm dừng chờ 2 câu.
  Người dùng tự bấm phát trong lúc chờ thì thôi chờ; chờ quá 45 s thì phát tiếp.
- App mở lại → extension tự gửi lại video đang lồng tiếng.
- Bấm "Dịch lại" nhiều lần: lượt dịch cũ không bị huỷ hẳn, vẫn chiếm khe của llama-server. Nay mỗi lượt có mã riêng
  (`translateGen`), yêu cầu HTTP bị đóng ngay khi huỷ (`Task.checkCancellation` trong vòng đọc SSE) — đo: 3 → 2 yêu cầu đang chạy
  0,7 s sau khi huỷ.
- "Khậc khậc" khi sang câu: app ra lệnh phát/dừng video, nhưng trạng thái cũ còn trên đường truyền làm đồng hồ bật/tắt liên tục,
  giọng vừa đọc bị dừng. Nay trong 1 s sau lệnh, trạng thái ngược với lệnh bị bỏ qua.
- Gemma 4 12B trên MacBook Air M1 16 GB: nạp 12 s (chạy một mình), tạo chữ ~7,5 token/s (4B ~22 token/s), chậm ~3 lần;
  chạy cùng app khác thì thiếu RAM, còn ~4 token/s. Dùng ngữ cảnh 4096 cho 12B để đỡ RAM, ghi rõ trong cài đặt.

## Chọn model dịch (3 model nhỏ)
Đã xoá Gemma 4 12B (quá chậm trên MacBook Air M1 16 GB). Mức "Trên máy" có nút chọn 1 trong 3 model:

| Model | File | Nơi để | Dung lượng | 30 câu Kurzgesagt (116 s lời thoại) |
|---|---|---|---|---|
| Gemma 3 4B | `gemma-3-4B-it-QAT-Q4_0.gguf` | LiveSub/data (dùng chung, chỉ đọc) | 2,4 GB | lô đầu 3,7 s · 50 s |
| Gemma 4 E4B | `gemma-4-E4B_q4_0-it.gguf` (google/gemma-4-E4B-it-qat-q4_0-gguf) | `LiveDub/models` | 5,2 GB | lô đầu 4,2 s · 54 s |
| Qwen3.5 4B | `Qwen_Qwen3.5-4B-Q4_K_M.gguf` (bartowski/Qwen_Qwen3.5-4B-GGUF) | `LiveDub/models` | 3,0 GB | lô đầu 5,4 s · 51 s |

Chất lượng: Gemma 4 E4B hiểu đúng nghĩa nhất ("AI slop" → "nội dung rác của AI", "Generative AI" → "AI tạo sinh");
Gemma 3 4B hay chêm "đấy"; Qwen3.5 4B vài chỗ sai nghĩa. Mỗi model có cache bản dịch riêng; đổi model thì app bật sẵn model mới.
`LiveDub/models/` không đưa vào git.
- App tốn ~55% CPU dù đang nghỉ: DubController đổi `now`/`voicedAhead` ~10 lần/giây → SwiftUI vẽ lại cả cửa sổ
  (danh sách 552 câu, bảng cài đặt). Tách số liệu đổi liên tục sang `LiveState`, `CueRow` không đọc controller
  (Equatable), `lastStateAt` của BridgeServer bỏ @Published → còn ~5–10% CPU khi nghỉ.
- Lồng tiếng Chrome: chỉ dịch trước ≤ 90 s so với chỗ đang xem (dịch xa hơn làm VieNeu chậm từ ~0,8 lên ~1,2 s
  cho mỗi 1 s giọng → video phải dừng chờ giọng). Piper chỉ ~0,09 s cho 1 s giọng.
- Chuyển câu mượt hơn ("khậc" khi sang câu): trước đây 114/161 câu bị cắt ngang (nhỏ dần 60 ms, 6 bậc, rồi tắt cứng khi câu sau
  vào) và 61/161 câu đọc nhanh ≥ ×1,15. Sửa: câu trước còn ≤ 0,6 s thì cho đọc nốt, câu sau vào trễ một chút;
  phải cắt thì nhỏ dần 150 ms (~25 bậc, đường cong mềm) và tắt hẳn trước khi câu sau vào; mỗi câu giọng tự vào/ra nhỏ dần
  10/40 ms; tốc độ tính theo thời gian tới câu sau (không chỉ thời lượng câu), trần ×1,3; prompt dặn số từ tối đa
  (~3,8 từ/giây, đo VieNeu ~3,5 âm tiết/giây). Cache bản dịch `-p3`.
  Thử 55 câu phụ đề tự sinh dày (173 s, VieNeu): cắt 6, đọc nốt 21, bỏ 0; tốc độ ≥ ×1,15 còn 9/53.
  Đánh đổi: câu vào trễ tối đa ~0,6 s khi câu trước đọc nốt (lệch TB 129 ms).
- Giọng thỉnh thoảng dừng hẳn, video dừng "Đang chuẩn bị giọng đọc 0/3 câu…", máy đứng yên (gặp ở video phụ đề tự sinh tiếng Ả Rập):
  bộ tổng hợp giọng đứng ở một câu đã trôi qua mà chưa dịch (thường là câu chỉ có dấu câu "،", ".", "\""), chờ bản dịch;
  bộ dịch không quay lại câu đã qua; app dừng video chờ giọng nên câu đó không bao giờ bị bỏ → chờ nhau mãi.
  Sửa: câu chưa dịch mà đã qua thì bỏ qua (cả khi tổng hợp giọng lẫn khi đếm câu đủ giọng để phát tiếp); câu chỉ có dấu câu /
  tiếng động bị bỏ ngay lúc nạp; tổng hợp hỏng 2 lần thì bỏ câu đó; bộ giọng im quá 60 s thì khởi động lại.
- Log luôn bật: `cache/livedub.log` (quá 5 MB đổi sang `livedub.old.log`). `/v1/debug` thêm nextIndex, câu đang tổng hợp, câu quanh vị trí xem.
- `NeuralBackend.isAvailable` chỉ kiểm tra ổ đĩa một lần (trước đây ~10 lần/giây trên luồng chính).
- Âm lượng (1.0.2):
  - Extension: các lần hạ / trả tiếng chồng nhau (lần mới tới khi lần cũ còn đang đổi dần) làm mức "bình thường" bị nhớ sai →
    video nhỏ dần (thử 20 lần: 80% → 58%). Sau quảng cáo YouTube tự đặt lại âm lượng → extension không hạ tiếng lại được.
    Sửa: mỗi lúc chỉ một lần đổi âm lượng (lần mới huỷ lần cũ); nhớ riêng mức bình thường của người dùng; 4 lần/giây theo dõi
    âm lượng do người dùng / YouTube đổi (sau quảng cáo, kéo thanh YouTube) rồi giữ đúng mức hạ; không đụng âm lượng lúc quảng cáo.
    Thử trên trang giả: 12/12 trường hợp đúng.
  - App: giọng > 100% trước đây chỉ áp dụng từ câu sau và bị giới hạn mềm nên gần như không to thêm.
    Nay dùng bộ giới hạn đỉnh của macOS (AUPeakLimiter): tăng ngay giữa câu, 200% ≈ +12 dB, đỉnh không vượt mức rè.
