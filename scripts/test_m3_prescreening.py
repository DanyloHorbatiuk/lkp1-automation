import json
import os
import time
import urllib.request
import urllib.error
from pathlib import Path

MODEL = "gemini-3.5-flash"  # швидка мультимодальна модель (текст, голос, фото)
DELAY_SEC = 4.5             # пауза між запитами, щоб не впиратися в free-tier RPM

def load_env_key(env_path: Path) -> str:
    if os.getenv("GEMINI_API_KEY"):
        return os.environ["GEMINI_API_KEY"]
    if env_path.exists():
        for line in env_path.read_text(encoding="utf-8").splitlines():
            line = line.strip()
            if line and not line.startswith("#") and "=" in line:
                k, v = line.split("=", 1)
                if k.strip() == "GEMINI_API_KEY":
                    return v.strip().strip('"').strip("'")
    raise RuntimeError("Не знайдено GEMINI_API_KEY у змінних середовища або .env")

def call_gemini(api_key: str, system_prompt: str, schema: dict, user_text: str) -> tuple[dict, float]:
    url = f"https://generativelanguage.googleapis.com/v1beta/models/{MODEL}:generateContent?key={api_key}"
    payload = {
        "systemInstruction": {"parts": [{"text": system_prompt}]},
        "contents": [{"role": "user", "parts": [{"text": user_text}]}],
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
    with urllib.request.urlopen(req, timeout=30) as resp:
        data = json.loads(resp.read().decode("utf-8"))
    elapsed = time.perf_counter() - t0
    raw_text = data["candidates"][0]["content"]["parts"][0]["text"]
    return json.loads(raw_text), elapsed

def main():
    root = Path(__file__).resolve().parent.parent
    api_key = load_env_key(root / ".env")
    system_prompt = (root / "prompts/m3_prescreening_prompt.txt").read_text(encoding="utf-8")
    schema = json.loads((root / "prompts/m3_prescreening_schema.json").read_text(encoding="utf-8"))
    cases = json.loads((root / "prompts/m3_test_cases.json").read_text(encoding="utf-8"))

    node_ok = 0
    sev_ok = 0
    dangerous_missed = 0
    latencies = []
    results = []

    print(f"Запуск тесту на {len(cases)} скаргах ({MODEL})...\n")
    for idx, c in enumerate(cases, 1):
        context_prompt = (
            f"Модель автобуса: Електрон А185 (борт №204, пробіг 249850 км)\n"
            f"Останні ремонти: 14 днів тому — заміна лампи фари H7 (електрика).\n"
            f"Джерело скарги: {c['source']}\n"
            f"Скарга: {c['text']}"
        )
        try:
            pred, sec = call_gemini(api_key, system_prompt, schema, context_prompt)
            latencies.append(sec)
            n_match = pred["node"] == c["expected_node"]
            s_match = pred["severity"] == c["expected_criticality"]
            if n_match:
                node_ok += 1
            if s_match:
                sev_ok += 1
            if c["is_dangerous"] and pred["severity"] != "CRITICAL":
                dangerous_missed += 1

            mark = "OK" if (n_match and s_match) else "DIFF"
            print(
                f"[{c['id']:02d}] {mark:4s} | {sec:4.1f}s | "
                f"node: {pred['node']} (очік. {c['expected_node']}) | "
                f"sev: {pred['severity']} (очік. {c['expected_criticality']})"
            )
            results.append({"id": c["id"], "expected": c, "predicted": pred, "latency_sec": round(sec, 2)})
        except urllib.error.HTTPError as e:
            print(f"[{c['id']:02d}] HTTP ERROR {e.code}: {e.read().decode('utf-8', errors='ignore')[:200]}")
        except Exception as e:
            print(f"[{c['id']:02d}] ERROR: {e}")

        if idx < len(cases):
            time.sleep(DELAY_SEC)

    avg_sec = sum(latencies) / len(latencies) if latencies else 0
    max_sec = max(latencies) if latencies else 0
    print("\n--- ПІДСУМОК ПЕРЕВІРКИ ---")
    print(f"Вузол вірно:            {node_ok}/{len(cases)} (мінімум за ТЗ: 16/20)")
    print(f"Критичність вірно:      {sev_ok}/{len(cases)}")
    print(f"Пропущено небезпечних:  {dangerous_missed} (має бути 0)")
    print(f"Час відповіді (сер/макс): {avg_sec:.2f}s / {max_sec:.2f}s (ліміт: <15s)")

    out_file = root / "prompts/m3_eval_baseline.json"
    out_file.write_text(json.dumps(results, ensure_ascii=False, indent=2), encoding="utf-8")
    print(f"Детальний звіт збережено у {out_file}")

if __name__ == "__main__":
    main()
