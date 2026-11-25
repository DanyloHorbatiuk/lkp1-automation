#!/usr/bin/env python3
"""
М4 · Перевірка якості класифікації звернень (п. 2–3 плану М4). Лише стандартна бібліотека.

Проганяє prompts/m4_test_cases.json через Gemini з ТИМ САМИМ промптом і JSON-схемою,
що й workflow «M4 · Бот пасажирів» (обидва беруть їх із prompts/m4_classification.md;
у БД їх завантажує scripts/db_migrate.sh), і рахує точність. Критерій: ≥ 17 з 20.
Змінили промпт → python3 scripts/m4_eval.py → ./scripts/db_migrate.sh (оновить промпт у БД).
Модель має збігатися з app_config 'm4.gemini_model' (за замовч. gemini-3.5-flash-lite).

  python3 scripts/m4_eval.py                   # ключ — з .env (GEMINI_API_KEY_M4)
  python3 scripts/m4_eval.py --model gemini-3.6-flash
  python3 scripts/m4_eval.py --save prompts/m4_eval_result.json

Код виходу 0 — критерій виконано, 1 — ні.
"""
import argparse, json, os, pathlib, re, sys, time, urllib.error, urllib.request

ROOT = pathlib.Path(__file__).resolve().parent.parent


def load_dotenv():
    f = ROOT / '.env'
    if f.exists():
        for line in f.read_text(encoding='utf8').splitlines():
            m = re.match(r'^\s*([A-Z0-9_]+)\s*=\s*(.*?)\s*(#.*)?$', line)
            if m and m.group(1) not in os.environ:
                os.environ[m.group(1)] = m.group(2).strip('\'"')


def build_request(prompt, schema, text):
    """Той самий формат запиту, що у вузлі «Gemini: запит» workflow."""
    return {
        'systemInstruction': {'parts': [{'text': prompt}]},
        'contents': [{'role': 'user', 'parts': [{'text': 'Звернення пасажира (текст):\n' + text}]}],
        'generationConfig': {'temperature': 0, 'responseMimeType': 'application/json', 'responseSchema': schema},
    }


def parse_answer(resp):
    txt = ''.join(p.get('text', '') for p in resp['candidates'][0]['content']['parts'])
    try:
        return json.loads(txt)
    except json.JSONDecodeError:
        m = re.search(r'\{.*\}', txt, re.S)
        return json.loads(m.group(0)) if m else {}


def call(base, model, key, body, retries=3):
    url = f'{base.rstrip("/")}/v1beta/models/{model}:generateContent'
    data = json.dumps(body).encode()
    for attempt in range(retries):
        req = urllib.request.Request(url, data=data, headers={'Content-Type': 'application/json', 'x-goog-api-key': key})
        try:
            with urllib.request.urlopen(req, timeout=60) as r:
                return json.load(r)
        except urllib.error.HTTPError as e:
            msg = e.read().decode()[:300]
            if e.code in (429, 500, 503) and attempt < retries - 1:
                time.sleep(5 * (attempt + 1)); continue
            raise RuntimeError(f'HTTP {e.code}: {msg}')


def main():
    load_dotenv()
    p = argparse.ArgumentParser()
    p.add_argument('--model', default=os.environ.get('GEMINI_MODEL', 'gemini-3.5-flash-lite'))
    p.add_argument('--save', help='зберегти детальні результати у JSON')
    p.add_argument('--pause', type=float, default=1.0, help='пауза між запитами, с (ліміти free tier)')
    a = p.parse_args()
    key = os.environ.get('GEMINI_API_KEY_M4')
    if not key:
        sys.exit('Немає GEMINI_API_KEY_M4 у .env')
    base = os.environ.get('GEMINI_BASE_URL', 'https://generativelanguage.googleapis.com')
    sys.path.insert(0, str(ROOT / 'scripts'))
    from m4_prompt import load
    prompt, schema = load()
    tests = json.loads((ROOT / 'prompts' / 'm4_test_cases.json').read_text(encoding='utf8'))

    print(f'Модель: {a.model}, звернень: {len(tests)}\n')
    rows, ok = [], 0
    for t in tests:
        try:
            ans = parse_answer(call(base, a.model, key, build_request(prompt, schema, t['text'])))
        except Exception as e:
            ans = {'category': f'ПОМИЛКА: {e}'}
        hit = ans.get('category') == t['expected_category']
        ok += hit
        urg = ''
        if t.get('expected_urgency') == 'high':
            urg = '  терміновість ' + ('✓' if ans.get('urgency') == 'high' else f'✗ ({ans.get("urgency")}; правила в коді піднімуть до high)')
        print(f'{"✓" if hit else "✗"} {t["id"]:>2}. {t["text"][:60]:<60} → {ans.get("category")}'
              + ('' if hit else f'  (очікувалось: {t["expected_category"]})') + urg)
        rows.append({**t, 'answer': ans, 'correct': hit})
        time.sleep(a.pause)

    print(f'\nТочність: {ok}/{len(tests)} ({100 * ok / len(tests):.0f}%). Критерій ≥ 17: {"ВИКОНАНО ✅" if ok >= 17 else "НЕ виконано ❌"}')
    cats = sorted({t['expected_category'] for t in tests})
    print('\nПо категоріях:')
    for c in cats:
        sub = [r for r in rows if r['expected_category'] == c]
        print(f'  {c:<14} {sum(r["correct"] for r in sub)}/{len(sub)}')
    if a.save:
        pathlib.Path(a.save).write_text(json.dumps({'model': a.model, 'correct': ok, 'total': len(tests), 'rows': rows},
                                                   ensure_ascii=False, indent=2), encoding='utf8')
        print(f'\nДеталі: {a.save}')
    sys.exit(0 if ok >= 17 else 1)


if __name__ == '__main__':
    main()
