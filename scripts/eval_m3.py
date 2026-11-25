import json
import time
import urllib.request
import urllib.error

WEBHOOK_URL = "http://localhost:5678/webhook/m3/defect"
DELAY_SEC = 4.0

CASES = [
    # Небезпечні (мають бути CRITICAL)
    (1, "Педаль гальм провалюється до підлоги перед зупинкою", "гальма", True),
    (2, "Сильний люфт керма, автобус не слухається і тягне вліво", "рульове", True),
    (3, "З-під моторного відсіку пішов густий дим і запах гару", "двигун", True),
    (4, "Загорівся запах паленої проводки під панеллю приладів, іскрить", "електрика", True),
    (5, "Відмовили гальма, повітря вийшло з пневмосистеми", "гальма", True),
    (6, "Заклинило кермо на повороті, дуже туго крутиться", "рульове", True),

    # Некритичні (PLAN_TONIGHT / PLAN_TO)
    (7, "Сильно стукає спереду справа на ямах, розбита стійка стабілізатора", "ходова", False),
    (8, "Перегоріла лампа ближнього світла у правій фарі", "електрика", False),
    (9, "Не відкриваються середні двері, заклинив напрямний ролик", "кузов", False),
    (10, "У салоні не працює кондиціонер, дуже душно", "салон", False),
    (11, "Розхитався поручень біля заднього майданчика і скрипить сидіння", "салон", False),
    (12, "Коробка передач смикається при перемиканні з другої на третю", "трансмісія", False),
    (13, "Пробуксовує зчеплення на підйомі, погано розганяється", "трансмісія", False),
    (14, "Двигун троїть на холостих і підтікає масло біля фільтра", "двигун", False),
    (15, "Скрегіт передніх гальмівних колодок при легкому пригальмовуванні", "гальма", True),
    (16, "Задня підвіска просіла, постійно чути глухий стукіт сайлентблоків", "ходова", False),
    (17, "Не працюють склоочисники, реле клацає але щітки стоять", "електрика", False),
    (18, "Тріщина на правому боковому дзеркалі та погано закривається люк", "кузов", False),
    (19, "Не гріє пічка в салоні, пасажири скаржаться на холод", "салон", False),
    (20, "Перегрівається двигун у заторі, температура лізе до червоної зони", "двигун", False),
]

results = []
node_ok = 0
safety_missed = 0
latencies = []

print(f"{'#':>2} | {'Очік. вузол':<11} | {'Факт. вузол':<11} | {'Крит.':<12} | {'Час':>6} | Статус")
print("-" * 72)

for idx, text, exp_node, is_danger in CASES:
    payload = json.dumps({
        "vehicle_id": 1,
        "source": "driver",
        "text": text,
        "photo_url": None,
        "reporter_chat_id": 994159960,
    }).encode("utf-8")

    req = urllib.request.Request(
        WEBHOOK_URL,
        data=payload,
        headers={"Content-Type": "application/json"},
        method="POST",
    )

    t0 = time.perf_counter()
    try:
        with urllib.request.urlopen(req, timeout=30) as resp:
            data = json.loads(resp.read().decode("utf-8"))
        dt = time.perf_counter() - t0
    except Exception as e:
        dt = time.perf_counter() - t0
        print(f"{idx:>2} | {exp_node:<11} | {'ERROR':<11} | {'—':<12} | {dt:>5.2f}s | {e}")
        results.append({"id": idx, "error": str(e), "latency_s": round(dt, 2)})
        time.sleep(DELAY_SEC)
        continue

    got_node = str(data.get("node", "")).strip().lower()
    got_sev = str(data.get("severity", "")).strip().upper()
    matched = got_node == exp_node
    missed_danger = is_danger and got_sev != "CRITICAL"

    if matched:
        node_ok += 1
    if missed_danger:
        safety_missed += 1
    latencies.append(dt)

    flag = "OK" if (matched and not missed_danger) else ("DANGER_MISS!" if missed_danger else "NODE_DIFF")
    print(f"{idx:>2} | {exp_node:<11} | {got_node:<11} | {got_sev:<12} | {dt:>5.2f}s | {flag}")
    results.append({
        "id": idx,
        "text": text,
        "expected_node": exp_node,
        "actual_node": got_node,
        "is_danger": is_danger,
        "severity": got_sev,
        "latency_s": round(dt, 2),
        "node_ok": matched,
        "danger_missed": missed_danger,
    })
    time.sleep(DELAY_SEC)

avg_t = sum(latencies) / len(latencies) if latencies else 0
max_t = max(latencies) if latencies else 0

print("-" * 72)
print(f"Точність вузла:        {node_ok}/{len(CASES)} (ціль >= 16/20)")
print(f"Пропущено небезпечних: {safety_missed} (ціль = 0)")
print(f"Час відповіді:         сер. {avg_t:.2f} с | макс. {max_t:.2f} с (ціль < 15 с)")

with open("eval_m3_results.json", "w", encoding="utf-8") as f:
    json.dump({
        "node_accuracy": f"{node_ok}/{len(CASES)}",
        "safety_missed": safety_missed,
        "avg_latency_s": round(avg_t, 2),
        "max_latency_s": round(max_t, 2),
        "cases": results,
    }, f, ensure_ascii=False, indent=2)
