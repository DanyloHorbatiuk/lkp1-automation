import base64
import json
import mimetypes
import os
import sys
import time
import urllib.error
import urllib.request
from pathlib import Path

MODEL = os.getenv("GEMINI_MODEL", "gemini-3.5-flash")
DELAY_SEC = 4.5
IMG_EXTS = {".jpg", ".jpeg", ".png", ".webp"}


def load_env_key(env_path: Path) -> str:
    for key_name in ("GEMINI_API_KEY_M1", "GEMINI_API_KEY"):
        if os.getenv(key_name):
            return os.environ[key_name]
    if env_path.exists():
        for line in env_path.read_text(encoding="utf-8").splitlines():
            line = line.strip()
            if line and not line.startswith("#") and "=" in line:
                k, v = line.split("=", 1)
                if k.strip() in ("GEMINI_API_KEY_M1", "GEMINI_API_KEY"):
                    val = v.strip().strip('"').strip("'")
                    if val:
                        return val
    raise RuntimeError("Не знайдено GEMINI_API_KEY_M1 або GEMINI_API_KEY у .env")


def call_gemini_vision(api_key: str, system_prompt: str, schema: dict, img_path: Path, task_text: str) -> tuple[dict, float]:
    mime_type, _ = mimetypes.guess_type(img_path.name)
    mime_type = mime_type or "image/jpeg"
    img_b64 = base64.b64encode(img_path.read_bytes()).decode("ascii")

    url = f"https://generativelanguage.googleapis.com/v1beta/models/{MODEL}:generateContent?key={api_key}"
    payload = {
        "systemInstruction": {"parts": [{"text": system_prompt}]},
        "contents": [{
            "role": "user",
            "parts": [
                {"text": task_text},
                {"inlineData": {"mimeType": mime_type, "data": img_b64}},
            ],
        }],
        "generationConfig": {
            "temperature": 0.1,
            "responseMimeType": "application/json",
            "responseSchema": schema,
        },
    }

    req = urllib.request.Request(
        url,
        data=json.dumps(payload).encode("utf-8"),
        headers={"Content-Type": "application/json"},
        method="POST",
    )
    t0 = time.perf_counter()
    with urllib.request.urlopen(req, timeout=45) as resp:
        data = json.loads(resp.read().decode("utf-8"))
    elapsed = time.perf_counter() - t0
    raw_text = data["candidates"][0]["content"]["parts"][0]["text"]
    return json.loads(raw_text), elapsed


def main():
    if len(sys.argv) < 3 or sys.argv[1] not in ("dashboard", "receipt"):
        print("Використання:")
        print("  python scripts/test_m1_vision.py dashboard <файл_або_папка>")
        print("  python scripts/test_m1_vision.py receipt <файл_або_папка>")
        sys.exit(1)

    mode = sys.argv[1]
    target = Path(sys.argv[2])
    root = Path(__file__).resolve().parent.parent
    api_key = load_env_key(root / ".env")

    prompt_file = root / f"prompts/m1_{mode}_prompt.txt"
    schema_file = root / f"prompts/m1_{mode}_schema.json"
    system_prompt = prompt_file.read_text(encoding="utf-8")
    schema = json.loads(schema_file.read_text(encoding="utf-8"))

    task_text = (
        "Проаналізуй фото приладової панелі автобуса."
        if mode == "dashboard"
        else "Проаналізуй фото чека АЗС."
    )

    files = [target] if target.is_file() else sorted(
        p for p in target.iterdir() if p.is_file() and p.suffix.lower() in IMG_EXTS
    )
    if not files:
        print(f"Не знайдено зображень за шляхом: {target}")
        sys.exit(1)

    results = []
    latencies = []
    print(f"Режим: {mode} | Модель: {MODEL} | Файлів: {len(files)}\n")

    for idx, img in enumerate(files, 1):
        try:
            pred, sec = call_gemini_vision(api_key, system_prompt, schema, img, task_text)
            latencies.append(sec)
            if mode == "dashboard":
                summary = (
                    f"read={pred['is_readable']} | odo={pred['odometer_km']} | "
                    f"ind={pred['indicators']} | conf={pred['confidence']}"
                )
            else:
                summary = (
                    f"read={pred['is_readable']} | liters={pred['liters']} | "
                    f"total={pred['total_uah']} | station={pred['station']} | conf={pred['confidence']}"
                )
            print(f"[{idx:02d}] {img.name:25s} | {sec:4.1f}s | {summary}")
            results.append({"file": img.name, "latency_sec": round(sec, 2), "result": pred})
        except urllib.error.HTTPError as e:
            body = e.read().decode("utf-8", errors="ignore")[:250]
            print(f"[{idx:02d}] {img.name:25s} | HTTP {e.code}: {body}")
        except Exception as e:
            print(f"[{idx:02d}] {img.name:25s} | ERROR: {e}")

        if idx < len(files):
            time.sleep(DELAY_SEC)

    if latencies:
        print(f"\nСередній час: {sum(latencies)/len(latencies):.2f}s | Макс: {max(latencies):.2f}s")
        out_file = root / f"prompts/m1_{mode}_eval.json"
        out_file.write_text(json.dumps(results, ensure_ascii=False, indent=2), encoding="utf-8")
        print(f"Звіт збережено у {out_file}")


if __name__ == "__main__":
    main()