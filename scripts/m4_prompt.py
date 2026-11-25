#!/usr/bin/env python3
"""
М4 · Розбір prompts/m4_classification.md → (системний промпт, JSON-схема).
  python3 scripts/m4_prompt.py --sql    # SQL для завантаження в таблицю m4_prompts (використовує db_migrate.sh)
Той самий розбір використовує scripts/m4_eval.py — тож перевіряється саме той промпт, що працює в боті.
"""
import json, pathlib, re, sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
FILE = ROOT / 'prompts' / 'm4_classification.md'


def load(path=FILE):
    md = pathlib.Path(path).read_text(encoding='utf8')
    m = re.search(r'^## Системний промпт\s*\n(.*?)^## ', md, re.S | re.M)
    s = re.search(r'^## JSON-схема відповіді\s*\n.*?```json\s*\n(.*?)```', md, re.S | re.M)
    if not m or not s:
        sys.exit(f'{path}: не знайдено розділів «## Системний промпт» / «## JSON-схема відповіді»')
    return m.group(1).strip(), json.loads(s.group(1))


def sql():
    prompt, schema = load()
    tag = '$m4prompt$'
    assert tag not in prompt
    return (f"INSERT INTO m4_prompts (name, content, schema) VALUES ('m4_classify', {tag}{prompt}{tag}, "
            f"{tag}{json.dumps(schema, ensure_ascii=False)}{tag}::jsonb)\n"
            "ON CONFLICT (name) DO UPDATE SET content = EXCLUDED.content, schema = EXCLUDED.schema, updated_at = now();\n")


if __name__ == '__main__':
    if '--sql' in sys.argv:
        sys.stdout.write(sql())
    else:
        p, s = load()
        print(p[:300] + '…\n'); print(json.dumps(s, ensure_ascii=False)[:300])
