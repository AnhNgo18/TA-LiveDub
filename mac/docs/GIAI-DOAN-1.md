# TA-LiveDub — Giai đoạn 1: khung app và giọng đọc

Làm theo `LiveSub/docs/KIEN-TRUC-APP-LONG-TIENG.md` (mục 11, giai đoạn 1). Không sửa gì trong LiveSub.

## Build và chạy

| Lệnh | Kết quả |
|---|---|
| `./build_app.sh` | `build/TA-LiveDub.app` (một module `LiveDub`, `swiftc -O`, macOS 14, ký ad-hoc với bundle id `local.livedub.translator`) |
| `open build/TA-LiveDub.app` | Mở app |
| `tests/run_core_tests.sh` | Kiểm tra phần logic thuần (đọc phụ đề, đọc kết quả dịch theo lô, tốc độ đọc, cache) |
| `build/TA-LiveDub.app/Contents/MacOS/LiveDub --selftest tests/mau-2-phut.srt` | Tự kiểm tra không giao diện: dịch → tổng hợp giọng → phát theo đồng hồ giả, đo lệch giờ bằng tiếng thật |

Tuỳ chọn tự kiểm tra: `--engine piper|vieneu|apple`, `--tier fast|premium|api`, `--rate 1.5`, `--seek 30:60` (tới giây 30 thì tua tới 60), `--pause 75:3` (tới giây 75 dừng 3 s), `--until 45`.

Biến môi trường: `LIVEDUB_DATA` (thư mục dữ liệu), `LIVEDUB_HOME` (thư mục project), `LIVEDUB_DEBUG=/đường/dẫn.log` (ghi log).

## Các file

### Chép từ LiveSub
| File | Thay đổi |
|---|---|
| `DubCore/Translator.swift` | Thêm `complete(system:user:maxTokens:maxSeconds:)` vào protocol `Translator` để dịch theo lô (không streaming ra ngoài, timeout 60 s). `PromptBuilder`, `clean()` để `public`. Prompt dịch lẻ giữ nguyên. |
| `DubCore/Quality.swift`, `WordFilter.swift`, `Speaker.swift` | Chép nguyên. |
| `DubMac/NeuralBackend.swift` | Giữ nguyên giao thức stdin/stdout. Thêm `synthesize(text) → VoiceClip` (tổng hợp cả câu, chưa phát). Bỏ việc chép đè script vào thư mục dữ liệu (dữ liệu LiveSub chỉ đọc), thêm `PYTHONDONTWRITEBYTECODE=1`. |
| `DubMac/LlamaServer.swift` | Port **8090**, chọn Gemma 3 4B hoặc Gemma 4 12B (chỉ một model chạy một lúc), `-c 8192`, log ở `cache/llama-server.log`. |
| `build_app.sh`, `tools/make_dmg.sh`, `Resources/AppIcon.*` | Đổi tên app. (`make_dmg.sh` chưa sửa nội dung, để giai đoạn 5.) |

### Mới
| File | Việc |
|---|---|
| `DubCore/Models.swift` | `SourceLanguage`, `TextNormalizer`, `TranslateTier` (Nhanh/Cao cấp/API), `APIProvider`, `OverflowPolicy` |
| `DubCore/Cue.swift`, `CueStore.swift` | Câu phụ đề; tìm câu theo thời gian; cache bản dịch JSON theo `videoId` + model; xuất SRT |
| `DubCore/CaptionParser.swift` | SRT, WebVTT, YouTube json3 (câu và từng mẩu chữ cho giai đoạn 2) |
| `DubCore/BatchTranslator.swift` | Dịch theo lô 10 câu + 3 câu ngữ cảnh, đánh số `N| [Xs] câu`, sai số dòng thì chia đôi, còn 1 câu thì dịch lẻ; bỏ `[Music]`, `<skip>`, câu "bịa" |
| `DubCore/DubPlanner.swift` | `speed = clamp(dàiGiọng / (end − start + 0.3), base, 1.4)`; điểm cắt = đầu câu kế tiếp; `DubClock` (đồng hồ vị trí video) |
| `DubMac/ClipPlayer.swift` | `VoiceClip` (đổi về 48 kHz, cắt khoảng lặng đầu/cuối), giọng Apple tổng hợp ra bộ nhớ, bộ phát chạy liên tục + **tự đo độ trễ khởi động** để đọc sớm đúng bằng độ trễ đó |
| `DubMac/DubScheduler.swift` | Lịch phát 100 lần/giây: tới giờ thì đọc, chồng câu sau thì cắt (nhỏ dần 60 ms) hoặc tạm dừng video chờ, phát hiện tua (nhảy > 1,5 s), video dừng thì dừng đọc |
| `DubMac/DubController.swift` | Nối: nạp phụ đề → dịch (ưu tiên từ vị trí đang xem, lô đầu 4 câu cho nhanh) → tổng hợp trước 5 câu kế → phát |
| `DubMac/DubSettings.swift`, `ContentView.swift`, `App.swift`, `Support.swift`, `SelfTest.swift` | Cài đặt, giao diện, điểm vào, đường dẫn/RAM/Keychain, tự kiểm tra |

## Cài đặt (UserDefaults của `local.livedub.translator`, tách khỏi LiveSub)
`tier` (fast), `language` (en), `names`, `liveFilter`, `apiProvider`/`apiBaseURL`/`apiModel` (key trong Keychain service `LiveDub`),
`voiceEngine` (piper), `piperVoiceID` (tramvang), `vieneuVoiceID` (Thiện Minh), `appleVoiceID`, `speed` (1.0), `volume` (1.0),
`duckVolume` (0.15, dùng ở giai đoạn 2), `overflow` (trim), `dataDirectory`.

## Đã thử (2026-12-06, MacBook Air M1 16 GB, macOS 14.6)
- File `tests/mau-2-phut.srt` (35 câu, 2 phút, có `[Music]`, `[Applause]`).
- Dịch bằng Gemma 3 4B: 35 câu trong khoảng 35 giây (lô 10 câu ~9 s). Lần sau lấy từ cache, không bật model.
- Lệch giờ đo bằng tiếng thật (nghe bộ trộn âm thanh, cộng độ trễ loa):
  - Piper, ×1: trung bình 12 ms, tối đa 24 ms (33 câu).
  - VieNeu: trung bình 15 ms, tối đa 32 ms.
  - Apple: trung bình 37 ms, tối đa 87 ms.
  - Piper, video ×1,5 + tua 30 → 60 s + dừng 3 s: trung bình 42 ms, tối đa 118 ms; không bỏ câu nào.
- Kiểm tra logic: 21/21 đạt.

## Chưa làm ở giai đoạn này
- Khung phụ đề nổi (Overlay), `SentenceMerger`, extension Chrome, `BridgeServer`, hạ tiếng video gốc (giai đoạn 2).
- Dịch cao cấp chạy nền thay bản nhanh, giới hạn dung lượng cache, cache giọng (giai đoạn 3). Mức Cao cấp hiện chỉ là "dịch bằng 12B thay cho 4B".
- Giọng VieNeu tổng hợp chậm hơn (0,7–1,2 s/câu, câu đầu ~4 s); với câu dồn dập liên tục có thể không kịp — sẽ theo dõi ở giai đoạn 2.
