"""Các lựa chọn cố định, giống bản Mac (Sources/DubCore/Models.swift, Sources/DubMac/LlamaServer.swift)."""

APP_NAME = "TA-LiveDub"
VERSION = "3.0.1"

BRIDGE_PORT = 38600   # extension Chrome nói chuyện với app ở cổng này (giống bản Mac, extension dùng chung)
LLAMA_PORT = 8090     # llama-server của LiveDub (LiveSub dùng 8089)

# Đổi khi sửa cách dịch (prompt) để bỏ qua bản dịch cũ trong cache. Giữ đúng như bản Mac.
PROMPT_VERSION = "p3"

# mã: (tên hiển thị, tên trong prompt)
LANGUAGES = {
    "en": ("Tiếng Anh", "English"),
    "ja": ("Tiếng Nhật", "Japanese"),
    "zh-Hans": ("Tiếng Trung (giản thể)", "Simplified Chinese"),
    "zh-Hant": ("Tiếng Trung (phồn thể)", "Traditional Chinese"),
    "ko": ("Tiếng Hàn", "Korean"),
    "auto": ("Ngôn ngữ khác (tự nhận)", "foreign-language"),
}


def language_from_code(code: str) -> str | None:
    """Đoán từ mã ngôn ngữ của YouTube ("en", "en-US", "ja"…)."""
    c = (code or "").lower()
    if c.startswith("en"):
        return "en"
    if c.startswith("ja"):
        return "ja"
    if c.startswith("ko"):
        return "ko"
    if c in ("zh-tw", "zh-hk") or c.startswith("zh-hant"):
        return "zh-Hant"
    if c.startswith("zh"):
        return "zh-Hans"
    return None


def is_cjk(lang: str) -> bool:
    return lang not in ("en", "auto")


TIERS = {"fast": "Trên máy", "lan": "Máy khác", "api": "API"}

# Bản 3.0: nơi chạy model dịch + giọng đọc. Máy ngoài = máy khác trong mạng nhà chạy TA-LiveSub Server (bản 1.2+).
COMPUTE = {"local": "Máy này", "remote": "Máy ngoài"}

# Model dịch chạy trên máy (llama.cpp). Khoá giữ như bản Mac để cache bản dịch dùng chung được.
LOCAL_MODELS = {
    "gemma4B": dict(
        title="Gemma 3 4B", file="gemma-3-4B-it-QAT-Q4_0.gguf", cache_key="gemma3-4b",
        url="https://huggingface.co/lmstudio-community/gemma-3-4B-it-qat-GGUF/resolve/main/gemma-3-4B-it-QAT-Q4_0.gguf",
        bytes=2_363_511_904, vram=3_200_000_000,
        note="2,4 GB. Nhanh nhất, nhẹ nhất. Hợp card 4–6 GB."),
    "gemma4E4B": dict(
        title="Gemma 4 E4B", file="gemma-4-E4B_q4_0-it.gguf", cache_key="gemma4-e4b",
        url="https://huggingface.co/google/gemma-4-E4B-it-qat-q4_0-gguf/resolve/main/gemma-4-E4B_q4_0-it.gguf",
        bytes=5_154_941_280, vram=6_000_000_000,
        note="5,2 GB. Dịch đúng nghĩa và tự nhiên nhất. Cần card từ 8 GB (thiếu thì chạy chậm hơn)."),
    "qwen35_4B": dict(
        title="Qwen3.5 4B", file="Qwen_Qwen3.5-4B-Q4_K_M.gguf", cache_key="qwen35-4b",
        url="https://huggingface.co/bartowski/Qwen_Qwen3.5-4B-GGUF/resolve/main/Qwen_Qwen3.5-4B-Q4_K_M.gguf",
        bytes=3_013_027_808, vram=3_800_000_000,
        note="3,0 GB. Tốc độ như Gemma 3 4B, vài chỗ sai nghĩa."),
}

# (tên, địa chỉ mặc định, model mặc định)
API_PROVIDERS = {
    "anthropic": ("Anthropic (Claude)", "https://api.anthropic.com", "claude-haiku-5-5"),
    "openai": ("OpenAI", "https://api.openai.com/v1", "gpt-5-mini"),
    "gemini": ("Google Gemini", "https://generativelanguage.googleapis.com/v1beta/openai", "gemini-2.5-flash"),
    "custom": ("Tuỳ chỉnh (OpenAI-compatible)", "", ""),
}

SPEECH_ENGINES = {"piper": "Neural nhanh (Piper)", "vieneu": "Neural cao cấp (VieNeu)", "windows": "Giọng Windows"}

OVERFLOW = {
    "trim": "Cắt bớt khi chồng câu sau",
    "pauseVideo": "Tạm dừng video chờ đọc xong",
}
