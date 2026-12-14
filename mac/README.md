# TA-LiveDub

Lồng tiếng Việt cho video (YouTube, mạng xã hội…), chạy hoàn toàn trên máy: model dịch local (Gemma) và giọng đọc local (Piper, VieNeu, Apple).

- Thiết kế: `../LiveSub/docs/KIEN-TRUC-APP-LONG-TIENG.md`
- Tiến độ: `docs/GIAI-DOAN-1.md`
- Build: `./build_app.sh` → `build/TA-LiveDub.app`. Đóng gói: `tools/make_dmg.sh` → `dist/TA-LiveDub-<phiên bản>.dmg`
- Bản 3.0.0 (Máy ngoài: dịch và tạo giọng trên TA-LiveSub Server ở máy khác): `docs/THAY-DOI-3.0.md`
- Dữ liệu model dùng chung (chỉ đọc): `../LiveSub/data`. Cache riêng: `cache/`.
